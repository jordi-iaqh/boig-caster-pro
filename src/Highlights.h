#import <Cocoa/Cocoa.h>

@interface BCHighlights : NSObject
+ (void)present:(NSString *)report automatic:(BOOL)automatic live:(BOOL (^)(void))live;
+ (void)interrupt;
+ (NSDictionary *)shorts:(NSString *)tool args:(NSDictionary *)args;
@end
