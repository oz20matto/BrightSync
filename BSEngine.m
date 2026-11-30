#import "BSEngine.h"
#import "BSGammaBackend.h"
#import "BSDDCBackend.h"
#import "BSMonitorProfile.h"
#import "BSSolar.h"
#import "BSDisplay.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CoreLocation/CoreLocation.h>
#import <AppKit/AppKit.h>

#define MAX_DISPLAYS 16
#define KELVIN_NEUTRAL 6500.0   // warmth 0
#define KELVIN_WARMEST 2700.0   // warmth 100

static BOOL engineSystemIsDark(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
    return s && [s caseInsensitiveCompare:@"Dark"] == NSOrderedSame;
}

static int currentHour(void) {
    NSDateComponents *c = [[NSCalendar currentCalendar]
        components:NSCalendarUnitHour fromDate:[NSDate date]];
    return (int)c.hour;
}

// Is hour 'h' inside the window [start, end)? (handles the midnight wrap)
static BOOL hourInWindow(int h, int start, int end) {
    if (start == end) return NO;
    if (start < end) return (h >= start && h < end);
    return (h >= start || h < end);          // e.g. 21..7
}

// Localized display name (for monitor profiles keyed by nameMatch). nil if
// it cannot be resolved.
static NSString *displayName(CGDirectDisplayID d) {
    for (NSScreen *s in [NSScreen screens]) {
        NSNumber *num = s.deviceDescription[@"NSScreenNumber"];
        if (num && (CGDirectDisplayID)num.unsignedIntValue == d)
            return s.localizedName;
    }
    return nil;
}

// List the external displays. Returns how many, filling out[].
static int externalDisplays(CGDirectDisplayID *out, int max) {
    uint32_t count = 0;
    CGGetActiveDisplayList(0, NULL, &count);
    CGDirectDisplayID ids[MAX_DISPLAYS];
    if (CGGetActiveDisplayList(MAX_DISPLAYS, ids, &count) != kCGErrorSuccess) return 0;
    int n = 0;
    for (uint32_t i = 0; i < count && n < max; i++)
        if (BSIsControllableExternal(ids[i])) out[n++] = ids[i];
    return n;
}

@interface BSEngine () <CLLocationManagerDelegate>
@property (strong) BSGammaBackend *gamma;
@property (strong) BSDDCBackend   *ddc;
@property (strong) CLLocationManager *locationManager;
@property (assign) double latitude;
@property (assign) double longitude;
@property (assign) BOOL   haveLocation;
@property (strong) NSArray<BSMonitorProfile *> *profiles;
@property (assign) BOOL             profileForcedDDC;   // a profile turned DDC on
@property (assign) BOOL             contrastAvail;      // a display exposes contrast over DDC
@property (assign) BOOL             sharpnessAvail;     // a display exposes sharpness over DDC
@property (assign) uint32_t         displaySignature;   // to detect config changes
@property (assign) double           animBrightness;     // gamma value currently drawn (animated)
@property (assign) double           animWarmth;         // same for warmth
@property (assign) double           lastEffectiveBrightness;
@property (strong) NSTimer         *animTimer;
@property (assign) int              sunCacheKey;     // y*10000+m*100+d of the cached solar hours
@property (assign) double           sunRise;         // cached local sunrise hour (0–24)
@property (assign) double           sunSet;          // cached local sunset hour (0–24)
@property (assign) int              sunPolar;        // -1 polar night, +1 polar day, 0 normal
@property (assign) NSTimeInterval   lastLocationReq; // last requestLocation (for throttling)
- (void)displaysReconfigured;
- (void)reapplyScheduled;
- (void)reapplySettled;
- (void)requestLocationIfNeeded;
- (void)purgeLocationIfUnused;
- (void)reassertGamma;
@end

// macOS calls this when a display changes configuration (resolution,
// mode, connect/disconnect): that is when a display may have reset its
// DDC values. userInfo = BSEngine.
static void displayReconfigCb(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    if (flags & kCGDisplayBeginConfigurationFlag) return;   // only at the end of reconfiguration
    BSEngine *engine = (__bridge BSEngine *)userInfo;
    [engine displaysReconfigured];
}

@implementation BSEngine

+ (double)kelvinForWarmth:(double)warmth {
    double mN = 1e6 / KELVIN_NEUTRAL, mW = 1e6 / KELVIN_WARMEST;
    double m = mN + (warmth / 100.0) * (mW - mN);
    return 1e6 / m;
}

+ (double)warmthForKelvin:(double)kelvin {
    double mN = 1e6 / KELVIN_NEUTRAL, mW = 1e6 / KELVIN_WARMEST, m = 1e6 / kelvin;
    double w = (m - mN) / (mW - mN) * 100.0;
    return w < 0 ? 0 : (w > 100 ? 100 : w);
}

- (double)currentKelvin {
    return [BSEngine kelvinForWarmth:self.warmth];
}

- (instancetype)init {
    if ((self = [super init])) {
        _brightness = 75.0;
        _warmth     = 0.0;
        _contrast   = 75.0;
        _sharpness  = 65.0;   // threshold below which large low-density panels look soft
        _steps      = 24;
        _nightKelvin   = 4500.0;   // lightly warm white (wide gamut pulls toward orange)
        _warmStartHour = 21;
        _warmEndHour   = 7;
        _nightBrightness = 30.0;
        _animBrightness = _brightness;
        _animWarmth     = _warmth;
        _lastEffectiveBrightness = -1.0;
        _sunCacheKey    = -1;      // no solar time in the cache
        _gamma      = [[BSGammaBackend alloc] init];
        _ddc        = [[BSDDCBackend alloc] init];
        _profiles   = [BSMonitorProfile loadAll];

        // when a background DDC probe confirms or rules out a display, re-apply:
        // gamma then stops dimming a display now driven in hardware, and the
        // UI shows the contrast/sharpness sliders as soon as they are available.
        __weak typeof(self) weakSelf = self;
        _ddc.onChanged = ^{ [weakSelf apply]; };

        // macOS light/dark appearance change -> update automatic warmth
        [[NSDistributedNotificationCenter defaultCenter]
            addObserver:self selector:@selector(tickAuto)
                   name:@"AppleInterfaceThemeChangedNotification" object:nil];
        // periodic tick for the automatic modes (warmth + brightness).
        // NSRunLoopCommonModes so it keeps firing while a popover
        // menu is open (event-tracking mode).
        NSTimer *tick = [NSTimer timerWithTimeInterval:60 target:self
                                              selector:@selector(tickAuto)
                                              userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:tick forMode:NSRunLoopCommonModes];
        // display reconfiguration (e.g. Chrome changes mode -> the display may
        // reset its brightness) and wake from standby/screen sleep -> re-apply
        CGDisplayRegisterReconfigurationCallback(displayReconfigCb, (__bridge void *)self);
        NSNotificationCenter *wc = [NSWorkspace sharedWorkspace].notificationCenter;
        [wc addObserver:self selector:@selector(displaysReconfigured)
                   name:NSWorkspaceDidWakeNotification object:nil];
        [wc addObserver:self selector:@selector(displaysReconfigured)
                   name:NSWorkspaceScreensDidWakeNotification object:nil];
    }
    return self;
}

// A display or wake event: the display may have reset its values,
// and the DDC cache is now stale -> invalidate, reattach, and re-apply (now and
// again a moment later, because the display may still be settling).
- (void)displaysReconfigured {
    // A reconfiguration or wake often fires a BURST of callbacks (one for each
    // display, plus the wake notification): they coalesce into one reattach+apply
    // ~150ms after the last event, plus a second pass at 1.5s because some
    // displays republish their DDC services late and settle afterwards.
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // force a rematch on the next apply
    self.lastEffectiveBrightness = -1.0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reapplyScheduled) object:nil];
    [self performSelector:@selector(reapplyScheduled) withObject:nil afterDelay:0.15 inModes:@[NSRunLoopCommonModes]];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reapplySettled) object:nil];
    [self performSelector:@selector(reapplySettled) withObject:nil afterDelay:1.5 inModes:@[NSRunLoopCommonModes]];
}

- (void)reapplyScheduled {
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // reattach (debounce the burst)
    [self apply];
}

- (void)reapplySettled {
    // DDC services may have been republished AFTER the first apply (typical
    // on wake): ALWAYS rematch, or the link map would stay empty or stale
    // and hardware control would stay dead.
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // force the rematch again (late links)
    [self apply];
}

// Factor 0..1 for the "night" window [start, end) (handles the midnight
// wrap and a window of any length), with a gradual ramp of 'ramp' hours at the edges.
// 1 = inside the window (full), 0 = outside. start=sunset, end=sunrise.
static double windowFactor(double t, double start, double end, double ramp) {
    double dStart = fmod(t - start + 24.0, 24.0);   // hours elapsed since the start
    double dEnd   = fmod(end - t + 24.0, 24.0);     // hours left until the end
    double len    = fmod(end - start + 24.0, 24.0); // window length
    if (len <= 0 || dStart >= len) return 0.0;      // outside the window
    double r = ramp < len / 2.0 ? ramp : len / 2.0; // short windows: a shorter ramp
    double up = dStart / r, down = dEnd / r;        // so 1.0 is still reached
    double f = up < down ? up : down;
    return f > 1.0 ? 1.0 : f;
}

// Night factor 0..1 for a mode (1=dark appearance, 2=schedule, 3=sunrise/sunset),
// with a gradual ramp. Returns -1 when off or when location is unavailable.
- (double)nightFactorForMode:(int)mode {
    if (mode == 0) return -1.0;
    if (mode == 1) return engineSystemIsDark() ? 1.0 : 0.0;
    NSDateComponents *c = [[NSCalendar currentCalendar]
        components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|NSCalendarUnitHour|NSCalendarUnitMinute
        fromDate:[NSDate date]];
    double now = c.hour + c.minute / 60.0;
    if (mode == 2)   // night window [start, end)
        return windowFactor(now, self.warmStartHour, self.warmEndHour, 1.5);
    // mode 3: sunrise/sunset -> night window [sunset, sunrise). Do NOT request
    // location here: this method runs up to 60 times/sec during animations.
    // tickAuto requests location (throttled); only the cache is used here.
    if (!self.haveLocation) return -1.0;
    int key = (int)(c.year * 10000 + c.month * 100 + c.day);
    if (key != self.sunCacheKey) {          // recompute the solar hours once a day
        double tz = [[NSTimeZone localTimeZone] secondsFromGMT] / 3600.0;
        double sr = 0, ss = 0; int polar = 0;
        if (BSSunTimes((int)c.year, (int)c.month, (int)c.day, self.latitude, self.longitude, tz, &sr, &ss, &polar)) {
            self.sunRise = sr; self.sunSet = ss; self.sunPolar = 0;
        } else {
            self.sunPolar = polar;          // -1 polar night, +1 polar day
        }
        self.sunCacheKey = key;
    }
    if (self.sunPolar < 0) return 1.0;      // polar night: always "night"
    if (self.sunPolar > 0) return 0.0;      // polar day: always "day"
    return windowFactor(now, self.sunSet, self.sunRise, 1.5);
}

- (void)updateAutoWarmth {
    double f = [self nightFactorForMode:self.autoWarmthMode];
    if (f < 0) return;                              // off, or location missing
    double target = f * [BSEngine warmthForKelvin:self.nightKelvin];
    if (fabs(target - self.warmth) < 0.5) return;
    _warmth = target;
    [[NSUserDefaults standardUserDefaults] setDouble:_warmth forKey:@"warmth"];
    [self applyAnimated];   // soft ramp
}

// Applied brightness: day = self.brightness; with auto on, interpolate
// toward nightBrightness by the night factor (gradual).
- (double)effectiveBrightness {
    if (self.autoBrightnessMode == 0) return self.brightness;
    double f = [self nightFactorForMode:self.autoBrightnessMode];
    if (f < 0) return self.brightness;
    return self.brightness * (1.0 - f) + self.nightBrightness * f;
}

- (void)updateAutoBrightness {
    if (self.autoBrightnessMode == 0) return;
    double eb = [self effectiveBrightness];
    if (fabs(eb - self.lastEffectiveBrightness) < 0.4) return;  // skip useless writes
    self.lastEffectiveBrightness = eb;
    [self applyAnimated];
}

- (void)tickAuto {
    // if an auto mode uses sunrise/sunset, refresh location (throttled)
    if (self.autoWarmthMode == 3 || self.autoBrightnessMode == 3) [self requestLocationIfNeeded];
    [self updateAutoWarmth];
    [self updateAutoBrightness];
    [self reassertGamma];   // self-heal if f.lux/ColorSync/sleep cleared the gamma
}

// Rewrite the current gamma: if another process (f.lux, Lunar, ColorSync) or a
// display-only sleep cleared it, software warmth and dimming come back
// within a minute with nothing for the user to touch. (A gamma write is
// cheap; it does not touch DDC hardware, already handled by reconfiguration callbacks.)
- (void)reassertGamma {
    if (self.animTimer) return;   // an animation is already writing the gamma
    [self renderGammaBrightness:[self effectiveBrightness] warmth:self.warmth];
}

// ---- location (CoreLocation) for sunrise/sunset mode ----

- (void)requestLocationIfNeeded {
    // throttle: sunrise and sunset shift by only a few minutes a day, so an
    // occasional fix is enough. requestLocation is a "heavy" one-shot API (Apple advises
    // against calling it while a request is already in flight).
    NSTimeInterval nowT = [NSDate timeIntervalSinceReferenceDate];
    if (self.locationManager) {
        if (self.haveLocation && (nowT - self.lastLocationReq) < 1800) return;   // < 30 min
        self.lastLocationReq = nowT;
        [self.locationManager requestLocation];
        return;
    }
    self.lastLocationReq = nowT;
    self.locationManager = [[CLLocationManager alloc] init];
    self.locationManager.delegate = self;
    self.locationManager.desiredAccuracy = kCLLocationAccuracyKilometer;
    [self.locationManager requestWhenInUseAuthorization];
    [self.locationManager requestLocation];
}

// Forget the cached location once no auto mode uses it anymore (or once
// permission is denied): do not keep a stale "home" location in the defaults.
- (void)purgeLocationIfUnused {
    if (self.autoWarmthMode == 3 || self.autoBrightnessMode == 3) return;
    self.haveLocation = NO;
    self.sunCacheKey = -1;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d removeObjectForKey:@"latitude"];
    [d removeObjectForKey:@"longitude"];
}

- (void)locationManager:(CLLocationManager *)m didUpdateLocations:(NSArray<CLLocation *> *)locs {
    CLLocation *loc = locs.lastObject;
    if (!loc) return;
    _latitude = loc.coordinate.latitude;
    _longitude = loc.coordinate.longitude;
    _haveLocation = YES;
    self.sunCacheKey = -1;     // new location: recompute the solar hours
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setDouble:_latitude forKey:@"latitude"];
    [d setDouble:_longitude forKey:@"longitude"];
    [self updateAutoWarmth];
    [self updateAutoBrightness];
}

- (void)locationManager:(CLLocationManager *)m didFailWithError:(NSError *)error {
    // no fix: stay on the cached location (if there is one)
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)m {
    CLAuthorizationStatus st = m.authorizationStatus;
    if (st == kCLAuthorizationStatusAuthorizedAlways || st == kCLAuthorizationStatusAuthorized) {
        [m requestLocation];
    } else if (st == kCLAuthorizationStatusDenied || st == kCLAuthorizationStatusRestricted) {
        // permission withdrawn: forget the cached location (privacy)
        self.haveLocation = NO;
        self.sunCacheKey = -1;
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d removeObjectForKey:@"latitude"];
        [d removeObjectForKey:@"longitude"];
    }
}

// Reattach the DDC services and apply monitor profiles (e.g. auto-force DDC).
- (void)rematch:(CGDirectDisplayID *)ids count:(int)n {
    [self.ddc refresh];
    self.profileForcedDDC = NO;
    for (int i = 0; i < n; i++) {
        BSMonitorProfile *p = [BSMonitorProfile matchVendor:CGDisplayVendorNumber(ids[i])
                                                      model:CGDisplayModelNumber(ids[i])
                                                       name:displayName(ids[i])
                                                         in:self.profiles];
        if (p.forceDDC) {
            [self.ddc setForced:YES forDisplay:ids[i]];
            self.profileForcedDDC = YES;
        }
    }
}

// DDC actually in use? (manual UI override, or a profile that forces it)
- (BOOL)ddcActive {
    return self.useDDC || self.profileForcedDDC;
}

- (BOOL)ddcForcedByProfile {
    return self.profileForcedDDC;
}

- (BOOL)autoLocationMissing {
    return (self.autoWarmthMode == 3 || self.autoBrightnessMode == 3) && !self.haveLocation;
}

- (BOOL)contrastAvailable {
    return self.contrastAvail;
}

- (BOOL)sharpnessAvailable {
    return self.sharpnessAvail;
}

- (BSMonitorProfile *)profileForDisplay:(CGDirectDisplayID)d {
    return [BSMonitorProfile matchVendor:CGDisplayVendorNumber(d)
                                   model:CGDisplayModelNumber(d)
                                    name:displayName(d)
                                      in:self.profiles];
}

// Signature of the display configuration: on change, reattach the DDC services.
- (uint32_t)signatureFor:(CGDirectDisplayID *)ids count:(int)n {
    uint32_t sig = (uint32_t)n;
    for (int i = 0; i < n; i++) sig = sig * 31u + ids[i];
    return sig;
}

// Write HARDWARE (DDC) values to the targets: brightness/contrast/sharpness.
// Always instant (the display does its own ramp; DDC writes are slow).
- (void)renderHardware {
    CGDirectDisplayID ids[MAX_DISPLAYS];
    int n = externalDisplays(ids, MAX_DISPLAYS);
    uint32_t sig = [self signatureFor:ids count:n];
    if (sig != self.displaySignature) {
        [self rematch:ids count:n];
        self.displaySignature = sig;
    }
    int eff = (int)lround([self effectiveBrightness]);
    BOOL contrastAvail = NO, sharpnessAvail = NO;
    for (int i = 0; i < n; i++) {
        BSMonitorProfile *p = [self profileForDisplay:ids[i]];
        // the set* calls do not block: the backend probes and decides on the queue and signals via
        // onChanged. No longer gated on the synchronous probe (it no longer exists).
        [self.ddc setBrightness:eff forDisplay:ids[i]];
        BOOL driving = [self.ddc supportsDisplay:ids[i]];   // cache: true after the probe
        if ([p hasControl:@"contrast"]) {
            int raw = (int)lround(self.contrast / 100.0 * [p maxForControl:@"contrast"]);
            [self.ddc setContrast:raw forDisplay:ids[i]];
            if (driving) contrastAvail = YES;
        }
        if ([p hasControl:@"sharpness"]) {
            int raw = (int)lround(self.sharpness / 100.0 * [p maxForControl:@"sharpness"]);
            [self.ddc setSharpness:raw forDisplay:ids[i]];
            if (driving) sharpnessAvail = YES;
        }
    }
    self.contrastAvail = contrastAvail;
    self.sharpnessAvail = sharpnessAvail;
}

// Write each display's gamma table with the given values (they can animate).
// On DDC displays the hardware owns brightness -> gamma brightness 100.
- (void)renderGammaBrightness:(double)b warmth:(double)w {
    CGDirectDisplayID ids[MAX_DISPLAYS];
    int n = externalDisplays(ids, MAX_DISPLAYS);
    double kelvin = [BSEngine kelvinForWarmth:w];
    for (int i = 0; i < n; i++) {
        if ([self.ddc supportsDisplay:ids[i]])
            [self.gamma applyBrightness:100.0 kelvin:kelvin toDisplay:ids[i]];
        else
            [self.gamma applyBrightness:b kelvin:kelvin toDisplay:ids[i]];
    }
}

// Apply at once (instant): used by sliders, reset, launch, and config changes.
- (void)apply {
    if (self.animTimer) { [self.animTimer invalidate]; self.animTimer = nil; }
    [self renderHardware];
    self.animBrightness = [self effectiveBrightness];
    self.animWarmth     = self.warmth;
    [self renderGammaBrightness:self.animBrightness warmth:self.animWarmth];
    [self.delegate engineDidChange];
}

// Apply with a smooth gamma transition (warmth everywhere, brightness on
// non-DDC displays). DDC hardware still jumps straight to the target.
- (void)applyAnimated {
    [self renderHardware];
    [self.delegate engineDidChange];
    if (!self.animTimer) {
        self.animTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0) target:self
                                   selector:@selector(animTick:) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:self.animTimer forMode:NSRunLoopCommonModes];
    }
}

- (void)animTick:(NSTimer *)t {
    double tb = [self effectiveBrightness], tw = self.warmth;
    self.animBrightness += (tb - self.animBrightness) * 0.30;
    self.animWarmth     += (tw - self.animWarmth)     * 0.30;
    if (fabs(tb - self.animBrightness) < 0.4 && fabs(tw - self.animWarmth) < 0.4) {
        self.animBrightness = tb; self.animWarmth = tw;
        [t invalidate]; self.animTimer = nil;
    }
    [self renderGammaBrightness:self.animBrightness warmth:self.animWarmth];
}

- (void)loadAndApply {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"brightness"]) _brightness = [d doubleForKey:@"brightness"];
    if ([d objectForKey:@"warmth"])     _warmth     = [d doubleForKey:@"warmth"];
    if ([d objectForKey:@"contrast"])   _contrast   = [d doubleForKey:@"contrast"];
    if ([d objectForKey:@"sharpness"])  _sharpness  = [d doubleForKey:@"sharpness"];
    if ([d integerForKey:@"steps"] > 0) _steps      = (int)[d integerForKey:@"steps"];
    if ([d objectForKey:@"useDDC"])         _useDDC         = [d boolForKey:@"useDDC"];
    if ([d objectForKey:@"autoWarmthMode"]) _autoWarmthMode = (int)[d integerForKey:@"autoWarmthMode"];
    if ([d objectForKey:@"nightKelvin"])    _nightKelvin    = [d doubleForKey:@"nightKelvin"];
    if ([d objectForKey:@"warmStartHour"])  _warmStartHour  = (int)[d integerForKey:@"warmStartHour"];
    if ([d objectForKey:@"warmEndHour"])    _warmEndHour    = (int)[d integerForKey:@"warmEndHour"];
    if ([d objectForKey:@"latitude"] && [d objectForKey:@"longitude"]) {
        _latitude = [d doubleForKey:@"latitude"]; _longitude = [d doubleForKey:@"longitude"]; _haveLocation = YES;
    }
    if ([d objectForKey:@"autoBrightnessMode"]) _autoBrightnessMode = (int)[d integerForKey:@"autoBrightnessMode"];
    if ([d objectForKey:@"nightBrightness"])    _nightBrightness    = [d doubleForKey:@"nightBrightness"];
    self.ddc.forceWriteOnly = _useDDC;
    [self updateAutoWarmth];   // if an auto mode is on, lock in the right warmth
    [self apply];              // the first apply runs rematch (profiles + DDC services) + effectiveBrightness
}

- (void)setBrightnessValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    if (self.autoBrightnessMode != 0) [self setAutoBrightnessModeValue:0];  // manual override
    _brightness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"brightness"];
    [self apply];
}

- (void)setWarmthValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    // moving warmth by hand turns auto off (manual override)
    if (self.autoWarmthMode != 0) [self setAutoWarmthModeValue:0];
    _warmth = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"warmth"];
    [self apply];
}

- (void)setContrastValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    _contrast = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"contrast"];
    [self apply];
}

- (void)setSharpnessValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    _sharpness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"sharpness"];
    [self apply];
}

- (void)applyPresetBrightness:(double)b contrast:(double)c sharpness:(double)s warmth:(double)w {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    _brightness = b < 0 ? 0 : (b > 100 ? 100 : b);
    _contrast   = c < 0 ? 0 : (c > 100 ? 100 : c);
    _sharpness  = s < 0 ? 0 : (s > 100 ? 100 : s);
    [d setDouble:_brightness forKey:@"brightness"];
    [d setDouble:_contrast   forKey:@"contrast"];
    [d setDouble:_sharpness  forKey:@"sharpness"];
    // the preset sets warmth only while auto is off; otherwise auto drives it
    if (self.autoWarmthMode == 0) {
        _warmth = w < 0 ? 0 : (w > 100 ? 100 : w);
        [d setDouble:_warmth forKey:@"warmth"];
    }
    [self applyAnimated];
}

- (void)setStepsValue:(int)v {
    _steps = v;
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:@"steps"];
}

- (void)setAutoWarmthModeValue:(int)v {
    _autoWarmthMode = v;
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:@"autoWarmthMode"];
    if (v == 3) [self requestLocationIfNeeded];   // sunrise/sunset: location is required
    [self purgeLocationIfUnused];                 // if nothing uses it anymore, forget it
    [self updateAutoWarmth];          // if on, lock in the right warmth immediately
    [self.delegate engineDidChange];  // update the UI (warmth slider enabled or not)
}

- (void)setNightKelvinValue:(double)v {
    _nightKelvin = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"nightKelvin"];
    [self updateAutoWarmth];
}

- (void)setWarmHoursStart:(int)start end:(int)end {
    _warmStartHour = start; _warmEndHour = end;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setInteger:start forKey:@"warmStartHour"];
    [d setInteger:end   forKey:@"warmEndHour"];
    [self updateAutoWarmth];
    [self updateAutoBrightness];   // the hours apply to brightness as well
}

- (void)setAutoBrightnessModeValue:(int)v {
    _autoBrightnessMode = v;
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:@"autoBrightnessMode"];
    if (v == 3) [self requestLocationIfNeeded];   // sunrise/sunset: location is required
    [self purgeLocationIfUnused];                 // if nothing uses it anymore, forget it
    self.lastEffectiveBrightness = -1.0;
    [self apply];                     // return to the day value, or lock in the night value immediately
    [self.delegate engineDidChange];
}

- (void)setNightBrightnessValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    _nightBrightness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"nightBrightness"];
    self.lastEffectiveBrightness = -1.0;
    [self apply];
}

- (void)setUseDDCValue:(BOOL)v {
    _useDDC = v;
    [[NSUserDefaults standardUserDefaults] setBool:v forKey:@"useDDC"];
    self.ddc.forceWriteOnly = v;
    if (!v) [self.gamma restoreAll];  // leave write-only: clear any leftover gamma
    self.displaySignature = 0;        // force a rematch on the next apply
    [self apply];
}

- (void)nudgeBrightnessByDirection:(int)dir {
    // the keys are MANUAL control: if auto brightness is on, turn it off,
    // starting from the real current value (no jumps)
    if (self.autoBrightnessMode != 0) {
        _brightness = [self effectiveBrightness];
        [self setAutoBrightnessModeValue:0];
    }
    double step = 100.0 / self.steps;
    double v = self.brightness + dir * step;
    if (v < 0) v = 0; if (v > 100) v = 100;
    _brightness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"brightness"];
    [self applyAnimated];   // the keys animate the transition
    if ([self.delegate respondsToSelector:@selector(engineDidNudgeBrightness:)])
        [self.delegate engineDidNudgeBrightness:[self effectiveBrightness]];
}

- (void)restore {
    [self.gamma restoreAll];          // clear gamma dimming on every display
    // also turn the automatic modes off, or auto brightness would pull back
    // to the night value and auto warmth would tint again within 60s ("100%/neutral" would not hold)
    if (self.autoWarmthMode != 0)     [self setAutoWarmthModeValue:0];
    if (self.autoBrightnessMode != 0) [self setAutoBrightnessModeValue:0];
    _brightness = 100; _warmth = 0;
    self.lastEffectiveBrightness = -1.0;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setDouble:100 forKey:@"brightness"];
    [d setDouble:0   forKey:@"warmth"];
    [self apply];                     // also bring DDC displays back to 100%
}

- (int)externalDisplayCount {
    CGDirectDisplayID ids[MAX_DISPLAYS];
    return externalDisplays(ids, MAX_DISPLAYS);
}

@end
