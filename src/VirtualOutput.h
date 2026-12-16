#import <Foundation/Foundation.h>

void BCRegisterVirtualOutput(void);

@interface BCVirtualOutput : NSObject
@property(nonatomic, readonly) NSString *cameraName;
@property(nonatomic, readonly) NSString *audioName;
+ (NSArray<NSDictionary *> *)cameras;
+ (NSArray<NSDictionary *> *)audioDestinations;
- (BOOL)startCamera:(NSDictionary *)device error:(NSString **)error;
@property(nonatomic, readonly) BOOL microphonePending;
- (void)startMicrophoneWithCompletion:(void (^)(NSString *error))completion;
- (BOOL)startAudio:(NSDictionary *)device error:(NSString **)error;
- (void)stopCamera;
- (void)stopAudio;
@end
