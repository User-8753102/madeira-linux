#include "NeptuneServer.h"

#include <errno.h>
#ifdef OBH_WITH_NEPTUNE
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

extern void vtest_serve_embedded(int listening_fd);

static bool started;

static void *serve(void *arg) {
    vtest_serve_embedded((int)(intptr_t)arg);
    return NULL;
}

int obh_neptune_start(const char *directory, const char *dxmt) {
    if (started) return -EALREADY;
    if (access(dxmt, R_OK)) return -errno;

    struct sockaddr_un address = {.sun_family = AF_UNIX};
    int length = snprintf(address.sun_path, sizeof address.sun_path, "%s/vtest.sock", directory);
    if (length < 0 || (size_t)length >= sizeof address.sun_path) return -ENAMETOOLONG;
    if (unlink(address.sun_path) && errno != ENOENT) return -errno;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -errno;
    if (bind(fd, (struct sockaddr *)&address, sizeof address) || chmod(address.sun_path, 0600) ||
        listen(fd, 8) || setenv("NPT_BACKEND", "dxmt", 1) ||
        setenv("NPT_D3D11_LIBRARY_PATH", dxmt, 1) || setenv("NPT_DXGI_LIBRARY_PATH", dxmt, 1)) {
        int result = -errno;
        close(fd);
        unlink(address.sun_path);
        return result;
    }
    pthread_t thread;
    int result = pthread_create(&thread, NULL, serve, (void *)(intptr_t)fd);
    if (result) {
        close(fd);
        unlink(address.sun_path);
        return -result;
    }
    pthread_detach(thread);
    started = true;
    return 0;
}

int obh_neptune_available(void) { return 1; }
#else
int obh_neptune_start(const char *directory, const char *dxmt) { return -ENOTSUP; }
int obh_neptune_available(void) { return 0; }
#endif
