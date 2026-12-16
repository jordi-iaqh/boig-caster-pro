#import <Foundation/Foundation.h>

// Cámara virtual propia «Boig Caster Pro» (extensión de cámara dentro de la app).
// Instalar: la primera vez macOS pide permitirla en Ajustes del Sistema.
@interface BCCameraExtension : NSObject
+ (NSString *)deviceName;                 // «Boig Caster Pro»
+ (BOOL)bundled;                          // la app trae la extensión (versión de venta)
+ (BOOL)installed;                        // el dispositivo ya aparece en el sistema
// Al abrir la app: si ya está instalada, la actualiza sin preguntar (misma versión: no hace nada).
+ (void)updateIfInstalled;
+ (BOOL)needsRestart;                     // activada, pero macOS no la muestra hasta reiniciar el Mac
// Desde el menú: instala o actualiza. completion(nil) si quedó lista; si hace falta permiso, needsApproval=YES.
+ (void)installWithCompletion:(void (^)(NSString *error, BOOL needsApproval))completion;
@end
