// render-hero — draws the README hero image from the real BrightSync popover code,
// fed by a fake engine with fixed demo values. No display, DDC, location or user
// data is read: every value shown comes from FakeEngine below.
//
// Usage: docs/hero/render.sh  (builds this file together with BSAppDelegate.m)

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "BSAppDelegate.h"
#import "BSEngine.h"
#import "BSEventTap.h"

// ---- fake engine: same interface as BSEngine, fixed demo state ----
@implementation BSEngine
- (instancetype)init {
    if ((self = [super init])) {
        _brightness = 72; _warmth = 18; _contrast = 70; _sharpness = 65; _steps = 16;
        _useDDC = YES; _autoWarmthMode = 3; _nightKelvin = 4000; _warmStartHour = 21; _warmEndHour = 7;
        _autoBrightnessMode = 0; _nightBrightness = 30;
    }
    return self;
}
- (void)loadAndApply {}
- (void)setBrightnessValue:(double)v {} - (void)setWarmthValue:(double)v {}
- (void)setContrastValue:(double)v {} - (void)setSharpnessValue:(double)v {}
- (void)setStepsValue:(int)v {} - (void)setUseDDCValue:(BOOL)v {}
- (void)setAutoWarmthModeValue:(int)v {} - (void)setNightKelvinValue:(double)v {}
- (void)setWarmHoursStart:(int)s end:(int)e {} - (void)setAutoBrightnessModeValue:(int)v {}
- (void)setNightBrightnessValue:(double)v {}
- (void)updateAutoWarmth {} - (void)updateAutoBrightness {}
- (double)effectiveBrightness { return _brightness; }
- (void)applyPresetBrightness:(double)b contrast:(double)c sharpness:(double)s warmth:(double)w {}
- (void)nudgeBrightnessByDirection:(int)dir {}
- (void)restore {}
- (int)externalDisplayCount { return 2; }
- (BOOL)ddcActive { return YES; }
- (BOOL)ddcForcedByProfile { return NO; }
- (BOOL)autoLocationMissing { return NO; }
- (BOOL)contrastAvailable { return YES; }
- (BOOL)sharpnessAvailable { return YES; }
- (double)currentKelvin { return [BSEngine kelvinForWarmth:_warmth]; }
+ (double)kelvinForWarmth:(double)w { double m0 = 1e6/6500, m1 = 1e6/2700; return 1e6 / (m0 + (m1 - m0) * w / 100.0); }
+ (double)warmthForKelvin:(double)k { double m0 = 1e6/6500, m1 = 1e6/2700; return (1e6/k - m0) / (m1 - m0) * 100.0; }
@end

// ---- event tap stub: the harness never installs a tap ----
@implementation BSEventTap
- (instancetype)initWithEngine:(BSEngine *)e { return [super init]; }
- (BOOL)install { return NO; }
- (BOOL)active { return NO; }
@end

// The popover is never really shown: report it as shown so engineDidChange fills the controls.
@interface BSShownPopover : NSPopover @end
@implementation BSShownPopover - (BOOL)isShown { return YES; } @end

@interface BSAppDelegate (Hero)
- (void)buildPopover;
- (void)relayout;
- (void)engineDidChange;
@end

static NSBitmapImageRep *renderPopover(BOOL expanded, NSAppearance *ap, NSSize *outSize) {
    BSAppDelegate *d = [BSAppDelegate new];
    BSEngine *e = [BSEngine new];
    [d setValue:e forKey:@"engine"];
    [d setValue:@YES forKey:@"tapActive"];
    [d buildPopover];
    NSPopover *p = [d valueForKey:@"popover"];
    object_setClass(p, [BSShownPopover class]);
    [d setValue:@(expanded) forKey:@"settingsExpanded"];
    [d engineDidChange];

    NSSize sz = p.contentSize;
    NSView *content = [d valueForKey:@"content"];
    [content removeFromSuperview];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, sz.width, sz.height)
                                              styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.appearance = ap;
    w.opaque = NO; w.backgroundColor = NSColor.clearColor;
    content.frame = NSMakeRect(0, 0, sz.width, sz.height);
    w.contentView = content;
    [content layoutSubtreeIfNeeded];
    [content displayIfNeeded];
    __block NSBitmapImageRep *rep;
    [ap performAsCurrentDrawingAppearance:^{
        rep = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [content cacheDisplayInRect:content.bounds toBitmapImageRep:rep];
    }];
    *outSize = sz;
    return rep;
}

static void drawPopover(NSBitmapImageRep *rep, NSSize sz, NSPoint origin, BOOL dark, CGFloat arrowX) {
    // arrowX < 0: no arrow (a detached panel)
    // origin = top-left of the popover body (canvas is not flipped: y goes up)
    NSRect body = NSMakeRect(origin.x, origin.y - sz.height, sz.width, sz.height);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:body xRadius:12 yRadius:12];
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(arrowX - 10, NSMaxY(body) - 0.5)];
    [arrow lineToPoint:NSMakePoint(arrowX, NSMaxY(body) + 9)];
    [arrow lineToPoint:NSMakePoint(arrowX + 10, NSMaxY(body) - 0.5)];
    [arrow closePath];
    if (arrowX >= 0) [path appendBezierPath:arrow];

    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.45]; sh.shadowBlurRadius = 28; sh.shadowOffset = NSMakeSize(0, -10);
    [sh set];
    [(dark ? [NSColor colorWithCalibratedRed:0.17 green:0.17 blue:0.19 alpha:0.96]
           : [NSColor colorWithCalibratedRed:0.95 green:0.95 blue:0.96 alpha:0.97]) setFill];
    [path fill];
    [NSGraphicsContext restoreGraphicsState];
    [(dark ? [NSColor colorWithWhite:1 alpha:0.12] : [NSColor colorWithWhite:0 alpha:0.10]) setStroke];
    path.lineWidth = 1; [path stroke];

    [rep drawInRect:body fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
           fraction:1 respectFlipped:YES hints:nil];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "usage: render-hero <out.png>\n"); return 2; }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSSize s1, s2;
        NSBitmapImageRep *main = renderPopover(NO, dark, &s1);
        NSBitmapImageRep *exp  = renderPopover(YES, dark, &s2);

        const CGFloat W = 960, H = MAX(s1.height, s2.height) + 120, scale = 2, MB = 30;
        NSBitmapImageRep *canvas = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)(W * scale) pixelsHigh:(NSInteger)(H * scale)
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        canvas.size = NSMakeSize(W, H);
        NSGraphicsContext *g = [NSGraphicsContext graphicsContextWithBitmapImageRep:canvas];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:g];
        [dark performAsCurrentDrawingAppearance:^{
            // abstract "dusk" wallpaper: cool blue at the top, warm amber at the bottom
            NSGradient *bg = [[NSGradient alloc] initWithColorsAndLocations:
                [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.27 alpha:1], 0.0,
                [NSColor colorWithCalibratedRed:0.33 green:0.22 blue:0.38 alpha:1], 0.55,
                [NSColor colorWithCalibratedRed:0.93 green:0.55 blue:0.30 alpha:1], 1.0, nil];
            [bg drawInRect:NSMakeRect(0, 0, W, H) angle:-90];

            // menu bar
            [[NSColor colorWithWhite:0.08 alpha:0.55] setFill];
            NSRectFillUsingOperation(NSMakeRect(0, H - MB, W, MB), NSCompositingOperationSourceOver);
            CGFloat itemX = W - 250;
            NSDictionary *mbAttr = @{NSFontAttributeName: [NSFont menuBarFontOfSize:14],
                                     NSForegroundColorAttributeName: NSColor.whiteColor};
            NSString *item = @"☀ 72";
            NSSize isz = [item sizeWithAttributes:mbAttr];
            NSRect hl = NSMakeRect(itemX - 8, H - MB + 3, isz.width + 16, MB - 6);
            [[NSColor colorWithWhite:1 alpha:0.22] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:hl xRadius:5 yRadius:5] fill];
            [item drawAtPoint:NSMakePoint(itemX, H - MB + (MB - isz.height) / 2) withAttributes:mbAttr];

            CGFloat top = H - MB - 14, cx = NSMidX(hl);
            // expanded settings on the left, main popover under the status item
            drawPopover(exp, s2, NSMakePoint(60, top - 10), YES, -1);
            drawPopover(main, s1, NSMakePoint(cx - s1.width / 2, top), YES, cx);

            // brightness-key OSD (same look as showHUD in BSAppDelegate.m), demo value 72%
            NSRect hud = NSMakeRect(cx - 100, 56, 200, 64);
            [NSGraphicsContext saveGraphicsState];
            NSShadow *sh = [NSShadow new];
            sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.4]; sh.shadowBlurRadius = 20; sh.shadowOffset = NSMakeSize(0, -6);
            [sh set];
            [[NSColor colorWithCalibratedRed:0.15 green:0.15 blue:0.17 alpha:0.92] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:hud xRadius:14 yRadius:14] fill];
            [NSGraphicsContext restoreGraphicsState];
            NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter;
            [@"☀ 72%" drawInRect:NSMakeRect(NSMinX(hud), NSMinY(hud) + 32, 200, 22) withAttributes:@{
                NSFontAttributeName: [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName: NSColor.whiteColor, NSParagraphStyleAttributeName: ps}];
            NSRect track = NSMakeRect(NSMinX(hud) + 24, NSMinY(hud) + 20, 152, 6);
            [[NSColor colorWithWhite:1 alpha:0.25] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3 yRadius:3] fill];
            track.size.width = 152 * 0.72;
            [NSColor.whiteColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:track xRadius:3 yRadius:3] fill];
        }];
        [NSGraphicsContext restoreGraphicsState];

        NSData *png = [canvas representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (![png writeToFile:@(argv[1]) atomically:YES]) { fprintf(stderr, "write failed\n"); return 1; }
        printf("wrote %s (%.0fx%.0f px)\n", argv[1], W * scale, H * scale);
    }
    return 0;
}
