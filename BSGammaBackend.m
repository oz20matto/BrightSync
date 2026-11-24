#import "BSGammaBackend.h"
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>

#define FLOOR_LEVEL 0.08
#define MAX_DISPLAYS 16
#define NEUTRAL_KELVIN 6500.0   // a questa temperatura nessuna virata

// Temperatura colore (corpo nero) -> moltiplicatori RGB 0..1 (approx. Tanner Helland).
static void kelvinToRGB(double K, double *r, double *g, double *b) {
    double t = K / 100.0, R, G, B;
    R = (t <= 66) ? 255.0 : 329.698727446 * pow(t - 60, -0.1332047592);
    G = (t <= 66) ? 99.4708025861 * log(t) - 161.1195681661
                  : 288.1221695283 * pow(t - 60, -0.0755148492);
    if (t >= 66) B = 255.0;
    else if (t <= 19) B = 0;
    else B = 138.5177312231 * log(t - 10) - 305.0447927307;
    R = R < 0 ? 0 : (R > 255 ? 255 : R);
    G = G < 0 ? 0 : (G > 255 ? 255 : G);
    B = B < 0 ? 0 : (B > 255 ? 255 : B);
    *r = R / 255.0; *g = G / 255.0; *b = B / 255.0;
}

@implementation BSGammaBackend

- (void)applyBrightness:(double)brightness kelvin:(double)kelvin toDisplay:(CGDirectDisplayID)display {
    double b = brightness / 100.0;
    CGGammaValue base = (CGGammaValue)(FLOOR_LEVEL + (1.0 - FLOOR_LEVEL) * b);
    // virata = temperatura target relativa al neutro 6500K (così kelvin=6500 -> 1,1,1)
    double r, g, bl, r0, g0, b0;
    kelvinToRGB(kelvin, &r, &g, &bl);
    kelvinToRGB(NEUTRAL_KELVIN, &r0, &g0, &b0);
    CGGammaValue rMax = base * (CGGammaValue)(r / r0);
    CGGammaValue gMax = base * (CGGammaValue)(g / g0);
    CGGammaValue bMax = base * (CGGammaValue)(bl / b0);
    CGSetDisplayTransferByFormula(display, 0, rMax, 1.0, 0, gMax, 1.0, 0, bMax, 1.0);
}

- (int)applyBrightness:(double)brightness kelvin:(double)kelvin {
    uint32_t count = 0;
    CGGetActiveDisplayList(0, NULL, &count);
    if (count == 0) return 0;
    CGDirectDisplayID ids[MAX_DISPLAYS];
    if (CGGetActiveDisplayList(MAX_DISPLAYS, ids, &count) != kCGErrorSuccess) return 0;
    int n = 0;
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayIsBuiltin(ids[i])) continue;
        [self applyBrightness:brightness kelvin:kelvin toDisplay:ids[i]];
        n++;
    }
    return n;
}

- (void)restoreAll {
    CGDisplayRestoreColorSyncSettings();
}

- (int)externalDisplayCount {
    uint32_t count = 0;
    CGGetActiveDisplayList(0, NULL, &count);
    CGDirectDisplayID ids[MAX_DISPLAYS];
    if (CGGetActiveDisplayList(MAX_DISPLAYS, ids, &count) != kCGErrorSuccess) return 0;
    int n = 0;
    for (uint32_t i = 0; i < count; i++) if (!CGDisplayIsBuiltin(ids[i])) n++;
    return n;
}

@end
