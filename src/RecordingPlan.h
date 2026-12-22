#import "Engine.h"
NSArray *BCPlanNames(void);
NSArray *BCPlanRates(BOOL vertical);
NSString *BCPlanFormat(NSInteger index);
NSString *BCPlanProfile(NSInteger index);
NSInteger BCPlanIndex(NSString *format, NSNumber *rate, NSString *profile, NSNumber *vertical);
double BCFileGB(NSString *format, NSInteger kbps, int height, double fps);
NSDictionary *BCStoragePlan(MREngine *e);
NSString *BCStorageText(NSDictionary *plan,double freeGB,double reserve);

@interface BCUsageWindow : NSObject
@property(nonatomic,readonly) double gbHour;
@property(nonatomic,readonly) BOOL stalled;
- (void)sample:(NSArray<NSNumber *> *)bytes generation:(NSUInteger)generation time:(double)now;
- (NSString *)display:(double)freeGB reserve:(double)reserve expected:(double)expected;
@end

void BCRememberDriveProbe(NSString *path,double speed);
NSString *BCWriteWarning(MREngine *e,BOOL multi);
