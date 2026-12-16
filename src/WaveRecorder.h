#import <Foundation/Foundation.h>
#include <media-io/audio-io.h>

@interface BCWaveRecorder : NSObject
@property(atomic,readonly) BOOL failed;
- (instancetype)initWithAudio:(audio_t *)audio mix:(size_t)mix path:(NSString *)path segmentSeconds:(NSUInteger)seconds;
- (BOOL)start;
- (void)stop;
@end
