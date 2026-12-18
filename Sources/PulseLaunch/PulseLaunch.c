#include "PulseLaunch.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static void close_pair(int pair[2]) {
    for (int i = 0; i < 2; ++i) {
        if (pair[i] >= 0) close(pair[i]);
        pair[i] = -1;
    }
}

// Keep every source above the destination range 0...5. Even with closed
// standard streams the spawn actions can never overwrite a later source.
static int make_pair(int pair[2]) {
    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) < 0) return errno;
    int error = 0;
    for (int i = 0; i < 2; ++i) {
        pair[i] = fcntl(sockets[i], F_DUPFD_CLOEXEC, 6);
        if (pair[i] < 0) { error = errno; break; }
    }
    close_pair(sockets);
    return error;
}

static int configure_client(int fd) {
    int yes = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0) return errno;
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return errno;
    return 0;
}

static int launch(const char *path, char *const argv[], char *const env[],
                  int first, int second, int ready, pid_t *pid) {
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attr);
    if (error) return error;
    error = posix_spawn_file_actions_init(&actions);
    if (error) {
        posix_spawnattr_destroy(&attr);
        return error;
    }
    sigset_t empty;
    sigemptyset(&empty);
    error = posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT |
                                     POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK);
    if (!error) error = posix_spawnattr_setsigmask(&attr, &empty);
    if (!error) error = posix_spawn_file_actions_addchdir_np(&actions, "/");
    if (!error) error = posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    if (!error) error = posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, 1, 2);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, first, 3);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, second, 4);
    if (!error && ready >= 0) error = posix_spawn_file_actions_adddup2(&actions, ready, 5);
    if (!error) error = posix_spawn(pid, path, &actions, &attr, argv, env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    return error;
}

// Reap this one child only. Never change the app's SIGCHLD disposition.
static void *reap_guard(void *opaque) {
    pid_t pid = (pid_t)(intptr_t)opaque;
    while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
    return NULL;
}

static int wait_ready(int fd) {
    if (fd < 0) return EBADF;
    struct pollfd p = { .fd = fd, .events = POLLIN };
    int n = poll(&p, 1, 2000);
    if (n < 0) return errno;
    if (n == 0) return ETIMEDOUT;
    char signal;
    return recv(fd, &signal, 1, MSG_DONTWAIT) == 1 && signal == 'R' ? 0 : EIO;
}

int pulse_spawn(const char *hostPath, const char *guardPath, pid_t *hostPID,
                int *outputFD, int *inputFD) {
    if (hostPID) *hostPID = -1;
    if (outputFD) *outputFD = -1;
    if (inputFD) *inputFD = -1;
    if (!hostPath || hostPath[0] != '/' || !guardPath || guardPath[0] != '/' ||
        !hostPID || !outputFD || !inputFD || outputFD == inputFD ||
        hostPID == outputFD || hostPID == inputFD) return EINVAL;

    // Derive the user directories from macOS. No inherited environment,
    // credentials, debugging variables, shell expansion or caller-supplied flags.
    struct passwd entry, *user = NULL;
    char buffer[16384], home[PATH_MAX + 5], temp[PATH_MAX + 7] = "TMPDIR=";
    int error = getpwuid_r(getuid(), &entry, buffer, sizeof(buffer), &user);
    if (error) return error;
    if (!user || !user->pw_dir || user->pw_dir[0] != '/') return ENOENT;
    int size = snprintf(home, sizeof(home), "HOME=%s", user->pw_dir);
    if (size < 0 || (size_t)size >= sizeof(home)) return ENAMETOOLONG;
    size_t len = confstr(_CS_DARWIN_USER_TEMP_DIR, temp + 7, PATH_MAX);
    if (!len || len > PATH_MAX) return ENOENT;
    char *hostEnv[] = { home, temp, "PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL };
    char *guardEnv[] = { NULL };
    char *hostArgs[] = { (char *)hostPath, "--remote-debugging-pipe", NULL };
    char *guardArgs[] = { (char *)guardPath, NULL };

    int output[2] = {-1, -1}, input[2] = {-1, -1}, ready[2] = {-1, -1};
    pid_t guard = -1, host = -1;
    error = make_pair(output);
    if (!error) error = make_pair(input);
    if (!error) error = make_pair(ready);
    if (!error) error = configure_client(output[0]);
    if (!error) error = configure_client(input[0]);
    if (error) goto done;

    error = launch(guardPath, guardArgs, guardEnv, output[0], input[0], ready[1], &guard);
    if (error) goto done;
    close(ready[1]);
    ready[1] = -1;
    pthread_t reaper;
    error = pthread_create(&reaper, NULL, reap_guard, (void *)(intptr_t)guard);
    if (error) {
        close_pair(ready);
        close_pair(input);
        close_pair(output);
        reap_guard((void *)(intptr_t)guard);
        return error;
    }
    pthread_detach(reaper);
    error = wait_ready(ready[0]);
    if (error) goto done;

    error = launch(hostPath, hostArgs, hostEnv, output[1], input[1], -1, &host);
    if (!error) {
        *hostPID = host;
        *outputFD = output[0];
        *inputFD = input[0];
        output[0] = input[0] = -1;
    }
done:
    close_pair(ready);
    close_pair(input);
    close_pair(output);
    return error;
}

// A separate instance owns the pipe during a Pulse restart. Inherited descriptors
// never pass through the local display protocol. No user-supplied executable or
// extra desktop invocation is involved in reconnecting.
int pulse_session_start(const char *selfPath, pid_t host, int output, int input) {
    if (!selfPath || selfPath[0] != '/' || host <= 1 || input < 0 || output < 0 || input == output)
        return EINVAL;
    int sync[2] = {-1, -1};
    int error = make_pair(sync);
    int a = -1, b = -1;
    pid_t worker = -1;
    char number[32];
    snprintf(number, sizeof(number), "%d", host);
    char *args[] = { (char *)selfPath, "--pulse-session", number, NULL };
    char *env[] = { "PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL };
    if (!error && (a = fcntl(output, F_DUPFD_CLOEXEC, 6)) < 0) error = errno;
    if (!error && (b = fcntl(input, F_DUPFD_CLOEXEC, 6)) < 0) error = errno;
    if (!error) error = configure_client(sync[0]);
    if (!error) error = launch(selfPath, args, env, a, b, sync[1], &worker);
    if (a >= 0) close(a);
    if (b >= 0) close(b);
    if (!error) {
        close(sync[1]);
        sync[1] = -1;
        pthread_t reaper;
        error = pthread_create(&reaper, NULL, reap_guard, (void *)(intptr_t)worker);
        if (error) {
            close_pair(sync);
            reap_guard((void *)(intptr_t)worker);
            return error;
        }
        pthread_detach(reaper);
        error = wait_ready(sync[0]);
        if (!error && send(sync[0], "G", 1, MSG_DONTWAIT) != 1) error = EIO;
    }
    close_pair(sync);
    return error;
}

// Unless the original client acknowledges the handoff, leave the pipe alone.
int pulse_session_ready(void) {
    int yes = 1, fd = 5;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0 ||
        send(fd, "R", 1, MSG_DONTWAIT) != 1) return 0;
    struct pollfd p = { .fd = fd, .events = POLLIN };
    char c = 0;
    int ok = poll(&p, 1, 3000) > 0 && recv(fd, &c, 1, MSG_DONTWAIT) == 1 && c == 'G';
    close(fd);
    return ok;
}
