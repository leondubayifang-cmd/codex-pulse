// Electron may quit when its debugging pipe closes. Hold a second reference
// to each client endpoint until the host closes both, even if Pulse exits.
// Never consume messages or send data on the session sockets.
#include <errno.h>
#include <sys/event.h>
#include <sys/socket.h>
#include <unistd.h>

int main(void) {
    const int ready = 5;
    int queue = kqueue();
    if (queue < 0) return 1;
    struct kevent watch[2];
    for (int i = 0; i < 2; ++i) {
        // EV_CLEAR lets us leave data unread without continuously waking up.
        EV_SET(&watch[i], 3 + i, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, NULL);
    }
    if (kevent(queue, watch, 2, NULL, 0, NULL) < 0) return 1;

    // A one-byte readiness signal on a separate, short-lived local socket.
    int yes = 1;
    if (setsockopt(ready, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0 ||
        send(ready, "R", 1, 0) != 1) return 1;
    close(ready);

    unsigned closed = 0;
    while (closed != 3) {
        struct kevent event;
        if (kevent(queue, NULL, 0, &event, 1, NULL) < 0) {
            if (errno == EINTR) continue;
            return 1;
        }
        if (event.flags & EV_EOF) {
            closed |= 1u << (event.ident - 3);
        }
    }
    return 0;
}
