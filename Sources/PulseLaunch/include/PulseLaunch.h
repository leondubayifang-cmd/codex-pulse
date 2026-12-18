#ifndef PULSE_LAUNCH_H
#define PULSE_LAUNCH_H

#include <sys/types.h>

/// Only call with the fixed, signature-verified app and bundled guard paths.
/// Returns zero or an errno value. On success the caller must reap hostPID.
/// Both descriptors are nonblocking. Write to outputFD and read from inputFD.
/// Close them individually. Never shutdown() the sockets shared with the guard.
int pulse_spawn(const char *hostPath, const char *guardPath, pid_t *hostPID,
                int *outputFD, int *inputFD);

#endif
