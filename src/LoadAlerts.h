#import <Foundation/Foundation.h>

// Main-thread snapshot from existing monitors. No polling, output controls or preferences.
typedef struct {
    double now,cpu,appCPU,gpu,freeGB,reserve;
    BOOL failed,stalled,hot,memory,render,multi,active;
    NSInteger drops,encoder;
    NSUInteger generation;
} BCLoadSample;

@interface BCLoadAlerts : NSObject
+ (instancetype)shared;
@property(nonatomic,readonly) NSString *first;
@property(nonatomic,readonly) NSString *details;
@property(nonatomic,readonly) BOOL critical;
- (void)update:(BCLoadSample)s encoder:(NSString *)message advice:(NSString *)advice;
@end
