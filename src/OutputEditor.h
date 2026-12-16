#import <Cocoa/Cocoa.h>

@interface MROutputEditor : NSWindowController
// 0..2 = destino, 3 = grabación.
- (instancetype)initWithIndex:(NSInteger)index;
+ (NSDictionary *)credentialsFor:(NSInteger)index provider:(NSString *)provider;
@end
