#include "LocalLink.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static int fail(int fd, int error) {
    if (fd >= 0) close(fd);
    errno = error;
    return -1;
}

static bool address(pid_t host, struct sockaddr_un *addr) {
    if (host <= 0) { errno = EINVAL; return false; }
    *addr = (struct sockaddr_un){ .sun_family = AF_UNIX, .sun_len = sizeof(*addr) };
    char *path = addr->sun_path;
    size_t capacity = sizeof(addr->sun_path);
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, path, capacity);
    if (n < 2 || n > capacity || path[0] != '/') { errno = ENAMETOOLONG; return false; }
    struct stat dir;
    if (lstat(path, &dir) < 0) return false;
    if (!S_ISDIR(dir.st_mode) || dir.st_uid != geteuid() || (dir.st_mode & 077)) {
        errno = EACCES;
        return false;
    }
    size_t space = capacity - n + 1;
    int written = snprintf(path + n - 1, space, "%scodexpulse-%d.sock", path[n-2] == '/' ? "" : "/", host);
    if (written < 0 || (size_t)written >= space) { errno = ENAMETOOLONG; return false; }
    return true;
}

static int configure(int fd, bool listener) {
    if (fd < 0) return -1;
    int yes = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0) return fail(fd, errno);
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, listener ? flags | O_NONBLOCK : flags & ~O_NONBLOCK) < 0) {
        return fail(fd, errno);
    }
    if (!listener) {
        struct timeval limit = { .tv_sec = 2 };
        if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit)) < 0 ||
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit)) < 0) return fail(fd, errno);
    }
    return fd;
}

// Validate the running code before consulting its signing information. An
// ad-hoc signature has no team identifier so compare the exact selected cdhash.
static CFDictionaryRef identity(SecCodeRef code) {
    CFDictionaryRef info = NULL;
    if (SecCodeCheckValidity(code, kSecCSDefaultFlags, NULL) != errSecSuccess ||
        SecCodeCopySigningInformation(code, kSecCSDynamicInformation, &info) != errSecSuccess) return NULL;
    return info;
}

static bool same_build(int fd) {
    uid_t user;
    gid_t group;
    audit_token_t token;
    socklen_t size = sizeof(token);
    if (getpeereid(fd, &user, &group) != 0 || user != geteuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) != 0 || size != sizeof(token)) return false;

    // Never look up a guest by PID. Bind validation to the kernel's audit token.
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
    if (!data) return false;
    const void *keys[] = { kSecGuestAttributeAudit }, *values[] = { data };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, values, 1,
                                               &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(data);
    if (!attrs) return false;
    SecCodeRef peer = NULL, self = NULL;
    bool matches = false;
    if (SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &peer) == errSecSuccess &&
        SecCodeCopySelf(kSecCSDefaultFlags, &self) == errSecSuccess) {
        CFDictionaryRef theirs = identity(peer), ours = identity(self);
        if (theirs && ours) {
            CFDataRef a = CFDictionaryGetValue(theirs, kSecCodeInfoUnique);
            CFDataRef b = CFDictionaryGetValue(ours, kSecCodeInfoUnique);
            CFURLRef path = CFDictionaryGetValue(theirs, kSecCodeInfoMainExecutable);
            CFURLRef here = CFDictionaryGetValue(ours, kSecCodeInfoMainExecutable);
            matches = a && b && path && here && CFGetTypeID(a) == CFDataGetTypeID() &&
                      CFDataGetLength(a) > 0 && CFEqual(a, b) && CFEqual(path, here);
        }
        if (theirs) CFRelease(theirs);
        if (ours) CFRelease(ours);
    }
    if (peer) CFRelease(peer);
    if (self) CFRelease(self);
    CFRelease(attrs);
    return matches;
}

static int authenticate(int fd) {
    if (configure(fd, false) < 0) return -1;
    if (!same_build(fd)) return fail(fd, EACCES);
    return fd;
}

// On macOS the listener's fstat inode differs from the on-disk socket.
// Remember the latter so cleanup can leave a replaced path alone.
struct binding {
    int fd;
    pid_t host;
    dev_t device;
    ino_t inode;
    struct binding *next;
};
static struct binding *bindings;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

int pulse_link_listen(pid_t host) {
    struct sockaddr_un addr;
    if (!address(host, &addr)) return -1;
    struct binding *record = calloc(1, sizeof(*record));
    if (!record) return -1;
    int fd = configure(socket(AF_UNIX, SOCK_STREAM, 0), true);
    // Never unlink an existing path on bind failure, even a stale socket.
    if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int error = errno;
        free(record);
        return fail(fd, error);
    }
    struct stat node;
    if (lstat(addr.sun_path, &node) < 0 || !S_ISSOCK(node.st_mode) || node.st_uid != geteuid()) {
        free(record);
        return fail(fd, EACCES);
    }
    *record = (struct binding){ .fd = fd, .host = host, .device = node.st_dev, .inode = node.st_ino };
    pthread_mutex_lock(&lock);
    record->next = bindings;
    bindings = record;
    pthread_mutex_unlock(&lock);
    if (fchmodat(AT_FDCWD, addr.sun_path, 0600, AT_SYMLINK_NOFOLLOW) < 0 || listen(fd, 4) < 0) {
        int error = errno;
        pulse_link_cleanup(fd, host);
        errno = error;
        return -1;
    }
    return fd;
}

int pulse_link_accept(int listener) {
    return authenticate(accept(listener, NULL, NULL));
}

int pulse_link_connect(pid_t host) {
    struct sockaddr_un addr;
    if (!address(host, &addr)) return -1;
    struct stat node;
    if (lstat(addr.sun_path, &node) < 0) return -1;
    if (!S_ISSOCK(node.st_mode) || node.st_uid != geteuid() || (node.st_mode & 077)) return fail(-1, EACCES);
    int fd = configure(socket(AF_UNIX, SOCK_STREAM, 0), true);
    if (fd < 0) return -1;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        if (errno != EINPROGRESS) return fail(fd, errno);
        struct pollfd p = { .fd = fd, .events = POLLOUT };
        int ready = poll(&p, 1, 300);
        if (ready <= 0) return fail(fd, ready == 0 ? ETIMEDOUT : errno);
        int error;
        socklen_t size = sizeof(error);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) != 0) return fail(fd, errno);
        if (error) return fail(fd, error);
    }
    return authenticate(fd);
}

void pulse_link_cleanup(int listener, pid_t host) {
    if (listener < 0) return;
    pthread_mutex_lock(&lock);
    struct binding **slot = &bindings;
    while (*slot && (*slot)->fd != listener) slot = &(*slot)->next;
    struct binding *record = *slot;
    if (record) *slot = record->next;
    pthread_mutex_unlock(&lock);
    if (!record) return;
    struct sockaddr_un addr;
    struct stat node;
    if (host == record->host && address(host, &addr) && lstat(addr.sun_path, &node) == 0 &&
        S_ISSOCK(node.st_mode) && node.st_uid == geteuid() &&
        node.st_dev == record->device && node.st_ino == record->inode) unlink(addr.sun_path);
    free(record);
    close(listener);
}
