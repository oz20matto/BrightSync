// BSEventTap — intercetta i tasti luminosità della tastiera e li inoltra
// all'engine, così la corsa dei tasti pilota i monitor esterni.
// - media-key luminosità (Apple): CGEventTap, richiede il permesso Accessibilità;
// - F14/F15 (tastiere PC/Logitech): scorciatoie globali, registrate all'init,
//   funzionano anche con l'input sicuro attivo e senza permessi.

#import <Foundation/Foundation.h>
@class BSEngine;

@interface BSEventTap : NSObject

- (instancetype)initWithEngine:(BSEngine *)engine;

// Installa l'event tap. Ritorna YES se attivo (richiede AXIsProcessTrusted).
- (BOOL)install;

@property (readonly) BOOL active;

@end
