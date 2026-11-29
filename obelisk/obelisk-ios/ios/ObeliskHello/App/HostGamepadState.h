// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "obelisk_input_protocol.h"
#include <stdint.h>

/* XInput's Y axis grows up; the Obelisk protocol follows SDL (Y grows down).
 * Convert through int32_t so -32768 never overflows an int16_t. */
static inline int16_t obh_host_y(int16_t value) { return value == INT16_MIN ? INT16_MAX : (int16_t)-value; }
static inline struct si_ev_state obh_host_state(uint32_t id, uint16_t buttons, uint8_t lt, uint8_t rt,
                                               int16_t lx, int16_t ly, int16_t rx, int16_t ry) {
    static const uint16_t masks[] = {0x1000,0x2000,0x4000,0x8000,0x0020,0x0400,0x0010,
                                     0x0040,0x0080,0x0100,0x0200,0x0001,0x0002,0x0004,0x0008};
    struct si_ev_state state = {.gamepad_id = id};
    for (unsigned i = 0; i < sizeof masks / sizeof *masks; ++i) if (buttons & masks[i]) state.buttons |= 1u << i;
    state.axes[SI_AXIS_LEFTX] = lx; state.axes[SI_AXIS_LEFTY] = obh_host_y(ly);
    state.axes[SI_AXIS_RIGHTX] = rx; state.axes[SI_AXIS_RIGHTY] = obh_host_y(ry);
    state.axes[SI_AXIS_LEFT_TRIGGER] = (int16_t)((lt * 32767u + 127u) / 255u);
    state.axes[SI_AXIS_RIGHT_TRIGGER] = (int16_t)((rt * 32767u + 127u) / 255u);
    return state;
}
