#import "Engine.h"

void BCRegisterChannelMatrix(void);
NSUInteger BCChannelMask(obs_source_t *source);
BOOL BCSetChannelMask(obs_source_t *source, NSUInteger mask);

@interface BCAudioMatrix : NSWindowController
- (void)refresh;
@end
