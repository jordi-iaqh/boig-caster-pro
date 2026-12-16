#import <Foundation/Foundation.h>
#include <obs.h>
void BCRegisterSoloMonitor(void);
@interface BCSoloMonitor : NSObject
- (instancetype)initWithSource:(obs_source_t *)source gain:(float)gain;
- (void)setGain:(float)gain;
@property(nonatomic,readonly) obs_source_t *monitorSource;
@end
