// Tecla retroiluminada de mesa de realización: carcasa hundida en el panel, tapa de plástico translúcido
// que se enciende con su color (apagada, a media luz o encendida del todo) y rótulo en mayúsculas.
// Se usa en la botonera y en cualquier otro sitio de la interfaz que quiera el mismo aspecto.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// Colores de la familia Boig (los de un switcher: programa, previo, utilidades, reproductores, marca).
NSColor *BCLitRed(void);      // programa / parar
NSColor *BCLitGreen(void);    // previo / reproducir
NSColor *BCLitBlue(void);     // utilidades
NSColor *BCLitAmber(void);    // reproductores / escucha previa
NSColor *BCLitYellow(void);   // marca Boig (#F6FF00)
NSColor *BCLitWhite(void);

// Dibuja la tecla en r (coordenadas de la vista). lit: 0 apagada · ~0.35 a media luz · 1 encendida.
// Devuelve el rectángulo de la tapa (para colocar el rótulo o barras de progreso encima).
NSRect BCLitKeyDraw(NSRect r, NSColor *color, CGFloat lit, BOOL pressed, BOOL flipped);
// Rótulo centrado en la tapa: oscuro sobre tecla encendida, claro sobre apagada (como las teclas reales).
void BCLitKeyLabel(NSRect cap, NSString *text, NSColor *color, CGFloat lit, CGFloat fontSize, BOOL flipped);
// Fuente de rótulo de tecla (condensada y gruesa).
NSFont *BCLitFont(CGFloat size);

// Botón listo para usar con ese aspecto. Si es de tipo conmutador (PushOnPushOff), se enciende al estar activo.
@interface BCLitButton : NSButton
@property (nonatomic, strong) NSColor *litColor;
@property (nonatomic) CGFloat litLevel;        // nivel cuando no está activo (0 apagada, 0.3 a media luz)
@property (nonatomic) BOOL forceLit;           // encendida aunque no sea conmutador (p. ej. «reproduciendo»)
@property (nonatomic) BOOL blink;              // parpadea mientras está encendida
@property (nonatomic) CGFloat fontSize;
+ (instancetype)keyWithTitle:(NSString *)title color:(NSColor *)color target:(nullable id)target action:(nullable SEL)action;
@end

NS_ASSUME_NONNULL_END
