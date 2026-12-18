#include "DesktopPort.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <arpa/inet.h>
#include <libproc.h>
#include <limits.h>
#include <pthread.h>
#include <pwd.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

struct desktop {
    pid_t pid;
    int port;
    uint64_t seconds, micros;
};
static struct desktop verified;
static pthread_mutex_t verification_lock = PTHREAD_MUTEX_INITIALIZER;

static bool desktop_path(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) return false;
    const char *suffix = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT";
    if (!strcmp(path, suffix)) return true;
    struct passwd record, *user = NULL;
    char buffer[16384], local[PATH_MAX];
    if (getpwuid_r(geteuid(), &record, buffer, sizeof(buffer), &user) ||
        !user || !user->pw_dir || user->pw_dir[0] != '/') return false;
    int n = snprintf(local, sizeof(local), "%s%s", user->pw_dir, suffix);
    return n > 0 && (size_t)n < sizeof(local) && !strcmp(local, path);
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

// KERN_PROCARGS2 starts with argc, the executable path and padding. Inspect
// only the separate argv entries, never any trailing environment or metadata.
static int declared_port(const char *data, size_t size) {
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
    const char key[] = "--remote-debugging-port";
    const char bind[] = "--remote-debugging-address";
    for (int i = 0; i < count; ++i) {
        const char *arg = cursor;
        const char *nul = memchr(cursor, 0, (size_t)(end - cursor));
        if (!nul) return -1;
        cursor = nul + 1;
        if (i == 0) continue;
        if (!strcmp(arg, "--")) break;
        if (!strncmp(arg, key, sizeof(key) - 1)) {
            if (port != -1 || arg[sizeof(key) - 1] != '=') return -1;
            const char *digits = arg + sizeof(key);
            if (digits >= nul || nul - digits > 5 || digits[0] == '0') return -1;
            port = 0;
            while (digits < nul) {
                if (*digits < '0' || *digits > '9') return -1;
                port = 10 * port + (*digits++ - '0');
            }
            if (port < 1024 || port > 65535) return -1;
        } else if (!strncmp(arg, bind, sizeof(bind) - 1)) {
            if (address || strcmp(arg + sizeof(bind) - 1, "=127.0.0.1")) return -1;
            address = true;
        } else if (!strncmp(arg, "--remote-debugging-pipe", sizeof("--remote-debugging-pipe") - 1)) {
            return -1;
        }
    }
    return port;
}

static int launch_port(pid_t pid) {
    int mib[] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t length = ARG_MAX;
    char *data = malloc(length);
    if (!data) return -1;
    int port = sysctl(mib, 3, data, &length, NULL, 0) ? -1 : declared_port(data, length);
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
static bool owns_listener(pid_t pid, int port) {
    int needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (needed <= 0 || needed > 1024 * 1024) return false;
    int capacity = needed + 32 * sizeof(struct proc_fdinfo);
    struct proc_fdinfo *list = malloc(capacity);
    if (!list) return false;
    int length = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, list, capacity);
    bool valid = length > 0 && length < capacity && length % sizeof(*list) == 0;
    bool found = false;
    for (size_t i = 0; valid && i < length / sizeof(*list); ++i) {
        if (list[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        if (proc_pidfdinfo(pid, list[i].proc_fd, PROC_PIDFDSOCKETINFO, &socket, sizeof(socket)) != sizeof(socket)) {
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

int pulse_desktop_port(pid_t pid) {
    struct desktop identity;
    if (!snapshot(pid, &identity) || !signed_desktop(pid) || !same_process(identity)) return -1;
    identity.port = launch_port(pid);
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
