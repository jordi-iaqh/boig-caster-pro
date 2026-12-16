// Conexión con ChatGPT (y otros asistentes en la nube) a través del puente MCP de Cloudflare (mesa-realizacion/relay).
// La app abre una conexión WebSocket SALIENTE al puente (no abre puertos en el Mac) y le pasa los mensajes MCP a su propio
// programa puente (Contents/Helpers/BoigCasterMCP), igual que hace Claude Desktop en local.
// El enlace secreto de la mesa (y su clave) se guardan en supportDir/relay.json (permisos 0600).
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCMCPRelay : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) NSString *status;      // «Desactivado», «Conectando…», «Conectado», …
@property (nonatomic, readonly, nullable) NSString *chatGPTURL;   // https://…/mcp/<enlace>
- (void)setEnabled:(BOOL)enabled;
- (void)newLink;                                         // el enlace anterior deja de funcionar
- (void)start;                                           // al arrancar la app (si está activado)
+ (void)showConnectDialog;
@end

NS_ASSUME_NONNULL_END
