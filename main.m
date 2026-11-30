// BrightSync — keeps brightness and warmth in sync on external displays, drives
// them with the keyboard brightness keys, and offers a light/dark appearance switch.
//
// Architecture (v2):
//   main            → NSApplication bootstrap (accessory / menu-bar only)
//   BSAppDelegate   → UI (status item + popover)
//   BSEngine        → central state + persistence; drives the backend
//   BSGammaBackend  → output via a gamma table (universal compatibility fallback)
//   BSEventTap      → brightness keys (CGEventTap)
//
// Build: see build.sh

#import <Cocoa/Cocoa.h>
#import "BSAppDelegate.h"

// NSApplication.delegate is weak: keep the delegate for the whole life of the app.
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
