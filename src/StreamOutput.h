#import <Foundation/Foundation.h>
#include <obs.h>

NSDictionary *MRReadOutputSettings(NSString *name);
BOOL MRWriteOutputSettings(NSString *name, NSDictionary *settings);

typedef NS_ENUM(NSInteger, MRStreamPhase) { MRIdle, MRConnecting, MRLive, MRReconnecting, MRStopping, MRFailed };

@interface MRStreamOutput : NSObject
- (instancetype)initWithNumber:(NSInteger)number;
@property (nonatomic, readonly) NSInteger number;
@property (atomic, readonly) MRStreamPhase phase;
@property (nonatomic, readonly) BOOL busy;
@property (nonatomic, readonly) NSInteger elapsed;
@property (nonatomic, readonly) NSInteger dropped;
@property (nonatomic, readonly) NSDictionary *settings;
+ (NSDictionary *)defaultSettings;
+ (BOOL)validAdvanced:(NSDictionary *)settings;
- (BOOL)saveSettings:(NSDictionary *)settings;
+ (NSString *)platformServer:(NSString *)provider;
- (BOOL)startOn:(video_t *)video server:(NSString *)server key:(NSString *)key settings:(NSDictionary *)settings error:(NSString **)err;
- (void)stop;
- (void)close;
@end
