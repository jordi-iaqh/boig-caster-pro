#import <Foundation/Foundation.h>
#include <obs.h>

// Private PCM clock for one ISO. A missing source produces timestamped silence.
@interface MRISOAudio : NSObject
- (instancetype)initWithSource:(obs_source_t *)source name:(NSString *)name;
@property (nonatomic, readonly) audio_t *output;
@end
