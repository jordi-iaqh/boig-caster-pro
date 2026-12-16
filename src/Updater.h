#import <Cocoa/Cocoa.h>

// «Buscar actualizaciones»: pregunta al servidor de licencias qué versión hay publicada (/api/version).
// No instala nada: el botón Descargar abre la página personal del cliente (/actualizar?l=LICENCIA)
// con la última versión. Al abrir la app avisa una sola vez por versión; nunca durante una emisión.
@interface BCUpdater : NSObject
+ (instancetype)shared;
@property (nonatomic, weak) NSMenuItem *menuItem;   // «Buscar actualizaciones…» → «⬆︎ Actualizar a la versión X…»
@property (nonatomic, readonly) NSString *available; // versión nueva, si la hay
- (void)start;
- (void)checkNow;
+ (BOOL)version:(NSString *)a isNewerThan:(NSString *)b;
@end
