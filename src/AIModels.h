// Modelos de la IA local (opcionales): Qwen3 4B para el asistente y Whisper large-v3-turbo para la voz.
// Se usan los de Boig Caster (Application Support/Boig Caster Pro/IA) o, si no, los de JB Dictado sin copiarlos.
// Al primer arranque se ofrece descargarlos (3,4 GB); se puede hacer luego desde el menú Asistente.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const BCAIModelsChanged;   // notificación: cambió el estado de modelos o descarga

@interface BCAIModels : NSObject
+ (instancetype)shared;
+ (int)availablePort;
+ (NSInteger)idleMinutes;
+ (void)prepareIfPinned;
+ (nullable NSString *)llmPath;        // modelo de lenguaje listo para usar
+ (nullable NSString *)whisperPath;    // modelo de voz listo para usar
+ (nullable NSString *)binary:(NSString *)name;   // llama-server / whisper-server (dentro de la app o de JB Dictado)
+ (NSString *)ownDirectory;
// Arranca un servidor de IA vigilado: si Boig Caster se cierra de golpe (sin ⌘Q), el servidor se apaga solo.
+ (nullable NSTask *)launchServer:(NSString *)binary arguments:(NSArray<NSString *> *)arguments;
@property (nonatomic, readonly) BOOL downloading;
@property (nonatomic, readonly) double progress;          // 0…1 de todo lo que falta
@property (nonatomic, readonly) NSString *statusText;
- (void)startDownload;
- (void)cancelDownload;
// Primer arranque: si no hay modelos, pregunta (en una hoja sobre la ventana) si se descargan. Solo una vez.
- (void)offerAtFirstLaunchIn:(NSWindow *)window;
- (void)showWindow;
@end

NS_ASSUME_NONNULL_END
