#import "BSEventTap.h"
#import "BSEngine.h"
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <os/log.h>

// "Classic" media keys (NX_SYSDEFINED subtype 8), e.g. MacBook/Magic Keyboard.
#define NX_KEYTYPE_BRIGHTNESS_UP   2
#define NX_KEYTYPE_BRIGHTNESS_DOWN 3
// Some keyboards (e.g. full-size/PC) send the brightness keys as F14/F15.
#define KEYCODE_F14 107   // brightness down
#define KEYCODE_F15 113   // brightness up

@interface BSEventTap ()
@property (strong) BSEngine *engine;
@property (assign) CFMachPortRef tap;
@property (assign) BOOL active;
@property (strong) NSTimer *repeatTimer;   // repeat while F14/F15 is held
@property (assign) int repeatDir;
@property (assign) int repeatCount;
@end

// The C callback reaches the engine through a static reference to the tap.
static __weak BSEventTap *gActiveTap;

// Diagnostic log (tap shutdowns and brightness keys only):
// /usr/bin/log show --last 1d --predicate 'subsystem == "com.local.brightsync"'
static os_log_t tapLog(void) {
    static os_log_t l; static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("com.local.brightsync", "tap"); });
    return l;
}

// The event-tap callback MUST be very fast: if it is slow, macOS disables it
// (and the keys "drop"). DDC writes are slow (usleep), so the nudge runs
// ASYNCHRONOUSLY on main, and the callback returns at once.
static void nudgeAsync(BSEngine *engine, int dir) {
    dispatch_async(dispatch_get_main_queue(), ^{ [engine nudgeBrightnessByDirection:dir]; });
}

static CGEventRef tapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    BSEventTap *self = gActiveTap;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        // re-enable ONLY while we are still authorized: if Accessibility permission
        // was revoked, re-enabling in a loop would ping-pong with the system.
        BOOL trusted = AXIsProcessTrusted();
        if (self.tap && trusted) CGEventTapEnable(self.tap, true);
        os_log(tapLog(), "tap disabled (%{public}s), trusted=%d, reenabled=%d",
               type == kCGEventTapDisabledByTimeout ? "timeout" : "user input",
               trusted, self.tap ? CGEventTapIsEnabled(self.tap) : 0);
        return event;
    }
    BSEngine *engine = self.engine;

    // Brightness keys as media keys (NX_SYSDEFINED subtype 8).
    if (type == (CGEventType)NSEventTypeSystemDefined) {
        @autoreleasepool {
            NSEvent *e = [NSEvent eventWithCGEvent:event];
            if (e && e.subtype == 8) {
                long data = (long)e.data1;
                int keyCode  = (int)((data & 0xFFFF0000) >> 16);
                int keyFlags = (int)(data & 0x0000FFFF);
                BOOL down = ((keyFlags & 0xFF00) >> 8) == 0x0A;
                if (down && (keyCode == NX_KEYTYPE_BRIGHTNESS_UP || keyCode == NX_KEYTYPE_BRIGHTNESS_DOWN))
                    os_log(tapLog(), "brightness media key %{public}s", keyCode == NX_KEYTYPE_BRIGHTNESS_UP ? "up" : "down");
                if (keyCode == NX_KEYTYPE_BRIGHTNESS_UP) {
                    if (down) nudgeAsync(engine, +1);
                    return NULL;
                } else if (keyCode == NX_KEYTYPE_BRIGHTNESS_DOWN) {
                    if (down) nudgeAsync(engine, -1);
                    return NULL;
                }
            }
        }
    }
    return event;
}

// F14/F15 as global hotkeys (RegisterEventHotKey), NOT from the event tap:
// while a process holds secure input on (e.g. loginwindow after a screen
// unlock, a macOS bug) ordinary keys no longer reach event taps, but
// registered hotkeys still do. Bonus: no Accessibility permission, and the
// app does not see the other keys. With no modifiers, Cmd/Ctrl/Opt/Shift+F14/F15
// stay free for system shortcuts, as before.
static OSStatus hotKeyHandler(EventHandlerCallRef call, EventRef ev, void *ctx) {
    EventHotKeyID hk;
    if (GetEventParameter(ev, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof hk, NULL, &hk) != noErr || hk.signature != 'BSnc')
        return eventNotHandledErr;
    BSEventTap *self = (__bridge BSEventTap *)ctx;
    int dir = (hk.id == KEYCODE_F15) ? +1 : -1;
    if (GetEventKind(ev) == kEventHotKeyPressed) {
        os_log(tapLog(), "key F%d", dir > 0 ? 15 : 14);
        [self.repeatTimer invalidate];
        [self.engine nudgeBrightnessByDirection:dir];
        // hotkeys do not repeat on their own: while held, after 0.4 s one
        // step every 0.1 s until release (a safety cap if the release is lost)
        self.repeatDir = dir; self.repeatCount = 0;
        self.repeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.4 target:self
                              selector:@selector(repeatStart:) userInfo:nil repeats:NO];
    } else if (dir == self.repeatDir) {
        [self.repeatTimer invalidate]; self.repeatTimer = nil;
    }
    return noErr;
}

@implementation BSEventTap

- (instancetype)initWithEngine:(BSEngine *)engine {
    if ((self = [super init])) { _engine = engine; [self registerHotKeys]; }
    return self;
}

- (void)registerHotKeys {
    EventTypeSpec types[2] = {{kEventClassKeyboard, kEventHotKeyPressed},
                              {kEventClassKeyboard, kEventHotKeyReleased}};
    InstallApplicationEventHandler(hotKeyHandler, 2, types, (__bridge void *)self, NULL);
    EventHotKeyRef ref;
    OSStatus a = RegisterEventHotKey(kVK_F14, 0, (EventHotKeyID){'BSnc', KEYCODE_F14},
                                     GetApplicationEventTarget(), 0, &ref);
    OSStatus b = RegisterEventHotKey(kVK_F15, 0, (EventHotKeyID){'BSnc', KEYCODE_F15},
                                     GetApplicationEventTarget(), 0, &ref);
    if (a != noErr || b != noErr)
        os_log_error(tapLog(), "F14/F15 shortcuts not registered (%d, %d)", (int)a, (int)b);
    else
        os_log(tapLog(), "F14/F15 shortcuts registered");
}

- (void)repeatStart:(NSTimer *)t {
    self.repeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 target:self
                          selector:@selector(repeatStep:) userInfo:nil repeats:YES];
}

- (void)repeatStep:(NSTimer *)t {
    if (++self.repeatCount > 40) { [t invalidate]; self.repeatTimer = nil; return; }
    [self.engine nudgeBrightnessByDirection:self.repeatDir];
}

- (BOOL)install {
    if (self.tap) return YES;
    // media keys only: F14/F15 go through the global hotkeys (see above)
    CGEventMask mask = CGEventMaskBit(NSEventTypeSystemDefined);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap,
                                         kCGEventTapOptionDefault, mask,
                                         tapCallback, NULL);
    if (!tap) { os_log_error(tapLog(), "CGEventTapCreate failed (trusted=%d)", AXIsProcessTrusted()); return NO; }
    self.tap = tap;
    gActiveTap = self;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CFRelease(src);
    CGEventTapEnable(tap, true);
    self.active = YES;
    os_log(tapLog(), "tap installed");
    return YES;
}

@end
