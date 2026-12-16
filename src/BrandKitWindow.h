// Ventana «Kit de marca»: lista de kits, identidad, colores, tipografías, logotipos y estilo, con una hoja de
// marca en vivo. Desde aquí se elige la marca activa y se crean los rótulos de marca.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCBrandKitWindow : NSWindowController <NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
+ (instancetype)shared;
- (void)show;
- (void)selectKitId:(nullable NSString *)kitId;
// Paleta sacada de una imagen (logotipo): hasta 3 colores #RRGGBB con matiz, del más presente al menos.
+ (NSArray<NSString *> *)paletteFromImageAtPath:(NSString *)path;
@end

NS_ASSUME_NONNULL_END
