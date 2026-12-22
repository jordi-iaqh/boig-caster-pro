#import <Foundation/Foundation.h>
#include <obs.h>

@interface BCWaveRecorder : NSObject
@property(nonatomic,readonly) NSString *firstPath;
@property(atomic,readonly) BOOL failed;
@property(nonatomic,readonly) uint64_t payloadBytes;
- (instancetype)initWithAudio:(audio_t *)audio mix:(size_t)mix path:(NSString *)path segmentSeconds:(NSUInteger)seconds;
- (void)synchronizeWith:(obs_output_t *)output;
- (BOOL)start;
- (void)stop;
@end
