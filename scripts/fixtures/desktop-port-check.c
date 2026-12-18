// Use only artificial arguments, temporary profiles and our own sockets.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

// Deterministically close a socket between the kernel's FD list and inspection.
static int disappearing = -1, unreadable = -1, failures;
static int inspect_socket(int pid, int fd, int flavor, void *buffer, int size) {
    if (fd == disappearing) {
        assert(close(fd) == 0);
        disappearing = -1;
    }
    if (fd == unreadable) {
        assert(++failures <= 3);
        errno = EBADF;
        return 0;
    }
    return proc_pidfdinfo(pid, fd, flavor, buffer, size);
}

#define proc_pidfdinfo inspect_socket
#include "../../Sources/PulseLaunch/DesktopPort.c"
#undef proc_pidfdinfo

static const struct desktop identity = { .seconds = 1700000000, .micros = 1 };
static const char *home;
static int test_args(const char *args, size_t length, int count) {
    char raw[PATH_MAX + 512] = {0};
    const char preamble[] = "path\0\0ChatGPT";
    size_t start = sizeof(int) + sizeof(preamble);
    assert(start + length <= sizeof(raw));
    memcpy(raw, &count, sizeof(count));
    memcpy(raw + sizeof(int), preamble, sizeof(preamble));
    memcpy(raw + start, args, length);
    return declared_port(raw, start + length, identity, home);
}

#define PARSE(text, count) test_args(text, sizeof(text), count)

static int explicit_profile(const char *path) {
    char args[PATH_MAX + 100];
    int n = snprintf(args, sizeof(args), "--remote-debugging-port=0%c--user-data-dir=%s", 0, path);
    assert(n > 0 && (size_t)n < sizeof(args));
    return test_args(args, (size_t)n + 1, 3);
}

static void write_profile(int dir, const char *contents) {
    int fd = openat(dir, "DevToolsActivePort", O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    assert(fd >= 0 && write(fd, contents, strlen(contents)) == (ssize_t)strlen(contents));
    assert(close(fd) == 0);
}

static void check_defaults(int dir) {
    const char *names[] = {"Library", "Library/Application Support", "Library/Application Support/Codex",
                           "Library/Application Support/ChatGPT"};
    for (int i = 0; i < 4; ++i) assert(mkdirat(dir, names[i], 0700) == 0);
    int codex = openat(dir, names[2], O_DIRECTORY | O_RDONLY);
    int chat = openat(dir, names[3], O_DIRECTORY | O_RDONLY);
    assert(codex >= 0 && chat >= 0);
    write_profile(codex, "43210\n/ignored");
    assert(PARSE("--remote-debugging-port=0", 2) == 43210);
    assert(PARSE("--remote-debugging-port=4444", 2) == 4444);
    assert(PARSE("--remote-debugging-port=00", 2) == -1);
    assert(PARSE("--unused\0--remote-debugging-port=0", 2) == -1);
    assert(PARSE("--\0--remote-debugging-port=0", 3) == -1);
    assert(PARSE("--remote-debugging-port=0\0--remote-debugging-port=4444", 3) == -1);
    assert(PARSE("--remote-debugging-port=0\0--remote-debugging-pipe", 3) == -1);
    assert(PARSE("--remote-debugging-port=0\0--remote-debugging-address=0.0.0.0", 3) == -1);
    assert(explicit_profile("relative") == -1 && explicit_profile("") == -1);
    assert(explicit_profile(home) == -1); // No fallback from an explicit profile.
    write_profile(chat, "65535\r\n/ignored");
    assert(PARSE("--remote-debugging-port=0", 2) == -1);
    assert(unlinkat(codex, "DevToolsActivePort", 0) == 0);
    assert(PARSE("--remote-debugging-port=0", 2) == 65535);
    assert(unlinkat(chat, "DevToolsActivePort", 0) == 0);
    close(codex);
    close(chat);
    for (int i = 3; i >= 0; --i) assert(unlinkat(dir, names[i], AT_REMOVEDIR) == 0);
}

static void check_profiles(void) {
    char path[] = "/private/tmp/pulse-ports.XXXXXX";
    assert(mkdtemp(path));
    home = path;
    int dir = open(path, O_DIRECTORY | O_RDONLY);
    assert(dir >= 0);
    check_defaults(dir);
    const char *invalid[] = {"0\n43210\n", "43210", "09876\n", "+3456\n", "1023\n", "65536\n", "123456\n",
                             "9876 \n", "9876\r\r\n", "9876a\n"};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(*invalid); ++i) {
        write_profile(dir, invalid[i]);
        assert(explicit_profile(path) == -1);
    }
    write_profile(dir, "43210\n/ignored");
    assert(explicit_profile(path) == 43210);
    const char *name = "DevToolsActivePort";
    int fd = openat(dir, name, O_RDWR);
    assert(fd >= 0);
    assert(first_line(fd) == 43210 && lseek(fd, 0, SEEK_CUR) == 6);
    struct timeval times[2] = {{.tv_sec = 1700000000}, {.tv_sec = 1700000000}};
    assert(futimes(fd, times) == 0 && explicit_profile(path) == -1);
    times[1].tv_sec = time(NULL) + 60;
    assert(futimes(fd, times) == 0 && explicit_profile(path) == -1);
    assert(ftruncate(fd, 4097) == 0 && explicit_profile(path) == -1);
    assert(ftruncate(fd, 6) == 0 && explicit_profile(path) == 43210);
    assert(fchmod(fd, 0620) == 0 && explicit_profile(path) == -1);
    assert(fchmod(fd, 0600) == 0);
    close(fd);
    assert(fchmod(dir, 0720) == 0 && explicit_profile(path) == -1);
    assert(fchmod(dir, 0700) == 0);
    char alias[PATH_MAX];
    snprintf(alias, sizeof(alias), "%s/alias", path);
    assert(symlinkat(".", dir, "alias") == 0 && explicit_profile(alias) == -1);
    assert(unlinkat(dir, "alias", 0) == 0);
    assert(linkat(dir, name, dir, "second", 0) == 0 && explicit_profile(path) == -1);
    assert(unlinkat(dir, name, 0) == 0);
    assert(symlinkat("second", dir, name) == 0 && explicit_profile(path) == -1);
    assert(unlinkat(dir, name, 0) == 0 && unlinkat(dir, "second", 0) == 0);
    assert(mkfifoat(dir, name, 0600) == 0 && explicit_profile(path) == -1);
    assert(unlinkat(dir, name, 0) == 0);
    write_profile(dir, "1024\n");
    assert(explicit_profile(path) == 1024);
    snprintf(alias, sizeof(alias), "%s/.", path);
    assert(explicit_profile(alias) == -1);
    assert(unlinkat(dir, name, 0) == 0);
    close(dir);
    assert(rmdir(path) == 0);
    home = NULL;
}

static int bind_local(int family, uint16_t port) {
    int fd = socket(family, SOCK_STREAM, 0);
    assert(fd >= 0);
    if (family == AF_INET) {
        struct sockaddr_in local = {.sin_family = AF_INET, .sin_len = sizeof(local),
            .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons(port)};
        assert(bind(fd, (const struct sockaddr *)&local, sizeof(local)) == 0);
    } else {
        struct sockaddr_in6 local = {.sin6_family = AF_INET6, .sin6_len = sizeof(local),
            .sin6_addr = in6addr_loopback, .sin6_port = htons(port)};
        assert(bind(fd, (const struct sockaddr *)&local, sizeof(local)) == 0);
    }
    return fd;
}

int main(void) {
    check_profiles();
    assert(PARSE("--remote-debugging-address=127.0.0.1\0--remote-debugging-port=43210", 3) == 43210);
    assert(PARSE("--remote-debugging-port=65535", 2) == 65535);
    assert(PARSE("--remote-debugging-port=65536", 2) == -1);
    assert(PARSE("--remote-debugging-port=1023", 2) == -1);
    assert(PARSE("--remote-debugging-port=0", 2) == -1);
    assert(PARSE("--remote-debugging-port=04444", 2) == -1);
    assert(PARSE("--remote-debugging-port=+4444", 2) == -1);
    assert(PARSE("--remote-debugging-port", 2) == -1);
    assert(PARSE("--remote-debugging-port=4444/", 2) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--remote-debugging-port=5555", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--remote-debugging-address=0.0.0.0", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--remote-debugging-address=0.0.0.0", 2) == 4444);
    assert(PARSE("--remote-debugging-port=4444\0--remote-debugging-address=::1", 3) == -1);
    assert(PARSE("--remote-debugging-address=127.0.0.1\0--remote-debugging-address=127.0.0.1\0--remote-debugging-port=4444", 4) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--remote-debugging-pipe", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--type=utility", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0-remote-debugging-port=4444", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--REMOTE-DEBUGGING-ADDRESS=0.0.0.0", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444\0--user-data-dir=a\0--user-data-dir=b", 4) == -1);
    assert(PARSE("--title= --remote-debugging-port=4444", 2) == -1);
    assert(PARSE("--\0--remote-debugging-port=4444", 3) == -1);
    assert(PARSE("--unused\0--remote-debugging-port=4444", 2) == -1);
    assert(PARSE("--remote-debugging-port=4444", 3) == -1);
    assert(PARSE("--remote-debugging-port=4444", -1) == -1);
    const char truncated[] = "--remote-debugging-port=4444";
    assert(test_args(truncated, sizeof(truncated) - 1, 2) == -1);
    assert(pulse_desktop_port(0) == -1 && pulse_desktop_port(getpid()) == -1);

    // Never bind wildcard or nonlocal addresses, even in tests.
    struct socket_info info = {.soi_family = AF_INET};
    struct in_sockinfo *ip = &info.soi_proto.pri_tcp.tcpsi_ini;
    assert(!loopback_address(&info));
    assert(inet_pton(AF_INET, "127.0.0.2", &ip->insi_laddr.ina_46.i46a_addr4) == 1);
    assert(!loopback_address(&info));
    assert(inet_pton(AF_INET, "192.0.2.1", &ip->insi_laddr.ina_46.i46a_addr4) == 1);
    assert(!loopback_address(&info));
    info.soi_family = AF_INET6;
    ip->insi_laddr.ina_6 = in6addr_any;
    assert(!loopback_address(&info));
    assert(inet_pton(AF_INET6, "::ffff:127.0.0.1", &ip->insi_laddr.ina_6) == 1);
    assert(!loopback_address(&info));

    int fd = bind_local(AF_INET, 0);
    struct sockaddr_in address;
    socklen_t size = sizeof(address);
    assert(getsockname(fd, (struct sockaddr *)&address, &size) == 0);
    int port = ntohs(address.sin_port);
    assert(!owns_listener(getpid(), port));
    assert(listen(fd, 1) == 0);
    assert(owns_listener(getpid(), port));
    assert(!pulse_desktop_owns_port(getpid(), port));
    disappearing = bind_local(AF_INET, 0);
    assert(owns_listener(getpid(), port));
    assert(disappearing == -1);
    unreadable = bind_local(AF_INET, 0);
    assert(!owns_listener(getpid(), port));
    close(unreadable);
    unreadable = -1;
    int other = bind_local(AF_INET6, port);
    assert(listen(other, 1) == 0);
    assert(owns_listener(getpid(), port));
    close(fd);
    assert(!owns_listener(getpid(), port));
    close(other);
    assert(!owns_listener(getpid(), port));
    puts("PASS · desktop flags, fresh local port files, loopback ownership and bounded FD retries");
}
