#import <Cocoa/Cocoa.h>
NSString *BCLanguageCode(NSString *choice, NSString *preferred);
BOOL BCUsesEnglish(void);
NSString *BCTr(NSString *source) NS_FORMAT_ARGUMENT(1);
NSMenuItem *BCLanguageMenu(void);
// Only for built-in option lists. Preserve each original value for persistence.
void BCLocalizeOptions(NSPopUpButton *popup);
NSString *BCActionTitle(NSString *identifier);
