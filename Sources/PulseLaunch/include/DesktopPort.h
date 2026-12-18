#ifndef PULSE_DESKTOP_PORT_H
#define PULSE_DESKTOP_PORT_H

#include <sys/types.h>

/// For the current user's signed desktop only, return its explicitly supplied
/// debugging port with a verified IPv4 loopback listener, or -1.
int pulse_desktop_port(pid_t pid);

/// Recheck the last verified PID, process birth time, path, user, and listener.
/// Returns 1 only if all still match. This never makes a network connection.
int pulse_desktop_owns_port(pid_t pid, int port);

#endif
