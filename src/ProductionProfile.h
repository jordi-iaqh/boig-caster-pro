#import <Foundation/Foundation.h>

@class MREngine;
@interface BCProductionProfile : NSObject
+ (NSDictionary *)snapshot:(MREngine *)engine;
+ (NSDictionary *)defaults;
+ (BOOL)apply:(NSDictionary *)profile engine:(MREngine *)engine error:(NSString **)error;
@end
