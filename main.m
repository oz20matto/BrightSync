// BrightSync — sincronizza luminosità + tono caldo dei monitor esterni, li pilota
// con i tasti luminosità della tastiera, e offre uno switch tema chiaro/scuro.
//
// Architettura (v2):
//   main            → bootstrap NSApplication (accessory / menu-bar only)
//   BSAppDelegate   → UI (status item + popover)
//   BSEngine        → stato centrale + persistenza, pilota il backend
//   BSGammaBackend  → output via gamma table (universale, fallback compatibilità)
//   BSEventTap      → tasti luminosità (CGEventTap)
//
// Build: vedi build.sh

#import <Cocoa/Cocoa.h>
#import "BSAppDelegate.h"

// NSApplication.delegate è weak: trattieni il delegate per tutta la vita dell'app.
static BSAppDelegate *gDelegate;

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        gDelegate = [BSAppDelegate new];
        app.delegate = gDelegate;
        [app run];
    }
    return 0;
}
