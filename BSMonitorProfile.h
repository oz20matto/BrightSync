// BSMonitorProfile — a per-monitor profile, contributed as a JSON file.
//
// Declares, for one specific model, behavior the core cannot detect on its own
// (for example "on this display DDC must be forced write-only because reads are
// unreliable"). Profiles live in:
//   - Resources/Profiles/*.json inside the bundle (built-in)
//   - ~/Library/Application Support/BrightSync/Profiles/*.json (user add-ons)
//
// Example JSON:
//   {
//     "name": "Samsung C49HG9x",
//     "vendorID": 19501,
//     "modelID": 3678,
//     "forceDDC": true,
//     "nativeKelvin": 6462
//   }

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface BSMonitorProfile : NSObject

@property (copy)   NSString *name;
@property (assign) long      vendorID;     // -1 = ignore in the match
@property (assign) long      modelID;      // -1 = ignore in the match
@property (copy, nullable) NSString *nameMatch;    // substring of the display name (optional)
@property (assign) BOOL      forceDDC;
@property (assign) double    nativeKelvin; // 0 = unknown (future use)
@property (copy)   NSArray<NSString *> *controls;  // e.g. @[@"brightness", @"contrast"]
@property (copy)   NSDictionary<NSString *, NSNumber *> *controlsMax; // per-control DDC scale

// YES if the display exposes the given control (e.g. @"contrast").
- (BOOL)hasControl:(NSString *)name;

// Maximum DDC value for a control (default 100). E.g. sharpness x4 -> 60 on the C49HG9x.
- (double)maxForControl:(NSString *)name;

// Load every profile (bundle + user folder).
+ (NSArray<BSMonitorProfile *> *)loadAll;

// Find the profile for a display. name may be nil.
+ (nullable BSMonitorProfile *)matchVendor:(long)vendor
                                     model:(long)model
                                      name:(nullable NSString *)name
                                        in:(NSArray<BSMonitorProfile *> *)profiles;

@end

NS_ASSUME_NONNULL_END
