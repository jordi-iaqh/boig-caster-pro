// Composiciones: plantillas propias de encuadres (de 2 a 6 personas, huecos A–F) con varias tomas.
// Cada toma es una entrada de imagen (fondo dibujado por la app) con las capas 1–6 = A–F. Todas las tomas de una
// composición comparten la asignación de A–F, así que el Merge desliza cada cámara de una toma a otra.
#import <Cocoa/Cocoa.h>
#import "Engine.h"

NS_ASSUME_NONNULL_BEGIN

// Plantillas: @[@{@"id", @"name", @"about", @"slots": @(n), @"shots": @[@{@"name", @"boxes": @[@{@"slot":@"A", @"x",@"y",@"w",@"h"}]}]}].
NSArray<NSDictionary *> *BCCompositionTemplates(void);
NSDictionary *_Nullable BCCompositionTemplate(NSString *templateId);
NSArray<NSString *> *BCCompositionStyles(void);
NSArray<NSString *> *BCCompositionLetters(void);   // A … F
// Huecos: además de las entradas, cada pantalla del Mac se ofrece con valor negativo (-1, -2…).
// BCCompositionResolveSlot convierte ese valor en una entrada de captura de pantalla (la reutiliza si ya existe).
NSArray<NSDictionary *> *BCCompositionScreenChoices(void);   // [{name, value}]
NSInteger BCCompositionResolveSlot(NSInteger value);

// Miniatura de una toma con los huecos marcados con su letra (para la interfaz).
NSImage *BCCompositionThumbnail(NSString *templateId, NSUInteger shot, NSString *style, NSSize size);

// Datos de la composición de una entrada (id, template, shot, style, slots{A:número}, chroma[letras]) o nil.
NSDictionary *_Nullable BCCompositionInfo(MRInput *input);
// Tomas (entradas) de la misma composición, en orden de toma.
NSArray<MRInput *> *BCCompositionMembers(MRInput *input);

// Crea todas las tomas como entradas nuevas. slots: @{@"A": @(número de entrada)…}; chroma: letras con croma.
NSArray<MRInput *> *BCCompositionCreate(NSString *templateId, NSString *style, NSDictionary<NSString *, NSNumber *> *slots,
                                        NSArray<NSString *> *chroma, NSString *_Nullable title);
// Aspecto con sus valores por defecto: style, bgColor, bgColor2 (ABGR), bgImage, cards, borderWidth, borderColor, radius.
NSDictionary *BCCompositionLook(NSDictionary *info);
// Cambia en todas las tomas cualquier clave de la composición (slots, chroma y las del aspecto) sin mover lo que el
// usuario haya retocado. borderColor = NSNull vuelve al color del estilo.
BOOL BCCompositionApply(MRInput *member, NSDictionary *changes);
// Guarda claves en la composición de esta toma sin tocar capas ni fondo (renumerar o borrar entradas).
void BCCompositionStore(MRInput *member, NSDictionary *changes);
// Recoloca las capas de una toma como venían en la plantilla.
void BCCompositionResetShot(MRInput *member);

NS_ASSUME_NONNULL_END
