// BSDisplay — helper condiviso per decidere quali display sono "esterni e
// controllabili". Header-only (static inline) così non serve toccare build.sh.
//
// Esclude: il display integrato e i display in MIRROR (un mirror non ha un proprio
// servizio DDC e non va contato due volte). NB: i display puramente virtuali
// (AirPlay/Sidecar) non sono ancora filtrati qui — richiederebbe l'API privata
// CoreDisplay; è un TODO per la compatibilità multi-monitor pubblica.

#ifndef BSDISPLAY_H
#define BSDISPLAY_H

#import <CoreGraphics/CoreGraphics.h>

static inline BOOL BSIsControllableExternal(CGDirectDisplayID d) {
    if (CGDisplayIsBuiltin(d)) return NO;
    if (CGDisplayMirrorsDisplay(d) != kCGNullDirectDisplay) return NO;  // è un mirror
    return YES;
}

#endif
