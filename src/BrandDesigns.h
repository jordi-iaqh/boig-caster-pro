// Biblioteca de diseños de marca: unos 100 rótulos (.bctitle) y stingers (.mov con transparencia) generados a partir
// de un kit de marca, con un sistema de color con criterio (roles, contraste y armonía) en lugar de colores sueltos.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// Esquema de color derivado del kit (#RRGGBB):
//   P primario · P2 compañero de degradado · PD primario legible sobre oscuro · PL primario legible sobre claro
//   A acento (distinto del primario) · AD acento sobre oscuro · AL acento sobre claro · S secundario
//   D base oscura · D2 panel oscuro · Lt base clara · onP/onD/onLt/onA texto legible sobre cada uno · mD/mLt texto secundario
NSDictionary<NSString *, NSString *> *BCBrandScheme(NSDictionary *kit);
// Revisión de la paleta para la ventana del kit: @[@{@"ok":@YES/NO, @"text":…}].
NSArray<NSDictionary *> *BCBrandPaletteReview(NSDictionary *kit);
// Propone colores mejor combinados a partir del primario (devuelve colors{…} completo).
NSDictionary<NSString *, NSString *> *BCBrandHarmonize(NSDictionary *kit);

// Modelos .bctitle (sin escribir): cada uno con name (sin prefijo), category (Inferiores, Titulares, Pantallas,
// Elementos, Tickers) y description.
NSArray<NSMutableDictionary *> *BCBrandDesignTemplates(NSDictionary *kit);

// Stingers: modelos con "in" (tapa la imagen) y "out" (la destapa). Se renderizan a .mov ProRes 4444 con alfa.
NSArray<NSDictionary *> *BCBrandStingerModels(NSDictionary *kit);
// Escribe el vídeo (1280×720, 30 fps). Devuelve el punto de corte en ms, o -1 si falla.
NSInteger BCRenderStinger(NSDictionary *model, NSString *path);

NS_ASSUME_NONNULL_END
