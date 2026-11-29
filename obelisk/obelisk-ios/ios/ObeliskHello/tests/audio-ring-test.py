#!/usr/bin/env python3
"""Exercise the production WSD render callback without an iPhone audio device."""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
source = (root/'App/WsdServer.m').read_text()
callback = source[source.index('struct wsd_audio_rt {'):source.index('static dispatch_queue_t g_audio_queue;')]
stubs = r'''
#include <stdint.h>
#include <stdatomic.h>
#include <string.h>
#include <assert.h>
typedef int OSStatus;
typedef unsigned AudioUnitRenderActionFlags;
typedef unsigned UInt32;
typedef struct {} AudioTimeStamp;
typedef struct { void *mData; } AudioBuffer;
typedef struct { AudioBuffer mBuffers[1]; } AudioBufferList;
#define kAudioUnitRenderAction_OutputIsSilence 1
#define noErr 0
struct wsd_audio_ring { uint64_t write_frames, read_frames, underrun_frames; };
'''
tests = r'''
int main(void) {
  struct wsd_audio_ring ring = {6,3,0};
  uint8_t samples[] = {40,50,60,30}, output[8];
  struct wsd_audio_rt rt = {.ring=&ring,.data=samples,.ring_frames=4,.frame_bytes=1};
  atomic_store(&rt.running,1);
  AudioBufferList buffers = {{{output}}}; unsigned flags=0;
  audio_render(&rt,&flags,0,0,4,&buffers);
  assert(output[0]==30 && output[1]==40 && output[2]==50 && output[3]==0);
  assert(ring.read_frames==6 && ring.underrun_frames==1);
  assert(rt.callbacks==1 && rt.consumed==3 && rt.nonSilent==1 && !flags);
  audio_render(&rt,&flags,0,0,4,&buffers);
  assert(flags && rt.consumed==3 && ring.underrun_frames==5);
  rt.silence=128; atomic_store(&rt.running,0); flags=0;
  audio_render(&rt,&flags,0,0,4,&buffers);
  for(int i=0;i<4;i++) assert(output[i]==128);
  assert(flags && ring.read_frames==6 && rt.consumed==3);
  atomic_store(&rt.running,1); memset(samples,128,4); ring.write_frames=10; flags=0;
  audio_render(&rt,&flags,0,0,4,&buffers);
  assert(rt.nonSilent==1 && rt.consumed==7 && ring.read_frames==10);
}
'''
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path/'audio.c').write_text(stubs+callback+tests)
    subprocess.run(['xcrun','clang','-std=c11','-Wall','-Wextra','-Wno-unused-parameter',str(path/'audio.c'),'-o',str(path/'test')],check=True)
    subprocess.run([str(path/'test')],check=True)
print('PASS: actual WSD callback, wraparound, underruns, stopped playback, U8 silence, consumption diagnostics')
