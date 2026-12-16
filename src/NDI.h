// NDI: entradas que reciben fuentes NDI de la red y salida de Programa como fuente NDI.
// La librería no va dentro de la app: se carga en tiempo de ejecución desde el NDI Runtime / NDI Tools instalado.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

void BCRegisterNDI(void);                 // registra la fuente «bc_ndi_source» y la salida «boig_ndi_output»
BOOL BCNDIAvailable(void);                // YES si se encontró y se inició libndi
NSString *BCNDIMissingHint(void);         // qué instalar si no está

@interface BCNDI : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) NSArray<NSString *> *sources;   // nombres «EQUIPO (Fuente)» vistos en la red, sin las nuestras
- (void)startDiscovery;
- (NSArray<NSString *> *)allSourcesIncludingOwn;   // también nuestra salida (para pruebas)
@property (nonatomic, readonly, nullable) NSString *outputName; // nombre NDI de la salida si está activa
- (BOOL)startOutputNamed:(NSString *)name error:(NSString *_Nullable *_Nullable)error;
- (void)stopOutput;
@property (nonatomic, readonly) NSInteger outputConnections;    // receptores conectados ahora
@end

NS_ASSUME_NONNULL_END
