// SPDX-License-Identifier: GPL-3.0-only
// Transport adapté de voile-lkd, input/obelisk-input.c, révision 9a210e6.
#import "GamepadInput.h"

#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif

#include "obelisk_input_protocol.h"
#include "HostGamepadState.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define LOG(fmt, ...) fprintf(stderr, "[input-ios] " fmt "\n", ##__VA_ARGS__)

@interface InputClient : NSObject
@property int fd;
@property BOOL ready, closed;
@property(strong) NSMutableData *incoming, *outgoing;
@property(strong) dispatch_source_t reader, writer;
- (void)send:(uint32_t)type payload:(const void *)payload size:(uint32_t)size;
- (void)readMessages;
- (void)close;
@end

static NSMutableArray<InputClient *> *clients;
static NSMutableDictionary<NSNumber *, NSData *> *descriptions;
static NSMutableDictionary<NSNumber *, NSData *> *states;
static NSMapTable<GCController *, NSNumber *> *controllers;
static dispatch_source_t listener;
static uint32_t nextID;
static BOOL active = YES;

@implementation InputClient
- (void)close {
    if (self.closed) return;
    self.closed = YES;
    if (self.reader) dispatch_source_cancel(self.reader);
    if (self.writer) dispatch_source_cancel(self.writer);
    close(self.fd);
    [clients removeObject:self];
}

- (void)flush {
    while (self.outgoing.length) {
        ssize_t n = write(self.fd, self.outgoing.bytes, self.outgoing.length);
        if (n > 0) {
            [self.outgoing replaceBytesInRange:NSMakeRange(0, n) withBytes:NULL length:0];
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) {
            if (!self.writer) {
                self.writer = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, self.fd, 0, dispatch_get_main_queue());
                __weak InputClient *client = self;
                dispatch_source_set_event_handler(self.writer, ^{ [client flush]; });
                dispatch_resume(self.writer);
            }
            return;
        }
        [self close];
        return;
    }
    if (self.writer) {
        dispatch_source_cancel(self.writer);
        self.writer = nil;
    }
}

- (void)send:(uint32_t)type payload:(const void *)payload size:(uint32_t)size {
    if (self.closed) return;
    struct si_hdr header = {type, size};
    if (self.outgoing.length + sizeof header + size > 65536) { [self close]; return; }
    [self.outgoing appendBytes:&header length:sizeof header];
    [self.outgoing appendBytes:payload length:size];
    [self flush];
}

- (void)readMessages {
    uint8_t bytes[sizeof(struct si_hdr) + SI_MAX_PAYLOAD];
    ssize_t n = read(self.fd, bytes, sizeof bytes);
    if (n <= 0) {
        if (n == 0 || (errno != EAGAIN && errno != EINTR)) [self close];
        return;
    }
    [self.incoming appendBytes:bytes length:n];
    while (!self.closed && self.incoming.length >= sizeof(struct si_hdr)) {
        struct si_hdr header;
        memcpy(&header, self.incoming.bytes, sizeof header);
        if (header.len > SI_MAX_PAYLOAD) { [self close]; return; }
        if (self.incoming.length < sizeof header + header.len) return;
        if (header.type == SI_HELLO && !self.ready) {
            struct si_hello hello;
            if (header.len < sizeof hello) { [self close]; return; }
            memcpy(&hello, (const uint8_t *)self.incoming.bytes + sizeof header, sizeof hello);
            if (hello.version != SI_PROTOCOL_VERSION) { [self close]; return; }
            struct si_hello reply = {SI_PROTOCOL_VERSION, (uint32_t)getpid()};
            self.ready = YES;
            [self send:SI_EV_HELLO payload:&reply size:sizeof reply];
            for (NSNumber *key in descriptions) {
                [self send:SI_EV_ADDED payload:descriptions[key].bytes size:sizeof(struct si_ev_added)];
                [self send:SI_EV_STATE payload:states[key].bytes size:sizeof(struct si_ev_state)];
            }
            LOG("HELLO v%u, client invité %u", hello.version, hello.pid);
        }
        // Les manettes n'annoncent aucune capacité de vibration dans cette version.
        [self.incoming replaceBytesInRange:NSMakeRange(0, sizeof header + header.len) withBytes:NULL length:0];
    }
}
@end

static void broadcast(uint32_t type, const void *payload, uint32_t size) {
    for (InputClient *client in [clients copy])
        if (client.ready) [client send:type payload:payload size:size];
}

static NSNumber *add_pad(const char *name) {
    if (descriptions.count >= 16) return nil;
    struct si_ev_added added = {.gamepad_id = ++nextID};
    strlcpy(added.name, name, sizeof added.name);
    NSNumber *key = @(added.gamepad_id);
    struct si_ev_state neutral = {.gamepad_id = added.gamepad_id};
    descriptions[key] = [NSData dataWithBytes:&added length:sizeof added];
    states[key] = [NSData dataWithBytes:&neutral length:sizeof neutral];
    broadcast(SI_EV_ADDED, &added, sizeof added);
    broadcast(SI_EV_STATE, &neutral, sizeof neutral);
    LOG("manette %u ajoutée (%s)", added.gamepad_id, added.name);
    return key;
}

static void update_pad(NSNumber *key, const struct si_ev_state *state) {
    NSData *previous = states[key];
    if (!previous || !memcmp(previous.bytes, state, sizeof *state)) return;
    const struct si_ev_state *old = previous.bytes;
    states[key] = [NSData dataWithBytes:state length:sizeof *state];
    broadcast(SI_EV_STATE, state, sizeof *state);
    // Journal : chaque changement de boutons (pas les axes), avec le nombre de clients invités prêts.
    static unsigned logged;
    if (old->buttons != state->buttons && logged++ < 300) {
        unsigned ready = 0;
        for (InputClient *client in clients) ready += client.ready;
        LOG("manette %u : boutons %#x, %u client(s) invité(s)", state->gamepad_id, state->buttons, ready);
    }
}

static void remove_pad(NSNumber *key) {
    struct si_gamepad removed = {key.unsignedIntValue};
    [descriptions removeObjectForKey:key];
    [states removeObjectForKey:key];
    broadcast(SI_EV_REMOVED, &removed, sizeof removed);
    LOG("manette %u retirée", removed.gamepad_id);
}

static int16_t axis(float value) {
    float unit = fminf(fmaxf(value, -1), 1);
    return (int16_t)lrintf(unit * (unit < 0 ? 32768 : 32767));
}

static void read_pad(NSNumber *key, GCExtendedGamepad *pad) {
    if (!active) return;
    struct si_ev_state s = {.gamepad_id = key.unsignedIntValue};
#define BUTTON(field, flag) if (pad.field.isPressed) s.buttons |= 1u << SI_BUTTON_ ## flag
    BUTTON(buttonA, SOUTH);
    BUTTON(buttonB, EAST);
    BUTTON(buttonX, WEST);
    BUTTON(buttonY, NORTH);
    BUTTON(buttonOptions, BACK);
    BUTTON(buttonHome, GUIDE);
    BUTTON(buttonMenu, START);
    BUTTON(leftThumbstickButton, LEFT_STICK);
    BUTTON(rightThumbstickButton, RIGHT_STICK);
    BUTTON(leftShoulder, LEFT_SHOULDER);
    BUTTON(rightShoulder, RIGHT_SHOULDER);
    BUTTON(dpad.up, DPAD_UP);
    BUTTON(dpad.down, DPAD_DOWN);
    BUTTON(dpad.left, DPAD_LEFT);
    BUTTON(dpad.right, DPAD_RIGHT);
#undef BUTTON
    s.axes[SI_AXIS_LEFTX] = axis(pad.leftThumbstick.xAxis.value);
    s.axes[SI_AXIS_LEFTY] = axis(-pad.leftThumbstick.yAxis.value);
    s.axes[SI_AXIS_RIGHTX] = axis(pad.rightThumbstick.xAxis.value);
    s.axes[SI_AXIS_RIGHTY] = axis(-pad.rightThumbstick.yAxis.value);
    s.axes[SI_AXIS_LEFT_TRIGGER] = axis(pad.leftTrigger.value);
    s.axes[SI_AXIS_RIGHT_TRIGGER] = axis(pad.rightTrigger.value);
    update_pad(key, &s);
}

static void connect_pad(GCController *controller) {
    GCExtendedGamepad *pad = controller.extendedGamepad;
    if (!pad || [controllers objectForKey:controller]) return;
    // GCController n'expose pas VID/PID. Ils restent à zéro.
    NSNumber *key = add_pad((controller.vendorName ?: @"GameController").UTF8String);
    if (!key) return;
    [controllers setObject:key forKey:controller];
    controller.handlerQueue = dispatch_get_main_queue();
    pad.valueChangedHandler = ^(GCExtendedGamepad *changed, GCControllerElement *element) { read_pad(key, changed); };
    read_pad(key, pad);
}

static BOOL hostStateMode;
static NSNumber *hostSlots[4];

static void watch_controllers(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:GCControllerDidConnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) { connect_pad(n.object); }];
    [center addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
        GCController *controller = n.object;
        NSNumber *key = [controllers objectForKey:controller];
        if (!key) return;
        controller.extendedGamepad.valueChangedHandler = nil;
        [controllers removeObjectForKey:controller];
        remove_pad(key);
    }];
#if TARGET_OS_IOS
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
        active = NO;
        for (NSNumber *key in [states.allKeys copy]) {
            struct si_ev_state neutral = {.gamepad_id = key.unsignedIntValue};
            update_pad(key, &neutral);
        }
    }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
        active = YES;
        for (GCController *c in controllers.keyEnumerator) read_pad([controllers objectForKey:c], c.extendedGamepad);
    }];
#endif
    for (GCController *c in GCController.controllers) connect_pad(c);
}

static void accept_client(int socket) {
    int fd = accept(socket, NULL, NULL);
    if (fd < 0) return;
    uid_t uid;
    gid_t gid;
    int one = 1;
    if (clients.count >= 8 || getpeereid(fd, &uid, &gid) || uid != getuid() ||
        fcntl(fd, F_SETFL, O_NONBLOCK) || setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one)) {
        close(fd);
        return;
    }
    InputClient *client = [InputClient new];
    client.fd = fd;
    client.incoming = [NSMutableData data];
    client.outgoing = [NSMutableData data];
    client.reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    __weak InputClient *weakClient = client;
    dispatch_source_set_event_handler(client.reader, ^{ [weakClient readMessages]; });
    [clients addObject:client];
    dispatch_resume(client.reader);
}

int obh_input_start(const char *directory) {
    if (listener) return 0;
    if (mkdir(directory, 0700) && errno != EEXIST) return -errno;
    struct stat info;
    if (lstat(directory, &info)) return -errno;
    if (!S_ISDIR(info.st_mode) || info.st_uid != getuid() || (info.st_mode & 0077)) return -EACCES;
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    int n = snprintf(address.sun_path, sizeof address.sun_path, "%s/input.sock", directory);
    if (n < 0 || (size_t)n >= sizeof address.sun_path) return -ENAMETOOLONG;
    if (unlink(address.sun_path) && errno != ENOENT) return -errno;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -errno;
    if (bind(fd, (struct sockaddr *)&address, sizeof address) || chmod(address.sun_path, 0600) ||
        listen(fd, 8) || fcntl(fd, F_SETFL, O_NONBLOCK)) {
        int result = -errno;
        close(fd);
        unlink(address.sun_path);
        return result;
    }
    clients = [NSMutableArray array];
    descriptions = [NSMutableDictionary dictionary];
    states = [NSMutableDictionary dictionary];
    controllers = [NSMapTable strongToStrongObjectsMapTable];
    listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(listener, ^{ accept_client(fd); });
    dispatch_resume(listener);
    if (!hostStateMode) watch_controllers();
    LOG("socket ouvert");
    return 0;
}

int obh_input_use_host_state(void) {
    if (!NSThread.isMainThread || listener) return -EBUSY;
    hostStateMode = YES;
    return 0;
}

void obh_input_set_host_state(int slot, int connected, uint16_t buttons, uint8_t lt, uint8_t rt,
                              int16_t lx, int16_t ly, int16_t rx, int16_t ry) {
    if (slot < 0 || slot >= 4) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!hostStateMode || !listener) return;
        NSNumber *key = hostSlots[slot];
        if (!connected) {
            if (key) { remove_pad(key); hostSlots[slot] = nil; }
            return;
        }
        if (!key) {
            char name[64]; snprintf(name, sizeof name, "Madeira player %d", slot + 1);
            key = add_pad(name); hostSlots[slot] = key;
        }
        if (!key) return;
        struct si_ev_state state = obh_host_state(key.unsignedIntValue, buttons, lt, rt, lx, ly, rx, ry);
        update_pad(key, &state);
    });
}
