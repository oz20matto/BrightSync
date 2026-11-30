// BSEventTap — catches the keyboard brightness keys and forwards them
// to the engine, so the key travel drives the external displays.
// - brightness media keys (Apple): CGEventTap; requires Accessibility permission;
// - F14/F15 (PC/Logitech keyboards): global hotkeys, registered at init,
//   which keep working with secure input on and need no permission.

#import <Foundation/Foundation.h>
@class BSEngine;

@interface BSEventTap : NSObject

- (instancetype)initWithEngine:(BSEngine *)engine;

// Install the event tap. Returns YES when it is active (requires AXIsProcessTrusted).
- (BOOL)install;

@property (readonly) BOOL active;

@end
