// Conexión con asistentes de IA (Claude, etc.) por MCP.
// La app escucha en un socket Unix privado del usuario (carpeta temporal del usuario, permisos 0600).
// El programa puente Contents/Helpers/BoigCasterMCP habla MCP por stdio con el asistente y reenvía aquí
// cada llamada a herramienta como una línea JSON {"tool":…, "args":{…}}; la respuesta es otra línea JSON
// {"text":…, "image": base64 JPEG opcional, "error": bool}.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCMCPServer : NSObject
+ (instancetype)shared;
// Ruta del socket (BC_MCP_SOCKET la cambia, para pruebas).
+ (NSString *)socketPath;
// Ruta del programa puente dentro de la app.
+ (NSString *)helperPath;
// Acciones de la ventana principal (las mismas que el teclado, MIDI y el control remoto).
@property (nonatomic, copy, nullable) void (^liveAction)(NSString *action);
@property (nonatomic, copy, nullable) void (^toggleStream)(NSInteger index);
@property (nonatomic, copy, nullable) BOOL (^moveInput)(id input, NSInteger position);
- (void)start;
// Ejecuta una herramienta en el hilo principal (también lo usan las pruebas).
- (NSDictionary *)call:(NSString *)tool args:(NSDictionary *)args;
// Ventana «Conectar con Claude…».
+ (void)showConnectDialog;
@end

NS_ASSUME_NONNULL_END
