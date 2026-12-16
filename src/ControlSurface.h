#import <Foundation/Foundation.h>

@interface BCControlSurface : NSObject
@property(nonatomic,copy) void (^perform)(NSString *);
@property(nonatomic,readonly) NSString *status;
+ (NSArray<NSString *> *)actions;
+ (NSArray<NSDictionary *> *)sources;
- (void)configure:(NSDictionary *)settings;
- (void)sendFeedback:(NSDictionary<NSString *,NSNumber *> *)states;
@end
