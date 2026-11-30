// BSDisplay — shared helper that decides which displays are "external and
// controllable". Header-only (static inline) so build.sh does not need to change.
//
// Excludes the built-in display and displays that are MIRRORING (a mirror has no
// DDC service of its own and must not be counted twice). Purely virtual displays
// (AirPlay/Sidecar) are not filtered here yet — that needs the private
// CoreDisplay API; it is a TODO for public multi-monitor support.

#ifndef BSDISPLAY_H
#define BSDISPLAY_H

#import <CoreGraphics/CoreGraphics.h>

static inline BOOL BSIsControllableExternal(CGDirectDisplayID d) {
    if (CGDisplayIsBuiltin(d)) return NO;
    if (CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay) return NO;  // it is a mirror
    return YES;
}

#endif
