// BSEngine — BrightSync's central state: brightness, warmth, key sensitivity.
// Owns the output backend (gamma today; later it will choose DDC or gamma
// for each display) and tells the UI about every change.

#import <Foundation/Foundation.h>

@protocol BSEngineDelegate <NSObject>
- (void)engineDidChange;   // the UI refreshes (refreshUI)
@optional
- (void)engineDidNudgeBrightness:(double)effective;  // brightness keys -> HUD
@end

@interface BSEngine : NSObject

@property (assign) double brightness;   // 0–100
@property (assign) double warmth;       // 0–100
@property (assign) double contrast;     // 0–100 (DDC only, on displays that expose it)
@property (assign) double sharpness;    // 0–100 (DDC only, on displays that expose it)
@property (assign) int    steps;        // keyboard steps across the full travel
@property (assign) BOOL   useDDC;       // force hardware brightness over DDC (write-only)

// Automatic warmth: 0 = off (manual), 1 = follow the macOS dark appearance,
// 2 = fixed hours. The "night/dark" temperature and the hours are configurable.
@property (assign) int    autoWarmthMode;
@property (assign) double  nightKelvin;   // temperature while "night/dark" is active
@property (assign) int     warmStartHour; // schedule mode: warmth starts (0–23)
@property (assign) int     warmEndHour;   // schedule mode: warmth ends (0–23)

// Automatic day/night brightness (same modes as warmth): brightness eases
// down at night and back up by day, staying inside the chosen preset.
@property (assign) int    autoBrightnessMode;  // 0 off, 1 dark appearance, 2 schedule, 3 sunrise/sunset
@property (assign) double  nightBrightness;     // night brightness target (0–100)

@property (weak)   id<BSEngineDelegate> delegate;

// Load the saved settings and apply the current state to the hardware.
- (void)loadAndApply;

// Setters that apply to the backend, save, and notify the UI.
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

// Recompute automatic warmth / brightness from the mode and the current time/appearance.
- (void)updateAutoWarmth;
- (void)updateAutoBrightness;

// Brightness actually applied (day value when auto brightness is off; interpolated
// day↔night when it is on). The `brightness` property stays the "day" target.
- (double)effectiveBrightness;

// Apply a preset: set all four axes together, save, and apply once.
// Values are percentages 0–100; controls the display does not support are ignored.
- (void)applyPresetBrightness:(double)b contrast:(double)c sharpness:(double)s warmth:(double)w;

// Used by the brightness keys: move brightness by one step (dir = +1 / -1).
- (void)nudgeBrightnessByDirection:(int)dir;

// Reset: clear dimming and return to neutral/100%.
- (void)restore;

- (int)externalDisplayCount;

// DDC actually in use (manual UI override, or a monitor profile that forces it).
- (BOOL)ddcActive;

// YES if DDC is forced by a monitor profile (the UI switch cannot turn it off).
- (BOOL)ddcForcedByProfile;

// YES if an auto mode needs location (sunrise/sunset) and it is not available.
- (BOOL)autoLocationMissing;

// YES if at least one connected display exposes contrast over DDC (profile + DDC active).
- (BOOL)contrastAvailable;

// YES if at least one connected display exposes sharpness over DDC (profile + DDC active).
- (BOOL)sharpnessAvailable;

// Current color temperature in Kelvin (derived from warmth). For the UI.
- (double)currentKelvin;

// Warmth (0–100) <-> color temperature (Kelvin). warmth 0 = 6500K
// (neutral), warmth 100 = 2700K. Linear in mired (perceptually uniform).
+ (double)kelvinForWarmth:(double)warmth;
+ (double)warmthForKelvin:(double)kelvin;

@end
