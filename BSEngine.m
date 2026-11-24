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

// L'ora 'h' è dentro la finestra [start, end)? (gestisce il wrap a mezzanotte)
static BOOL hourInWindow(int h, int start, int end) {
    if (start == end) return NO;
    if (start < end) return (h >= start && h < end);
    return (h >= start || h < end);          // es. 21..7
}

// Nome localizzato del display (per i profili monitor keyed by nameMatch). nil se
// non risolvibile.
static NSString *displayName(CGDirectDisplayID d) {
    for (NSScreen *s in [NSScreen screens]) {
        NSNumber *num = s.deviceDescription[@"NSScreenNumber"];
        if (num && (CGDirectDisplayID)num.unsignedIntValue == d)
            return s.localizedName;
    }
    return nil;
}

// Elenca i display esterni. Ritorna quanti, riempiendo out[].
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
@property (assign) BOOL             profileForcedDDC;   // un profilo ha attivato il DDC
@property (assign) BOOL             contrastAvail;      // un monitor espone il contrasto via DDC
@property (assign) BOOL             sharpnessAvail;     // un monitor espone la nitidezza via DDC
@property (assign) uint32_t         displaySignature;   // per rilevare cambi di config
@property (assign) double           animBrightness;     // valore gamma correntemente reso (animato)
@property (assign) double           animWarmth;         // idem per il tono caldo
@property (assign) double           lastEffectiveBrightness;
@property (strong) NSTimer         *animTimer;
@property (assign) int              sunCacheKey;     // y*10000+m*100+d delle ore solari in cache
@property (assign) double           sunRise;         // ora locale alba in cache (0–24)
@property (assign) double           sunSet;          // ora locale tramonto in cache (0–24)
@property (assign) int              sunPolar;        // -1 notte polare, +1 giorno polare, 0 normale
@property (assign) NSTimeInterval   lastLocationReq; // ultimo requestLocation (per throttle)
- (void)displaysReconfigured;
- (void)reapplyScheduled;
- (void)reapplySettled;
- (void)requestLocationIfNeeded;
- (void)purgeLocationIfUnused;
- (void)reassertGamma;
@end

// macOS chiama questo quando un display cambia configurazione (risoluzione,
// modalità, aggancio/sgancio): è quando un monitor può aver resettato i suoi
// valori DDC. userInfo = BSEngine.
static void displayReconfigCb(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    if (flags & kCGDisplayBeginConfigurationFlag) return;   // solo a fine riconfigurazione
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
        _sharpness  = 65.0;   // soglia sotto cui i pannelli grandi a bassa densità sfocano
        _steps      = 24;
        _nightKelvin   = 4500.0;   // bianco-caldo leggero (wide-gamut tira all'arancio)
        _warmStartHour = 21;
        _warmEndHour   = 7;
        _nightBrightness = 30.0;
        _animBrightness = _brightness;
        _animWarmth     = _warmth;
        _lastEffectiveBrightness = -1.0;
        _sunCacheKey    = -1;      // nessuna ora solare in cache
        _gamma      = [[BSGammaBackend alloc] init];
        _ddc        = [[BSDDCBackend alloc] init];
        _profiles   = [BSMonitorProfile loadAll];

        // quando un probe DDC in background conferma/esclude un monitor, ri-applica:
        // così la gamma smette di dimmerare un display ora pilotato in hardware e la
        // UI mostra gli slider contrasto/nitidezza appena disponibili.
        __weak typeof(self) weakSelf = self;
        _ddc.onChanged = ^{ [weakSelf apply]; };

        // cambio tema chiaro/scuro di macOS -> aggiorna il caldo automatico
        [[NSDistributedNotificationCenter defaultCenter]
            addObserver:self selector:@selector(tickAuto)
                   name:@"AppleInterfaceThemeChangedNotification" object:nil];
        // tick periodico per le modalità automatiche (caldo + luminosità).
        // In NSRunLoopCommonModes così continua a scattare anche mentre un menu
        // a comparsa del popover è aperto (event-tracking mode).
        NSTimer *tick = [NSTimer timerWithTimeInterval:60 target:self
                                              selector:@selector(tickAuto)
                                              userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:tick forMode:NSRunLoopCommonModes];
        // riconfigurazione display (es. Chrome cambia modalità -> il monitor può
        // resettare la sua luminosità) e risveglio dallo standby/schermo -> ri-applica
        CGDisplayRegisterReconfigurationCallback(displayReconfigCb, (__bridge void *)self);
        NSNotificationCenter *wc = [NSWorkspace sharedWorkspace].notificationCenter;
        [wc addObserver:self selector:@selector(displaysReconfigured)
                   name:NSWorkspaceDidWakeNotification object:nil];
        [wc addObserver:self selector:@selector(displaysReconfigured)
                   name:NSWorkspaceScreensDidWakeNotification object:nil];
    }
    return self;
}

// Un evento di display/risveglio: il monitor può aver resettato i suoi valori,
// e la cache DDC è ora obsoleta -> invalida, riaggancia e ri-applica (subito e
// dopo un attimo, perché il monitor può assestarsi).
- (void)displaysReconfigured {
    // Una riconfigurazione/risveglio genera spesso una RAFFICA di callback (uno per
    // display + la notifica di wake): si coalizzano in un solo riaggancio+apply
    // ~150ms dopo l'ultimo evento, più una seconda passata a 1.5s perché alcuni
    // monitor ripubblicano i servizi DDC in ritardo e si assestano dopo.
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // forza il rematch alla prossima apply
    self.lastEffectiveBrightness = -1.0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reapplyScheduled) object:nil];
    [self performSelector:@selector(reapplyScheduled) withObject:nil afterDelay:0.15 inModes:@[NSRunLoopCommonModes]];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(reapplySettled) object:nil];
    [self performSelector:@selector(reapplySettled) withObject:nil afterDelay:1.5 inModes:@[NSRunLoopCommonModes]];
}

- (void)reapplyScheduled {
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // riaggancia (debounce della raffica)
    [self apply];
}

- (void)reapplySettled {
    // I servizi DDC possono essere stati ripubblicati DOPO la prima apply (tipico
    // al risveglio): si rifà SEMPRE il rematch, altrimenti resterebbe una mappa di
    // link vuota/obsoleta e il controllo hardware resterebbe morto.
    [self.ddc invalidateCache];
    self.displaySignature = 0;          // forza di nuovo il rematch (link tardivi)
    [self apply];
}

// Fattore 0..1 per la finestra "notte" [start, end) (gestisce il wrap a
// mezzanotte e finestre qualunque), con rampa graduale di 'ramp' ore ai bordi.
// 1 = dentro la finestra (piena), 0 = fuori. start=tramonto, end=alba.
static double windowFactor(double t, double start, double end, double ramp) {
    double dStart = fmod(t - start + 24.0, 24.0);   // ore trascorse dall'inizio
    double dEnd   = fmod(end - t + 24.0, 24.0);     // ore mancanti alla fine
    double len    = fmod(end - start + 24.0, 24.0); // durata finestra
    if (len <= 0 || dStart >= len) return 0.0;      // fuori finestra
    double r = ramp < len / 2.0 ? ramp : len / 2.0; // finestre brevi: rampa accorciata
    double up = dStart / r, down = dEnd / r;        // così si raggiunge comunque 1.0
    double f = up < down ? up : down;
    return f > 1.0 ? 1.0 : f;
}

// Fattore notte 0..1 per una modalità (1=tema scuro, 2=orari, 3=alba/tramonto),
// con rampa graduale. Ritorna -1 se off o posizione non disponibile.
- (double)nightFactorForMode:(int)mode {
    if (mode == 0) return -1.0;
    if (mode == 1) return engineSystemIsDark() ? 1.0 : 0.0;
    NSDateComponents *c = [[NSCalendar currentCalendar]
        components:NSCalendarUnitYear|NSCalendarUnitMonth|NSCalendarUnitDay|NSCalendarUnitHour|NSCalendarUnitMinute
        fromDate:[NSDate date]];
    double now = c.hour + c.minute / 60.0;
    if (mode == 2)   // finestra notte [start, end)
        return windowFactor(now, self.warmStartHour, self.warmEndHour, 1.5);
    // mode 3: alba/tramonto -> finestra notte [tramonto, alba). NON si richiede la
    // posizione qui: questo metodo è chiamato fino a 60 volte/sec nelle animazioni.
    // La posizione la richiede tickAuto (throttolata); qui si usa solo la cache.
    if (!self.haveLocation) return -1.0;
    int key = (int)(c.year * 10000 + c.month * 100 + c.day);
    if (key != self.sunCacheKey) {          // ricalcolo le ore solari una volta al giorno
        double tz = [[NSTimeZone localTimeZone] secondsFromGMT] / 3600.0;
        double sr = 0, ss = 0; int polar = 0;
        if (BSSunTimes((int)c.year, (int)c.month, (int)c.day, self.latitude, self.longitude, tz, &sr, &ss, &polar)) {
            self.sunRise = sr; self.sunSet = ss; self.sunPolar = 0;
        } else {
            self.sunPolar = polar;          // -1 notte polare, +1 giorno polare
        }
        self.sunCacheKey = key;
    }
    if (self.sunPolar < 0) return 1.0;      // notte polare: sempre "notte"
    if (self.sunPolar > 0) return 0.0;      // giorno polare: sempre "giorno"
    return windowFactor(now, self.sunSet, self.sunRise, 1.5);
}

- (void)updateAutoWarmth {
    double f = [self nightFactorForMode:self.autoWarmthMode];
    if (f < 0) return;                              // off o posizione assente
    double target = f * [BSEngine warmthForKelvin:self.nightKelvin];
    if (fabs(target - self.warmth) < 0.5) return;
    _warmth = target;
    [[NSUserDefaults standardUserDefaults] setDouble:_warmth forKey:@"warmth"];
    [self applyAnimated];   // ramp morbido
}

// Luminosità applicata: giorno = self.brightness; con auto attivo interpola
// verso nightBrightness secondo il fattore notte (graduale).
- (double)effectiveBrightness {
    if (self.autoBrightnessMode == 0) return self.brightness;
    double f = [self nightFactorForMode:self.autoBrightnessMode];
    if (f < 0) return self.brightness;
    return self.brightness * (1.0 - f) + self.nightBrightness * f;
}

- (void)updateAutoBrightness {
    if (self.autoBrightnessMode == 0) return;
    double eb = [self effectiveBrightness];
    if (fabs(eb - self.lastEffectiveBrightness) < 0.4) return;  // evita scritture inutili
    self.lastEffectiveBrightness = eb;
    [self applyAnimated];
}

- (void)tickAuto {
    // se una modalità auto usa alba/tramonto, rinfresca la posizione (throttolata)
    if (self.autoWarmthMode == 3 || self.autoBrightnessMode == 3) [self requestLocationIfNeeded];
    [self updateAutoWarmth];
    [self updateAutoBrightness];
    [self reassertGamma];   // auto-guarigione se f.lux/ColorSync/sleep hanno resettato la gamma
}

// Riscrive la gamma corrente: se un altro processo (f.lux, Lunar, ColorSync) o uno
// sleep del solo display l'ha azzerata, il tono caldo/dimming software si ripristina
// entro un minuto senza che l'utente debba toccare nulla. (Una scrittura gamma è
// economica; non tocca l'hardware DDC, già gestito dai callback di riconfigurazione.)
- (void)reassertGamma {
    if (self.animTimer) return;   // un'animazione sta già scrivendo la gamma
    [self renderGammaBrightness:[self effectiveBrightness] warmth:self.warmth];
}

// ---- posizione (CoreLocation) per la modalità alba/tramonto ----

- (void)requestLocationIfNeeded {
    // throttle: le ore di alba/tramonto cambiano di pochi minuti al giorno, basta un
    // fix ogni tanto. requestLocation è una API one-shot "pesante" (Apple sconsiglia
    // di chiamarla con una richiesta già in corso).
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

// Dimentica la posizione in cache quando nessuna modalità auto la usa più (o quando
// il permesso viene negato): non si tiene una posizione "casa" obsoleta nei defaults.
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
    self.sunCacheKey = -1;     // nuova posizione: ricalcola le ore solari
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setDouble:_latitude forKey:@"latitude"];
    [d setDouble:_longitude forKey:@"longitude"];
    [self updateAutoWarmth];
    [self updateAutoBrightness];
}

- (void)locationManager:(CLLocationManager *)m didFailWithError:(NSError *)error {
    // niente fix: si resta sulla posizione in cache (se presente)
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)m {
    CLAuthorizationStatus st = m.authorizationStatus;
    if (st == kCLAuthorizationStatusAuthorizedAlways || st == kCLAuthorizationStatusAuthorized) {
        [m requestLocation];
    } else if (st == kCLAuthorizationStatusDenied || st == kCLAuthorizationStatusRestricted) {
        // permesso ritirato: dimentica la posizione in cache (privacy)
        self.haveLocation = NO;
        self.sunCacheKey = -1;
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d removeObjectForKey:@"latitude"];
        [d removeObjectForKey:@"longitude"];
    }
}

// Riaggancia i servizi DDC e applica i profili monitor (es. auto-forza DDC).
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

// DDC realmente in uso? (override manuale UI oppure un profilo che lo forza)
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

// Firma della configurazione monitor: se cambia, riaggancia i servizi DDC.
- (uint32_t)signatureFor:(CGDirectDisplayID *)ids count:(int)n {
    uint32_t sig = (uint32_t)n;
    for (int i = 0; i < n; i++) sig = sig * 31u + ids[i];
    return sig;
}

// Scrive i valori HARDWARE (DDC) ai target: luminosità/contrasto/nitidezza.
// Sempre istantaneo (il monitor fa la sua rampa; le scritture DDC sono lente).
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
        // le set* sono non bloccanti: il backend prova/decide in coda e segnala via
        // onChanged. Non si gatea più sul probe sincrono (che non esiste più).
        [self.ddc setBrightness:eff forDisplay:ids[i]];
        BOOL driving = [self.ddc supportsDisplay:ids[i]];   // cache: vera dopo il probe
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

// Scrive la gamma table di ogni display con i valori dati (animabili).
// Sui display DDC la luminosità la fa l'hardware -> gamma brightness 100.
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

// Applica subito (istantaneo): usato da slider, ripristino, avvio, cambi config.
- (void)apply {
    if (self.animTimer) { [self.animTimer invalidate]; self.animTimer = nil; }
    [self renderHardware];
    self.animBrightness = [self effectiveBrightness];
    self.animWarmth     = self.warmth;
    [self renderGammaBrightness:self.animBrightness warmth:self.animWarmth];
    [self.delegate engineDidChange];
}

// Applica con transizione morbida della gamma (caldo ovunque, luminosità sui
// monitor non-DDC). L'hardware DDC va comunque subito al target.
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
    [self updateAutoWarmth];   // se una modalità auto è attiva, fissa il caldo giusto
    [self apply];              // alla prima apply scatta rematch (profili + servizi DDC) + effectiveBrightness
}

- (void)setBrightnessValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    if (self.autoBrightnessMode != 0) [self setAutoBrightnessModeValue:0];  // override manuale
    _brightness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"brightness"];
    [self apply];
}

- (void)setWarmthValue:(double)v {
    if (v < 0) v = 0; if (v > 100) v = 100;
    // muovere il caldo a mano disattiva l'auto (override manuale)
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
    // il caldo lo imposta il preset solo se l'auto è spento; altrimenti lo guida l'auto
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
    if (v == 3) [self requestLocationIfNeeded];   // alba/tramonto: serve la posizione
    [self purgeLocationIfUnused];                 // se nessuno la usa più, dimenticala
    [self updateAutoWarmth];          // se acceso, fissa subito il caldo giusto
    [self.delegate engineDidChange];  // aggiorna la UI (slider caldo abilitato/no)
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
    [self updateAutoBrightness];   // gli orari valgono anche per la luminosità
}

- (void)setAutoBrightnessModeValue:(int)v {
    _autoBrightnessMode = v;
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:@"autoBrightnessMode"];
    if (v == 3) [self requestLocationIfNeeded];   // alba/tramonto: serve la posizione
    [self purgeLocationIfUnused];                 // se nessuno la usa più, dimenticala
    self.lastEffectiveBrightness = -1.0;
    [self apply];                     // torna al giorno o fissa subito il valore notte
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
    if (!v) [self.gamma restoreAll];  // esci dal write-only: pulisci eventuale gamma residua
    self.displaySignature = 0;        // forza il rematch alla prossima apply
    [self apply];
}

- (void)nudgeBrightnessByDirection:(int)dir {
    // i tasti sono controllo MANUALE: se l'auto-luminosità è attiva la spegne,
    // ripartendo dal valore reale corrente (niente salti)
    if (self.autoBrightnessMode != 0) {
        _brightness = [self effectiveBrightness];
        [self setAutoBrightnessModeValue:0];
    }
    double step = 100.0 / self.steps;
    double v = self.brightness + dir * step;
    if (v < 0) v = 0; if (v > 100) v = 100;
    _brightness = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"brightness"];
    [self applyAnimated];   // i tasti animano la transizione
    if ([self.delegate respondsToSelector:@selector(engineDidNudgeBrightness:)])
        [self.delegate engineDidNudgeBrightness:[self effectiveBrightness]];
}

- (void)restore {
    [self.gamma restoreAll];          // azzera il dimming gamma su tutti
    // spegne anche le modalità automatiche, altrimenti l'auto-luminosità riporterebbe
    // al valore notte e l'auto-caldo ri-virerebbe entro 60s (il "100%/neutro" non terrebbe)
    if (self.autoWarmthMode != 0)     [self setAutoWarmthModeValue:0];
    if (self.autoBrightnessMode != 0) [self setAutoBrightnessModeValue:0];
    _brightness = 100; _warmth = 0;
    self.lastEffectiveBrightness = -1.0;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setDouble:100 forKey:@"brightness"];
    [d setDouble:0   forKey:@"warmth"];
    [self apply];                     // riporta anche i display DDC a 100%
}

- (int)externalDisplayCount {
    CGDirectDisplayID ids[MAX_DISPLAYS];
    return externalDisplays(ids, MAX_DISPLAYS);
}

@end
