#import <Cocoa/Cocoa.h>
#include <obs.h>

// One timeline per start command. Joint Program + ISO share a single origin.
@interface BCRecordingJournal : NSObject
+ (instancetype)begin:(NSArray<NSString *> *)firstFiles blocks:(BOOL)blocks reference:(obs_output_t *)reference;
- (void)cancel;
- (void)finishWithDrops:(NSUInteger)drops failed:(BOOL)failed;
+ (BOOL)mark:(NSUInteger)kind seconds:(NSUInteger)seconds note:(NSString *)note;
+ (BOOL)markAction:(NSString *)action;
+ (BOOL)active;
+ (void)show;
+ (void)waitForReports;
+ (NSString *)status;
@end
