#import <Cocoa/Cocoa.h>

@interface BCRecordingRescue : NSObject
+ (void)scan;
+ (NSString *)begin:(NSArray<NSString *> *)files blocks:(BOOL)blocks;
+ (void)finish:(NSString *)ticket failed:(BOOL)failed;
+ (void)interrupt;
+ (NSString *)notice;
+ (void)show;
@end
