#include "DesktopPort.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pthread.h>
#include <pwd.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

struct desktop {
    pid_t pid;
    int port;
    uint64_t seconds, micros;
};
static struct desktop verified;
static pthread_mutex_t verification_lock = PTHREAD_MUTEX_INITIALIZER;

static bool account_home(char home[PATH_MAX]) {
    struct passwd record, *user = NULL;
    char buffer[16384];
    return !getpwuid_r(geteuid(), &record, buffer, sizeof(buffer), &user) && user &&
           user->pw_dir && user->pw_dir[0] == '/' && strlcpy(home, user->pw_dir, PATH_MAX) < PATH_MAX;
}

static bool desktop_path(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) return false;
    const char *suffix = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT";
    if (!strcmp(path, suffix)) return true;
    char local[PATH_MAX];
    return account_home(local) && strlcat(local, suffix, sizeof(local)) < sizeof(local) && !strcmp(local, path);
}

static bool snapshot(pid_t pid, struct desktop *identity) {
    struct proc_bsdinfo info;
    if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        info.pbi_pid != (uint32_t)pid || info.pbi_uid != geteuid() || info.pbi_ruid != getuid() ||
        !info.pbi_start_tvsec || (info.pbi_flags & PROC_FLAG_INEXIT) || !desktop_path(pid)) return false;
    identity->pid = pid;
    identity->seconds = info.pbi_start_tvsec;
    identity->micros = info.pbi_start_tvusec;
    return true;
}

static bool same_process(struct desktop identity) {
    struct desktop now;
    return snapshot(identity.pid, &now) && now.seconds == identity.seconds && now.micros == identity.micros;
}

// Match DesktopIdentity's production signature policy against the running code.
// Recheck process birth time before using the result, even if the PID is reused.
static bool signed_desktop(pid_t pid) {
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &pid);
    if (!number) return false;
    const void *keys[] = { kSecGuestAttributePid }, *values[] = { number };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks,
                                               &kCFTypeDictionaryValueCallBacks);
    CFRelease(number);
    if (!attrs) return false;
    SecCodeRef code = NULL;
    SecRequirementRef policy = NULL;
    CFStringRef rule = CFSTR("anchor apple generic and identifier \"com.openai.codex\" and "
                             "certificate leaf[subject.OU] = \"2DC432GLL2\" and "
                             "certificate leaf[field.1.2.840.113635.100.6.1.13] exists");
    bool valid = SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &code) == errSecSuccess &&
                 SecRequirementCreateWithString(rule, kSecCSDefaultFlags, &policy) == errSecSuccess &&
                 SecCodeCheckValidity(code, kSecCSDefaultFlags, policy) == errSecSuccess;
    if (policy) CFRelease(policy);
    if (code) CFRelease(code);
    CFRelease(attrs);
    return valid;
}

static int numeric_port(const char *digits, size_t size) {
    if (size < 4 || size > 5 || digits[0] == '0') return -1;
    int port = 0;
    for (size_t i = 0; i < size; ++i) {
        if (digits[i] < '0' || digits[i] > '9') return -1;
        port = 10 * port + (digits[i] - '0');
    }
    return port >= 1024 && port <= 65535 ? port : -1;
}

// Read one byte at a time. Never consume the browser identifier on line two.
static int first_line(int fd) {
    char line[7];
    for (size_t i = 0; i < sizeof(line); ++i) {
        if (read(fd, &line[i], 1) != 1) return -1;
        if (line[i] == '\n') return numeric_port(line, i && line[i - 1] == '\r' ? i - 1 : i);
    }
    return -1;
}

static bool fresh_file(const struct stat *file, struct desktop identity) {
    struct timespec modified = file->st_mtimespec, now;
    if (!identity.seconds || clock_gettime(CLOCK_REALTIME, &now) || modified.tv_sec > now.tv_sec ||
        (modified.tv_sec == now.tv_sec && modified.tv_nsec > now.tv_nsec)) return false;
    struct timespec start = { .tv_sec = identity.seconds, .tv_nsec = identity.micros * 1000 };
    return modified.tv_sec > start.tv_sec || (modified.tv_sec == start.tv_sec && modified.tv_nsec >= start.tv_nsec);
}

// Anchor the fixed filename to a verified local directory. Do not follow
// symlinks anywhere in the path or wait for a writer on a substituted FIFO.
static int profile_port(const char *path, struct desktop identity) {
    if (path[0] != '/' || !path[1]) return -1;
    for (const char *part = path + 1; *part; ) {
        size_t length = strcspn(part, "/");
        if (!length || (length == 1 && *part == '.') || (length == 2 && !strncmp(part, "..", 2))) return -1;
        part += length;
        if (*part) ++part;
    }
    int dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
    if (dir < 0) return -1;
    struct statfs fs;
    struct stat folder, file;
    int fd = -1, port = -1;
    if (!fstatfs(dir, &fs) && (fs.f_flags & MNT_LOCAL) && !fstat(dir, &folder) &&
        folder.st_uid == geteuid() && !(folder.st_mode & 022)) {
        fd = openat(dir, "DevToolsActivePort", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | O_NOCTTY);
    }
    close(dir);
    if (fd < 0) return -1;
    if (!fstat(fd, &file) && S_ISREG(file.st_mode) && file.st_dev == folder.st_dev &&
        file.st_uid == geteuid() && !(file.st_mode & 022) && file.st_nlink == 1 &&
        file.st_size >= 5 && file.st_size <= 4096 && fresh_file(&file, identity)) {
        port = first_line(fd);
    }
    close(fd);
    return port;
}

static int dynamic_port(const char *profile, const char *home, struct desktop identity) {
    if (profile) return profile_port(profile, identity);
    if (!home) return -1;
    const char *names[] = {"Codex", "ChatGPT"};
    int port = -1;
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); ++i) {
        char path[PATH_MAX];
        int n = snprintf(path, sizeof(path), "%s/Library/Application Support/%s", home, names[i]);
        if (n <= 0 || (size_t)n >= sizeof(path)) return -1;
        int candidate = profile_port(path, identity);
        if (candidate < 0) continue;
        if (port != -1 && candidate != port) return -1;
        port = candidate;
    }
    return port;
}

// KERN_PROCARGS2 starts with argc, the executable path and padding. Inspect
// only the separate argv entries, never any trailing environment or metadata.
static int declared_port(const char *data, size_t size, struct desktop identity, const char *home) {
    int count;
    if (size <= sizeof(count)) return -1;
    memcpy(&count, data, sizeof(count));
    if (count < 2 || count > 4096) return -1;
    const char *end = data + size;
    const char *cursor = memchr(data + sizeof(count), 0, size - sizeof(count));
    if (!cursor) return -1;
    while (cursor < end && !*cursor) cursor++;
    int port = -1;
    bool address = false;
    const char *profile = NULL;
    const char key[] = "--remote-debugging-port=";
    const char dir[] = "--user-data-dir=";
    for (int i = 0; i < count; ++i) {
        const char *arg = cursor;
        const char *nul = memchr(cursor, 0, (size_t)(end - cursor));
        if (!nul) return -1;
        cursor = nul + 1;
        if (i == 0) continue;
        if (!strcmp(arg, "--")) break;
        if (!strncmp(arg, key, sizeof(key) - 1)) {
            if (port != -1) return -1;
            const char *digits = arg + sizeof(key) - 1;
            port = !strcmp(digits, "0") ? 0 : numeric_port(digits, (size_t)(nul - digits));
            if (port < 0) return -1;
        } else if (!strcmp(arg, "--remote-debugging-address=127.0.0.1")) {
            if (address) return -1;
            address = true;
        } else if (!strncmp(arg, dir, sizeof(dir) - 1)) {
            if (profile || !arg[sizeof(dir) - 1]) return -1;
            profile = arg + sizeof(dir) - 1;
        } else if (arg[0] == '-' || arg[0] == '/') {
            const char *name = arg + strspn(arg, "-/");
            if (!strncasecmp(name, "remote-debugging-", sizeof("remote-debugging-") - 1) ||
                !strncasecmp(name, "user-data-dir", sizeof("user-data-dir") - 1) ||
                !strcasecmp(name, "type") || !strncasecmp(name, "type=", 5)) return -1;
        }
    }
    return port == 0 ? dynamic_port(profile, home, identity) : port;
}

static int launch_port(struct desktop identity) {
    int mib[] = { CTL_KERN, KERN_PROCARGS2, identity.pid };
    char home[PATH_MAX];
    size_t length = ARG_MAX;
    char *data = malloc(length);
    if (!data) return -1;
    int port = sysctl(mib, 3, data, &length, NULL, 0) ? -1 :
               declared_port(data, length, identity, account_home(home) ? home : NULL);
    memset_s(data, ARG_MAX, 0, ARG_MAX);
    free(data);
    return port;
}

static bool loopback_address(const struct socket_info *info) {
    const struct in_sockinfo *ip = &info->soi_proto.pri_tcp.tcpsi_ini;
    if (info->soi_family == AF_INET)
        return ip->insi_laddr.ina_46.i46a_addr4.s_addr == htonl(INADDR_LOOPBACK);
    return info->soi_family == AF_INET6 && IN6_IS_ADDR_LOOPBACK(&ip->insi_laddr.ina_6);
}

// Inspect the specified host's own descriptors, matching just the declared
// TCP listener. The HTTP client uses numeric IPv4, so ::1 alone is insufficient.
static bool listener_snapshot(pid_t pid, int port, bool *retry) {
    int needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (needed <= 0 || needed > 1024 * 1024) return false;
    int capacity = needed + 32 * sizeof(struct proc_fdinfo);
    struct proc_fdinfo *list = malloc(capacity);
    if (!list) return false;
    int length = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, list, capacity);
    *retry = length == capacity;
    bool valid = length > 0 && length < capacity && length % sizeof(*list) == 0;
    bool found = false;
    for (size_t i = 0; valid && i < length / sizeof(*list); ++i) {
        if (list[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        int bytes = proc_pidfdinfo(pid, list[i].proc_fd, PROC_PIDFDSOCKETINFO, &socket, sizeof(socket));
        if (bytes != sizeof(socket)) {
            *retry = bytes <= 0 && (errno == EBADF || errno == ENOENT || errno == ENOTSOCK ||
                                    errno == EINVAL || errno == EINTR);
            valid = false;
            break;
        }
        const struct socket_info *info = &socket.psi;
        const struct tcp_sockinfo *tcp = &info->soi_proto.pri_tcp;
        if (info->soi_kind != SOCKINFO_TCP || tcp->tcpsi_state != TSI_S_LISTEN ||
            ntohs((uint16_t)tcp->tcpsi_ini.insi_lport) != port) continue;
        valid = loopback_address(info);
        if (valid && info->soi_family == AF_INET) found = true;
    }
    free(list);
    return valid && found;
}

// A socket may close between PROC_PIDLISTFDS and PROC_PIDFDSOCKETINFO.
// Discard the whole snapshot on churn. Never skip an uninspected socket.
static bool owns_listener(pid_t pid, int port) {
    for (int attempt = 0; attempt < 3; ++attempt) {
        bool retry = false;
        if (listener_snapshot(pid, port, &retry)) return true;
        if (!retry) return false;
    }
    return false;
}

int pulse_desktop_port(pid_t pid) {
    struct desktop identity = {0};
    if (!snapshot(pid, &identity) || !signed_desktop(pid) || !same_process(identity)) return -1;
    identity.port = launch_port(identity);
    if (identity.port < 0 || !owns_listener(pid, identity.port) || !same_process(identity)) return -1;
    pthread_mutex_lock(&verification_lock);
    verified = identity;
    pthread_mutex_unlock(&verification_lock);
    return identity.port;
}

int pulse_desktop_owns_port(pid_t pid, int port) {
    pthread_mutex_lock(&verification_lock);
    struct desktop identity = verified;
    pthread_mutex_unlock(&verification_lock);
    return pid > 1 && pid == identity.pid && port == identity.port &&
           same_process(identity) && owns_listener(pid, port) && same_process(identity);
}
