#import <Foundation/Foundation.h>
#include <obs.h>
void BCRegisterSoloMonitor(void);
@interface BCSoloMonitor : NSObject
- (instancetype)initWithSource:(obs_source_t *)source gain:(float)gain;
- (void)discardBacklog;
- (void)setGain:(float)gain;
@property(nonatomic,readonly) obs_source_t *monitorSource;
@end
// Escucha de una mezcla completa (Master o bus A–E) por los auriculares de la mesa.
@interface BCBusMonitor : NSObject
- (nullable instancetype)initWithMix:(NSUInteger)mix gain:(float)gain;
- (void)discardBacklog;
- (void)setGain:(float)gain;
@end
