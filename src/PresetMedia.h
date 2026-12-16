#import <Foundation/Foundation.h>

@interface BCPresetMedia : NSObject
// Called off the main thread once the engine has written its snapshot into staging.
+ (BOOL)packageAt:(NSURL *)staging destination:(NSURL *)destination error:(NSError **)error;
// Resolves only media references written by this exporter. Ordinary presets pass through.
+ (NSDictionary *)relativeIfNeeded:(NSDictionary *)preset directory:(NSString *)directory;
+ (NSDictionary *)resolve:(NSDictionary *)preset directory:(NSString *)directory;
@end
