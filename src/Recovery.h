#import "Engine.h"
@interface BCRecovery : NSObject
@property(nonatomic,readonly) NSString *status;
@property(nonatomic,readonly) BOOL failed;
@property(nonatomic,readonly) NSDictionary *layout;
- (instancetype)initWithEngine:(MREngine *)engine;
- (void)restore;
- (BOOL)saveLayout:(NSDictionary *)layout;
- (void)allowNewSession;
@end
