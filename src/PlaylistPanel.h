#import "Engine.h"
@interface BCPlaylistPanel : NSView
@property(nonatomic,copy) void (^changedInputs)(void);
@property(nonatomic,copy) void (^editInput)(MRInput *);
- (void)refresh;
@end
