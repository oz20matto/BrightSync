// BSDDCBackend — HARDWARE control (brightness/contrast/sharpness over DDC/CI)
// on displays that support it. On Apple Silicon it uses the private IOAVService APIs.
//
// DDC WRITES are reliable; READS are not — so support for a display is detected
// with a probe (and "write-only" displays are forced).
//
// IMPORTANT: all I2C I/O (slow: usleep) runs on a dedicated SERIAL queue,
// never on the main thread. Public methods do not block: they record the intent
// and return at once, so the event-tap callback (keys) is not slowed down.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface BSDDCBackend : NSObject

// GLOBAL "force DDC" mode (manual override from the UI): treat every attached
// display as supported, with no confirming read. Needed on displays (for example
// many Samsungs) where DDC WRITES work but READS do not.
@property (assign) BOOL forceWriteOnly;

// Called on the MAIN thread when the set of displays driven over DDC changes
// (for example a background probe confirmed or ruled out a display): the UI/engine
// must re-render (so gamma stops dimming a display now driven in hardware).
@property (copy) void (^onChanged)(void);

// (Re)build the display->DDC service map. Call when the display configuration
// changes. Asynchronous (dedicated queue).
- (void)refresh;

// Force write-only DDC on one specific display (used by monitor profiles).
- (void)setForced:(BOOL)forced forDisplay:(CGDirectDisplayID)display;

// Forget the last values written: the next write really happens again
// (needed when the display has reset its values, e.g. on a mode change).
- (void)invalidateCache;

// YES if the display is currently driven over DDC (main-thread cache, does not block).
- (BOOL)supportsDisplay:(CGDirectDisplayID)display;

// Set hardware brightness (0–100). Does not block (write coalesced onto the queue).
- (void)setBrightness:(int)percent forDisplay:(CGDirectDisplayID)display;

// Set hardware contrast via VCP 0x12 (raw DDC value, already scaled). Does not block.
- (void)setContrast:(int)value forDisplay:(CGDirectDisplayID)display;

// Set sharpness via VCP 0x87 (raw DDC value, already scaled). Does not block.
- (void)setSharpness:(int)value forDisplay:(CGDirectDisplayID)display;

@end
