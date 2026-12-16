// Navegador completo con el motor de Safari (WebKit): pestañas, atrás/adelante y sesiones guardadas.
// La página vive en un WKWebView de verdad; la fuente "bc_webkit" copia su imagen al vídeo.
#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>
#include <obs.h>

void BCRegisterWebKit(void);
BOOL BCWebKitIsSource(obs_source_t *source);

@interface BCWebHost : NSObject
+ (instancetype)hostFor:(obs_source_t *)source;   // nil si no es una fuente Safari
@property (nonatomic, readonly) NSArray<WKWebView *> *tabs;
@property (nonatomic, readonly) NSInteger active;
@property (nonatomic, readonly) WKWebView *current;
@property (nonatomic, copy) void (^onChange)(void);   // pestañas, título, URL o historial cambiados
@property (nonatomic) BOOL muted;                    // silencia el sonido de las páginas
- (void)load:(NSString *)url;
- (void)newTab:(NSString *)url;
- (void)selectTab:(NSInteger)index;
- (void)closeTab:(NSInteger)index;
- (void)goBack; - (void)goForward; - (void)reload;
// Mete la página en una vista de la ventana grande (ajustada a 16:9) para usarla con ratón y teclado; detach la devuelve.
- (void)attachTo:(NSView *)view;
// Igual, pero dentro de una composición: visible = parte que se ve de la capa y full = la página entera, ambas en 0…1 del lienzo.
- (void)attachTo:(NSView *)view visible:(NSRect)visible full:(NSRect)full;
- (void)detach;
@end
