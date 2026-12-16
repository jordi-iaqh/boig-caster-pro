// Tema visual común de Boig Caster Pro (el de DJ Caster): fondo casi negro, tarjetas con borde fino y radio 12,
// títulos en letra de tecla amarillo Boig y teclas retroiluminadas (LitKey). Solo cambia el aspecto, nunca la lógica.
#import <Cocoa/Cocoa.h>
#import "LitKey.h"

NS_ASSUME_NONNULL_BEGIN

NSColor *BCThemeBg(void);        // #090A0D · fondo de ventana
NSColor *BCThemePanel(void);     // #0E0F12 · zonas hundidas, listas
NSColor *BCThemeCard(void);      // #111215 · tarjetas
NSColor *BCThemeBorder(void);    // #2A2C31 · borde de tarjeta
NSColor *BCThemeText(void);      // texto principal
NSColor *BCThemeDim(void);       // texto secundario

// Tarjeta: fondo, borde #2A2C31 y radio 12 (capa de la vista).
void BCThemeStyleCard(NSView *v);
// Título de sección: letra de tecla (condensada, gruesa) en amarillo Boig.
void BCThemeTitle(NSTextField *label, CGFloat size);
// Tecla retroiluminada lista para colocar (BCLitButton).
BCLitButton *BCThemeKey(NSString *title, NSColor *color, id _Nullable target, SEL _Nullable action);
// Aplica el tema a una ventana: apariencia oscura, fondo, listas, cajas y títulos de sección.
void BCThemeApplyWindow(NSWindow *w);
// Marca una ventana para que el tema automático no la toque (la mesa principal y DJ Caster ya van a mano).
void BCThemeSkipWindow(NSWindow *w);
// Menú con el aspecto de la mesa: cabeceras en letra de tecla y pilotos de color en iniciar/detener.
void BCThemeMenu(NSMenu *menu);
// Instala el tema para toda la app (llamar al arrancar).
void BCThemeInstall(void);

NS_ASSUME_NONNULL_END
