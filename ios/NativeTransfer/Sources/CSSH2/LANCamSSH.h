#ifndef LANCAM_SSH_H
#define LANCAM_SSH_H
#include <libssh2.h>
#include <libssh2_sftp.h>
int lancam_ssh_connect(const char *host, const char *port, int timeout_ms);
#endif
