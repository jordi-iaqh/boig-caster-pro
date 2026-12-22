#import "BCLanguage.h"
static NSString *const preference = @"BCProInterfaceLanguage";
NSString *BCLanguageCode(NSString *choice, NSString *preferred) {
    if ([choice isEqual:@"es"] || [choice isEqual:@"en"]) return choice;
    NSString *lang = [preferred.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]].firstObject;
    return [lang isEqual:@"es"] ? @"es" : @"en";
}
BOOL BCUsesEnglish(void) {
    static dispatch_once_t once;
    static BOOL english;
    dispatch_once(&once, ^{
        NSProcessInfo *proc = NSProcessInfo.processInfo;
        if ([proc.arguments containsObject:@"--solo-dj"] || proc.environment[@"BC_SOLO_DJ"] ||
            [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BCSoloDJ"] boolValue]) return;
        english = [BCLanguageCode([NSUserDefaults.standardUserDefaults stringForKey:preference],NSLocale.preferredLanguages.firstObject) isEqual:@"en"];
    });
    return english;
}
NSString *BCTr(NSString *source) {
    if (!BCUsesEnglish() || !source.length) return source;
    static NSDictionary *catalog;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"ProEnglish" withExtension:@"json"];
        NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
        if (data) catalog = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    });
    return catalog[source] ?: source;
}
@interface BCProLanguagePicker : NSObject
@end
@implementation BCProLanguagePicker
- (void)choose:(NSMenuItem *)item {
    [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:preference];
    for (NSMenuItem *other in item.menu.itemArray) other.state = other == item ? NSControlStateValueOn : NSControlStateValueOff;
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"Idioma / Language");
    a.informativeText = BCUsesEnglish() ? @"The change will take effect the next time you open Boig Caster Pro." : @"El cambio se aplicará al volver a abrir Boig Caster Pro.";
    [a runModal];
}
@end
NSMenuItem *BCLanguageMenu(void) {
    static BCProLanguagePicker *picker;
    if (!picker) picker = [BCProLanguagePicker new];
    NSMenuItem *root = [[NSMenuItem alloc] initWithTitle:BCTr(@"Idioma / Language") action:nil keyEquivalent:@""];
    root.submenu = [[NSMenu alloc] initWithTitle:root.title];
    NSString *current = [NSUserDefaults.standardUserDefaults stringForKey:preference] ?: @"auto";
    for (NSArray *pair in @[@[@"auto",BCTr(@"Automático / System")],@[@"es",@"Español"],@[@"en",@"English"]]) {
        NSMenuItem *i = [root.submenu addItemWithTitle:pair[1] action:@selector(choose:) keyEquivalent:@""];
        i.representedObject = pair[0]; i.target = picker;
        i.state = [current isEqual:pair[0]] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return root;
}

void BCLocalizeOptions(NSPopUpButton *popup) {
    for (NSMenuItem *item in popup.itemArray) {
        if (item.representedObject) continue;
        item.representedObject = item.title;
        item.title = BCTr(item.title);
    }
}
NSString *BCActionTitle(NSString *identifier) {
    if (!BCUsesEnglish() || !identifier.length) return identifier;
    NSString *label = BCTr(identifier);
    if (![label isEqual:identifier]) return label;
    for (NSString *pattern in @[@"Entrada %d a Preview",@"Entrada %d a Programa",@"Audio entrada %d",@"Master entrada %d"]) {
        NSString *prefix = [pattern componentsSeparatedByString:@"%d"].firstObject;
        if (![identifier hasPrefix:prefix]) continue;
        int n = [identifier substringFromIndex:prefix.length].intValue;
        if ([[NSString stringWithFormat:pattern,n] isEqual:identifier])
            return [NSString stringWithFormat:BCTr(pattern),n];
    }
    for (NSString *prefix in @[@"A · ", @"B · ", @"Elegida · ", @"Botón "])
        if ([identifier hasPrefix:prefix])
            return [( [prefix isEqual:@"Elegida · "] ? @"Selected · " : BCTr(prefix)) stringByAppendingString:BCTr([identifier substringFromIndex:prefix.length])];
    return identifier;
}
