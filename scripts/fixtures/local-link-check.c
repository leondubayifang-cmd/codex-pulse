#include "LocalLink.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static void check_flags(int fd, int listening) {
    assert(fd >= 0 && (fcntl(fd, F_GETFD) & FD_CLOEXEC));
    assert(!!(fcntl(fd, F_GETFL) & O_NONBLOCK) == listening);
    int yes = 0;
    socklen_t size = sizeof(yes);
    assert(!getsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, &size) && yes);
    if (!listening) {
        struct timeval time;
        size = sizeof(time);
        assert(!getsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, &size) && time.tv_sec == 2);
        assert(!getsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, &size) && time.tv_sec == 2);
    }
}

static void run_peer(int listener, pid_t host, const char *binary, int same) {
    char id[32];
    snprintf(id, sizeof(id), "%d", host);
    char *args[] = {(char *)binary, id, same ? "same" : "other", NULL};
    pid_t child;
    assert(!posix_spawn(&child, binary, NULL, NULL, args, environ));
    struct pollfd pollfd = {.fd = listener, .events = POLLIN};
    assert(poll(&pollfd, 1, 3000) == 1);
    int fd = pulse_link_accept(listener);
    if (same) {
        check_flags(fd, 0);
        char byte;
        assert(read(fd, &byte, 1) == 1 && byte == 'a');
        assert(write(fd, "b", 1) == 1);
        close(fd);
    } else {
        assert(fd == -1 && errno == EACCES);
    }
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

int main(int argc, char **argv) {
    alarm(12);
    if (argc == 3) {
        int peer = pulse_link_connect(atoi(argv[1]));
        if (!strcmp(argv[2], "other")) {
            assert(peer == -1 && errno == EACCES);
            return 0;
        }
        check_flags(peer, 0);
        assert(write(peer, "a", 1) == 1);
        char byte;
        assert(read(peer, &byte, 1) == 1 && byte == 'b');
        close(peer);
        return 0;
    }
    assert(argc == 2);
    assert(pulse_link_listen(0) == -1 && pulse_link_connect(-1) == -1);
    pid_t host = getpid();
    int listener = pulse_link_listen(host);
    check_flags(listener, 1);
    struct sockaddr_un addr;
    socklen_t size = sizeof(addr);
    assert(!getsockname(listener, (struct sockaddr *)&addr, &size));
    assert(addr.sun_family == AF_UNIX);
    struct stat entry;
    assert(!lstat(addr.sun_path, &entry));
    assert(S_ISSOCK(entry.st_mode) && (entry.st_mode & 0777) == 0600);
    assert(pulse_link_accept(listener) == -1 && errno == EAGAIN);
    assert(pulse_link_listen(host) == -1);
    run_peer(listener, host, argv[0], 1);
    run_peer(listener, host, argv[1], 0);
    run_peer(listener, host, argv[0], 1);
    pulse_link_cleanup(listener, host);
    assert(lstat(addr.sun_path, &entry) == -1 && errno == ENOENT);
    assert(pulse_link_connect(host) == -1);

    listener = pulse_link_listen(host);
    assert(listener >= 0);
    assert(!unlink(addr.sun_path));
    int marker = open(addr.sun_path, O_WRONLY | O_CREAT | O_EXCL, 0400);
    assert(marker >= 0);
    close(marker);
    pulse_link_cleanup(listener, host);
    assert(pulse_link_listen(host) == -1 && pulse_link_connect(host) == -1);
    assert(!lstat(addr.sun_path, &entry) && S_ISREG(entry.st_mode) && (entry.st_mode & 0777) == 0400);
    assert(!unlink(addr.sun_path));
    puts("PASS normal, reconnect, mismatched path, flags, timeout, nonblocking listener and safe cleanup");
}
