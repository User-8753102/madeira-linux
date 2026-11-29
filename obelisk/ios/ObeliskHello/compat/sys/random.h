/* ObeliskHello : le SDK iOS ne fournit pas <sys/random.h>. getentropy est remplacé par
 * arc4random_buf, qui puise dans le même générateur du noyau et ne peut pas échouer. */
#ifndef OBELISK_COMPAT_SYS_RANDOM_H
#define OBELISK_COMPAT_SYS_RANDOM_H
#include <errno.h>
#include <stddef.h>
#include <stdlib.h>
static inline int obelisk_getentropy(void *buffer, size_t size) {
    if (size > 256) { errno = EIO; return -1; }
    arc4random_buf(buffer, size);
    return 0;
}
#define getentropy obelisk_getentropy
#endif
