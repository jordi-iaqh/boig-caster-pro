#import <Foundation/Foundation.h>
#include <obs.h>

// Main thread only. Samples existing counters, never touches output settings.
@interface BCEncoderWatch : NSObject
@property(nonatomic,readonly) NSInteger level;
@property(nonatomic,readonly) NSString *message;
@property(nonatomic,readonly) NSString *advice;
- (void)beginFrame:(uint32_t)frames late:(uint32_t)late fps:(double)fps time:(double)now;
- (void)observe:(obs_encoder_t *)encoder group:(NSString *)group;
- (void)finish;
#ifdef BC_STRESS_TEST
+ (BOOL)selfTest;
#endif
@end
