// Rótulos animados por capas (motor propio de Boig Caster).
// Un rótulo es un árbol de capas (grupos, rectángulos, elipses, triángulos, textos, imágenes y tickers) con
// animaciones de entrada, salida y continuas. Se dibuja en CPU (CoreGraphics) y llega a libobs como una fuente.
// Formato propio: JSON (.bctitle). También se importan paquetes .gtzip hechos por el usuario.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <obs.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BCMotionPhase) {
    BCMotionHidden,   // no se dibuja
    BCMotionIn,       // animación de entrada (t desde que empezó)
    BCMotionShown,    // en reposo
    BCMotionOut       // animación de salida (t desde que empezó)
};

@interface BCMotionTitle : NSObject
// Lee un .bctitle (JSON) o importa un .gtzip. error describe por qué no se pudo.
+ (nullable instancetype)titleWithFile:(NSString *)path error:(NSString *_Nullable *_Nullable)error;
// Convierte un .gtzip al modelo propio (diccionario del .bctitle) y copia sus recursos a assetsDir.
+ (nullable NSDictionary *)importGT:(NSString *)path assetsDir:(NSString *)assetsDir error:(NSString *_Nullable *_Nullable)error;
- (nullable instancetype)initWithModel:(NSDictionary *)model baseDir:(NSString *)dir;

@property (nonatomic, readonly) NSDictionary *model;
@property (nonatomic, readonly) CGSize size;
@property (nonatomic, readonly) double inDuration, outDuration;
@property (nonatomic, readonly) NSArray<NSString *> *fieldNames;          // capas de texto, imagen y ticker con nombre
@property (nonatomic, readonly) NSArray<NSString *> *unsupported;         // animaciones o efectos que aún se ignoran
@property (nonatomic, readonly) BOOL hasContinuous;
// Píxeles por unidad de las capas en caché (1 en 1080p, 2 en un programa 4K). Cambiarlo borra la caché.
@property (nonatomic) CGFloat rasterScale;                       // ticker o animación continua: se redibuja siempre
- (nullable NSString *)valueForField:(NSString *)name;
// Texto (o ruta de imagen) de un campo. En un ticker: elementos separados por saltos de línea o « | ».
- (void)setValue:(NSString *)value forField:(NSString *)name;
// Fotograma completo con transparencia (BGRA premultiplicado). t en segundos dentro de la fase; clock: tiempo
// continuo para tickers y animaciones en bucle.
- (nullable CGImageRef)copyFrameAt:(double)t phase:(BCMotionPhase)phase clock:(double)clock CF_RETURNS_RETAINED;
- (void)drawFrameInContext:(CGContextRef)ctx at:(double)t phase:(BCMotionPhase)phase clock:(double)clock;
@end

// Fuente libobs "bc_motion". Ajustes: "bcMotion" (ruta), "bcMotionFields" (JSON {campo: valor}).
// Entra al pasar a Programa (o con "in"); "out" lanza la salida; "show" deja el rótulo en reposo.
void BCRegisterMotion(void);
BOOL BCIsMotion(obs_source_t *source);
void BCMotionCommand(obs_source_t *source, NSString *command);
double BCMotionOutDuration(obs_source_t *source);
NSArray<NSString *> *BCMotionFields(obs_source_t *source);

NS_ASSUME_NONNULL_END
