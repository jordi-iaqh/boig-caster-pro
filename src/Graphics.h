// Rótulos animados: rótulo inferior, cuenta atrás, reloj y rótulo deslizante.
#import <Foundation/Foundation.h>
#include <obs.h>

// Plantillas que acepta el ajuste "bcGraphic".
#define BCGraphicLower     @"lower"
#define BCGraphicCountdown @"countdown"
#define BCGraphicClock     @"clock"
#define BCGraphicTicker    @"ticker"

void BCRegisterGraphics(void);
// YES si la fuente es un rótulo animado.
BOOL BCIsGraphic(obs_source_t *source);
// Órdenes: start, pause, toggle, reset, next, prev, replay, reload.
void BCGraphicCommand(obs_source_t *source, NSString *command);
// mode, running (BOOL), remaining (s), row, rows.
NSDictionary *BCGraphicState(obs_source_t *source);
// Lee un CSV sencillo (comas o punto y coma, comillas dobles).
NSArray<NSArray<NSString *> *> *BCReadCSV(NSString *path);
void BCRegisterTextHD(void);   // texto simple que en 4K se rasteriza a resolución real
