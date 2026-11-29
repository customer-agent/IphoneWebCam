#include "LANCamSSH.h"
#include <sys/socket.h>
#include <sys/time.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <errno.h>
#include <time.h>

static long long milliseconds(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return (long long)value.tv_sec * 1000 + value.tv_nsec / 1000000;
}

/* Runs on the transfer worker, never the UI/capture thread. DNS uses the OS
 * resolver. The connection deadline is shared by all returned addresses. */
int lancam_ssh_connect(const char *host, const char *port, int timeout_ms) {
    struct addrinfo hints = {0}, *addresses = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if(getaddrinfo(host, port, &hints, &addresses)) { errno = EHOSTUNREACH; return -1; }
    long long deadline = milliseconds() + timeout_ms;
    int connected = -1, last_error = ECONNREFUSED;
    for(struct addrinfo *address = addresses; address; address = address->ai_next) {
        int remaining = (int)(deadline - milliseconds());
        if(remaining <= 0) { last_error = ETIMEDOUT; break; }
        int descriptor = socket(address->ai_family, address->ai_socktype, address->ai_protocol);
        if(descriptor < 0) { last_error = errno; continue; }
        int flags = fcntl(descriptor, F_GETFL, 0), one = 1;
        if(flags < 0 || fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) < 0 ||
           setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) < 0) {
            last_error = errno; close(descriptor); continue;
        }
        int result = connect(descriptor, address->ai_addr, address->ai_addrlen);
        if(result < 0 && errno == EINPROGRESS) {
            struct pollfd waiting = {descriptor, POLLOUT, 0};
            do {
                remaining = (int)(deadline - milliseconds());
                if(remaining <= 0) { result = 0; break; }
                result = poll(&waiting, 1, remaining);
            } while(result < 0 && errno == EINTR);
            if(result > 0) {
                int error = 0; socklen_t length = sizeof(error);
                result = getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length);
                if(result == 0 && error) { errno = error; result = -1; }
            } else { if(result == 0) errno = ETIMEDOUT; result = -1; }
        }
        if(result == 0 && fcntl(descriptor, F_SETFL, flags) == 0) {
            struct timeval timeout = {timeout_ms / 1000, (timeout_ms % 1000) * 1000};
            if(setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) == 0 &&
               setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)) == 0) {
                connected = descriptor; break;
            }
        }
        last_error = errno; close(descriptor);
    }
    freeaddrinfo(addresses);
    if(connected < 0) errno = last_error;
    return connected;
}
