#import <Cocoa/Cocoa.h>

@interface BCPodcast : NSObject
+ (void)show;
+ (void)tick:(double)now;
+ (BOOL)automatic;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
+ (int)quickTest;
#endif
@end
