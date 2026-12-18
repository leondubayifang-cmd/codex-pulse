#ifndef PULSE_LAUNCH_H
#define PULSE_LAUNCH_H

#include "LocalLink.h"
#include "DesktopPort.h"

#include <sys/types.h>

/// Only call with the fixed, signature-verified app and bundled guard paths.
/// Returns zero or an errno value. On success the caller must reap hostPID.
/// Both descriptors are nonblocking. Write to outputFD and read from inputFD.
/// Close them individually. Never shutdown() the sockets shared with the guard.
int pulse_spawn(const char *hostPath, const char *guardPath, pid_t *hostPID,
                int *outputFD, int *inputFD);

/// Spawn the same packaged executable in session mode with a readiness handshake.
int pulse_session_start(const char *selfPath, pid_t host, int output, int input);
int pulse_session_ready(void);

#endif
