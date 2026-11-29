// Fenêtre de présentation pour le banc macOS. WsdServer.m compose le bureau Wine.
#import <AppKit/AppKit.h>
#import "WsdServer.h"

@interface ObhMacWindow : NSWindow
@end

@implementation ObhMacWindow
- (void)keyDown:(NSEvent *)event {
    if (!event.isARepeat) wsd_ios_key(event.keyCode, 1, (uint32_t)(event.modifierFlags >> 16));
}
- (void)keyUp:(NSEvent *)event {
    wsd_ios_key(event.keyCode, 0, (uint32_t)(event.modifierFlags >> 16));
}
- (void)resignKeyWindow {
    wsd_ios_release_keys();
    [super resignKeyWindow];
}
@end

@interface ObhMacView : NSView
@end

@implementation ObhMacView
- (void)sendTouch:(int)phase event:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    CGSize viewSize = self.bounds.size;
    CGSize desktop = wsd_ios_layer().drawableSize;
    wsd_ios_touch(phase, point.x * desktop.width / viewSize.width,
                  (viewSize.height - point.y) * desktop.height / viewSize.height);
}
- (void)mouseDown:(NSEvent *)event { [self sendTouch:0 event:event]; }
- (void)mouseDragged:(NSEvent *)event { [self sendTouch:1 event:event]; }
- (void)mouseUp:(NSEvent *)event { [self sendTouch:2 event:event]; }
@end

void obh_mac_desktop(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSRect bounds = NSMakeRect(0, 0, 960, 540);
    NSWindow *window = [[ObhMacWindow alloc] initWithContentRect:bounds
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"ObeliskHello · Banc Mac";
    NSView *view = [[ObhMacView alloc] initWithFrame:bounds];
    window.contentView = view;
    view.wantsLayer = YES;
    CAMetalLayer *metal = wsd_ios_layer();
    metal.frame = view.bounds;
    [view.layer addSublayer:metal];
    [window makeKeyAndOrderFront:nil];
    [NSApp run];
}
