#import <Cocoa/Cocoa.h>
@class MREngine, BCRecovery;
@interface BCStudioCheck : NSWindowController <NSWindowDelegate>
- (instancetype)initWithEngine:(MREngine *)engine recovery:(BCRecovery *)recovery;
// Non-intrusive checks used by the switcher even when the panel is closed.
+ (NSString *)sourceWarning:(MREngine *)engine;
- (void)showCheck;
- (void)finish;
@end
