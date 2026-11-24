#import "BSDDCBackend.h"
#import "BSDisplay.h"
#import <IOKit/IOKitLib.h>

// --- API private IOAVService (in IOKit.framework, non nei .h pubblici) ---
typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef, uint32_t, uint32_t, void *, uint32_t);

#define VCP_BRIGHTNESS 0x10
#define VCP_CONTRAST   0x12
#define VCP_SHARPNESS  0x87
#define DDC_CHIP 0x37
#define DDC_DATA 0x51
#define MAX_DISPLAYS 16

// Un display agganciato a un servizio DDC. TUTTI i campi sono toccati SOLO sulla
// coda seriale _q (eccetto display/svc che, una volta creati, non cambiano fino al
// refresh che gira anch'esso su _q).
typedef struct {
    CGDirectDisplayID display;
    IOAVServiceRef    svc;
    int               maxValue;   // max VCP 0x10 (default 100)
    int               supported;  // -1 sconosciuto, 0 no, 1 sì
    int               forced;     // 1 = forzato DDC da profilo monitor
    int               lastB, lastC, lastS;  // ultimi valori scritti (-1 = mai)
    int               wantB, wantC, wantS;  // target desiderati per il coalescing (-1 = nessuno)
    int               dirtyB, dirtyC, dirtyS; // 1 = un flush è già in coda
} BSLink;

@implementation BSDDCBackend {
    BSLink _links[MAX_DISPLAYS];
    int    _count;
    dispatch_queue_t _q;                 // seriale: confina TUTTO l'I/O I2C e _links
    NSMutableSet<NSNumber *> *_driving;   // display pilotati via DDC — SOLO main thread
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("com.local.brightsync.ddc", DISPATCH_QUEUE_SERIAL);
        _driving = [NSMutableSet set];
    }
    return self;
}

// ---- I2C DDC/CI (girano SEMPRE su _q) ----

static BOOL ddcWrite(IOAVServiceRef svc, uint8_t cmd, uint16_t value) {
    uint8_t hi = (value >> 8) & 0xFF, lo = value & 0xFF;
    uint8_t chk = 0x6E ^ DDC_DATA ^ 0x84 ^ 0x03 ^ cmd ^ hi ^ lo;
    uint8_t packet[6] = { 0x84, 0x03, cmd, hi, lo, chk };
    // Doppio ciclo (workaround Apple Silicon, come MonitorControl): "riuscito" =
    // ALMENO un ciclo a buon fine; la pausa va SOLO fra i due cicli, non dopo l'ultimo.
    BOOL ok = NO;
    for (int c = 0; c < 2; c++) {
        if (IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, packet, sizeof(packet)) == 0) ok = YES;
        if (c == 0) usleep(12000);
    }
    return ok;
}

static BOOL ddcRead(IOAVServiceRef svc, uint8_t cmd, uint16_t *cur, uint16_t *max) {
    uint8_t req[4] = { 0x82, 0x01, cmd, (uint8_t)(0x6E ^ DDC_DATA ^ 0x82 ^ 0x01 ^ cmd) };
    if (IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, req, sizeof(req)) != 0) return NO;
    usleep(50000);
    uint8_t reply[11] = {0};
    if (IOAVServiceReadI2C(svc, DDC_CHIP, DDC_DATA, reply, sizeof(reply)) != 0) return NO;
    // Validazione della risposta "Get VCP Feature Reply" (DDC/CI):
    if (reply[2] != 0x02) return NO;     // non è una risposta VCP
    if (reply[3] != 0x00) return NO;     // result code (0x01 = VCP non supportato)
    if (reply[4] != cmd)  return NO;     // eco dell'opcode richiesto (replica corrotta?)
    if (max) *max = (uint16_t)(reply[6] << 8 | reply[7]);
    if (cur) *cur = (uint16_t)(reply[8] << 8 | reply[9]);
    return YES;
}

// ---- matching IOAVService <-> CGDirectDisplayID ----

static long numFromDict(CFDictionaryRef d, CFStringRef key) {
    CFNumberRef n = d ? CFDictionaryGetValue(d, key) : NULL;
    long v = -1;
    if (n && CFGetTypeID(n) == CFNumberGetTypeID()) CFNumberGetValue(n, kCFNumberLongType, &v);
    return v;
}

// Risale i parent dal DCPAVServiceProxy finché trova "DisplayAttributes"
// e ne estrae ProductID / LegacyManufacturerID / SerialNumber.
static BOOL productAttrsForService(io_service_t start, long *productID, long *vendorID, long *serial) {
    io_registry_entry_t e = start;
    IOObjectRetain(e);
    BOOL found = NO;
    for (int depth = 0; depth < 12 && e; depth++) {
        CFDictionaryRef da = IORegistryEntryCreateCFProperty(e, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
        if (da && CFGetTypeID(da) == CFDictionaryGetTypeID()) {
            CFDictionaryRef pa = CFDictionaryGetValue(da, CFSTR("ProductAttributes"));
            if (pa && CFGetTypeID(pa) == CFDictionaryGetTypeID()) {
                *productID = numFromDict(pa, CFSTR("ProductID"));
                *vendorID  = numFromDict(pa, CFSTR("LegacyManufacturerID"));
                *serial    = numFromDict(pa, CFSTR("SerialNumber"));
                found = YES;
            }
        }
        if (da) CFRelease(da);
        if (found) break;
        io_registry_entry_t parent = 0;
        if (IORegistryEntryGetParentEntry(e, kIOServicePlane, &parent) != KERN_SUCCESS) { break; }
        IOObjectRelease(e);
        e = parent;
    }
    if (e) IOObjectRelease(e);
    return found;
}

// Candidato servizio DDC esterno con i suoi attributi prodotto.
typedef struct { IOAVServiceRef svc; long productID, vendorID, serial; BOOL hasAttrs; } BSCand;

- (void)freeLinksOnQueue {
    for (int i = 0; i < _count; i++) if (_links[i].svc) CFRelease(_links[i].svc);
    _count = 0;
}

- (void)refresh {
    dispatch_async(_q, ^{ [self refreshOnQueue]; });
}

- (void)refreshOnQueue {
    [self freeLinksOnQueue];

    // 1) display esterni controllabili (no integrato, no mirror)
    uint32_t dn = 0;
    CGGetActiveDisplayList(0, NULL, &dn);
    CGDirectDisplayID all[MAX_DISPLAYS];
    CGGetActiveDisplayList(MAX_DISPLAYS, all, &dn);
    CGDirectDisplayID ids[MAX_DISPLAYS]; uint32_t en = 0;
    for (uint32_t i = 0; i < dn && en < MAX_DISPLAYS; i++)
        if (BSIsControllableExternal(all[i])) ids[en++] = all[i];

    // 2) candidati servizio DDC (DCPAVServiceProxy Location=External)
    BSCand cands[MAX_DISPLAYS]; int cn = 0;
    io_registry_entry_t root = IORegistryGetRootEntry(kIOMainPortDefault);
    io_iterator_t iter = 0;
    IORegistryEntryCreateIterator(root, kIOServicePlane, kIORegistryIterateRecursively, &iter);
    if (root) IOObjectRelease(root);     // da rilasciare per il chiamante (era un leak)
    io_service_t entry;
    // NB: la guardia sulla capacità va PRIMA di IOIteratorNext, altrimenti l'ultimo
    // io_service_t restituito a capacità piena non verrebbe rilasciato (leak).
    while (cn < MAX_DISPLAYS && (entry = IOIteratorNext(iter))) {
        io_name_t cls;
        if (IOObjectGetClass(entry, cls) == KERN_SUCCESS && strcmp(cls, "DCPAVServiceProxy") == 0) {
            CFStringRef loc = IORegistryEntryCreateCFProperty(entry, CFSTR("Location"), kCFAllocatorDefault, 0);
            BOOL external = (loc && CFGetTypeID(loc) == CFStringGetTypeID() &&
                             CFStringCompare(loc, CFSTR("External"), 0) == kCFCompareEqualTo);
            if (loc) CFRelease(loc);
            if (external) {
                IOAVServiceRef svc = IOAVServiceCreateWithService(kCFAllocatorDefault, entry);
                if (svc) {
                    BSCand c = { svc, -1, -1, -1, NO };
                    c.hasAttrs = productAttrsForService(entry, &c.productID, &c.vendorID, &c.serial);
                    cands[cn++] = c;
                }
            }
        }
        IOObjectRelease(entry);
    }
    if (iter) IOObjectRelease(iter);

    // 3) aggancio: per ogni display esterno, trova il candidato per vendor/modello/seriale
    BOOL usedCand[MAX_DISPLAYS] = {0};
    for (uint32_t i = 0; i < en && _count < MAX_DISPLAYS; i++) {
        long v = CGDisplayVendorNumber(ids[i]);
        long m = CGDisplayModelNumber(ids[i]);
        long s = CGDisplaySerialNumber(ids[i]);
        int best = -1;
        for (int c = 0; c < cn; c++) {
            if (usedCand[c] || !cands[c].hasAttrs) continue;
            BOOL vendorOK = (cands[c].vendorID  == v) || cands[c].vendorID  < 0 || v == 0;
            BOOL modelOK  = (cands[c].productID == m) || cands[c].productID < 0 || m == 0;
            BOOL serialOK = (cands[c].serial    == s) || cands[c].serial    <= 0 || s == 0;
            if (vendorOK && modelOK && serialOK) { best = c; break; }
        }
        // fallback: se 1 display e 1 candidato, accoppia comunque
        if (best < 0 && en == 1 && cn == 1 && !usedCand[0]) best = 0;
        // fallback per ordine, MA solo fra candidati senza attributi in conflitto:
        // non agganciare un candidato il cui vendor/modello è noto e DIVERSO dal
        // display (eviterebbe di pilotare il monitor sbagliato in multi-monitor).
        if (best < 0)
            for (int c = 0; c < cn; c++) {
                if (usedCand[c]) continue;
                if (cands[c].hasAttrs && cands[c].vendorID >= 0 && v != 0 && cands[c].vendorID != v) continue;
                if (cands[c].hasAttrs && cands[c].productID >= 0 && m != 0 && cands[c].productID != m) continue;
                best = c; break;
            }

        if (best >= 0) {
            usedCand[best] = YES;
            _links[_count].display   = ids[i];
            _links[_count].svc       = cands[best].svc;  // ownership trasferita
            _links[_count].maxValue  = 100;
            _links[_count].supported = -1;
            _links[_count].forced    = 0;
            _links[_count].lastB = _links[_count].lastC = _links[_count].lastS = -1;
            _links[_count].wantB = _links[_count].wantC = _links[_count].wantS = -1;
            _links[_count].dirtyB = _links[_count].dirtyC = _links[_count].dirtyS = 0;
            _count++;
        }
    }
    // rilascia i candidati non agganciati
    for (int c = 0; c < cn; c++) if (!usedCand[c] && cands[c].svc) CFRelease(cands[c].svc);
}

- (BSLink *)linkOnQueue:(CGDirectDisplayID)d {
    for (int i = 0; i < _count; i++) if (_links[i].display == d) return &_links[i];
    return NULL;
}

// Aggiorna la cache main-thread dei display pilotati e notifica se cambia.
- (void)publishDriving:(CGDirectDisplayID)display on:(BOOL)on {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSNumber *k = @(display);
        BOOL had = [self->_driving containsObject:k];
        if (on == had) return;
        if (on) [self->_driving addObject:k]; else [self->_driving removeObject:k];
        if (self.onChanged) self.onChanged();
    });
}

// Determina (una volta) se il link è pilotabile via DDC. Gira su _q.
- (BOOL)ensureSupportedOnQueue:(BSLink *)l {
    if (l->supported == 1) return YES;
    if (self.forceWriteOnly || l->forced) {
        // write-only: le letture sono inaffidabili. Lettura del max best-effort
        // (validata); se fallisce si tiene il default — niente blocco, niente garbage.
        if (l->supported != 1) {
            uint16_t cur = 0, mx = 0;
            if (ddcRead(l->svc, VCP_BRIGHTNESS, &cur, &mx) && mx > 0) l->maxValue = mx;
            l->supported = 1;
            [self publishDriving:l->display on:YES];
        }
        return YES;
    }
    if (l->supported == 0) return NO;    // già provato e fallito: non ri-probare
    // auto: una lettura riuscita e VALIDA di 0x10 = supportato (monitor "educati").
    uint16_t cur = 0, mx = 0;
    BOOL ok = NO;
    for (int retry = 0; retry < 5 && !ok; retry++) { ok = ddcRead(l->svc, VCP_BRIGHTNESS, &cur, &mx); if (!ok) usleep(50000); }
    if (ok && mx > 0) l->maxValue = mx;
    l->supported = ok ? 1 : 0;
    [self publishDriving:l->display on:ok];
    return ok;
}

// ---- API pubblica non bloccante (l'I/O vero avviene su _q) ----

- (BOOL)supportsDisplay:(CGDirectDisplayID)display {
    return [_driving containsObject:@(display)];     // cache main-thread
}

- (void)enqueueVCP:(uint8_t)vcp value:(int)value forDisplay:(CGDirectDisplayID)display {
    dispatch_async(_q, ^{
        BSLink *l = [self linkOnQueue:display];
        if (!l) return;
        if (![self ensureSupportedOnQueue:l]) return;
        int v = value < 0 ? 0 : value;
        if (vcp == VCP_BRIGHTNESS && v > 100) v = 100;
        int *want, *dirty;
        if (vcp == VCP_BRIGHTNESS)    { want = &l->wantB; dirty = &l->dirtyB; }
        else if (vcp == VCP_CONTRAST) { want = &l->wantC; dirty = &l->dirtyC; }
        else                          { want = &l->wantS; dirty = &l->dirtyS; }
        *want = v;
        // coalescing: durante un trascinamento si scrive solo l'ULTIMO valore, non
        // tutti gli intermedi (un solo flush in coda per "raffica").
        if (!*dirty) {
            *dirty = 1;
            dispatch_async(self->_q, ^{ [self flushVCP:vcp forDisplay:display]; });
        }
    });
}

- (void)flushVCP:(uint8_t)vcp forDisplay:(CGDirectDisplayID)display {
    BSLink *l = [self linkOnQueue:display];
    if (!l) return;
    int *want, *dirty, *last;
    if (vcp == VCP_BRIGHTNESS)    { want = &l->wantB; dirty = &l->dirtyB; last = &l->lastB; }
    else if (vcp == VCP_CONTRAST) { want = &l->wantC; dirty = &l->dirtyC; last = &l->lastC; }
    else                          { want = &l->wantS; dirty = &l->dirtyS; last = &l->lastS; }
    *dirty = 0;
    int v = *want;
    if (v < 0 || v == *last) return;                 // niente da scrivere / già a valore
    uint16_t out = (vcp == VCP_BRIGHTNESS) ? (uint16_t)lround(v / 100.0 * l->maxValue)
                                           : (uint16_t)v;   // contrasto/nitidezza: raw già scalato
    if (ddcWrite(l->svc, vcp, out)) *last = v;
}

- (void)setBrightness:(int)percent forDisplay:(CGDirectDisplayID)display {
    [self enqueueVCP:VCP_BRIGHTNESS value:percent forDisplay:display];
}
- (void)setContrast:(int)value forDisplay:(CGDirectDisplayID)display {
    [self enqueueVCP:VCP_CONTRAST value:value forDisplay:display];
}
- (void)setSharpness:(int)value forDisplay:(CGDirectDisplayID)display {
    [self enqueueVCP:VCP_SHARPNESS value:value forDisplay:display];
}

- (void)setForced:(BOOL)forced forDisplay:(CGDirectDisplayID)display {
    dispatch_async(_q, ^{
        BSLink *l = [self linkOnQueue:display];
        if (l) { l->forced = forced ? 1 : 0; if (forced) l->supported = -1; }
    });
}

- (void)invalidateCache {
    dispatch_async(_q, ^{
        for (int i = 0; i < self->_count; i++) {
            self->_links[i].lastB = self->_links[i].lastC = self->_links[i].lastS = -1;
            self->_links[i].wantB = self->_links[i].wantC = self->_links[i].wantS = -1;
        }
    });
}

- (void)dealloc {
    // svolge l'eventuale coda e libera i servizi sulla coda dedicata
    dispatch_sync(_q, ^{ [self freeLinksOnQueue]; });
}

@end
