// BSGammaBackend — dimming via a gamma table (CoreGraphics). Universal backend:
// works on ANY external display, including when hardware DDC/CI does not
// respond. It is the project's compatibility fallback.
//
// Applies brightness + warmth to every external display in one pass.
// (Later, warmth will always stay here — it is the only universal color control.)

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface BSGammaBackend : NSObject

// Apply brightness (0–100) and color temperature (Kelvin) to every external
// display. Neutral is 6500K (no tint). Returns how many displays were touched.
- (int)applyBrightness:(double)brightness kelvin:(double)kelvin;

// Same as above, for a single display. Displays driven over DDC are passed
// brightness=100 (no gamma dimming) and only the color temperature.
- (void)applyBrightness:(double)brightness kelvin:(double)kelvin toDisplay:(CGDirectDisplayID)display;

// Clear gamma dimming on every display (back to the ColorSync profiles).
- (void)restoreAll;

// Number of external displays currently connected.
- (int)externalDisplayCount;

@end
