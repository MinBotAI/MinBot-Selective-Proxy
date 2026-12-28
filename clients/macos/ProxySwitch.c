// Local switch for the root-owned, pre-approved launchd configurations.
// Requests contain a fixed action and a non-secret account revision, never paths,
// shell commands, proxy credentials, or configuration data.
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#define SOCKET_PATH "/var/run/ai.minbot.selective-proxy.switch"
#define LAUNCHER "/Library/Application Support/MinBot Selective Proxy/control/launcher.sh"
enum { FAILED = 1, SETUP = 78 };
static const char *actions[] = {"off", "selective", "global"};
struct request { unsigned char action; char revision[64]; };

static int apply(unsigned char action) {
    pid_t pid = fork();
    if (pid < 0) return FAILED;
    if (!pid) {
        char *const args[] = {"/bin/bash", LAUNCHER, "_switch-service", (char *)actions[action], NULL};
        char *const env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root", NULL};
        execve(args[0], args, env);
        _exit(127);
    }
    int status;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR) return FAILED;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : FAILED;
}

static int handle(int fd, uid_t owner, const char *revision) {
    uid_t uid;
    gid_t gid;
    if (getpeereid(fd, &uid, &gid) || uid != owner) return SETUP;
    struct timeval timeout = {2, 0};
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout)) return FAILED;
    struct request req;
    if (recv(fd, &req, sizeof req, MSG_WAITALL) != sizeof req || req.action > 2)
        return FAILED;
    if (req.action && strncmp(req.revision, revision, sizeof req.revision)) return SETUP;
    return apply(req.action);
}

static int serve(int fd, struct sockaddr_un *address, uid_t owner, const char *revision) {
    if (geteuid() || !owner || owner == (uid_t)-1 || !*revision || strlen(revision) >= 64)
        return FAILED;
    umask(077);
    unlink(SOCKET_PATH);
    if (bind(fd, (struct sockaddr *)address, sizeof *address) ||
        chown(SOCKET_PATH, owner, (gid_t)-1) || chmod(SOCKET_PATH, 0600) || listen(fd, 8)) return FAILED;
    // Authenticate with kernel credentials, independent of filesystem socket semantics.
    for (;;) {
        int peer = accept(fd, NULL, NULL);
        if (peer < 0) {
            if (errno == EINTR) continue;
            return FAILED;
        }
        if (fcntl(peer, F_SETFD, FD_CLOEXEC) == 0) {
            unsigned char result = handle(peer, owner, revision);
            send(peer, &result, 1, 0);
        }
        close(peer);
    }
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || fcntl(fd, F_SETFD, FD_CLOEXEC)) return FAILED;
    struct sockaddr_un address = {.sun_family = AF_UNIX, .sun_path = SOCKET_PATH};
    address.sun_len = sizeof address;
    if (argc == 4 && !strcmp(argv[1], "serve")) {
        char *end = NULL;
        unsigned long uid = strtoul(argv[2], &end, 10);
        if (*end || uid >= UINT32_MAX) return FAILED;
        return serve(fd, &address, (uid_t)uid, argv[3]);
    }
    if (argc != 3 || strlen(argv[2]) >= 64) return FAILED;
    struct request req = {0};
    for (; req.action < 3; req.action++)
        if (!strcmp(argv[1], actions[req.action])) break;
    if (req.action == 3) return FAILED;
    strcpy(req.revision, argv[2]);
    if (connect(fd, (struct sockaddr *)&address, sizeof address))
        return errno == ENOENT || errno == ECONNREFUSED || errno == EACCES ? SETUP : FAILED;
    unsigned char result;
    struct timeval timeout = {60, 0};
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout) ||
        send(fd, &req, sizeof req, 0) != sizeof req || recv(fd, &result, 1, 0) != 1)
        return FAILED;
    return result;
}
