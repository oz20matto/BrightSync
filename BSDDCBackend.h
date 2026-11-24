// BSDDCBackend — controllo HARDWARE (luminosità/contrasto/nitidezza via DDC/CI)
// sui monitor che lo supportano. Su Apple Silicon usa le API private IOAVService.
//
// Le SCRITTURE DDC sono affidabili; le LETTURE no — quindi il supporto di un
// display si rileva con un probe (e i monitor "write-only" si forzano).
//
// IMPORTANTE: tutto l'I/O I2C (lento: usleep) gira su una CODA SERIALE dedicata,
// mai sul main thread. I metodi pubblici sono non-bloccanti: registrano l'intento
// e ritornano subito, così il callback dell'event tap (tasti) non viene rallentato.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface BSDDCBackend : NSObject

// Modalità "forza DDC" GLOBALE (override manuale dall'UI): considera supportato
// ogni display agganciato, senza lettura di conferma. Serve sui monitor (es.
// molti Samsung) dove le SCRITTURE DDC funzionano ma le LETTURE no.
@property (assign) BOOL forceWriteOnly;

// Invocato sul MAIN thread quando cambia l'insieme dei display pilotabili via DDC
// (es. un probe in background ha confermato/escluso un monitor): la UI/engine deve
// ri-renderizzare (così la gamma smette di dimmerare un monitor pilotato in hardware).
@property (copy) void (^onChanged)(void);

// (Ri)costruisce la mappa display->servizio DDC. Da chiamare quando cambia la
// configurazione dei monitor. Asincrono (coda dedicata).
- (void)refresh;

// Forza DDC write-only su uno specifico display (usato dai profili monitor).
- (void)setForced:(BOOL)forced forDisplay:(CGDirectDisplayID)display;

// Dimentica gli ultimi valori scritti: la prossima scrittura riavviene davvero
// (serve quando il monitor ha resettato i suoi valori, es. su cambio modalità).
- (void)invalidateCache;

// YES se il display è attualmente pilotato via DDC (cache main-thread, non bloccante).
- (BOOL)supportsDisplay:(CGDirectDisplayID)display;

// Imposta la luminosità hardware (0–100). Non bloccante (scrittura coalescata in coda).
- (void)setBrightness:(int)percent forDisplay:(CGDirectDisplayID)display;

// Imposta il contrasto hardware via VCP 0x12 (valore DDC raw, già scalato). Non bloccante.
- (void)setContrast:(int)value forDisplay:(CGDirectDisplayID)display;

// Imposta la nitidezza via VCP 0x87 (valore DDC raw, già scalato). Non bloccante.
- (void)setSharpness:(int)value forDisplay:(CGDirectDisplayID)display;

@end
