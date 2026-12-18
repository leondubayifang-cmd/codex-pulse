#ifndef PULSE_LOCAL_LINK_H
#define PULSE_LOCAL_LINK_H

#include <sys/types.h>

// A local stream for bounded, typed Pulse messages. Never pass desktop
// descriptors or debugging commands over this link. PID selects a name only.
// Each open returns an owned descriptor, or -1 with errno set.
int pulse_link_listen(pid_t host);                 // nonblocking
int pulse_link_connect(pid_t host);                // verified, blocking with timeouts
int pulse_link_accept(int listener);               // verified, blocking with timeouts
void pulse_link_cleanup(int listener, pid_t host); // removes our socket and closes listener

#endif
