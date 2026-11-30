// ddcprobe.m — diagnostic tool: checks whether hardware DDC/CI responds
// on external displays (Apple Silicon, IOAVService I2C).
//
// NB: a separate, optional tool, NOT used by the BrightSync app (which drives
// displays via software gamma). The Apple Silicon I2C DDC/CI packet format
// (addresses 0x37/0x51, checksum) comes from the DDC/CI standard and from
// MonitorControl (https://github.com/MonitorControl/MonitorControl, MIT license).
//
// Build: clang -fobjc-arc -framework Foundation -framework IOKit -o ddcprobe ddcprobe.m
// Run:   ./ddcprobe
//
// Needs no TCC permission. It changes brightness briefly, then restores it.

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

// --- private IOAVService API (present in IOKit.framework, not in the public headers) ---
typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);

#define VCP_BRIGHTNESS 0x10
#define DDC_CHIP   0x37
#define DDC_DATA   0x51
#define MAX_DISP   8

// Write a VCP command over DDC. Returns YES if IOReturn == 0.
static BOOL ddcWrite(IOAVServiceRef svc, uint8_t cmd, uint16_t value) {
    uint8_t hi = (value >> 8) & 0xFF;
    uint8_t lo = value & 0xFF;
    // checksum = XOR of {destAddr(0x6E), dataAddr(0x51), len(0x84), op(0x03), cmd, hi, lo}
    uint8_t chk = 0x6E ^ DDC_DATA ^ 0x84 ^ 0x03 ^ cmd ^ hi ^ lo;
    uint8_t packet[6] = { 0x84, 0x03, cmd, hi, lo, chk };
    IOReturn r = -1;
    for (int cycle = 0; cycle < 2; cycle++) {           // 2 cycles, as MonitorControl does
        r = IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, packet, sizeof(packet));
        usleep(12000);                                  // 12 ms
    }
    return r == 0;
}

// Read a VCP (best-effort). Returns YES and fills *current/*max on success.
static BOOL ddcRead(IOAVServiceRef svc, uint8_t cmd, uint16_t *current, uint16_t *max) {
    uint8_t req[4] = { 0x82, 0x01, cmd, (uint8_t)(0x6E ^ DDC_DATA ^ 0x82 ^ 0x01 ^ cmd) };
    if (IOAVServiceWriteI2C(svc, DDC_CHIP, DDC_DATA, req, sizeof(req)) != 0) return NO;
    usleep(50000);                                      // 50 ms before the read
    uint8_t reply[11] = {0};
    if (IOAVServiceReadI2C(svc, DDC_CHIP, DDC_DATA, reply, sizeof(reply)) != 0) return NO;
    // reply: [src,len,0x02,result,vcp,type,maxHi,maxLo,curHi,curLo,chk]
    if (reply[2] != 0x02) return NO;                    // not a valid feature reply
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
            fprintf(stderr, "IORegistryEntryCreateIterator failed: 0x%x\n", kr);
            return 1;
        }

        printf("== Scanning IORegistry for DCPAVServiceProxy ==\n");
        io_service_t entry;
        while ((entry = IOIteratorNext(iter)) && n < MAX_DISP) {
            io_name_t cls;
            if (IOObjectGetClass(entry, cls) == KERN_SUCCESS &&
                strcmp(cls, "DCPAVServiceProxy") == 0) {
                CFStringRef loc = IORegistryEntryCreateCFProperty(entry, CFSTR("Location"), kCFAllocatorDefault, 0);
                char locStr[64] = "(none)";
                if (loc && CFGetTypeID(loc) == CFStringGetTypeID())
                    CFStringGetCString(loc, locStr, sizeof(locStr), kCFStringEncodingUTF8);

                BOOL external = (loc && CFStringCompare(loc, CFSTR("External"), 0) == kCFCompareEqualTo);
                printf("  found DCPAVServiceProxy  Location=%-10s %s\n",
                       locStr, external ? "-> EXTERNAL, using it" : "-> skipping");

                if (external) {
                    IOAVServiceRef svc = IOAVServiceCreateWithService(kCFAllocatorDefault, entry);
                    if (svc) svcs[n++] = svc;
                    else     printf("    (IOAVServiceCreateWithService returned NULL)\n");
                }
                if (loc) CFRelease(loc);
            }
            IOObjectRelease(entry);
        }
        IOObjectRelease(iter);

        printf("\nControllable external displays found: %d\n", n);
        if (n == 0) {
            printf("No external display over DDC. The output above shows why.\n");
            return 2;
        }

        // Read each display's current brightness (so it can be restored).
        uint16_t saved[MAX_DISP];
        for (int i = 0; i < n; i++) {
            uint16_t cur = 0, mx = 0;
            if (ddcRead(svcs[i], VCP_BRIGHTNESS, &cur, &mx)) {
                saved[i] = cur;
                printf("  display %d: current brightness = %u (max %u)\n", i, cur, mx);
            } else {
                saved[i] = 75;
                printf("  display %d: read failed (will restore to 75)\n", i);
            }
        }

        // A visible sweep on ALL displays together: 20 -> 100 -> 50.
        const uint16_t sweep[] = { 20, 100, 50 };
        for (int s = 0; s < 3; s++) {
            printf("\n>> writing brightness = %u on all...\n", sweep[s]);
            for (int i = 0; i < n; i++) {
                BOOL ok = ddcWrite(svcs[i], VCP_BRIGHTNESS, sweep[s]);
                printf("   display %d: %s\n", i, ok ? "OK" : "WRITE FAILED");
            }
            usleep(800000); // 0.8 s, long enough to see it
        }

        // Restore.
        printf("\n>> restoring original brightness...\n");
        for (int i = 0; i < n; i++) ddcWrite(svcs[i], VCP_BRIGHTNESS, saved[i]);

        for (int i = 0; i < n; i++) CFRelease(svcs[i]);
        printf("\nDone. If the displays changed, Stage 1 passed. ✅\n");
        return 0;
    }
}
