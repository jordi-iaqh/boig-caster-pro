#import <Cocoa/Cocoa.h>
NSDictionary *BCDefaultKeys(void);
NSString *BCShortcut(NSString *text);
NSString *BCEventShortcut(NSEvent *event);
NSArray<NSString *> *BCKeyboardActions(void);
NSDictionary *BCMigrateKeys(NSDictionary *keys);
NSString *BCShortcutLabel(NSString *key);
