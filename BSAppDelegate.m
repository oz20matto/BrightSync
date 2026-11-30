#import "BSAppDelegate.h"
#import "BSEventTap.h"
#import <ServiceManagement/ServiceManagement.h>
#import <QuartzCore/QuartzCore.h>

static BOOL systemIsDark(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"];
    return s && [s caseInsensitiveCompare:@"Dark"] == NSOrderedSame;
}

// Top-left origin, so layout runs from the top down.
@interface FlippedView : NSView @end
@implementation FlippedView - (BOOL)isFlipped { return YES; } @end

#define POPOVER_W 300
#define MARGIN    16

// Activity presets: brightness/contrast/sharpness in percent, color temperature
// in KELVIN. Controls the display does not support are ignored by the engine.
// Values follow calibration guidance (RTINGS, eye strain): keep sharpness low
// to avoid halos; contrast 65–75%; movie and gaming at 6500K (accuracy /
// pure color), work at 6000K (daytime comfort), night at 5000K (a lightly warm
// white — deliberately not too orange on the wide-gamut C49HG9x; see nightKelvin).
// The "right" sharpness depends on the panel: on large low-density displays
// (for example the 49" C49HG9x, ~81 ppi) anything under ~60 looks soft; these
// values stay above that threshold.
typedef struct { const char *name; double b, c, s, kelvin; } BSPreset;
static const BSPreset kPresets[] = {
    { "Work",   65, 70, 65, 6000 },
    { "Movie",  80, 75, 60, 6500 },
    { "Gaming", 85, 75, 70, 6500 },
    { "Night",  30, 65, 65, 5000 },
};
#define BS_PRESET_COUNT 4

@interface BSAppDelegate ()
@property (strong) BSEngine *engine;
@property (strong) BSEventTap *eventTap;
@property (strong) NSStatusItem *statusItem;
@property (strong) NSPopover *popover;
@property (strong) NSVisualEffectView *fxView;
@property (strong) FlippedView *content;
@property (strong) NSImageView *logoView;
@property (strong) NSArray<NSButton *> *presetButtons;
// sliders + labels
@property (strong) NSTextField *brightLabel;  @property (strong) NSSlider *brightSlider;
@property (strong) NSTextField *contrastLabel; @property (strong) NSSlider *contrastSlider;
@property (strong) NSTextField *sharpLabel;    @property (strong) NSSlider *sharpSlider;
@property (strong) NSTextField *warmthLabel;   @property (strong) NSSlider *warmthSlider;
// settings (revealed on demand)
@property (strong) NSButton *settingsButton;
@property (strong) NSTextField *darkLabel;     @property (strong) NSSwitch *darkSwitch;
@property (strong) NSTextField *ddcLabel;      @property (strong) NSSwitch *ddcSwitch;
@property (strong) NSTextField *loginLabel;    @property (strong) NSSwitch *loginSwitch;
@property (strong) NSTextField *sensLabel;     @property (strong) NSPopUpButton *sensPopup;
@property (strong) NSTextField *autoLabel;     @property (strong) NSPopUpButton *autoPopup;
@property (strong) NSTextField *nightLabel;    @property (strong) NSPopUpButton *nightPopup;
@property (strong) NSTextField *autoBrLabel;   @property (strong) NSPopUpButton *autoBrPopup;
@property (strong) NSTextField *nightBrLabel;  @property (strong) NSPopUpButton *nightBrPopup;
@property (strong) NSTextField *hoursLabel;    @property (strong) NSPopUpButton *startPopup; @property (strong) NSPopUpButton *endPopup;
// footer
@property (strong) NSTextField *infoLabel;
@property (strong) NSButton *keyButton;
@property (strong) NSButton *restoreButton;
@property (strong) NSButton *quitButton;
@property (assign) BOOL tapActive;
@property (assign) BOOL settingsExpanded;
// brightness HUD (keys)
@property (strong) NSPanel *hud;
@property (strong) NSTextField *hudLabel;
@property (strong) NSView *hudBar;
@end

@implementation BSAppDelegate

- (NSTextField *)mklabel:(NSString *)s small:(BOOL)small {
    NSTextField *l = [NSTextField labelWithString:s];
    l.font = [NSFont systemFontOfSize:(small ? 10 : 12)];
    if (small) l.textColor = NSColor.secondaryLabelColor;
    return l;
}

- (NSSlider *)mkslider:(SEL)action {
    NSSlider *s = [[NSSlider alloc] initWithFrame:NSZeroRect];
    s.minValue = 0; s.maxValue = 100; s.continuous = YES;
    s.target = self; s.action = action;
    return s;
}

- (void)buildPopover {
    self.fxView = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, POPOVER_W, 400)];
    self.fxView.material = NSVisualEffectMaterialPopover;
    self.fxView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    self.fxView.state = NSVisualEffectStateActive;

    self.content = [[FlippedView alloc] initWithFrame:self.fxView.bounds];
    self.content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.fxView addSubview:self.content];

    NSString *lp = [[NSBundle mainBundle] pathForResource:@"logo-app" ofType:@"png"];
    if (lp) {
        self.logoView = [[NSImageView alloc] initWithFrame:NSZeroRect];
        self.logoView.image = [[NSImage alloc] initWithContentsOfFile:lp];
        self.logoView.imageScaling = NSImageScaleProportionallyUpOrDown;
        [self.content addSubview:self.logoView];
    }

    NSMutableArray *presets = [NSMutableArray array];
    for (int i = 0; i < BS_PRESET_COUNT; i++) {
        NSButton *pb = [NSButton buttonWithTitle:NSLocalizedString(@(kPresets[i].name), nil) target:self action:@selector(presetClicked:)];
        pb.tag = i;
        pb.bezelStyle = NSBezelStyleRounded;
        pb.controlSize = NSControlSizeSmall;
        pb.font = [NSFont systemFontOfSize:11];
        [presets addObject:pb];
    }
    self.presetButtons = presets;

    self.brightLabel = [self mklabel:NSLocalizedString(@"Brightness", nil) small:NO];
    self.brightSlider = [self mkslider:@selector(brightChanged:)];
    self.contrastLabel = [self mklabel:NSLocalizedString(@"Contrast", nil) small:NO];
    self.contrastSlider = [self mkslider:@selector(contrastChanged:)];
    self.sharpLabel = [self mklabel:NSLocalizedString(@"Sharpness", nil) small:NO];
    self.sharpSlider = [self mkslider:@selector(sharpChanged:)];
    self.warmthLabel = [self mklabel:NSLocalizedString(@"Warmth (night)", nil) small:NO];
    self.warmthSlider = [self mkslider:@selector(warmthChanged:)];

    self.settingsButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleSettings:)];
    self.settingsButton.bordered = NO;
    self.settingsButton.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    self.settingsButton.alignment = NSTextAlignmentLeft;

    self.darkLabel = [self mklabel:NSLocalizedString(@"Dark mode", nil) small:NO];
    self.darkSwitch = [[NSSwitch alloc] initWithFrame:NSZeroRect];
    self.darkSwitch.target = self; self.darkSwitch.action = @selector(toggleDark:);
    self.ddcLabel = [self mklabel:NSLocalizedString(@"Hardware brightness (DDC)", nil) small:NO];
    self.ddcSwitch = [[NSSwitch alloc] initWithFrame:NSZeroRect];
    self.ddcSwitch.target = self; self.ddcSwitch.action = @selector(toggleDDC:);
    self.loginLabel = [self mklabel:NSLocalizedString(@"Launch at login", nil) small:NO];
    self.loginSwitch = [[NSSwitch alloc] initWithFrame:NSZeroRect];
    self.loginSwitch.target = self; self.loginSwitch.action = @selector(toggleLogin:);
    self.sensLabel = [self mklabel:NSLocalizedString(@"Key sensitivity", nil) small:NO];
    self.sensPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.sensPopup addItemsWithTitles:@[@"12", @"16", @"24", @"32", @"48"]];
    self.sensPopup.target = self; self.sensPopup.action = @selector(sensChanged:);

    self.autoLabel = [self mklabel:NSLocalizedString(@"Auto warmth", nil) small:NO];
    self.autoPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.autoPopup addItemsWithTitles:@[NSLocalizedString(@"Off", nil), NSLocalizedString(@"Dark mode", nil), NSLocalizedString(@"Schedule", nil), NSLocalizedString(@"Dawn/dusk", nil)]];
    self.autoPopup.target = self; self.autoPopup.action = @selector(autoChanged:);

    self.nightLabel = [self mklabel:NSLocalizedString(@"Night warmth", nil) small:NO];
    self.nightPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.nightPopup addItemsWithTitles:@[@"3500 K", @"4000 K", @"4500 K", @"5000 K"]];
    self.nightPopup.target = self; self.nightPopup.action = @selector(nightChanged:);

    self.autoBrLabel = [self mklabel:NSLocalizedString(@"Auto brightness", nil) small:NO];
    self.autoBrPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.autoBrPopup addItemsWithTitles:@[NSLocalizedString(@"Off", nil), NSLocalizedString(@"Dark mode", nil), NSLocalizedString(@"Schedule", nil), NSLocalizedString(@"Dawn/dusk", nil)]];
    self.autoBrPopup.target = self; self.autoBrPopup.action = @selector(autoBrChanged:);

    self.nightBrLabel = [self mklabel:NSLocalizedString(@"Night brightness", nil) small:NO];
    self.nightBrPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.nightBrPopup addItemsWithTitles:@[@"10%", @"20%", @"30%", @"40%", @"50%"]];
    self.nightBrPopup.target = self; self.nightBrPopup.action = @selector(nightBrChanged:);

    self.hoursLabel = [self mklabel:NSLocalizedString(@"Night from / to", nil) small:NO];
    self.startPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.endPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (int h = 0; h < 24; h++) {
        NSString *t = [NSString stringWithFormat:@"%02d:00", h];
        [self.startPopup addItemWithTitle:t]; [self.endPopup addItemWithTitle:t];
    }
    self.startPopup.target = self; self.startPopup.action = @selector(hoursChanged:);
    self.endPopup.target = self; self.endPopup.action = @selector(hoursChanged:);

    self.infoLabel = [self mklabel:@"" small:YES];

    self.keyButton = [NSButton buttonWithTitle:@"" target:self action:@selector(openAX:)];
    self.keyButton.bordered = NO;
    self.keyButton.font = [NSFont systemFontOfSize:11];
    self.keyButton.alignment = NSTextAlignmentLeft;

    self.restoreButton = [NSButton buttonWithTitle:NSLocalizedString(@"Reset", nil) target:self action:@selector(restore:)];
    self.quitButton = [NSButton buttonWithTitle:NSLocalizedString(@"Quit", nil) target:self action:@selector(quit:)];

    NSMutableArray *allViews = [@[self.brightLabel, self.brightSlider, self.contrastLabel, self.contrastSlider,
                        self.sharpLabel, self.sharpSlider, self.warmthLabel, self.warmthSlider,
                        self.settingsButton, self.darkLabel, self.darkSwitch, self.ddcLabel, self.ddcSwitch,
                        self.loginLabel, self.loginSwitch,
                        self.sensLabel, self.sensPopup, self.autoLabel, self.autoPopup,
                        self.nightLabel, self.nightPopup, self.autoBrLabel, self.autoBrPopup,
                        self.nightBrLabel, self.nightBrPopup, self.hoursLabel, self.startPopup, self.endPopup,
                        self.infoLabel, self.keyButton,
                        self.restoreButton, self.quitButton] mutableCopy];
    [allViews addObjectsFromArray:self.presetButtons];
    for (NSView *v in allViews) [self.content addSubview:v];

    NSViewController *vc = [[NSViewController alloc] init];
    vc.view = self.fxView;
    self.popover = [[NSPopover alloc] init];
    self.popover.contentViewController = vc;
    self.popover.behavior = NSPopoverBehaviorTransient;
    self.popover.animates = YES;
    [self relayout];
}

// --- dynamic layout: place only what is visible, from the top ---

- (CGFloat)placeSliderLabel:(NSTextField *)label slider:(NSSlider *)slider atY:(CGFloat)y {
    CGFloat CW = POPOVER_W - 2 * MARGIN;
    label.hidden = NO; slider.hidden = NO;
    label.frame  = NSMakeRect(MARGIN, y, CW, 16);
    slider.frame = NSMakeRect(MARGIN, y + 18, CW, 20);
    return y + 44;
}

- (CGFloat)placeSwitchLabel:(NSTextField *)label control:(NSView *)ctrl height:(CGFloat)h atY:(CGFloat)y {
    CGFloat cw = ctrl.frame.size.width;
    CGFloat labelW = POPOVER_W - 2 * MARGIN - cw - 8;   // fit the label to the control; no overlap
    label.frame = NSMakeRect(MARGIN, y + 2, labelW, 18);
    ctrl.frame  = NSMakeRect(POPOVER_W - MARGIN - cw, y + (21 - h) / 2, cw, h);
    return y + 30;
}

- (void)relayout {
    CGFloat y = 12, CW = POPOVER_W - 2 * MARGIN;

    if (self.logoView) { self.logoView.frame = NSMakeRect((POPOVER_W - 200) / 2, y, 200, 56); y += 56 + 12; }

    // preset row: 4 evenly spaced buttons
    CGFloat gap = 6, pw = (CW - gap * (BS_PRESET_COUNT - 1)) / BS_PRESET_COUNT;
    for (int i = 0; i < BS_PRESET_COUNT; i++)
        self.presetButtons[i].frame = NSMakeRect(MARGIN + i * (pw + gap), y, pw, 24);
    y += 24 + 14;

    y = [self placeSliderLabel:self.brightLabel slider:self.brightSlider atY:y];
    if ([self.engine contrastAvailable]) y = [self placeSliderLabel:self.contrastLabel slider:self.contrastSlider atY:y];
    else { self.contrastLabel.hidden = YES; self.contrastSlider.hidden = YES; }
    if ([self.engine sharpnessAvailable]) y = [self placeSliderLabel:self.sharpLabel slider:self.sharpSlider atY:y];
    else { self.sharpLabel.hidden = YES; self.sharpSlider.hidden = YES; }
    y = [self placeSliderLabel:self.warmthLabel slider:self.warmthSlider atY:y];

    y += 4;
    self.settingsButton.title = self.settingsExpanded ? NSLocalizedString(@"▾ Settings", nil) : NSLocalizedString(@"▸ Settings", nil);
    self.settingsButton.frame = NSMakeRect(MARGIN, y, CW, 20);
    y += 26;

    BOOL exp = self.settingsExpanded;
    BOOL hoursMode = (self.engine.autoWarmthMode == 2 || self.engine.autoBrightnessMode == 2);
    self.darkLabel.hidden = self.darkSwitch.hidden = !exp;
    self.ddcLabel.hidden  = self.ddcSwitch.hidden  = !exp;
    self.loginLabel.hidden = self.loginSwitch.hidden = !exp;
    self.sensLabel.hidden = self.sensPopup.hidden  = !exp;
    self.autoLabel.hidden = self.autoPopup.hidden  = !exp;
    self.nightLabel.hidden = self.nightPopup.hidden = !exp;
    self.autoBrLabel.hidden = self.autoBrPopup.hidden = !exp;
    self.nightBrLabel.hidden = self.nightBrPopup.hidden = !exp;
    self.hoursLabel.hidden = self.startPopup.hidden = self.endPopup.hidden = !(exp && hoursMode);
    if (exp) {
        self.darkSwitch.frame = NSMakeRect(0, 0, 38, 21);
        y = [self placeSwitchLabel:self.darkLabel control:self.darkSwitch height:21 atY:y];
        self.ddcSwitch.frame = NSMakeRect(0, 0, 38, 21);
        y = [self placeSwitchLabel:self.ddcLabel control:self.ddcSwitch height:21 atY:y];
        self.loginSwitch.frame = NSMakeRect(0, 0, 38, 21);
        y = [self placeSwitchLabel:self.loginLabel control:self.loginSwitch height:21 atY:y];
        self.sensPopup.frame = NSMakeRect(0, 0, 86, 25);
        y = [self placeSwitchLabel:self.sensLabel control:self.sensPopup height:25 atY:y];
        self.autoPopup.frame = NSMakeRect(0, 0, 110, 25);
        y = [self placeSwitchLabel:self.autoLabel control:self.autoPopup height:25 atY:y];
        self.nightPopup.frame = NSMakeRect(0, 0, 86, 25);
        y = [self placeSwitchLabel:self.nightLabel control:self.nightPopup height:25 atY:y];
        self.autoBrPopup.frame = NSMakeRect(0, 0, 110, 25);
        y = [self placeSwitchLabel:self.autoBrLabel control:self.autoBrPopup height:25 atY:y];
        self.nightBrPopup.frame = NSMakeRect(0, 0, 70, 25);
        y = [self placeSwitchLabel:self.nightBrLabel control:self.nightBrPopup height:25 atY:y];
        if (hoursMode) {
            self.hoursLabel.frame = NSMakeRect(MARGIN, y + 3, 120, 18);
            self.startPopup.frame = NSMakeRect(POPOVER_W - MARGIN - 70 - 6 - 70, y, 70, 25);
            self.endPopup.frame   = NSMakeRect(POPOVER_W - MARGIN - 70, y, 70, 25);
            y += 30;
        }
        y += 2;
    }

    self.infoLabel.frame = NSMakeRect(MARGIN, y, CW, 14); y += 18;

    if (!self.tapActive) {
        self.keyButton.hidden = NO;
        self.keyButton.frame = NSMakeRect(MARGIN, y, CW, 18); y += 22;
    } else {
        self.keyButton.hidden = YES;
    }

    self.restoreButton.frame = NSMakeRect(MARGIN, y, 112, 28);
    self.quitButton.frame = NSMakeRect(POPOVER_W - MARGIN - 112, y, 112, 28);
    y += 28 + 12;

    self.popover.contentSize = NSMakeSize(POPOVER_W, y);
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    self.engine = [[BSEngine alloc] init];
    self.engine.delegate = self;

    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.target = self;
    self.statusItem.button.action = @selector(togglePopover:);

    [self buildPopover];

    self.eventTap = [[BSEventTap alloc] initWithEngine:self.engine];
    if (AXIsProcessTrusted()) {
        self.tapActive = [self.eventTap install];
    } else {
        NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
        [NSTimer scheduledTimerWithTimeInterval:1.5 target:self
                                       selector:@selector(pollAX:) userInfo:nil repeats:YES];
    }

    [self.engine loadAndApply];
}

- (void)pollAX:(NSTimer *)t {
    if (AXIsProcessTrusted() && [self.eventTap install]) {
        self.tapActive = YES;
        [t invalidate];
        [self engineDidChange];
    }
}

- (void)togglePopover:(id)sender {
    if (self.popover.isShown) { [self.popover close]; return; }
    // show FIRST (so isShown==YES), then fill in: engineDidChange now skips the
    // expensive work while the popover is closed.
    [self.popover showRelativeToRect:self.statusItem.button.bounds
                              ofView:self.statusItem.button
                           preferredEdge:NSRectEdgeMinY];
    [self engineDidChange];
    [NSApp activateIgnoringOtherApps:YES];
}

// BSEngineDelegate
- (void)engineDidChange {
    int v = (int)lround([self.engine effectiveBrightness]);
    self.statusItem.button.title = [NSString stringWithFormat:@"☀ %d", v];
    // With the popover closed, do nothing else: no synchronous XPC to SMAppService
    // and no relayout of ~30 controls on every key press / automatic tick.
    if (!self.popover.isShown) return;

    BOOL autoBr = (self.engine.autoBrightnessMode != 0);
    self.brightSlider.doubleValue = autoBr ? [self.engine effectiveBrightness] : self.engine.brightness;
    self.brightSlider.enabled = !autoBr;   // with auto brightness the slider is driven
    self.brightLabel.stringValue = autoBr
        ? [NSString stringWithFormat:NSLocalizedString(@"Brightness · %d%% (auto)", nil), v] : NSLocalizedString(@"Brightness", nil);
    self.warmthSlider.doubleValue = self.engine.warmth;
    BOOL autoOn = (self.engine.autoWarmthMode != 0);
    self.warmthSlider.enabled = !autoOn;
    self.warmthLabel.stringValue = [NSString stringWithFormat:NSLocalizedString(@"Warmth · %d K%@", nil),
        (int)lround([self.engine currentKelvin] / 50.0) * 50, autoOn ? NSLocalizedString(@" (auto)", nil) : @""];
    [self.autoPopup selectItemAtIndex:self.engine.autoWarmthMode];
    double nk = self.engine.nightKelvin;
    [self.nightPopup selectItemAtIndex:(nk <= 3750 ? 0 : nk <= 4250 ? 1 : nk <= 4750 ? 2 : 3)];
    [self.startPopup selectItemAtIndex:self.engine.warmStartHour];
    [self.endPopup selectItemAtIndex:self.engine.warmEndHour];
    [self.autoBrPopup selectItemAtIndex:self.engine.autoBrightnessMode];
    int nb = (int)lround(self.engine.nightBrightness);
    [self.nightBrPopup selectItemAtIndex:(nb <= 15 ? 0 : nb <= 25 ? 1 : nb <= 35 ? 2 : nb <= 45 ? 3 : 4)];
    self.contrastSlider.doubleValue = self.engine.contrast;
    self.sharpSlider.doubleValue = self.engine.sharpness;
    self.darkSwitch.state = systemIsDark() ? NSControlStateValueOn : NSControlStateValueOff;
    // The DDC switch shows the value it CONTROLS (useDDC). If a monitor profile
    // forces it, the switch is on but disabled, and the label says why.
    BOOL forced = [self.engine ddcForcedByProfile];
    self.ddcSwitch.state = (self.engine.useDDC || forced) ? NSControlStateValueOn : NSControlStateValueOff;
    self.ddcSwitch.enabled = !forced;
    self.ddcLabel.stringValue = forced ? NSLocalizedString(@"Hardware brightness (DDC) · profile", nil)
                                       : NSLocalizedString(@"Hardware brightness (DDC)", nil);
    if (@available(macOS 13.0, *)) {
        self.loginSwitch.state = ([SMAppService mainAppService].status == SMAppServiceStatusEnabled)
            ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [self.sensPopup selectItemWithTitle:[NSString stringWithFormat:@"%d", self.engine.steps]];
    if ([self.engine autoLocationMissing])
        self.infoLabel.stringValue = NSLocalizedString(@"No location: allow Location access for Dawn/dusk.", nil);
    else
        self.infoLabel.stringValue = [NSString stringWithFormat:NSLocalizedString(@"External displays: %d%@", nil),
            [self.engine externalDisplayCount], [self.engine ddcActive] ? NSLocalizedString(@" · DDC", nil) : NSLocalizedString(@" · gamma", nil)];
    if (self.tapActive) {
        self.keyButton.title = NSLocalizedString(@"⌨︎ Brightness keys: active", nil);
        self.keyButton.enabled = NO;
    } else {
        self.keyButton.title = NSLocalizedString(@"⌨︎ Grant Accessibility permission…", nil);
        self.keyButton.enabled = YES;
    }
    [self relayout];   // height follows the controls that are available
}

// HUD: a small panel that appears when the brightness keys change the value
// (the only other feedback was the menu-bar text, invisible in fullscreen).
- (void)engineDidNudgeBrightness:(double)effective {
    [self showHUD:(int)lround(effective)];
}

#define HUD_W 200
#define HUD_TRACK 152

- (void)showHUD:(int)value {
    if (value < 0) value = 0; if (value > 100) value = 100;
    if (!self.hud) {
        NSRect r = NSMakeRect(0, 0, HUD_W, 64);
        self.hud = [[NSPanel alloc] initWithContentRect:r
            styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
            backing:NSBackingStoreBuffered defer:NO];
        self.hud.level = NSScreenSaverWindowLevel;
        self.hud.opaque = NO;
        self.hud.backgroundColor = NSColor.clearColor;
        self.hud.ignoresMouseEvents = YES;
        self.hud.hasShadow = YES;
        self.hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
            NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;

        NSVisualEffectView *fx = [[NSVisualEffectView alloc] initWithFrame:r];
        fx.material = NSVisualEffectMaterialHUDWindow;
        fx.state = NSVisualEffectStateActive;
        fx.wantsLayer = YES;
        fx.layer.cornerRadius = 14;
        fx.layer.masksToBounds = YES;
        self.hud.contentView = fx;

        self.hudLabel = [NSTextField labelWithString:@"☀ 0%"];
        self.hudLabel.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
        self.hudLabel.alignment = NSTextAlignmentCenter;
        self.hudLabel.frame = NSMakeRect(0, 34, HUD_W, 22);
        [fx addSubview:self.hudLabel];

        NSView *track = [[NSView alloc] initWithFrame:NSMakeRect((HUD_W - HUD_TRACK) / 2, 22, HUD_TRACK, 6)];
        track.wantsLayer = YES;
        track.layer.backgroundColor = [NSColor.secondaryLabelColor colorWithAlphaComponent:0.3].CGColor;
        track.layer.cornerRadius = 3;
        [fx addSubview:track];

        self.hudBar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, HUD_TRACK / 2, 6)];
        self.hudBar.wantsLayer = YES;
        self.hudBar.layer.backgroundColor = NSColor.labelColor.CGColor;
        self.hudBar.layer.cornerRadius = 3;
        [track addSubview:self.hudBar];
    }
    self.hudLabel.stringValue = [NSString stringWithFormat:@"☀ %d%%", value];
    self.hudBar.frame = NSMakeRect(0, 0, HUD_TRACK * value / 100.0, 6);

    // bottom center of the active screen
    NSScreen *scr = [NSScreen mainScreen] ?: [NSScreen screens].firstObject;
    NSRect sf = scr.frame, hf = self.hud.frame;
    [self.hud setFrameOrigin:NSMakePoint(NSMidX(sf) - hf.size.width / 2, sf.origin.y + 120)];
    [self.hud orderFrontRegardless];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideHUD) object:nil];
    [self performSelector:@selector(hideHUD) withObject:nil afterDelay:1.0];
}

- (void)hideHUD { [self.hud orderOut:nil]; }

- (void)brightChanged:(NSSlider *)s { [self.engine setBrightnessValue:s.doubleValue]; }
- (void)warmthChanged:(NSSlider *)s { [self.engine setWarmthValue:s.doubleValue]; }
- (void)contrastChanged:(NSSlider *)s { [self.engine setContrastValue:s.doubleValue]; }
- (void)sharpChanged:(NSSlider *)s { [self.engine setSharpnessValue:s.doubleValue]; }
- (void)sensChanged:(NSPopUpButton *)p { [self.engine setStepsValue:p.titleOfSelectedItem.intValue]; }
- (void)toggleDDC:(NSSwitch *)sw { [self.engine setUseDDCValue:(sw.state == NSControlStateValueOn)]; }

- (void)toggleLogin:(NSSwitch *)sw {
    if (@available(macOS 13.0, *)) {
        BOOL want = (sw.state == NSControlStateValueOn);
        sw.enabled = NO;   // register/unregister are synchronous XPC: keep them off the main thread
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            SMAppService *svc = [SMAppService mainAppService];
            NSError *err = nil;
            if (want) [svc registerAndReturnError:&err];
            else      [svc unregisterAndReturnError:&err];
            SMAppServiceStatus status = svc.status;
            dispatch_async(dispatch_get_main_queue(), ^{
                sw.enabled = YES;
                [self engineDidChange];   // realign the switch with the real status
                if (status == SMAppServiceStatusRequiresApproval) {
                    self.infoLabel.stringValue = NSLocalizedString(@"Approve BrightSync in System Settings › Login Items.", nil);
                    [SMAppService openSystemSettingsLoginItems];
                } else if (err) {
                    self.infoLabel.stringValue = NSLocalizedString(@"Launch at login failed.", nil);
                }
            });
        });
    }
}
- (void)toggleSettings:(id)sender { self.settingsExpanded = !self.settingsExpanded; [self relayout]; }
- (void)autoChanged:(NSPopUpButton *)p { [self.engine setAutoWarmthModeValue:(int)p.indexOfSelectedItem]; }
- (void)hoursChanged:(id)sender {
    [self.engine setWarmHoursStart:(int)self.startPopup.indexOfSelectedItem
                               end:(int)self.endPopup.indexOfSelectedItem];
}
- (void)nightChanged:(NSPopUpButton *)p {
    double k[] = {3500, 4000, 4500, 5000};
    [self.engine setNightKelvinValue:k[p.indexOfSelectedItem]];
}
- (void)autoBrChanged:(NSPopUpButton *)p { [self.engine setAutoBrightnessModeValue:(int)p.indexOfSelectedItem]; }
- (void)nightBrChanged:(NSPopUpButton *)p {
    double v[] = {10, 20, 30, 40, 50};
    [self.engine setNightBrightnessValue:v[p.indexOfSelectedItem]];
}

- (void)presetClicked:(NSButton *)b {
    if (b.tag < 0 || b.tag >= BS_PRESET_COUNT) return;
    BSPreset p = kPresets[b.tag];
    [self.engine applyPresetBrightness:p.b contrast:p.c sharpness:p.s
                                warmth:[BSEngine warmthForKelvin:p.kelvin]];
}

- (void)toggleDark:(NSSwitch *)sw {
    BOOL on = (sw.state == NSControlStateValueOn);
    NSString *src = [NSString stringWithFormat:
        @"tell application \"System Events\" to tell appearance preferences to set dark mode to %@",
        on ? @"true" : @"false"];
    // The Apple event is slow and, the first time, shows the Automation (TCC)
    // prompt: on the main thread it BLOCKS the system keyboard until the user
    // answers. Run it through osascript in the BACKGROUND (the permission stays
    // attributed to BrightSync).
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *t = [[NSTask alloc] init];
        t.launchPath = @"/usr/bin/osascript";
        t.arguments = @[@"-e", src];
        int status = -1;
        @try { [t launch]; [t waitUntilExit]; status = t.terminationStatus; }
        @catch (__unused NSException *e) { status = -1; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (status != 0) {   // permission denied or another error: realign the switch with the real state
                sw.state = systemIsDark() ? NSControlStateValueOn : NSControlStateValueOff;
                self.infoLabel.stringValue = NSLocalizedString(@"Dark mode: grant Automation in System Settings.", nil);
            }
        });
    });
}

- (void)openAX:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)restore:(id)sender { [self.engine restore]; }
- (void)quit:(id)sender { [NSApp terminate:nil]; }

@end
