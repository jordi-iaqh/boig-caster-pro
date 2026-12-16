// Diseñador de rótulos animados (motor propio, Motion.h).
// Galería con vista previa animada de las plantillas incluidas y de las propias, y editor básico:
// textos, tipografía, tamaño, colores del tema y posición. Guarda plantillas propias (.bctitle) en
// ~/Library/Application Support/Boig Caster Pro/Rotulos y crea o actualiza entradas Título de la mesa.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@class MRInput;

@interface BCTitleDesigner : NSWindowController <NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
+ (instancetype)shared;
// Galería: «Usar en la mesa» crea una entrada Título nueva.
- (void)showGallery;
// Galería filtrada por sección («Marca», «Inferiores»…), con miniaturas de las plantillas propias renovadas.
- (void)showGallerySection:(NSString *)section;
// Edita el rótulo de una entrada existente: «Aplicar a la entrada» la actualiza.
- (void)editInput:(MRInput *)input;
// Carpeta de plantillas propias.
+ (NSString *)userTemplatesDir;
- (void)debugDraftSelfTest:(nullable NSString *)outDir;

// Personas y datos: un mismo diseño con varias filas (nombre, cargo…). La entrada guarda todas las filas
// (bcMotionRows) y la que se ve (bcMotionRow).
+ (BOOL)isTitlerInput:(MRInput *)input;
// @{@"columns": @[…], @"rows": @[@[…], …]}, o nil si la entrada no tiene filas.
+ (nullable NSDictionary *)peopleForInput:(MRInput *)input;
+ (NSInteger)rowIndexForInput:(MRInput *)input;
// Pone esa fila en la entrada (sus textos) sin reiniciar la animación.
+ (void)selectRow:(NSInteger)row forInput:(MRInput *)input;
// Texto corto de una fila para listas: «Ana Gómez · Directora».
+ (NSString *)summaryOfRow:(NSArray *)row;
// Panel del clic derecho en la caja: lista de personas; al elegir una se aplica y la entrada pasa a Previo.
+ (void)showPeoplePickerForInput:(MRInput *)input inView:(NSView *)view at:(NSPoint)point more:(nullable void (^)(void))more;
@end

NS_ASSUME_NONNULL_END
