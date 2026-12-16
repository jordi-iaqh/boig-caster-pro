#import <Cocoa/Cocoa.h>

@interface MRTransitionEditor : NSViewController
@property (nonatomic, copy) void (^mapKey)(void);
- (instancetype)initWithSlot:(NSString *)slot;
@property (nonatomic, copy) void (^closeEditor)(void);
@end
