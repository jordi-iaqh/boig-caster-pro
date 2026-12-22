#import <Foundation/Foundation.h>
#include <obs.h>

NSDictionary *MRReadOutputSettings(NSString *name);
BOOL MRWriteOutputSettings(NSString *name, NSDictionary *settings);

typedef NS_ENUM(NSInteger, MRStreamPhase) { MRIdle, MRConnecting, MRLive, MRReconnecting, MRStopping, MRFailed };

@class BCEncoderWatch;
@interface MRStreamOutput : NSObject
- (instancetype)initWithNumber:(NSInteger)number;
@property (nonatomic, readonly) NSInteger number;
@property (nonatomic, readonly) NSString *activeEncoder;
@property (nonatomic, readonly) NSInteger activeHeight;
@property (atomic, readonly) MRStreamPhase phase;
@property (nonatomic, readonly) BOOL busy;
@property (nonatomic, readonly) NSInteger elapsed;
@property (nonatomic, readonly) NSInteger dropped;
@property (nonatomic, readonly) NSDictionary *settings;
+ (NSDictionary *)defaultSettings;
+ (NSDictionary *)canonicalSettings:(NSDictionary *)values;
+ (BOOL)validAdvanced:(NSDictionary *)settings;
- (BOOL)saveSettings:(NSDictionary *)settings;
+ (NSString *)platformServer:(NSString *)provider;
- (BOOL)startOn:(video_t *)video server:(NSString *)server key:(NSString *)key settings:(NSDictionary *)settings error:(NSString **)err;
- (void)observeEncoding:(BCEncoderWatch *)watch recording:(BOOL)recording;
- (void)stop;
- (void)close;
@end
