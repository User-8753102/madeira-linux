// wsd-ios : sous-ensemble du protocole wsd v1 pour iOS, dans le processus de l'app (ObeliskHello).
// Adaptation de voile-lkd wsd/wsd.m (GPL-3.0) : même transport (AF_UNIX, SCM_RIGHTS), même import des
// tampons (mmap partagé, MTLBuffer sans copie, texture linéaire), même boîte aux lettres par fenêtre.
// À la place des NSWindow : un bureau virtuel unique, composé par Metal dans un CAMetalLayer.
// Gérés : HELLO, WINDOW_CREATE/DESTROY/SHOW/SET_FRAME/SET_STYLE/FOCUS, BUFFER_ATTACH/DETACH,
// PRESENT, PRESENT_REGION, SET_TITLE, SET_FRAME_RATE, PING, CURSOR_* (ignorés).
// Les autres requêtes répondent EV_ERROR -ENOSYS.
#import "WsdServer.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <AudioToolbox/AudioToolbox.h>
#if TARGET_OS_IOS
#import <AVFoundation/AVFoundation.h>
#endif
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include "wsd_protocol.h"
#include "WsdCompose.h"

#define LOG(fmt, ...) fprintf(stderr, "[wsd-ios] " fmt "\n", ##__VA_ARGS__)

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

/* Sortie audio (WSD_AUDIO_*, 15 nov. 2026) : portage de la partie sortie de voile wsd/wsd.m. Une unité RemoteIO par flux,
 * dont le rappel lit directement l'anneau partagé du client (wineobeliskaudio.drv). CoreAudio convertit format et fréquence.
 * Les appels CoreAudio peuvent bloquer : création, démarrage, arrêt et destruction se font dans l'ordre sur g_audio_queue. */
struct wsd_audio_rt {
  struct wsd_audio_ring *ring;
  uint8_t *data;
  uint32_t ring_frames, frame_bytes;
  uint8_t silence;
  _Atomic int running, closed;
  _Atomic uint64_t callbacks, consumed, nonSilent;
};
static OSStatus audio_render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                             UInt32 frames, AudioBufferList *io) {
  struct wsd_audio_rt *rt = ref;
  uint8_t *out = io->mBuffers[0].mData;
  uint32_t want = frames, got = 0;
  atomic_fetch_add_explicit(&rt->callbacks, 1, memory_order_relaxed);
  (void)ts; (void)bus;
  if (atomic_load_explicit(&rt->running, memory_order_acquire)) {
    _Atomic uint64_t *wp = (_Atomic uint64_t *)&rt->ring->write_frames, *rp = (_Atomic uint64_t *)&rt->ring->read_frames;
    uint64_t w = atomic_load_explicit(wp, memory_order_acquire), r = atomic_load_explicit(rp, memory_order_relaxed);
    uint64_t avail = w > r ? w - r : 0;
    if (avail > rt->ring_frames) avail = rt->ring_frames;
    got = avail < want ? (uint32_t)avail : want;
    for (uint32_t done = 0; done < got;) {
      uint32_t pos = (uint32_t)((r + done) % rt->ring_frames), n = rt->ring_frames - pos;
      if (n > got - done) n = got - done;
      memcpy(out + (size_t)done * rt->frame_bytes, rt->data + (size_t)pos * rt->frame_bytes, (size_t)n * rt->frame_bytes);
      done += n;
    }
    atomic_store_explicit(rp, r + got, memory_order_release);
    atomic_fetch_add_explicit(&rt->consumed, got, memory_order_relaxed);
    // Diagnostic only: did the guest send anything other than format silence?
    for (size_t i = 0; i < (size_t)got * rt->frame_bytes; ++i) {
      if (out[i] != rt->silence) {
        atomic_fetch_add_explicit(&rt->nonSilent, 1, memory_order_relaxed);
        break;
      }
    }
    if (got < want) rt->ring->underrun_frames += want - got;
  }
  if (got < want) memset(out + (size_t)got * rt->frame_bytes, rt->silence, (size_t)(want - got) * rt->frame_bytes);
  if (got == 0 && flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
  return noErr;
}
static dispatch_queue_t g_audio_queue;

@interface WsdAudio : NSObject
@property uint32_t streamId;
@property AudioComponentInstance unit;
@property void *map;
@property size_t mapLen;
@property struct wsd_audio_rt *rt;
@end
@implementation WsdAudio
- (OSStatus)setUp:(struct wsd_audio_open)o sample:(uint32_t)sample {
  AudioComponentDescription desc = {kAudioUnitType_Output, kAudioUnitSubType_RemoteIO, kAudioUnitManufacturer_Apple, 0, 0};
  AudioComponent comp = AudioComponentFindNext(NULL, &desc);
  AudioComponentInstance unit = NULL;
  LOG("audio setup: stream=%u step=component-new begin", o.stream_id);
  OSStatus e = comp ? AudioComponentInstanceNew(comp, &unit) : -1;
  LOG("audio setup: stream=%u step=component-new status=%d", o.stream_id, (int)e);
  if (e == noErr) {
    AudioStreamBasicDescription f = {0};
    f.mSampleRate = o.rate;
    f.mFormatID = kAudioFormatLinearPCM;
    f.mFormatFlags = kAudioFormatFlagIsPacked |
                     (o.format == WSD_AUDIO_F32 ? kAudioFormatFlagIsFloat : o.format == WSD_AUDIO_U8 ? 0 : kAudioFormatFlagIsSignedInteger);
    f.mFramesPerPacket = 1;
    f.mChannelsPerFrame = o.channels;
    f.mBitsPerChannel = sample * 8;
    f.mBytesPerFrame = f.mBytesPerPacket = o.frame_bytes;
    e = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof(f));
    LOG("audio setup: stream=%u step=format status=%d", o.stream_id, (int)e);
  }
  if (e == noErr) {
    AURenderCallbackStruct cb = {audio_render, self.rt};
    e = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof(cb));
    LOG("audio setup: stream=%u step=callback status=%d", o.stream_id, (int)e);
  }
  if (e == noErr) {
    LOG("audio setup: stream=%u step=initialize begin", o.stream_id);
    e = AudioUnitInitialize(unit);
    LOG("audio setup: stream=%u step=initialize status=%d", o.stream_id, (int)e);
  }
  self.unit = unit;
  if (e != noErr) [self teardown];
  return e;
}
- (void)teardown {
  if (!self.unit) return;
  LOG("audio teardown: stream=%u step=stop begin", self.streamId);
  OSStatus stopped = AudioOutputUnitStop(self.unit);
  LOG("audio teardown: stream=%u step=stop status=%d", self.streamId, (int)stopped);
  OSStatus uninitialized = AudioUnitUninitialize(self.unit);
  LOG("audio teardown: stream=%u step=uninitialize status=%d", self.streamId, (int)uninitialized);
  LOG("audio teardown: stream=%u step=dispose begin", self.streamId);
  OSStatus disposed = AudioComponentInstanceDispose(self.unit);
  LOG("audio teardown: stream=%u step=dispose status=%d", self.streamId, (int)disposed);
  self.unit = NULL;
}
- (void)dealloc {
  if (self.map) munmap(self.map, self.mapLen);
  free(self.rt);
}
@end

static id<MTLDevice> g_dev;
static id<MTLCommandQueue> g_queue;
static id<MTLRenderPipelineState> g_pipe;
static CAMetalLayer *g_layer;
static int g_w = 1280, g_h = 720;
static NSMutableArray *g_clients;
static NSMutableArray *g_zorder; /* WsdWin, du fond vers l'avant */
static BOOL g_dirty;
static atomic_uint g_nwindows, g_npresents, g_nbuffers;
static _Atomic uint64_t g_shownFrames, g_renderedFrames;
static uint64_t g_lastShownNs;
static struct { uint64_t time; double ms; } g_frameTimes[2048];
static unsigned g_frameHead, g_frameCount;
static _Atomic uint64_t g_maxFrameNs;

@interface WsdBuf : NSObject
@property uint32_t bufferId, width, height, stride, format;
@property(strong) id<MTLTexture> texture;
@property uint8_t *cpu;          /* pixels partagés (premier pixel) */
@property BOOL copy;             /* texture privée remplie à chaque PRESENT (alignement non linéaire) */
@property size_t mapLen;
@property void *map;
@end
@implementation WsdBuf
- (void)dealloc { if (_copy && _map) munmap(_map, _mapLen); }
@end

@class WsdCli;
@interface WsdWin : NSObject
@property uint32_t windowId, style;
@property(weak) WsdCli *client;
@property int x, y, w, h;
@property BOOL visible;
@property(strong) WsdBuf *shown, *pending;
@property uint64_t pendingSerial, pendingClientNs, pendingRx;
@property uint32_t replaced;
@property BOOL hasOverlay;
@property int ox, oy, ow, oh;
@property(strong) WsdBuf *oShown, *oPending;
@property uint64_t oSerial, oClientNs, oRx;
@end
@implementation WsdWin
@end

@interface WsdCli : NSObject
@property int fd;
@property pid_t pid;
@property BOOL dead;
@property(strong) NSMutableData *inbuf, *outbuf;
@property(strong) NSMutableArray<NSNumber *> *fdQueue;
@property(strong) NSMutableDictionary<NSNumber *, WsdWin *> *windows;
@property(strong) NSMutableDictionary<NSNumber *, WsdBuf *> *buffers;
@property(strong) NSMutableDictionary<NSNumber *, WsdAudio *> *audio;
@property(strong) dispatch_source_t readSrc, writeSrc;
- (void)send:(uint32_t)type payload:(const void *)p len:(uint32_t)n;
@end

/* Main-thread snapshot; all AudioUnit mutations remain serial with setup/teardown. */
static void resume_audio(void) {
#if TARGET_OS_IOS
  NSMutableArray<WsdAudio *> *streams = [NSMutableArray array];
  for (WsdCli *client in g_clients) [streams addObjectsFromArray:client.audio.allValues];
  dispatch_async(g_audio_queue, ^{
    LOG("audio session: activate-enter");
    NSError *error = nil;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    BOOL active = [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault
                              options:AVAudioSessionCategoryOptionMixWithOthers error:&error] &&
                  [session setActive:YES error:&error];
    LOG("audio session: active=%d volume=%.2f rate=%.0f error=%ld", active, session.outputVolume,
        session.sampleRate, (long)error.code);
    for (AVAudioSessionPortDescription *port in session.currentRoute.outputs)
      LOG("audio route: %s", port.portType.UTF8String);
    if (!active) return;
    for (WsdAudio *audio in streams) {
      if (!audio.unit || atomic_load_explicit(&audio.rt->closed, memory_order_acquire) ||
          !atomic_load_explicit(&audio.rt->running, memory_order_acquire)) continue;
      OSStatus e = AudioOutputUnitStart(audio.unit);
      LOG("audio resume: stream=%u status=%d", audio.streamId, (int)e);
    }
  });
#endif
}

static void report_audio(void) {
  static uint64_t last;
  uint64_t now = now_ns();
  if (now - last < 5 * NSEC_PER_SEC) return;
  last = now;
  for (WsdCli *client in g_clients) for (WsdAudio *audio in client.audio.allValues) {
    struct wsd_audio_rt *rt = audio.rt;
    if (!atomic_load_explicit(&rt->running, memory_order_acquire)) continue;
    LOG("audio progress: stream=%u callbacks=%llu consumed=%llu non_silent=%llu", audio.streamId,
        (unsigned long long)atomic_load_explicit(&rt->callbacks, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&rt->consumed, memory_order_relaxed),
        (unsigned long long)atomic_load_explicit(&rt->nonSilent, memory_order_relaxed));
  }
}

static void send_win(WsdWin *w, uint32_t type, const void *p, uint32_t n) { [w.client send:type payload:p len:n]; }

static __weak WsdWin *g_focus;
static __weak WsdWin *g_grab;
static __weak WsdWin *g_scroll;
static BOOL g_keys[128];

static void send_key(WsdWin *w, uint32_t code, BOOL down, uint32_t modifiers, const char *text) {
  struct wsd_ev_key key = {w.windowId, down ? WSD_KEY_DOWN : 0, code, modifiers, now_ns()};
  uint8_t payload[sizeof key + 4];
  size_t length = text ? strlen(text) : 0;
  if (length > 4) return;
  memcpy(payload, &key, sizeof key);
  if (length) memcpy(payload + sizeof key, text, length);
  send_win(w, WSD_EV_KEY, payload, (uint32_t)(sizeof key + length));
}

void wsd_ios_release_keys(void) {
  WsdWin *w = g_focus;
  for (uint32_t code = 0; code < sizeof g_keys / sizeof *g_keys; ++code) {
    if (!g_keys[code]) continue;
    g_keys[code] = NO;
    if (w) send_key(w, code, NO, 0, NULL);
  }
}

static void set_focus(WsdWin *w) {
  WsdWin *old = g_focus;
  if (old == w) return;
  wsd_ios_release_keys();
  g_focus = w;
  if (old) {
    struct wsd_window_flag f = {old.windowId, 0};
    send_win(old, WSD_EV_FOCUS, &f, sizeof f);
  }
  if (w) {
    struct wsd_window_flag f = {w.windowId, 1};
    send_win(w, WSD_EV_FOCUS, &f, sizeof f);
    LOG("EV_FOCUS fenêtre %u", w.windowId);
  }
}

static void focus_front_window(void) {
  for (WsdWin *w in g_zorder.reverseObjectEnumerator) {
    if (!(w.style & WSD_STYLE_NOACTIVATE)) { set_focus(w); return; }
  }
  set_focus(nil);
}

static void activate_window(WsdWin *w) {
  if (w.style & WSD_STYLE_NOACTIVATE) return;
  [g_zorder removeObject:w];
  // Garder les menus sans activation et les fenêtres topmost devant.
  NSUInteger index = g_zorder.count;
  while (index > 0) {
    WsdWin *front = g_zorder[index - 1];
    if (!(front.style & WSD_STYLE_NOACTIVATE) &&
        (!(front.style & WSD_STYLE_TOPMOST) || (w.style & WSD_STYLE_TOPMOST))) break;
    --index;
  }
  [g_zorder insertObject:w atIndex:index];
  g_dirty = YES;
  set_focus(w);
}

static void send_resize(WsdWin *w) {
  struct wsd_ev_resize r = {w.windowId, (uint32_t)w.w, (uint32_t)w.h, 1000};
  send_win(w, WSD_EV_RESIZE, &r, sizeof r);
}

@implementation WsdCli
- (void)send:(uint32_t)type payload:(const void *)p len:(uint32_t)n {
  if (self.dead || n > WSD_MAX_PAYLOAD) return;
  struct wsd_hdr h = {type, n};
  [self.outbuf appendBytes:&h length:sizeof h];
  if (n) [self.outbuf appendBytes:p length:n];
  if (self.outbuf.length > (8u << 20)) { [self close]; return; }
  [self flush];
}
- (void)flush {
  while (self.outbuf.length) {
    ssize_t r = write(self.fd, self.outbuf.bytes, self.outbuf.length);
    if (r > 0) { [self.outbuf replaceBytesInRange:NSMakeRange(0, (NSUInteger)r) withBytes:NULL length:0]; continue; }
    if (r < 0 && errno == EAGAIN) {
      if (!self.writeSrc) {
        self.writeSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, (uintptr_t)self.fd, 0, dispatch_get_main_queue());
        __weak WsdCli *ws = self;
        dispatch_source_set_event_handler(self.writeSrc, ^{
          WsdCli *s = ws;
          [s flush];
          if (s && !s.outbuf.length && s.writeSrc) { dispatch_source_cancel(s.writeSrc); s.writeSrc = nil; }
        });
        dispatch_resume(self.writeSrc);
      }
      return;
    }
    [self close];
    return;
  }
}
- (void)error:(uint32_t)req code:(int32_t)code {
  struct wsd_ev_error e = {req, code};
  if (code != -ENOSYS) LOG("client %d : requête %u refusée (%d)", self.pid, req, code);
  [self send:WSD_EV_ERROR payload:&e len:sizeof e];
}
- (void)audioOpen:(const struct wsd_audio_open *)o {
  if (!self.fdQueue.count) { [self error:WSD_AUDIO_OPEN code:-EBADF]; return; }
  int fd = self.fdQueue.firstObject.intValue;
  [self.fdQueue removeObjectAtIndex:0];
  if (!self.audio) self.audio = [NSMutableDictionary dictionary];
  uint32_t sample = o->format == WSD_AUDIO_S16 ? 2 : o->format == WSD_AUDIO_S24 ? 3 : o->format == WSD_AUDIO_U8 ? 1
                    : (o->format == WSD_AUDIO_S32 || o->format == WSD_AUDIO_F32) ? 4 : 0;
  struct stat st;
  size_t page = (size_t)getpagesize();
  uint64_t floor_off = o->offset & ~(uint64_t)(page - 1), delta = o->offset - floor_off;
  uint64_t maplen = (delta + o->size + page - 1) & ~(uint64_t)(page - 1);
  if (!o->stream_id || self.audio[@(o->stream_id)] || self.audio.count >= 32 || !sample || !o->channels ||
      o->channels > 8 || o->frame_bytes != sample * o->channels || o->rate < 4000 || o->rate > 384000 ||
      !o->ring_frames || o->ring_frames > (1u << 22) || o->size < sizeof(struct wsd_audio_ring) +
      (uint64_t)o->ring_frames * o->frame_bytes || (delta % 8) || fstat(fd, &st) ||
      (uint64_t)st.st_size < o->offset + o->size) {
    close(fd);
    [self error:WSD_AUDIO_OPEN code:-EINVAL];
    return;
  }
  void *p = mmap(NULL, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)floor_off);
  close(fd);
  if (p == MAP_FAILED) { [self error:WSD_AUDIO_OPEN code:-errno]; return; }
  WsdAudio *a = [WsdAudio new];
  a.streamId = o->stream_id;
  a.map = p;
  a.mapLen = (size_t)maplen;
  struct wsd_audio_rt *rt = calloc(1, sizeof(*rt));
  rt->ring = (struct wsd_audio_ring *)((uint8_t *)p + delta);
  rt->data = (uint8_t *)rt->ring + sizeof(struct wsd_audio_ring);
  rt->ring_frames = o->ring_frames;
  rt->frame_bytes = o->frame_bytes;
  rt->silence = o->format == WSD_AUDIO_U8 ? 0x80 : 0;
  a.rt = rt;
  self.audio[@(o->stream_id)] = a;
  LOG("client %d : flux audio %u : format %u, %u Hz, %u canaux, anneau %u trames", self.pid, o->stream_id, o->format,
      o->rate, o->channels, o->ring_frames);
  struct wsd_audio_open open = *o;
  pid_t pid = self.pid;
  __weak WsdCli *weakSelf = self;
  dispatch_async(g_audio_queue, ^{
    if (atomic_load_explicit(&a.rt->closed, memory_order_acquire)) {
      LOG("audio queue: stream=%u setup-cancelled-closed", open.stream_id);
      return;
    }
    LOG("audio queue: stream=%u setup-enter", open.stream_id);
    OSStatus e = [a setUp:open sample:sample];
    if (e == noErr || atomic_load_explicit(&a.rt->closed, memory_order_acquire)) return;
    LOG("client %d : flux audio %u : échec de l'AudioUnit (%d)", pid, open.stream_id, (int)e);
    dispatch_async(dispatch_get_main_queue(), ^{
      WsdCli *c = weakSelf;
      if (c.audio[@(open.stream_id)] != a) return;
      [c.audio removeObjectForKey:@(open.stream_id)];
      [c error:WSD_AUDIO_OPEN code:-EIO];
    });
  });
}
- (void)close {
  if (self.dead) return;
  self.dead = YES;
  if (self.readSrc) dispatch_source_cancel(self.readSrc);
  if (self.writeSrc) dispatch_source_cancel(self.writeSrc);
  close(self.fd);
  for (NSNumber *f in self.fdQueue) close(f.intValue);
  BOOL lostFocus = g_focus.client == self;
  for (WsdWin *w in self.windows.allValues) {
    w.visible = NO;
    [g_zorder removeObject:w];
  }
  if (lostFocus) focus_front_window();
  [self.windows removeAllObjects];
  [self.buffers removeAllObjects];
  for (WsdAudio *a in self.audio.allValues) {
    atomic_store_explicit(&a.rt->running, 0, memory_order_release);
    atomic_store_explicit(&a.rt->closed, 1, memory_order_release);
    dispatch_async(g_audio_queue, ^{ [a teardown]; });
  }
  [self.audio removeAllObjects];
  [g_clients removeObject:self];
  g_dirty = YES;
  LOG("client %d déconnecté", self.pid);
}
- (WsdWin *)win:(uint32_t)wid req:(uint32_t)req {
  WsdWin *w = self.windows[@(wid)];
  if (!w) [self error:req code:-ENOENT];
  return w;
}
- (void)attach:(const struct wsd_buffer_attach *)a {
  if (!self.fdQueue.count) { [self error:WSD_BUFFER_ATTACH code:-EBADF]; return; }
  int fd = self.fdQueue.firstObject.intValue;
  [self.fdQueue removeObjectAtIndex:0];
  MTLPixelFormat pf = a->format == WSD_FMT_BGRA8 ? MTLPixelFormatBGRA8Unorm
                      : a->format == WSD_FMT_RGBA8 ? MTLPixelFormatRGBA8Unorm
                      : a->format == WSD_FMT_RGB10A2 ? MTLPixelFormatRGB10A2Unorm : MTLPixelFormatInvalid;
  NSUInteger align = pf != MTLPixelFormatInvalid ? [g_dev minimumLinearTextureAlignmentForPixelFormat:pf] : 1;
  size_t page = (size_t)getpagesize();
  uint64_t floor_off = a->offset & ~(uint64_t)(page - 1), delta = a->offset - floor_off;
  uint64_t maplen = (delta + a->size + page - 1) & ~(uint64_t)(page - 1);
  struct stat st;
  if (!a->buffer_id || self.buffers[@(a->buffer_id)] || self.buffers.count >= WSD_MAX_BUFFERS ||
      pf == MTLPixelFormatInvalid || !a->width || !a->height || a->width > 16384 || a->height > 16384 ||
      a->stride < (uint64_t)a->width * 4 || a->size < (uint64_t)a->stride * a->height || fstat(fd, &st) ||
      (uint64_t)st.st_size < floor_off + maplen) {
    close(fd);
    [self error:WSD_BUFFER_ATTACH code:-EINVAL];
    return;
  }
  void *p = mmap(NULL, maplen, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)floor_off);
  close(fd);
  if (p == MAP_FAILED) { [self error:WSD_BUFFER_ATTACH code:-errno]; return; }
  WsdBuf *b = [WsdBuf new];
  b.bufferId = a->buffer_id; b.width = a->width; b.height = a->height; b.stride = a->stride; b.format = a->format;
  b.cpu = (uint8_t *)p + delta;
  MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:a->width
                                                                               height:a->height mipmapped:NO];
  td.usage = MTLTextureUsageShaderRead;
  td.storageMode = MTLStorageModeShared;
  /* Chemin sans copie (comme wsd macOS) si l'alignement du GPU le permet ; sinon texture remplie au PRESENT. */
  if (!(a->stride % align) && !(delta % align)) {
    id<MTLBuffer> mb = [g_dev newBufferWithBytesNoCopy:p length:(NSUInteger)maplen options:MTLResourceStorageModeShared
                                           deallocator:^(void *ptr, NSUInteger l) { munmap(ptr, l); }];
    if (mb) b.texture = [mb newTextureWithDescriptor:td offset:(NSUInteger)delta bytesPerRow:a->stride];
  }
  if (!b.texture) {
    b.copy = YES; b.map = p; b.mapLen = (size_t)maplen;
    b.texture = [g_dev newTextureWithDescriptor:td];
    if (!b.texture) { [self error:WSD_BUFFER_ATTACH code:-ENOMEM]; return; }
  }
  self.buffers[@(a->buffer_id)] = b;
  atomic_fetch_add(&g_nbuffers, 1);
  LOG("client %d : tampon %u %ux%u stride %u %s", self.pid, a->buffer_id, a->width, a->height, a->stride,
      b.copy ? "(copie)" : "(sans copie)");
}
- (void)handle:(uint32_t)type data:(const uint8_t *)d len:(uint32_t)n {
#define NEED(T) if (n < sizeof(struct T)) { [self error:type code:-EMSGSIZE]; return; } const struct T *m = (const void *)d
  switch (type) {
  case WSD_HELLO: {
    struct wsd_hello_reply r = {0};
    r.version = 1; r.server_pid = (uint32_t)getpid();
    r.display_width_px = r.work_width = r.native_width_px = (uint32_t)g_w;
    r.display_height_px = r.work_height = r.native_height_px = (uint32_t)g_h;
    r.max_refresh_hz = 60; r.backing_scale_x1000 = 1000;
    LOG("client %d : hello, bureau %dx%d", self.pid, g_w, g_h);
    [self send:WSD_EV_HELLO payload:&r len:sizeof r];
    break;
  }
  case WSD_WINDOW_CREATE: {
    NEED(wsd_window_create);
    if (!m->window_id || self.windows[@(m->window_id)] || self.windows.count >= WSD_MAX_WINDOWS) {
      [self error:type code:-EINVAL];
      break;
    }
    WsdWin *w = [WsdWin new];
    w.windowId = m->window_id; w.client = self; w.style = m->style;
    w.w = (int)m->width_px; w.h = (int)m->height_px;
    w.x = MAX(0, (g_w - w.w) / 2); w.y = MAX(0, (g_h - w.h) / 2);
    self.windows[@(m->window_id)] = w;
    atomic_fetch_add(&g_nwindows, 1);
    NSString *title = [[NSString alloc] initWithBytes:d + sizeof(*m) length:n - sizeof(*m) encoding:NSUTF8StringEncoding];
    LOG("client %d : fenêtre %u %dx%d « %s »", self.pid, w.windowId, w.w, w.h, title.UTF8String ?: "");
    /* Comme macOS place une fenêtre neuve : le client apprend où elle est. */
    struct wsd_window_frame f = {w.windowId, WSD_FRAME_MOVE | WSD_FRAME_SIZE, w.x, w.y, (uint32_t)w.w, (uint32_t)w.h};
    [self send:WSD_EV_FRAME payload:&f len:sizeof f];
    break;
  }
  case WSD_WINDOW_DESTROY: {
    NEED(wsd_window);
    WsdWin *w = [self win:m->window_id req:type];
    if (w) {
      w.visible = NO;
      [g_zorder removeObject:w];
      if (w == g_focus) focus_front_window();
      [self.windows removeObjectForKey:@(m->window_id)];
      g_dirty = YES;
    }
    break;
  }
  case WSD_WINDOW_SHOW: {
    NEED(wsd_window_flag);
    WsdWin *w = [self win:m->window_id req:type];
    if (!w) break;
    [g_zorder removeObject:w];
    w.visible = m->value != 0;
    if (w.visible) {
      [g_zorder addObject:w];
      send_resize(w);
      if (m->value == 1 && w.visible) activate_window(w);
    } else if (w == g_focus) {
      focus_front_window();
    }
    g_dirty = YES;
    break;
  }
  case WSD_WINDOW_FULLSCREEN: {
    /* Wine Linux from Voile v26.3.0-26 on: a game's fullscreen window. macOS's wsd makes it borderless at the
     * screen's frame and sends its size (sendResize). Here the window covers the whole desktop, which is the screen. */
    NEED(wsd_window_flag);
    WsdWin *w = [self win:m->window_id req:type];
    if (!w) break;
    if (m->value) { w.x = 0; w.y = 0; w.w = g_w; w.h = g_h; }
    send_resize(w);
    g_dirty = YES;
    break;
  }
  case WSD_WINDOW_FOCUS: {
    NEED(wsd_window);
    WsdWin *w = [self win:m->window_id req:type];
    if (w.visible) activate_window(w);
    break;
  }
  case WSD_WINDOW_SET_FRAME: {
    NEED(wsd_window_frame);
    WsdWin *w = [self win:m->window_id req:type];
    if (!w) break;
    if (m->flags & WSD_FRAME_MOVE) { w.x = m->x; w.y = m->y; }
    if ((m->flags & WSD_FRAME_SIZE) && m->width && m->height && m->width <= 16384 && m->height <= 16384) {
      w.w = (int)m->width; w.h = (int)m->height;
      send_resize(w);
    }
    g_dirty = YES;
    break;
  }
  case WSD_BUFFER_ATTACH: {
    NEED(wsd_buffer_attach);
    [self attach:m];
    break;
  }
  case WSD_BUFFER_DETACH: {
    NEED(wsd_buffer);
    [self.buffers removeObjectForKey:@(m->buffer_id)];
    break;
  }
  case WSD_PRESENT: {
    NEED(wsd_present);
    WsdWin *w = [self win:m->window_id req:type];
    WsdBuf *b = self.buffers[@(m->buffer_id)];
    if (!w) break;
    if (!b) { [self error:type code:-ENOENT]; break; }
    if (w.pending) { /* boîte aux lettres : l'image non montrée est rendue */
      struct wsd_ev_release r = {w.pending.bufferId, 0, w.pendingSerial};
      [self send:WSD_EV_RELEASE payload:&r len:sizeof r];
      w.replaced++;
    }
    w.pending = b; w.pendingSerial = m->serial; w.pendingClientNs = m->client_time_ns; w.pendingRx = now_ns();
    g_dirty = YES;
    break;
  }
  case WSD_PRESENT_REGION: {
    NEED(wsd_present_region);
    WsdWin *w = [self win:m->present.window_id req:type];
    if (!w) break;
    if (!m->width || !m->height) { w.hasOverlay = NO; w.oShown = w.oPending = nil; g_dirty = YES; break; }
    WsdBuf *b = self.buffers[@(m->present.buffer_id)];
    if (!b) { [self error:type code:-ENOENT]; break; }
    if (w.oPending) {
      struct wsd_ev_release r = {w.oPending.bufferId, 0, w.oSerial};
      [self send:WSD_EV_RELEASE payload:&r len:sizeof r];
    }
    w.hasOverlay = YES; w.ox = m->x; w.oy = m->y; w.ow = (int)m->width; w.oh = (int)m->height;
    w.oPending = b; w.oSerial = m->present.serial; w.oClientNs = m->present.client_time_ns; w.oRx = now_ns();
    g_dirty = YES;
    break;
  }
  case WSD_PING: {
    NEED(wsd_ping);
    struct wsd_ping r = *m;
    r.time_ns = now_ns();
    [self send:WSD_EV_PONG payload:&r len:sizeof r];
    break;
  }
  case WSD_SET_TITLE: case WSD_SET_FRAME_RATE: case WSD_WINDOW_SET_STYLE: case WSD_CURSOR_VISIBLE:
  case WSD_CURSOR_CLIP: case WSD_RELATIVE_MOUSE: case WSD_CURSOR_SET: case WSD_SCREEN_SAVER: case WSD_CURSOR_WARP:
    break; /* sans effet sur iOS pour l'instant */
  case WSD_AUDIO_OPEN: {
    NEED(wsd_audio_open);
    [self audioOpen:m];
    break;
  }
  case WSD_AUDIO_START: case WSD_AUDIO_STOP: case WSD_AUDIO_RESET: case WSD_AUDIO_CLOSE: {
    NEED(wsd_audio_stream);
    WsdAudio *a = self.audio[@(m->stream_id)];
    if (!a) { [self error:type code:-ENOENT]; break; }
    if (type == WSD_AUDIO_START) {
      atomic_store_explicit(&a.rt->running, 1, memory_order_release);
      uint32_t stream = m->stream_id;
      pid_t pid = self.pid;
      dispatch_async(g_audio_queue, ^{
        if (atomic_load_explicit(&a.rt->closed, memory_order_acquire) ||
            !atomic_load_explicit(&a.rt->running, memory_order_acquire)) {
          LOG("audio queue: stream=%u start-cancelled-inactive", stream);
          return;
        }
        LOG("audio queue: stream=%u start-enter unit=%d", stream, a.unit != NULL);
        if (!a.unit) return;
        OSStatus e = AudioOutputUnitStart(a.unit);
        UInt32 running = 0, size = sizeof(running);
        OSStatus query = AudioUnitGetProperty(a.unit, kAudioOutputUnitProperty_IsRunning,
                                             kAudioUnitScope_Global, 0, &running, &size);
        LOG("audio start: stream=%u status=%d running=%u query=%d", stream, (int)e, running, (int)query);
        if (e != noErr) LOG("client %d : flux audio %u : démarrage refusé (%d)", pid, stream, (int)e);
      });
    } else if (type == WSD_AUDIO_STOP) {
      atomic_store_explicit(&a.rt->running, 0, memory_order_release);
      dispatch_async(g_audio_queue, ^{ if (a.unit) AudioOutputUnitStop(a.unit); });
    } else if (type == WSD_AUDIO_RESET) {
      _Atomic uint64_t *wp = (_Atomic uint64_t *)&a.rt->ring->write_frames;
      atomic_store_explicit((_Atomic uint64_t *)&a.rt->ring->read_frames, atomic_load_explicit(wp, memory_order_acquire),
                            memory_order_release);
    } else {
      atomic_store_explicit(&a.rt->running, 0, memory_order_release);
      atomic_store_explicit(&a.rt->closed, 1, memory_order_release);
      [self.audio removeObjectForKey:@(m->stream_id)];
      dispatch_async(g_audio_queue, ^{ [a teardown]; });
    }
    break;
  }
  case WSD_CURSOR_DEFINE: case WSD_APP_ICON: case WSD_AUDIO_OPEN_INPUT:
    if (self.fdQueue.count) { close(self.fdQueue.firstObject.intValue); [self.fdQueue removeObjectAtIndex:0]; }
    [self error:type code:-ENOSYS];
    break;
  default:
    [self error:type code:-ENOSYS];
    break;
  }
#undef NEED
}
- (void)readable {
  uint8_t buf[16384];
  char ctl[CMSG_SPACE(sizeof(int) * 4)];
  struct iovec iov = {buf, sizeof buf};
  struct msghdr mh = {0};
  mh.msg_iov = &iov; mh.msg_iovlen = 1;
  mh.msg_control = ctl; mh.msg_controllen = sizeof ctl;
  ssize_t r = recvmsg(self.fd, &mh, 0);
  if (r == 0 || (r < 0 && errno != EAGAIN && errno != EINTR)) { [self close]; return; }
  if (r < 0) return;
  for (struct cmsghdr *c = CMSG_FIRSTHDR(&mh); c; c = CMSG_NXTHDR(&mh, c))
    if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
      int nfd = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int));
      for (int i = 0; i < nfd; i++) {
        int f;
        memcpy(&f, CMSG_DATA(c) + i * sizeof(int), sizeof f);
        if (self.fdQueue.count >= 8) close(f); else [self.fdQueue addObject:@(f)];
      }
    }
  [self.inbuf appendBytes:buf length:(NSUInteger)r];
  NSUInteger off = 0;
  while (!self.dead && self.inbuf.length - off >= sizeof(struct wsd_hdr)) {
    struct wsd_hdr h;
    memcpy(&h, (const uint8_t *)self.inbuf.bytes + off, sizeof h);
    if (h.len > WSD_MAX_PAYLOAD) { [self close]; return; }
    if (self.inbuf.length - off < sizeof h + h.len) break;
    uint8_t payload[WSD_MAX_PAYLOAD];
    memcpy(payload, (const uint8_t *)self.inbuf.bytes + off + sizeof h, h.len);
    off += sizeof h + h.len;
    [self handle:h.type data:payload len:h.len];
  }
  if (!self.dead) [self.inbuf replaceBytesInRange:NSMakeRange(0, off) withBytes:NULL length:0];
}
@end

/* ---- composition du bureau ---- */

static void upload_if_copy(WsdBuf *b) {
  if (!b.copy) return;
  [b.texture replaceRegion:MTLRegionMake2D(0, 0, b.width, b.height) mipmapLevel:0 withBytes:b.cpu bytesPerRow:b.stride];
}

static void draw_quad(id<MTLRenderCommandEncoder> enc, id<MTLTexture> t, int x, int y, int w, int h) {
  wsd_compose_quad(enc, t, x, y, w, h, g_w, g_h);
}

@interface WsdTicker : NSObject
@end
@implementation WsdTicker
- (void)tick:(id)sender {
  report_audio();
  if (!g_dirty || !g_layer) return;
  // 16 nov. (mesure) : OBH_WSD_NODRAW=1 n'affiche rien ; chaque tampon est déclaré présenté puis rendu tout de suite,
  // pour mesurer le débit brut du jeu (l'écran reste figé). Une minuterie à 1 kHz s'ajoute alors à l'écran.
  static int nodraw = -1; if (nodraw < 0) { const char *e = getenv("OBH_WSD_NODRAW"); nodraw = e && *e == '1'; }
  if (nodraw) {
    g_dirty = NO;
    uint64_t t0 = now_ns();
    for (WsdWin *w in g_zorder) {
      WsdBuf *bs[2] = { w.pending, w.oPending };
      uint64_t ser[2] = { w.pendingSerial, w.oSerial }, cl[2] = { w.pendingClientNs, w.oClientNs }, rx[2] = { w.pendingRx, w.oRx };
      if (w.pending) { w.shown = w.pending; w.pending = nil; }
      if (w.oPending) { w.oShown = w.oPending; w.oPending = nil; }
      for (int k = 0; k < 2; k++) {
        if (!bs[k]) continue;
        struct wsd_ev_presented ev = {w.windowId, bs[k].bufferId, ser[k], cl[k], rx[k], t0, t0, w.replaced, 0};
        w.replaced = 0;
        send_win(w, WSD_EV_PRESENTED, &ev, sizeof ev);
        struct wsd_ev_release r = {bs[k].bufferId, 1, ser[k]};
        send_win(w, WSD_EV_RELEASE, &r, sizeof r);
        atomic_fetch_add(&g_npresents, 1);
      }
    }
    return;
  }
  id<CAMetalDrawable> d = [g_layer nextDrawable];
  if (!d) return;
  g_dirty = NO;
  struct pend { WsdWin *w; WsdBuf *b; uint64_t serial, client, rx; BOOL overlay; };
  NSMutableArray *events = [NSMutableArray array];
  for (WsdWin *w in g_zorder) {
    if (w.pending) {
      [events addObject:@[ w, w.pending, @(w.pendingSerial), @(w.pendingClientNs), @(w.pendingRx), @NO ]];
      w.shown = w.pending; w.pending = nil;
      upload_if_copy(w.shown);
    }
    if (w.oPending) {
      [events addObject:@[ w, w.oPending, @(w.oSerial), @(w.oClientNs), @(w.oRx), @YES ]];
      w.oShown = w.oPending; w.oPending = nil;
      upload_if_copy(w.oShown);
    }
  }
  MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
  rp.colorAttachments[0].texture = d.texture;
  rp.colorAttachments[0].loadAction = MTLLoadActionClear;
  rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.18, 0.35, 1.0); /* fond du bureau */
  rp.colorAttachments[0].storeAction = MTLStoreActionStore;
  id<MTLCommandBuffer> cb = [g_queue commandBuffer];
  id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
  [enc setRenderPipelineState:g_pipe];
  BOOL overlayDrawn = NO;
  for (WsdWin *w in g_zorder) {
    if (!w.visible) continue;
    if (w.shown)
      draw_quad(enc, w.shown.texture, w.x, w.y, MIN(w.w, (int)w.shown.width), MIN(w.h, (int)w.shown.height));
    if (w.hasOverlay && w.oShown) {
      draw_quad(enc, w.oShown.texture, w.x + w.ox, w.y + w.oy, w.ow, w.oh);
      overlayDrawn = YES;
    }
  }
  [enc endEncoding];
  uint64_t tick = now_ns();
  static uint64_t lastMetalSample;
  if (overlayDrawn && tick - lastMetalSample >= NSEC_PER_SEC) {
    lastMetalSample = tick;
    LOG("Metal : %.1f Mio alloués", g_dev.currentAllocatedSize / 1048576.0);
  }
  // An initial clear or a redraw without a guest update must not end the
  // launch screen or inflate the game's FPS. Snapshot visibility at encoding.
  BOOL confirmedGuestContent = NO;
  BOOL confirmedRenderedContent = NO;
  for (NSArray *event in events) {
    WsdWin *updated = event[0];
    if (updated.visible) {
      confirmedGuestContent = YES;
      if ([event[5] boolValue] && updated.hasOverlay) confirmedRenderedContent = YES;
    }
  }
  [d addPresentedHandler:^(id<MTLDrawable> dr) {
    uint64_t presented = (uint64_t)(dr.presentedTime * 1e9);
    dispatch_async(dispatch_get_main_queue(), ^{
      /* One confirmed drawable, not one buffer/window or GPU completion.
       * Snapshot/hidden paths can report zero: never count those as shown. */
      if (presented && confirmedGuestContent) {
        atomic_fetch_add(&g_shownFrames, 1);
        if (confirmedRenderedContent) atomic_fetch_add(&g_renderedFrames, 1);
        if (presented > g_lastShownNs) {
          if (g_lastShownNs) {
            uint64_t gap = presented - g_lastShownNs;
            if (gap > atomic_load(&g_maxFrameNs)) atomic_store(&g_maxFrameNs, gap);
            g_frameTimes[g_frameHead].time = presented;
            g_frameTimes[g_frameHead].ms = gap / 1e6;
            g_frameHead = (g_frameHead + 1) % 2048;
            if (g_frameCount < 2048) ++g_frameCount;
          }
          g_lastShownNs = presented;
        }
      }
      for (NSArray *e in events) {
        WsdWin *w = e[0];
        WsdBuf *b = e[1];
        struct wsd_ev_presented ev = {w.windowId, b.bufferId, [e[2] unsignedLongLongValue], [e[3] unsignedLongLongValue],
                                      [e[4] unsignedLongLongValue], tick, presented, w.replaced, 0};
        w.replaced = 0;
        send_win(w, WSD_EV_PRESENTED, &ev, sizeof ev);
      }
    });
  }];
  [cb addCompletedHandler:^(id<MTLCommandBuffer> c) {
    if (c.status == MTLCommandBufferStatusError)
      LOG("erreur Metal : %s", c.error.localizedDescription.UTF8String ?: "inconnue");
    dispatch_async(dispatch_get_main_queue(), ^{
      for (NSArray *e in events) {
        WsdWin *w = e[0];
        WsdBuf *b = e[1];
        struct wsd_ev_release r = {b.bufferId, 1, [e[2] unsignedLongLongValue]};
        send_win(w, WSD_EV_RELEASE, &r, sizeof r);
        atomic_fetch_add(&g_npresents, 1);

      }
    });
  }];
  [cb presentDrawable:d];
  [cb commit];
}
@end

static WsdTicker *g_ticker;

static void accept_one(int ls) {
  int fd = accept(ls, NULL, NULL);
  if (fd < 0) return;
  pid_t pid = -1;
  socklen_t pl = sizeof pid;
  getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pl);
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
  fcntl(fd, F_SETFL, O_NONBLOCK);
  WsdCli *c = [WsdCli new];
  c.fd = fd; c.pid = pid;
  c.inbuf = [NSMutableData data]; c.outbuf = [NSMutableData data];
  c.fdQueue = [NSMutableArray array];
  c.windows = [NSMutableDictionary dictionary]; c.buffers = [NSMutableDictionary dictionary];
  c.readSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, dispatch_get_main_queue());
  __weak WsdCli *wc = c;
  dispatch_source_set_event_handler(c.readSrc, ^{ [wc readable]; });
  dispatch_resume(c.readSrc);
  [g_clients addObject:c];
  LOG("client accepté");
}

int wsd_ios_start(const char *dir, int width, int height) {
  static BOOL started;
  if (started) return -EALREADY;
  started = YES;
  g_w = width; g_h = height;
  g_dev = MTLCreateSystemDefaultDevice();
  g_queue = [g_dev newCommandQueue];
  NSError *err = nil;
  id<MTLLibrary> lib = [g_dev newLibraryWithSource:kWsdComposeShader options:nil error:&err];
  MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
  pd.vertexFunction = [lib newFunctionWithName:@"vmain"];
  pd.fragmentFunction = [lib newFunctionWithName:@"fmain"];
  pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
  g_pipe = [g_dev newRenderPipelineStateWithDescriptor:pd error:&err];
  if (!g_pipe) { LOG("pipeline Metal : %s", err.localizedDescription.UTF8String); return -EIO; }
  g_layer = [CAMetalLayer layer];
  g_layer.device = g_dev;
  g_layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  g_layer.framebufferOnly = YES;
  g_layer.drawableSize = CGSizeMake(width, height);
  g_layer.opaque = YES;
  g_clients = [NSMutableArray array];
  g_zorder = [NSMutableArray array];
  g_audio_queue = dispatch_queue_create("wsd-ios.audio", DISPATCH_QUEUE_SERIAL);
#if TARGET_OS_IOS
  resume_audio();
  NSNotificationCenter *notifications = [NSNotificationCenter defaultCenter];
  [notifications addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) { resume_audio(); }];
  [notifications addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
    if ([note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded)
      resume_audio();
  }];
#endif
  g_dirty = YES;

  if (mkdir(dir, 0700) && errno != EEXIST) return -errno;
  struct sockaddr_un sa = {.sun_family = AF_UNIX};
  int n = snprintf(sa.sun_path, sizeof sa.sun_path, "%s/wsd.sock", dir);
  if (n < 0 || (size_t)n >= sizeof sa.sun_path) { LOG("chemin du socket trop long"); return -ENAMETOOLONG; }
  unlink(sa.sun_path);
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (s < 0 || bind(s, (struct sockaddr *)&sa, sizeof sa) || chmod(sa.sun_path, 0600) || listen(s, 8)) {
    int e = errno;
    LOG("écoute %s : %s", sa.sun_path, strerror(e));
    return -e;
  }
  fcntl(s, F_SETFL, O_NONBLOCK);
  dispatch_source_t acc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)s, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(acc, ^{ accept_one(s); });
  dispatch_resume(acc);
  static dispatch_source_t keep;
  keep = acc;
  g_ticker = [WsdTicker new];
#if TARGET_OS_IOS
  CADisplayLink *link = [CADisplayLink displayLinkWithTarget:g_ticker selector:@selector(tick:)];
  // 16 nov. : ProMotion (Info.plist CADisableMinimumFrameDurationOnPhone). OBH_WSD_HZ=60 rétablit l'ancien plafond.
  {
    const char *hzs = getenv("OBH_WSD_HZ");
    float hz = hzs && atof(hzs) > 0 ? (float)atof(hzs) : 120.0f;
    link.preferredFrameRateRange = CAFrameRateRangeMake(MIN(hz, 60.0f), hz, hz);
    LOG("composition : CADisplayLink jusqu'à %.0f Hz (écran max %ld Hz)", hz, (long)UIScreen.mainScreen.maximumFramesPerSecond);
  }
  [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  if (getenv("OBH_WSD_NODRAW") && *getenv("OBH_WSD_NODRAW") == '1') {
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.001 target:g_ticker selector:@selector(tick:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    LOG("composition : mesure sans affichage (OBH_WSD_NODRAW=1)");
  }
#else
  // Banc Mac avec la même composition et le même serveur que l'app.
  NSTimer *timer = [NSTimer timerWithTimeInterval:1.0 / 60.0 target:g_ticker selector:@selector(tick:) userInfo:nil repeats:YES];
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
#endif
  LOG("écoute sur %s, bureau %dx%d", sa.sun_path, width, height);
  return 0;
}

CAMetalLayer *wsd_ios_layer(void) { return g_layer; }

uint64_t wsd_ios_take_max_frame_ns(void) { return atomic_exchange(&g_maxFrameNs, 0); }

void wsd_ios_stats(unsigned *windows, unsigned *presents, unsigned *buffers) {
  if (windows) *windows = atomic_load(&g_nwindows);
  if (presents) *presents = atomic_load(&g_npresents);
  if (buffers) *buffers = atomic_load(&g_nbuffers);
}

/* Entrées du bureau, sur le fil principal comme les messages des clients. */
static WsdWin *window_at(double x, double y) {
  for (WsdWin *w in g_zorder.reverseObjectEnumerator)
    if (x >= w.x && y >= w.y && x - w.x < w.w && y - w.y < w.h) return w;
  return nil;
}

static void send_motion(WsdWin *w, double x, double y) {
  struct wsd_ev_motion mo = {w.windowId, 0, (float)(x - w.x), (float)(y - w.y), now_ns()};
  send_win(w, WSD_EV_MOTION, &mo, sizeof mo);
}

static void send_button(WsdWin *w, uint32_t button, BOOL down, double x, double y) {
  struct wsd_ev_button b = {w.windowId, button, down, 0, (float)(x - w.x), (float)(y - w.y), now_ns()};
  send_win(w, WSD_EV_BUTTON, &b, sizeof b);
  LOG("EV_BUTTON %s %s, fenêtre %u en (%.0f, %.0f)",
      button ? "droit" : "gauche", down ? "appuyé" : "relâché", w.windowId, b.x, b.y);
}

// Durée d'appui des entrées logicielles (clavier à l'écran, tape, appui long). Un jeu qui lit l'état des touches
// une fois par image rate un appui et un relâchement envoyés à la même milliseconde : Rocket League tournait à
// 4 images/s sur l'écran PRESS ANY BUTTON (8 novembre). 400 ms couvrent au moins une image jusqu'à 2,5 i/s.
#define OBH_HOLD_NS (400 * NSEC_PER_MSEC)

void wsd_ios_touch(int phase, double x, double y) {
  if (phase == 0) {
    g_grab = window_at(x, y);
    if (g_grab) activate_window(g_grab);
  }
  WsdWin *w = g_grab;
  if (phase == 2) g_grab = nil;
  if (!w.visible) return;
  send_motion(w, x, y);
  if (phase != 1) send_button(w, 0, phase == 0, x, y);
}

void wsd_ios_right_click(double x, double y) {
  WsdWin *w = window_at(x, y);
  if (!w) return;
  activate_window(w);
  send_motion(w, x, y);
  send_button(w, 1, YES, x, y);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, OBH_HOLD_NS), dispatch_get_main_queue(), ^{
    if (w.visible) send_button(w, 1, NO, x, y);
  });
}

void wsd_ios_scroll(int phase, double x, double y, double dx, double dy) {
  if (phase == 0) {
    g_scroll = window_at(x, y);
    if (g_scroll) send_motion(g_scroll, x, y);
  }
  WsdWin *w = g_scroll;
  if (phase == 2) g_scroll = nil;
  if (!w.visible || (dx == 0 && dy == 0)) return;
  struct wsd_ev_wheel wheel = {w.windowId, 1, (float)dx, (float)dy, now_ns()};
  send_win(w, WSD_EV_WHEEL, &wheel, sizeof wheel);
  if (phase == 0) LOG("EV_WHEEL fenêtre %u", w.windowId);
}

void wsd_ios_key(uint32_t code, int down, uint32_t modifiers) {
  WsdWin *w = g_focus;
  if (!w.visible || code >= sizeof g_keys / sizeof *g_keys || g_keys[code] == (down != 0)) return;
  g_keys[code] = down != 0;
  send_key(w, code, down, modifiers, NULL);
}

void wsd_ios_type(uint32_t code, int shift, const char *text) {
  WsdWin *w = g_focus;
  if (!w.visible) return;
  uint32_t modifiers = shift ? 2 : 0; // NSEventModifierFlagShift >> 16
  if (shift) send_key(w, 0x38, YES, modifiers, NULL); // kVK_Shift
  send_key(w, code, YES, modifiers, text);
  // Relâchement différé : voir OBH_HOLD_NS.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, OBH_HOLD_NS), dispatch_get_main_queue(), ^{
    if (!w.visible) return;
    send_key(w, code, NO, modifiers, NULL);
    if (shift) send_key(w, 0x38, NO, 0, NULL);
  });
  LOG("EV_KEY logiciel %#x, fenêtre %u (relâchée après 400 ms)", code, w.windowId);
}

void winios_display_mode_changed(int w, int h) { (void)w; (void)h; }
void winios_screen_size(int *w, int *h) {
  if (w) *w = g_w;
  if (h) *h = g_h;
}

uint64_t wsd_ios_shown_frame_count(void) { return atomic_load(&g_shownFrames); }
unsigned wsd_ios_copy_frame_times(double *values, unsigned capacity, unsigned window_ms, double *since_ms) {
    if (!NSThread.isMainThread) { if (since_ms) *since_ms = 0; return 0; }
    uint64_t now = (uint64_t)(CACurrentMediaTime() * 1e9);
    if (since_ms) *since_ms = g_lastShownNs && now > g_lastShownNs ? (now - g_lastShownNs) / 1e6 : 0;
    if (!values || !capacity) return 0;
    unsigned n = 0;
    for (unsigned i = 0; i < g_frameCount && n < capacity; ++i) {
        unsigned index = (g_frameHead + 2048 - 1 - i) % 2048;
        if (now > g_frameTimes[index].time && now - g_frameTimes[index].time > (uint64_t)window_ms * 1000000) break;
        values[n++] = g_frameTimes[index].ms;
    }
    /* The HUD graph expects oldest first. */
    for (unsigned i = 0; i < n / 2; ++i) { double tmp = values[i]; values[i] = values[n-1-i]; values[n-1-i] = tmp; }
    return n;
}

/* Native host input uses Windows MOUSEEVENTF flags and desktop pixels. */
void wsd_ios_pointer(double x, double y, uint32_t flags, uint32_t data) {
    WsdWin *w = g_grab ?: window_at(x, y);
    if (!w.visible) return;
    if (flags & (2u | 8u | 32u)) activate_window(w);
    if (flags & 1u) send_motion(w, x, y);
    static const uint32_t down[] = {2,8,32}, up[] = {4,16,64};
    for (unsigned i = 0; i < 3; ++i) {
        if (flags & down[i]) { g_grab = w; send_button(w, i, YES, x, y); }
        if (flags & up[i]) { send_button(w, i, NO, x, y); g_grab = nil; }
    }
    if (flags & (0x0800u | 0x1000u)) {
        float delta = (int32_t)data / 120.0f;
        struct wsd_ev_wheel wheel = {w.windowId, 0, flags & 0x1000u ? delta : 0,
                                     flags & 0x0800u ? delta : 0, now_ns()};
        send_win(w, WSD_EV_WHEEL, &wheel, sizeof wheel);
    }
}

uint64_t wsd_ios_rendered_frame_count(void) { return atomic_load(&g_renderedFrames); }
