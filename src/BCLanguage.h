#import <Cocoa/Cocoa.h>
NSString *BCLanguageCode(NSString *choice, NSString *preferred);
BOOL BCUsesEnglish(void);
NSString *BCTr(NSString *source) NS_FORMAT_ARGUMENT(1);
NSMenuItem *BCLanguageMenu(void);
