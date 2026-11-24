// BSGammaBackend — dimming via gamma table (CoreGraphics). Backend universale:
// funziona su QUALSIASI monitor esterno, anche quando il DDC/CI hardware non
// risponde. È il fallback di compatibilità del progetto.
//
// Applica luminosità + tono caldo a tutti i monitor esterni in un colpo solo.
// (In futuro il tono caldo resterà sempre qui — è l'unica leva colore universale.)

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface BSGammaBackend : NSObject

// Applica luminosità (0–100) e temperatura colore (Kelvin) a tutti i monitor
// esterni. Il neutro è 6500K (nessuna virata). Ritorna quanti monitor toccati.
- (int)applyBrightness:(double)brightness kelvin:(double)kelvin;

// Come sopra ma su un singolo display. Per i display pilotati via DDC si passa
// brightness=100 (niente dimming gamma) e solo la temperatura colore.
- (void)applyBrightness:(double)brightness kelvin:(double)kelvin toDisplay:(CGDirectDisplayID)display;

// Annulla il dimming gamma su tutti i display (torna ai profili ColorSync).
- (void)restoreAll;

// Numero di monitor esterni attualmente collegati.
- (int)externalDisplayCount;

@end
