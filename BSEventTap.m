#import "BSEventTap.h"
#import "BSEngine.h"
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <os/log.h>

// Media-key "classici" (NX_SYSDEFINED subtype 8), es. MacBook/Magic Keyboard.
#define NX_KEYTYPE_BRIGHTNESS_UP   2
#define NX_KEYTYPE_BRIGHTNESS_DOWN 3
// Alcune tastiere (es. full-size/PC) mandano i tasti luminosità come F14/F15.
#define KEYCODE_F14 107   // luminosità giù
#define KEYCODE_F15 113   // luminosità su

@interface BSEventTap ()
@property (strong) BSEngine *engine;
@property (assign) CFMachPortRef tap;
@property (assign) BOOL active;
@property (strong) NSTimer *repeatTimer;   // ripetizione col tasto F14/F15 tenuto premuto
@property (assign) int repeatDir;
@property (assign) int repeatCount;
@end

// La callback C raggiunge l'engine tramite riferimento statico al tap.
static __weak BSEventTap *gActiveTap;

// Log diagnostico (solo spegnimenti del tap e tasti luminosità):
// /usr/bin/log show --last 1d --predicate 'subsystem == "com.local.brightsync"'
static os_log_t tapLog(void) {
    static os_log_t l; static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("com.local.brightsync", "tap"); });
    return l;
}

// Il callback dell'event tap DEVE essere velocissimo: se è lento macOS lo
// disabilita (e i tasti "cadono"). Le scritture DDC sono lente (usleep), quindi
// si fa il nudge in ASINCRONO sul main, e il callback ritorna subito.
static void nudgeAsync(BSEngine *engine, int dir) {
    dispatch_async(dispatch_get_main_queue(), ^{ [engine nudgeBrightnessByDirection:dir]; });
}

static CGEventRef tapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    BSEventTap *self = gActiveTap;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        // riabilita SOLO se siamo ancora autorizzati: se il permesso Accessibilità è
        // stato revocato, riabilitare in loop creerebbe un ping-pong con il sistema.
        BOOL trusted = AXIsProcessTrusted();
        if (self.tap && trusted) CGEventTapEnable(self.tap, true);
        os_log(tapLog(), "tap spento (%{public}s), fidato=%d, riacceso=%d",
               type == kCGEventTapDisabledByTimeout ? "timeout" : "input utente",
               trusted, self.tap ? CGEventTapIsEnabled(self.tap) : 0);
        return event;
    }
    BSEngine *engine = self.engine;

    // Tasti luminosità come media-key (NX_SYSDEFINED subtype 8).
    if (type == (CGEventType)NSEventTypeSystemDefined) {
        @autoreleasepool {
            NSEvent *e = [NSEvent eventWithCGEvent:event];
            if (e && e.subtype == 8) {
                long data = (long)e.data1;
                int keyCode  = (int)((data & 0xFFFF0000) >> 16);
                int keyFlags = (int)(data & 0x0000FFFF);
                BOOL down = ((keyFlags & 0xFF00) >> 8) == 0x0A;
                if (down && (keyCode == NX_KEYTYPE_BRIGHTNESS_UP || keyCode == NX_KEYTYPE_BRIGHTNESS_DOWN))
                    os_log(tapLog(), "media-key luminosità %{public}s", keyCode == NX_KEYTYPE_BRIGHTNESS_UP ? "su" : "giù");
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

// F14/F15 come scorciatoie globali (RegisterEventHotKey) e NON dall'event tap:
// quando un processo tiene acceso l'input sicuro (es. loginwindow dopo uno sblocco
// dello schermo, bug di macOS) i tasti normali non arrivano più agli event tap,
// mentre le scorciatoie registrate sì. Bonus: niente permesso Accessibilità e
// l'app non vede gli altri tasti. Senza modificatori: Cmd/Ctrl/Opt/Shift+F14/F15
// restano liberi per le scorciatoie di sistema, come prima.
static OSStatus hotKeyHandler(EventHandlerCallRef call, EventRef ev, void *ctx) {
    EventHotKeyID hk;
    if (GetEventParameter(ev, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof hk, NULL, &hk) != noErr || hk.signature != 'BSnc')
        return eventNotHandledErr;
    BSEventTap *self = (__bridge BSEventTap *)ctx;
    int dir = (hk.id == KEYCODE_F15) ? +1 : -1;
    if (GetEventKind(ev) == kEventHotKeyPressed) {
        os_log(tapLog(), "tasto F%d", dir > 0 ? 15 : 14);
        [self.repeatTimer invalidate];
        [self.engine nudgeBrightnessByDirection:dir];
        // le scorciatoie non si ripetono da sole: tenendo premuto, dopo 0,4 s un
        // passo ogni 0,1 s fino al rilascio (tetto di sicurezza se il rilascio si perde)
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
        os_log_error(tapLog(), "scorciatoie F14/F15 non registrate (%d, %d)", (int)a, (int)b);
    else
        os_log(tapLog(), "scorciatoie F14/F15 registrate");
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
    // solo i media-key: F14/F15 passano dalle scorciatoie globali (vedi sopra)
    CGEventMask mask = CGEventMaskBit(NSEventTypeSystemDefined);
    CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap,
                                         kCGEventTapOptionDefault, mask,
                                         tapCallback, NULL);
    if (!tap) { os_log_error(tapLog(), "CGEventTapCreate fallito (fidato=%d)", AXIsProcessTrusted()); return NO; }
    self.tap = tap;
    gActiveTap = self;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CFRelease(src);
    CGEventTapEnable(tap, true);
    self.active = YES;
    os_log(tapLog(), "tap installato");
    return YES;
}

@end
