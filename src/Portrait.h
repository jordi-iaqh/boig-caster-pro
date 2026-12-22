#import "Engine.h"
NSArray *BCRates(void);
NSArray *BCRateNames(void);
NSArray *BCProfiles(void);
NSArray *BCProfileNames(void);
NSArray *BCModes(void);
NSDictionary *BCIsoOptions(NSDictionary *raw);
BOOL BCVerticalInput(MRInput *input);
obs_source_t *BCPortraitSource(MRInput *input, NSDictionary *options);
NSDictionary *BCEditPortrait(MRInput *input, NSDictionary *options);
