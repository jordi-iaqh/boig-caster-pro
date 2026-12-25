#import <Foundation/Foundation.h>

// Only pass the verified certificate bound to this Mac. The offer outlives the trial.
static inline NSString *BCTrialOfferURL(NSDictionary *certificate, BOOL english, NSString *organic)
{
    NSString *slug = certificate[@"embajador"];
    if ([certificate[@"prueba"] doubleValue] <= 0 || ![slug isKindOfClass:NSString.class] ||
        slug.length < 3 || slug.length > 24 ||
        [slug rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789"].invertedSet].location != NSNotFound)
        return organic;
    return [NSString stringWithFormat:@"https://go.iahoraquehago.com/pro-embajadores/licencia?am_id=%@&utm_source=embajador%@", slug, english ? @"&lang=en" : @""];
}
