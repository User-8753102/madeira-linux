#!/usr/bin/env python3
"""Replay the production deferred setup block after short-lived guest streams close."""
from pathlib import Path
import subprocess,tempfile
root=Path(__file__).resolve().parents[1]
s=(root/'App/WsdServer.m').read_text()
a=s.index('  dispatch_async(g_audio_queue, ^{',s.index('  struct wsd_audio_open open = *o;'))
b=s.index('\n}\n- (void)close',a)
block=s[a:b]
prefix=r'''
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <assert.h>
#include <errno.h>
typedef int OSStatus;
#define noErr 0
#define WSD_AUDIO_OPEN 1
#define LOG(...) ((void)0)
struct wsd_audio_open {unsigned stream_id;};
struct wsd_audio_rt {_Atomic int closed;};
static unsigned setups;
@interface WsdAudio:NSObject
@property struct wsd_audio_rt *rt;
-(OSStatus)setUp:(struct wsd_audio_open)o sample:(unsigned)sample;
@end
@implementation WsdAudio
-(OSStatus)setUp:(struct wsd_audio_open)o sample:(unsigned)sample {setups++;return 0;}
-(void)dealloc {free(_rt);}
@end
@interface WsdCli:NSObject
@property NSMutableDictionary *audio;
-(void)error:(unsigned)request code:(int)error;
@end
@implementation WsdCli
-(void)error:(unsigned)request code:(int)error {assert(0);}
@end
static dispatch_queue_t g_audio_queue;
static NSMutableArray *jobs;
static void enqueue(dispatch_queue_t queue,dispatch_block_t block) {
  if(queue==g_audio_queue) [jobs addObject:[block copy]]; else block();
}
#define dispatch_async enqueue
static void queue_setup(WsdAudio *a) {
  struct wsd_audio_open open={1}; unsigned sample=4; pid_t pid=1;
  __weak WsdCli *weakSelf=nil;
'''
suffix=r'''
}
int main(void) {@autoreleasepool {
  g_audio_queue=dispatch_queue_create("test",DISPATCH_QUEUE_SERIAL); jobs=[NSMutableArray array];
  for(int i=0;i<500;i++) {
    WsdAudio *a=[WsdAudio new];a.rt=calloc(1,sizeof(*a.rt));
    queue_setup(a); atomic_store(&a.rt->closed,1);
  }
  WsdAudio *live=[WsdAudio new];live.rt=calloc(1,sizeof(*live.rt));queue_setup(live);
  for(dispatch_block_t job in jobs) job();
  assert(setups==1); // Cancelled history cannot delay the currently live stream with AudioUnit work.
  [jobs removeAllObjects];
}}
'''
with tempfile.TemporaryDirectory() as t:
 p=Path(t);(p/'test.m').write_text(prefix+block+suffix)
 subprocess.run(['xcrun','clang','-fobjc-arc','-fblocks',str(p/'test.m'),'-framework','Foundation','-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)
print('PASS: production setup queue skips 500 closed streams and initializes the surviving stream')
