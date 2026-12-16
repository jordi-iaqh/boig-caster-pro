#import <Cocoa/Cocoa.h>
// Recuadro de color que se puede cambiar todas las veces que quieras: cada clic abre la paleta de macOS
// y la deja enlazada a este recuadro (no depende de la «activación» de NSColorWell, que se perdía tras el primer color).
@interface BCColorWell : NSColorWell
@end
