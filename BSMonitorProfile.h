// BSMonitorProfile — profilo per-monitor, contribuibile come file JSON.
//
// Permette di dichiarare, per uno specifico modello, comportamenti che il core
// non può rilevare da solo (es. "su questo monitor il DDC va forzato write-only
// perché le letture sono inaffidabili"). I profili stanno in:
//   - Resources/Profiles/*.json del bundle (built-in)
//   - ~/Library/Application Support/BrightSync/Profiles/*.json (addon utente)
//
// Esempio JSON:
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
@property (assign) long      vendorID;     // -1 = ignora nel match
@property (assign) long      modelID;      // -1 = ignora nel match
@property (copy, nullable) NSString *nameMatch;    // substring del nome display (opz.)
@property (assign) BOOL      forceDDC;
@property (assign) double    nativeKelvin; // 0 = sconosciuto (uso futuro)
@property (copy)   NSArray<NSString *> *controls;  // es. @[@"brightness", @"contrast"]
@property (copy)   NSDictionary<NSString *, NSNumber *> *controlsMax; // scala DDC per-controllo

// YES se il monitor espone il controllo dato (es. @"contrast").
- (BOOL)hasControl:(NSString *)name;

// Valore DDC massimo per un controllo (default 100). Es. sharpness ×4 -> 60 sul C49HG9x.
- (double)maxForControl:(NSString *)name;

// Carica tutti i profili (bundle + cartella utente).
+ (NSArray<BSMonitorProfile *> *)loadAll;

// Trova il profilo per un monitor. name può essere nil.
+ (nullable BSMonitorProfile *)matchVendor:(long)vendor
                                     model:(long)model
                                      name:(nullable NSString *)name
                                        in:(NSArray<BSMonitorProfile *> *)profiles;

@end

NS_ASSUME_NONNULL_END
