// API de control para Stream Deck, Bitfocus Companion y cualquier botonera que haga peticiones HTTP.
// URLs fijas con clave: http://127.0.0.1:8099/api/accion?nombre=Cut&clave=…
// Por defecto solo escucha en este Mac; se puede abrir a la red local (Companion en otro equipo).
#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN

@interface BCDeckAPI : NSObject
+ (instancetype)shared;
@property (nonatomic, copy, nullable) void (^perform)(NSString *action);   // acción de la mesa (la de los atajos)
@property (nonatomic, copy, nullable) NSDictionary *(^stateProvider)(void);       // estado para /api/estado
@property (nonatomic, readonly) NSString *status;
@property (nonatomic, readonly) NSString *baseURL;   // http://127.0.0.1:8099 o la IP de la red local
@property (nonatomic, readonly) NSString *key;
- (void)start;                // según los ajustes guardados
- (void)showPanel;
// Para pruebas: responde a una ruta como si llegara por HTTP («/api/accion?nombre=Cut&clave=…»).
- (NSDictionary *)handlePath:(NSString *)pathAndQuery remote:(BOOL)remote;
@end

NS_ASSUME_NONNULL_END
