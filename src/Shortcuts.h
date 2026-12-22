#import <Cocoa/Cocoa.h>
NSArray<NSString *> *BCMarkerActions(void);
NSDictionary *BCDefaultKeys(void);
NSString *BCShortcut(NSString *text);
NSString *BCEventShortcut(NSEvent *event);
NSArray<NSString *> *BCKeyboardActions(void);
NSDictionary *BCMigrateKeys(NSDictionary *keys);
NSString *BCShortcutLabel(NSString *key);
