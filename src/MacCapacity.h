#import "Engine.h"
@interface BCCapacityProbe : NSObject
@property(atomic) BOOL cancelled;
@property(atomic,copy) NSString *progress;
@property(nonatomic,readonly) NSInteger passed;
@property(nonatomic,readonly) double fps;
@property(nonatomic,readonly) int height;
@property(nonatomic,readonly) BOOL cleaned;
- (void)runIn:(NSString *)dir height:(int)height fps:(double)fps;
@end
@interface BCMacCapacity : NSView
- (instancetype)initWithEngine:(MREngine *)engine;
- (void)refreshSpeed:(double)speed lag:(double)lag busy:(BOOL)busy;
- (void)stop;
- (void)finish;
- (void)toggleTest;
@property(nonatomic,readonly) BOOL running;
@property(nonatomic,readonly) NSInteger passed;
@property(nonatomic,readonly) BOOL cleaned;
@end
