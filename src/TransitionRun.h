#import <Foundation/Foundation.h>
#include <obs.h>

// Una ejecución posee exclusivamente sus escenas temporales o su clip.
@interface MRTransitionRun : NSObject
- (BOOL)mergeFrom:(obs_scene_t *)from to:(obs_scene_t *)to transition:(obs_source_t *)transition duration:(uint32_t)ms;
- (BOOL)stinger:(NSString *)path to:(obs_source_t *)target transition:(obs_source_t *)transition
         overlay:(obs_source_t *)overlay duration:(uint32_t)ms cut:(uint32_t)cut;
@property (nonatomic, copy) void (^finished)(void);
- (void)finish;
@end
