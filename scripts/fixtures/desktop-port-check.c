// Parser and listener checks use only artificial arguments and our own sockets.
#include "../../Sources/PulseLaunch/DesktopPort.c"
#include <assert.h>

static int test_args(const char *args, size_t length, int count) {
    char raw[512] = {0};
    const char preamble[] = "path\0\0ChatGPT";
    size_t start = sizeof(int) + sizeof(preamble);
    assert(start + length <= sizeof(raw));
    memcpy(raw, &count, sizeof(count));
    memcpy(raw + sizeof(int), preamble, sizeof(preamble));
    memcpy(raw + start, args, length);
    return declared_port(raw, start + length);
}

#define PARSE(text, count) test_args(text, sizeof(text), count)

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
    int other = bind_local(AF_INET6, port);
    assert(listen(other, 1) == 0);
    assert(owns_listener(getpid(), port));
    close(fd);
    assert(!owns_listener(getpid(), port));
    close(other);
    assert(!owns_listener(getpid(), port));
    puts("PASS · exact desktop flags, user identity and loopback listener ownership");
}
