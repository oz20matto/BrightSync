// BSEngine — stato centrale di BrightSync: luminosità, tono caldo, sensibilità
// tasti. Possiede il backend di output (oggi gamma; in futuro sceglierà fra DDC
// e gamma per-monitor) e notifica la UI a ogni cambiamento.

#import <Foundation/Foundation.h>

@protocol BSEngineDelegate <NSObject>
- (void)engineDidChange;   // la UI si aggiorna (refreshUI)
@optional
- (void)engineDidNudgeBrightness:(double)effective;  // tasti luminosità -> OSD
@end

@interface BSEngine : NSObject

@property (assign) double brightness;   // 0–100
@property (assign) double warmth;       // 0–100
@property (assign) double contrast;     // 0–100 (solo via DDC, sui monitor che lo espongono)
@property (assign) double sharpness;    // 0–100 (solo via DDC, sui monitor che la espongono)
@property (assign) int    steps;        // passi tastiera per la corsa completa
@property (assign) BOOL   useDDC;       // forza luminosità hardware via DDC (write-only)

// Caldo automatico: 0 = off (manuale), 1 = segue il tema scuro di macOS,
// 2 = orari fissi. La temperatura "notte/scuro" e gli orari sono configurabili.
@property (assign) int    autoWarmthMode;
@property (assign) double  nightKelvin;   // temperatura quando "notte/scuro" è attivo
@property (assign) int     warmStartHour; // modalità orari: inizio caldo (0–23)
@property (assign) int     warmEndHour;   // modalità orari: fine caldo (0–23)

// Luminosità automatica giorno/notte (stesse modalità del caldo): la luminosità
// scende gradualmente di notte e risale di giorno, restando nel preset scelto.
@property (assign) int    autoBrightnessMode;  // 0 off, 1 tema scuro, 2 orari, 3 alba/tramonto
@property (assign) double  nightBrightness;     // luminosità target di notte (0–100)

@property (weak)   id<BSEngineDelegate> delegate;

// Carica le impostazioni salvate e applica lo stato corrente all'hardware.
- (void)loadAndApply;

// Setter che applicano al backend, salvano e notificano la UI.
- (void)setBrightnessValue:(double)v;
- (void)setWarmthValue:(double)v;
- (void)setContrastValue:(double)v;
- (void)setSharpnessValue:(double)v;
- (void)setStepsValue:(int)v;
- (void)setUseDDCValue:(BOOL)v;
- (void)setAutoWarmthModeValue:(int)v;
- (void)setNightKelvinValue:(double)v;
- (void)setWarmHoursStart:(int)start end:(int)end;
- (void)setAutoBrightnessModeValue:(int)v;
- (void)setNightBrightnessValue:(double)v;

// Ricalcola caldo / luminosità automatici in base a modalità e ora/tema correnti.
- (void)updateAutoWarmth;
- (void)updateAutoBrightness;

// Luminosità effettivamente applicata (giorno se auto-luminosità off; interpolata
// giorno↔notte se attiva). La proprietà `brightness` resta il target "di giorno".
- (double)effectiveBrightness;

// Applica un preset: imposta i quattro assi insieme, salva e applica una sola volta.
// I valori sono percentuali 0–100; i controlli non supportati dal monitor sono ignorati.
- (void)applyPresetBrightness:(double)b contrast:(double)c sharpness:(double)s warmth:(double)w;

// Usato dai tasti luminosità: muove la luminosità di un passo (dir = +1 / -1).
- (void)nudgeBrightnessByDirection:(int)dir;

// Ripristina: annulla il dimming e torna a neutro/100%.
- (void)restore;

- (int)externalDisplayCount;

// DDC realmente in uso (override manuale UI oppure un profilo monitor che lo forza).
- (BOOL)ddcActive;

// YES se il DDC è forzato da un profilo monitor (lo switch UI non può disattivarlo).
- (BOOL)ddcForcedByProfile;

// YES se una modalità auto richiede la posizione (alba/tramonto) ma non è disponibile.
- (BOOL)autoLocationMissing;

// YES se almeno un monitor collegato espone il contrasto via DDC (profilo + DDC attivo).
- (BOOL)contrastAvailable;

// YES se almeno un monitor collegato espone la nitidezza via DDC (profilo + DDC attivo).
- (BOOL)sharpnessAvailable;

// Temperatura colore corrente in Kelvin (derivata da warmth). Per la UI.
- (double)currentKelvin;

// Conversioni tono caldo (0–100) <-> temperatura colore (Kelvin). warmth 0 = 6500K
// (neutro), warmth 100 = 2700K. Lineari in mired (percettivamente uniformi).
+ (double)kelvinForWarmth:(double)warmth;
+ (double)warmthForKelvin:(double)kelvin;

@end
