#import <Cocoa/Cocoa.h>
// «Tablet, móvil u otro ordenador…»: enciende la página de la mesa y muestra un QR para ver y otro con mando.
@interface BCRemotePanel : NSObject <NSWindowDelegate>
+ (instancetype)shared;
- (void)show;
@end
