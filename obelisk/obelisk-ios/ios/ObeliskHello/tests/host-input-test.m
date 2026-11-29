// SPDX-License-Identifier: GPL-3.0-only
// Exercise the actual host-fed input server over its Unix socket on macOS.
#import <Foundation/Foundation.h>
#include "GamepadInput.h"
#include "HostGamepadState.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static void pump(void) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]]; }
static unsigned added, removed;
static struct si_ev_state latest;
static void read_events(int fd) {
    uint8_t bytes[8192]; size_t used = 0;
    for (;;) { ssize_t n = read(fd, bytes + used, sizeof bytes - used); if (n <= 0) break; used += n; }
    for (size_t offset = 0; offset + sizeof(struct si_hdr) <= used;) {
        struct si_hdr header; memcpy(&header, bytes + offset, sizeof header); offset += sizeof header;
        assert(offset + header.len <= used);
        if (header.type == SI_EV_ADDED) ++added;
        if (header.type == SI_EV_REMOVED) ++removed;
        if (header.type == SI_EV_STATE) { assert(header.len == sizeof latest); memcpy(&latest, bytes + offset, sizeof latest); }
        offset += header.len;
    }
}
int main(void) {
    @autoreleasepool {
        static const uint16_t masks[] = {0x1000,0x2000,0x4000,0x8000,0x20,0x400,0x10,0x40,0x80,0x100,0x200,1,2,4,8};
        for (unsigned i = 0; i < 15; ++i) {
            struct si_ev_state state = obh_host_state(1, masks[i], 0, 255, -32768, -32768, 32767, 32767);
            assert(state.buttons == 1u << i);
            assert(state.axes[SI_AXIS_LEFTX] == -32768 && state.axes[SI_AXIS_LEFTY] == 32767);
            assert(state.axes[SI_AXIS_RIGHTX] == 32767 && state.axes[SI_AXIS_RIGHTY] == -32767);
            assert(state.axes[SI_AXIS_LEFT_TRIGGER] == 0 && state.axes[SI_AXIS_RIGHT_TRIGGER] == 32767);
        }
        char directory[] = "/tmp/obh-input.XXXXXX"; assert(mkdtemp(directory));
        assert(obh_input_use_host_state() == 0); assert(obh_input_start(directory) == 0);
        assert(obh_input_use_host_state() < 0); // Do not switch collectors after startup.
        int fd = socket(AF_UNIX, SOCK_STREAM, 0); assert(fd >= 0);
        struct sockaddr_un address = {.sun_family = AF_UNIX};
        snprintf(address.sun_path, sizeof address.sun_path, "%s/input.sock", directory);
        assert(connect(fd, (struct sockaddr *)&address, sizeof address) == 0);
        struct { struct si_hdr h; struct si_hello hello; } message = {{SI_HELLO,sizeof(struct si_hello)},{SI_PROTOCOL_VERSION,1}};
        assert(write(fd, &message, sizeof message) == sizeof message);
        fcntl(fd, F_SETFL, O_NONBLOCK); pump(); read_events(fd); assert(added == 0);
        obh_input_set_host_state(0, 1, 0x1000 | 0x0004, 255, 0, 123, -32768, -456, 32767);
        pump(); read_events(fd);
        assert(added == 1 && latest.buttons == ((1u << SI_BUTTON_SOUTH) | (1u << SI_BUTTON_DPAD_LEFT)));
        assert(latest.axes[SI_AXIS_LEFTX] == 123 && latest.axes[SI_AXIS_LEFTY] == 32767);
        obh_input_set_host_state(0, 1, 0, 0, 0, 0, 0, 0, 0); pump(); read_events(fd);
        assert(latest.buttons == 0); for (unsigned i = 0; i < SI_AXIS_COUNT; ++i) assert(latest.axes[i] == 0);
        obh_input_set_host_state(0, 0, 0, 0, 0, 0, 0, 0, 0); pump(); read_events(fd); assert(removed == 1);
        close(fd); unlink(address.sun_path); rmdir(directory);
        puts("Host input: all 15 buttons, axis/trigger limits, socket delivery, neutral and disconnect passed");
    }
}
