// Subtítulos en directo: lo que se dice por el micrófono elegido aparece en Programa (y por tanto en la grabación
// y en las emisiones), en 1 o 2 líneas con el estilo elegido. Reconocimiento en el Mac (Speech de Apple).
// Al terminar cada grabación se guarda un .srt al lado del archivo, con los tiempos de cada frase.
#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN

void BCRegisterCaptions(void);   // fuente «bc_captions» de libobs (la crea el motor en su canal de Programa)

@interface BCCaptions : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL active;
- (void)setActive:(BOOL)on;
- (void)showPanel;
- (nullable NSString *)exportSRTTo:(NSString *)path;   // toda la sesión; devuelve un error o nil
- (NSDictionary *)statusInfo;
@end

NS_ASSUME_NONNULL_END
