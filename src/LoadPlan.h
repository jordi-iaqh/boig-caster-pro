#import "Engine.h"

typedef NS_ENUM(NSInteger, BCLoadTarget) { BCLoadStream, BCLoadRecording, BCLoadMulti, BCLoadPreview };
@interface BCLoadPlan : NSObject
@property(nonatomic,readonly) BOOL risk;
@property(nonatomic,readonly) NSString *recommended;
@property(nonatomic,readonly) NSString *detail;
@property(nonatomic,readonly) NSString *advice;
+ (NSString *)machine;
+ (instancetype)forEngine:(MREngine *)engine target:(BCLoadTarget)target stream:(NSDictionary *)settings;
- (NSDictionary *)resolve:(NSDictionary *)settings;
#ifdef BC_STRESS_TEST
+ (BOOL)selfTest;
#endif
@end
