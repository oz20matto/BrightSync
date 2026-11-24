// ddcprobe.m — strumento diagnostico: verifica se il DDC/CI hardware risponde
// sui monitor esterni (Apple Silicon, IOAVService I2C).
//
// NB: strumento separato e facoltativo, NON usato dall'app BrightSync (che pilota
// i monitor via gamma software). Il formato del pacchetto I2C DDC/CI per Apple
// Silicon (indirizzi 0x37/0x51, checksum) deriva dallo standard DDC/CI e da
// MonitorControl (https://github.com/MonitorControl/MonitorControl, licenza MIT).
//
// Build: clang -fobjc-arc -framework Foundation -framework IOKit -o ddcprobe ddcprobe.m
// Run:   ./ddcprobe
//
// Non richiede permessi TCC. Cambia temporaneamente la luminosità e la ripristina.

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

// --- API private IOAVService (presenti in IOKit.framework, non nei .h pubblici) ---
typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);

#define VCP_BRIGHTNESS 0x10
#define DDC_CHIP   0x37
#define DDC_DATA   0x51
#define MAX_DISP   8

// Scrive un comando VCP via DDC. Ritorna YES se IOReturn == 0.
static BOOL ddcWrite(IOAVServiceRef svc, uint8_t cmd, uint16_t value) {
    uint8_t hi = (value >> 8) & 0xFF;
    uint8_t lo = value & 0xFF;
    // checksum = XOR di {destAddr(0x6E), dataAddr(0x51), len(0x84), op(0x03), cmd, hi, lo}
    uint8_t chk = 0x6E ^ DDC_DATA ^ 0x84 ^ 0x03 ^ cmd ^ hi ^ lo;
    uint8_t packet[6] = { 0x84, 0x03, cmd, hi, lo, chk };
    IOReturn r = -1;
    for (int cycle = 0; cycle < 2; cycle++) {           // 2 cicli come MonitorControl
        r = IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, packet, sizeof(packet));
        usleep(12000);                                  // 12 ms
    }
    return r == 0;
}

// Legge un VCP (best-effort). Ritorna YES e popola *current/*max se riesce.
static BOOL ddcRead(IOAVServiceRef svc, uint8_t cmd, uint16_t *current, uint16_t *max) {
    uint8_t req[4] = { 0x82, 0x01, cmd, (uint8_t)(0x6E ^ DDC_DATA ^ 0x82 ^ 0x01 ^ cmd) };
    if (IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, req, sizeof(req)) != 0) return NO;
    usleep(50000);                                      // 50 ms prima di leggere
    uint8_t reply[11] = {0};
    if (IOAVServiceReadI2C(svc, DDC_CHIP, DDC_DATA, reply, sizeof(reply)) != 0) return NO;
    // reply: [src,len,0x02,result,vcp,type,maxHi,maxLo,curHi,curLo,chk]
    if (reply[2] != 0x02) return NO;                    // non è una feature-reply valida
    if (max)     *max     = (uint16_t)(reply[6] << 8 | reply[7]);
    if (current) *current = (uint16_t)(reply[8] << 8 | reply[9]);
    return YES;
}

int main(void) {
    @autoreleasepool {
        IOAVServiceRef svcs[MAX_DISP];
        int n = 0;

        io_iterator_t iter = 0;
        kern_return_t kr = IORegistryEntryCreateIterator(
            IORegistryGetRootEntry(kIOMainPortDefault),
            kIOServicePlane, kIORegistryIterateRecursively, &iter);
        if (kr != KERN_SUCCESS) {
            fprintf(stderr, "IORegistryEntryCreateIterator fallito: 0x%x\n", kr);
            return 1;
        }

        printf("== Scansione IORegistry per DCPAVServiceProxy ==\n");
        io_service_t entry;
        while ((entry = IOIteratorNext(iter)) && n < MAX_DISP) {
            io_name_t cls;
            if (IOObjectGetClass(entry, cls) == KERN_SUCCESS &&
                strcmp(cls, "DCPAVServiceProxy") == 0) {
                CFStringRef loc = IORegistryEntryCreateCFProperty(entry, CFSTR("Location"), kCFAllocatorDefault, 0);
                char locStr[64] = "(nessuna)";
                if (loc && CFGetTypeID(loc) == CFStringGetTypeID())
                    CFStringGetCString(loc, locStr, sizeof(locStr), kCFStringEncodingUTF8);

                BOOL external = (loc && CFStringCompare(loc, CFSTR("External"), 0) == kCFCompareEqualTo);
                printf("  trovato DCPAVServiceProxy  Location=%-10s %s\n",
                       locStr, external ? "-> EXTERNAL, lo uso" : "-> ignoro");

                if (external) {
                    IOAVServiceRef svc = IOAVServiceCreateWithService(kCFAllocatorDefault, entry);
                    if (svc) svcs[n++] = svc;
                    else     printf("    (IOAVServiceCreateWithService ha dato NULL)\n");
                }
                if (loc) CFRelease(loc);
            }
            IOObjectRelease(entry);
        }
        IOObjectRelease(iter);

        printf("\nMonitor esterni pilotabili trovati: %d\n", n);
        if (n == 0) {
            printf("Nessun monitor esterno via DDC. Output sopra utile per capire perché.\n");
            return 2;
        }

        // Leggo la luminosità attuale di ciascuno (per ripristinarla dopo).
        uint16_t saved[MAX_DISP];
        for (int i = 0; i < n; i++) {
            uint16_t cur = 0, mx = 0;
            if (ddcRead(svcs[i], VCP_BRIGHTNESS, &cur, &mx)) {
                saved[i] = cur;
                printf("  display %d: luminosità attuale = %u (max %u)\n", i, cur, mx);
            } else {
                saved[i] = 75;
                printf("  display %d: lettura non riuscita (la riporterò a 75)\n", i);
            }
        }

        // Spazzata visibile su TUTTI i monitor insieme: 20 -> 100 -> 50.
        const uint16_t sweep[] = { 20, 100, 50 };
        for (int s = 0; s < 3; s++) {
            printf("\n>> scrivo luminosità = %u su tutti...\n", sweep[s]);
            for (int i = 0; i < n; i++) {
                BOOL ok = ddcWrite(svcs[i], VCP_BRIGHTNESS, sweep[s]);
                printf("   display %d: %s\n", i, ok ? "OK" : "WRITE FALLITA");
            }
            usleep(800000); // 0.8 s, così lo vedi a occhio
        }

        // Ripristino.
        printf("\n>> ripristino luminosità originale...\n");
        for (int i = 0; i < n; i++) ddcWrite(svcs[i], VCP_BRIGHTNESS, saved[i]);

        for (int i = 0; i < n; i++) CFRelease(svcs[i]);
        printf("\nFatto. Se hai visto i monitor cambiare, lo Stage 1 è passato. ✅\n");
        return 0;
    }
}
