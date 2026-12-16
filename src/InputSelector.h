#import "Engine.h"

@interface MRInputSelector : NSWindowController
- (instancetype)initWithEngine:(MREngine *)engine added:(void (^)(MRInput *))added;
- (void)presentFor:(NSWindow *)parent;
/// Si se asigna, el selector cambia la fuente de esta entrada en lugar de crear otra.
@property (nonatomic, weak) MRInput *replacing;
@end
