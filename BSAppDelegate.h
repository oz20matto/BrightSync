// BSAppDelegate — menu-bar UI: a sun icon and a translucent popover with
// sliders, an appearance switch, and settings. Owns the engine and the event tap.

#import <Cocoa/Cocoa.h>
#import "BSEngine.h"

@interface BSAppDelegate : NSObject <NSApplicationDelegate, BSEngineDelegate>
@end
