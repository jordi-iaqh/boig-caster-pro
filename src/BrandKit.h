// Kit de marca (Brand Book): colores, tipografías, logotipos, estilo y datos de una marca.
// Cada kit vive en supportDir/Marca/<id>/ con su kit.json y los logotipos copiados. Uno es el activo.
// Lo usan el diseñador de rótulos («Aplicar mi marca»), las composiciones (estilo «Marca»), las plantillas
// de rótulos generadas y las herramientas MCP «marca» y «crear_grafico».
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const BCBrandKitChangedNotification;   // se publica al guardar, borrar o cambiar el kit activo

// Formato de kit.json:
// {format:"boig-brand", version:1, id, name,
//  colors:{primary, secondary, accent, background, surface, text} (#RRGGBB),
//  fonts:{heading, body}, logos:{main, light, dark, icon} (nombre de archivo dentro de la carpeta del kit),
//  style:{corners:"rectas|suaves|redondas", motion:"suave|energica", shadow:BOOL},
//  info:{brand, slogan, web, social, hashtag}}
@interface BCBrandKit : NSObject
+ (NSString *)kitsDir;
+ (NSArray<NSDictionary *> *)allKits;                         // ordenados por nombre
+ (nullable NSDictionary *)kitWithId:(NSString *)kitId;
+ (nullable NSDictionary *)activeKit;
+ (nullable NSString *)activeKitId;
+ (void)setActiveKitId:(nullable NSString *)kitId;
+ (NSMutableDictionary *)newKitNamed:(NSString *)name;         // con valores de partida cuidados (no se guarda)
+ (NSMutableDictionary *)duplicateKit:(NSDictionary *)kit;     // copia con logotipos (se guarda)
+ (BOOL)saveKit:(NSDictionary *)kit;
+ (void)deleteKit:(NSString *)kitId;
+ (NSString *)dirForKit:(NSDictionary *)kit;
// Copia el archivo al kit como logotipo de esa ranura (main, light, dark, icon). Devuelve el nombre o nil.
+ (nullable NSString *)setLogoFile:(nullable NSString *)source slot:(NSString *)slot kit:(NSMutableDictionary *)kit;
// Ruta absoluta del logotipo; con fallback = YES busca otro logotipo si esa ranura está vacía.
+ (nullable NSString *)logoPath:(NSDictionary *)kit slot:(NSString *)slot fallback:(BOOL)fallback;
// Logotipo que mejor se ve sobre un fondo oscuro (YES) o claro (NO).
+ (nullable NSString *)logoForDarkBackground:(BOOL)dark kit:(NSDictionary *)kit;

// Un único archivo .bcbrand (JSON con los logotipos en base64).
+ (BOOL)exportKit:(NSDictionary *)kit toPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;
+ (nullable NSDictionary *)importFromPath:(NSString *)path error:(NSString *_Nullable *_Nullable)error;

// Colores
+ (nullable NSColor *)color:(nullable NSString *)hex fallback:(nullable NSColor *)fallback;
+ (NSString *)hexFromColor:(NSColor *)color;                   // #RRGGBB
+ (NSString *)kitColor:(NSDictionary *)kit key:(NSString *)key; // #RRGGBB con su valor por defecto
+ (NSString *)readableTextOn:(NSString *)hex kit:(NSDictionary *)kit; // texto legible sobre ese fondo
+ (uint32_t)abgr:(NSString *)hex;                              // para fuentes de libobs

// Rótulos
+ (NSMutableDictionary *)applyKit:(NSDictionary *)kit toTitleModel:(NSDictionary *)model;
+ (NSArray<NSString *> *)generateTemplatesForKit:(NSDictionary *)kit;   // escribe los .bctitle y devuelve sus rutas
// Stingers de marca: vídeos con alfa (ProRes 4444) en la carpeta del kit. Se crean en segundo plano.
+ (void)renderStingersForKit:(NSDictionary *)kit progress:(nullable void (^)(NSUInteger done, NSUInteger total))progress completion:(nullable void (^)(NSArray<NSDictionary *> *made))completion;
+ (NSArray<NSDictionary *> *)stingersForKit:(NSDictionary *)kit;   // @{name, path, cut(ms)}
+ (NSArray<NSDictionary *> *)allBrandStingers;                      // de todos los kits; añade kit (nombre)
+ (NSString *)templatePrefixForKit:(NSDictionary *)kit;                 // «Marca · Nombre · »

// Composiciones: claves de aspecto (Degradado con los colores de la marca y borde de acento).
+ (NSDictionary *)compositionLookForKit:(NSDictionary *)kit;

// Gráficos HTML y la IA
+ (NSString *)cssForKit:(NSDictionary *)kit assetsDir:(nullable NSString *)dir; // copia los logotipos a dir si se da
+ (NSDictionary *)descriptionForAI:(NSDictionary *)kit;
@end

// Utilidades de color (#RRGGBB; ARGB devuelve #AARRGGBB, el formato de .bctitle).
double BCColorLuminance(NSString *hex);
double BCColorContrast(NSString *a, NSString *b);
NSString *BCColorMix(NSString *a, NSString *b, double t);
NSString *BCColorARGB(NSString *hex, double alpha);

NS_ASSUME_NONNULL_END
