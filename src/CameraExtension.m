#import "BCLanguage.h"
#import "CameraExtension.h"
#import "VirtualOutput.h"
#import <SystemExtensions/SystemExtensions.h>
#include <sys/sysctl.h>

static NSString *const kExtensionID = @"com.iahoraquehago.mesa.camara";

@interface BCCameraRequest : NSObject <OSSystemExtensionRequestDelegate>
@property(nonatomic, copy) void (^completion)(NSString *, BOOL);
@property(nonatomic) BOOL silent, approvalShown;
@end

static NSMutableSet *pending;   // mantiene vivos los delegados hasta que macOS responde

@implementation BCCameraRequest
- (void)finish:(NSString *)error approval:(BOOL)approval {
    void (^c)(NSString *, BOOL) = self.completion; self.completion = nil;
    if (c) c(error, approval);
    if (!approval) [pending removeObject:self];
}
- (OSSystemExtensionReplacementAction)request:(OSSystemExtensionRequest *)request actionForReplacingExtension:(OSSystemExtensionProperties *)existing withExtension:(OSSystemExtensionProperties *)ext {
    // Misma versión: no se toca (evita reiniciar la cámara en mitad de una videollamada).
    BOOL same = [existing.bundleVersion isEqualToString:ext.bundleVersion] && [existing.bundleShortVersion isEqualToString:ext.bundleShortVersion];
    return same ? OSSystemExtensionReplacementActionCancel : OSSystemExtensionReplacementActionReplace;
}
- (void)requestNeedsUserApproval:(OSSystemExtensionRequest *)request {
    NSLog(@"[camara] falta el permiso en Ajustes del Sistema");
    self.approvalShown = YES;
    [self finish:nil approval:YES];
}
- (void)request:(OSSystemExtensionRequest *)request didFinishWithResult:(OSSystemExtensionRequestResult)result {
    NSLog(@"[camara] lista (resultado %ld)", (long)result);
    if (result == OSSystemExtensionRequestWillCompleteAfterReboot) NSLog(@"[camara] se activará al reiniciar el Mac");
    [NSUserDefaults.standardUserDefaults setDouble:NSDate.date.timeIntervalSince1970 forKey:@"BCCameraActivated"];
    [self finish:nil approval:NO];
    [pending removeObject:self];
}
- (void)request:(OSSystemExtensionRequest *)request didFailWithError:(NSError *)error {
    NSLog(@"[camara] error %@", error);
    // «Cancelada» = ya estaba esa misma versión: es un éxito.
    if (error.code == OSSystemExtensionErrorRequestCanceled) { [self finish:nil approval:NO]; [pending removeObject:self]; return; }
    NSString *why;
    switch (error.code) {
        case OSSystemExtensionErrorUnsupportedParentBundleLocation:
            why = BCTr(@"Para instalar la cámara, Boig Caster Pro tiene que estar en la carpeta Aplicaciones. Muévela allí, ábrela de nuevo y vuelve a intentarlo."); break;
        case OSSystemExtensionErrorExtensionNotFound:
        case OSSystemExtensionErrorMissingEntitlement:
            why = BCTr(@"Esta copia de Boig Caster Pro no incluye la cámara virtual. Descarga la versión más reciente."); break;
        case OSSystemExtensionErrorAuthorizationRequired:
            why = BCTr(@"macOS necesita tu permiso: abre Ajustes del Sistema › General › Elementos de inicio y extensiones y permite la cámara de Boig Caster Pro."); break;
        default:
            why = [NSString stringWithFormat:BCTr(@"macOS no pudo instalar la cámara (%@)."), error.localizedDescription];
    }
    [self finish:why approval:NO];
    [pending removeObject:self];
}
@end

@implementation BCCameraExtension
+ (NSString *)deviceName { return @"Boig Caster Pro"; }
+ (BOOL)bundled {
    NSURL *u = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:[NSString stringWithFormat:@"Contents/Library/SystemExtensions/%@.systemextension", kExtensionID]];
    return [NSFileManager.defaultManager fileExistsAtPath:u.path];
}
+ (BOOL)installed {
    for (NSDictionary *d in BCVirtualOutput.cameras) if ([d[@"name"] isEqualToString:self.deviceName]) return YES;
    return NO;
}
// Activada en macOS pero sin aparecer como cámara: la extensión anterior sigue ocupando su sitio
// hasta que se reinicia el Mac (pasa al sustituir una versión por otra).
+ (BOOL)needsRestart {
    if (self.installed) return NO;
    double t = [NSUserDefaults.standardUserDefaults doubleForKey:@"BCCameraActivated"];
    if (t <= 0) return NO;
    struct timeval boot; size_t len = sizeof boot; int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    if (sysctl(mib, 2, &boot, &len, NULL, 0) != 0) return YES;
    return t > boot.tv_sec;   // activada después del último arranque
}
+ (void)submit:(BOOL)silent completion:(void (^)(NSString *, BOOL))completion {
    if (!pending) pending = [NSMutableSet new];
    BCCameraRequest *d = [BCCameraRequest new]; d.silent = silent; d.completion = completion;
    [pending addObject:d];
    OSSystemExtensionRequest *r = [OSSystemExtensionRequest activationRequestForExtension:kExtensionID queue:dispatch_get_main_queue()];
    r.delegate = d;
    [OSSystemExtensionManager.sharedManager submitRequest:r];
}
+ (void)updateIfInstalled {
    if (!self.bundled || !self.installed) return;
    [self submit:YES completion:nil];
}
+ (void)installWithCompletion:(void (^)(NSString *, BOOL))completion {
    if (!self.bundled) { completion(BCTr(@"Esta copia de Boig Caster Pro no incluye la cámara virtual. Descarga la versión más reciente."), NO); return; }
    if (![NSBundle.mainBundle.bundlePath hasPrefix:@"/Applications/"]) {
        completion(BCTr(@"Para instalar la cámara, Boig Caster Pro tiene que estar en la carpeta Aplicaciones. Muévela allí, ábrela de nuevo y vuelve a intentarlo."), NO); return;
    }
    [self submit:NO completion:completion];
}
@end
