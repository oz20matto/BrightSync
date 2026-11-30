#import "BSMonitorProfile.h"

@implementation BSMonitorProfile

// Build a profile from a JSON dictionary, checking the TYPE of every field:
// a malformed contributed profile (a number in quotes, null, the wrong type)
// must not crash the app at launch — it is simply ignored.
+ (instancetype)fromDict:(NSDictionary *)d {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    BSMonitorProfile *p = [BSMonitorProfile new];

    id name = d[@"name"];
    p.name = [name isKindOfClass:[NSString class]] ? name : @"(unnamed)";

    id vendor = d[@"vendorID"];
    p.vendorID = [vendor isKindOfClass:[NSNumber class]] ? [vendor longValue] : -1;

    id model = d[@"modelID"];
    p.modelID = [model isKindOfClass:[NSNumber class]] ? [model longValue] : -1;

    id nm = d[@"nameMatch"];
    p.nameMatch = [nm isKindOfClass:[NSString class]] ? nm : nil;

    id force = d[@"forceDDC"];
    p.forceDDC = [force isKindOfClass:[NSNumber class]] ? [force boolValue] : NO;

    id nk = d[@"nativeKelvin"];
    p.nativeKelvin = [nk isKindOfClass:[NSNumber class]] ? [nk doubleValue] : 0.0;

    // controls: keep strings only
    NSMutableArray *ctrls = [NSMutableArray array];
    if ([d[@"controls"] isKindOfClass:[NSArray class]])
        for (id c in (NSArray *)d[@"controls"])
            if ([c isKindOfClass:[NSString class]]) [ctrls addObject:c];
    p.controls = ctrls.count ? [ctrls copy] : @[@"brightness"];

    // controlsMax: keep string->number pairs only
    NSMutableDictionary *cmax = [NSMutableDictionary dictionary];
    if ([d[@"controlsMax"] isKindOfClass:[NSDictionary class]])
        [(NSDictionary *)d[@"controlsMax"] enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
            if ([k isKindOfClass:[NSString class]] && [v isKindOfClass:[NSNumber class]]) cmax[k] = v;
        }];
    p.controlsMax = [cmax copy];

    // a profile with no usable match criterion could never attach
    if (p.vendorID < 0 && p.modelID < 0 && p.nameMatch.length == 0) return nil;
    return p;
}

- (BOOL)hasControl:(NSString *)name {
    for (NSString *c in self.controls)
        if ([c caseInsensitiveCompare:name] == NSOrderedSame) return YES;
    return NO;
}

- (double)maxForControl:(NSString *)name {
    NSNumber *m = self.controlsMax[name];
    return (m && m.doubleValue > 0) ? m.doubleValue : 100.0;
}

+ (void)loadDir:(NSString *)dir into:(NSMutableArray *)out {
    if (!dir) return;
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    for (NSString *f in files) {
        if (![f.pathExtension.lowercaseString isEqualToString:@"json"]) continue;
        NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
        if (!data) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        BSMonitorProfile *p = [self fromDict:obj];
        if (p) [out addObject:p];
    }
}

+ (NSArray<BSMonitorProfile *> *)loadAll {
    NSMutableArray *out = [NSMutableArray array];
    // user add-ons BEFORE built-ins: matchVendor returns the first match, so
    // a user profile for the same display OVERRIDES the one shipped in the bundle.
    NSString *appSup = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject];
    if (appSup) {
        NSString *userDir = [appSup stringByAppendingPathComponent:@"BrightSync/Profiles"];
        // create the folder if it is missing, so the user can just drop JSON files in
        [[NSFileManager defaultManager] createDirectoryAtPath:userDir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        [self loadDir:userDir into:out];
    }
    // built-in profiles in the bundle
    NSString *bundleDir = [[NSBundle mainBundle] resourcePath];
    if (bundleDir) [self loadDir:[bundleDir stringByAppendingPathComponent:@"Profiles"] into:out];
    return out;
}

+ (BSMonitorProfile *)matchVendor:(long)vendor model:(long)model name:(NSString *)name
                               in:(NSArray<BSMonitorProfile *> *)profiles {
    for (BSMonitorProfile *p in profiles) {
        BOOL vendorSet = (p.vendorID >= 0);
        BOOL modelSet  = (p.modelID  >= 0);
        BOOL nameSet   = (p.nameMatch.length > 0);
        if (!vendorSet && !modelSet && !nameSet) continue;  // no catch-all profiles

        BOOL vendorOK = !vendorSet || (p.vendorID == vendor);
        BOOL modelOK  = !modelSet  || (p.modelID  == model);
        BOOL nameOK;
        if (!nameSet) {
            nameOK = YES;
        } else if (name == nil) {
            // name unavailable: nameMatch does not block when vendor/model are set
            nameOK = (vendorSet || modelSet);
        } else {
            nameOK = ([name rangeOfString:p.nameMatch options:NSCaseInsensitiveSearch].location != NSNotFound);
        }
        if (vendorOK && modelOK && nameOK) return p;
    }
    return nil;
}

@end
