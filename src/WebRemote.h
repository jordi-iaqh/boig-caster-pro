#import <Foundation/Foundation.h>

@interface BCWebRemote : NSObject
+ (instancetype)shared;
+ (NSArray<NSDictionary *> *)interfaces;
@property(nonatomic,copy) NSDictionary *(^snapshot)(void);
@property(nonatomic,copy) BOOL (^command)(NSDictionary *);
@property(nonatomic,readonly) NSString *address;
@property(nonatomic,readonly) NSString *status;
@property(nonatomic,readonly) NSString *invitation;
- (void)configure:(NSDictionary *)settings;
- (void)rotateKey;
@end
