#import <Foundation/Foundation.h>
#include <obs.h>
NSUInteger BCBlockSeconds(NSUInteger seconds);
void BCRegisterFileWriters(void);
NSArray<NSNumber *> *BCBlockMinutes(void);
NSString *BCSequenceStart(NSString *singlePath, NSUInteger seconds);
NSString *BCSequencePart(NSString *firstPath, NSUInteger number);
obs_output_t *BCCreateFileOutput(NSString *path, NSUInteger seconds, const char *name);
