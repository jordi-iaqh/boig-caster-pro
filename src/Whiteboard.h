// Pizarra y control directo de una entrada en su ventana grande (⤢).
// · Navegar: en entradas web, el ratón (clic, arrastre, rueda) y el teclado van a la página, aunque la entrada
//   esté en Previo o en Programa.
// · Dibujar: lápiz, rotulador, resaltador, líneas, flechas, rectángulos, círculos, texto, emojis y símbolos en
//   cualquier color, sobre cualquier entrada. Lo dibujado es una capa transparente de la propia entrada, así que
//   sale en Previo, en Programa, en la grabación y en la emisión.
#import <Cocoa/Cocoa.h>
#import "Engine.h"

NS_ASSUME_NONNULL_BEGIN

void BCRegisterWhiteboard(void);

@interface BCWhiteboard : NSObject
+ (BOOL)canNavigate:(MRInput *)input;
// Puntero y lupa que ve el público (u en 0…1 del lienzo de la entrada).
+ (void)pointer:(MRInput *)input at:(NSPoint)u inside:(BOOL)inside;
+ (void)setPointerStyle:(NSInteger)style zoom:(double)zoom forInput:(MRInput *)input;   // entrada web o composición con una capa web
// Abre (o trae al frente) la ventana grande de la entrada, con pizarra y, si es web, control del navegador.
+ (void)showForInput:(MRInput *)input near:(nullable NSWindow *)parent;
// YES si la entrada tiene algo dibujado.
+ (BOOL)hasDrawing:(MRInput *)input;
// Borra lo dibujado en la entrada.
+ (void)clearInput:(MRInput *)input;
@end

NS_ASSUME_NONNULL_END
