#import <Cocoa/Cocoa.h>

// Activación de la licencia de Boig Caster Pro.
// El servidor (Worker boigcaster-licencias) devuelve un certificado firmado con Ed25519 que vale
// 30 días sin conexión. Se guarda en ~/Library/Application Support/MesaRealizacion/licencia.json
// y se renueva solo cuando faltan menos de 10 días. Nunca interrumpe una grabación o emisión.
// BC_SKIP_LICENSE=1 omite la comprobación (solo para pruebas; desaparece al compilar con -DBC_RELEASE=1).
@interface BCLicense : NSObject
+ (instancetype)shared;
// Comprueba el certificado al arrancar; si no es válido, muestra la hoja de activación sobre la ventana.
- (void)startWithWindow:(NSWindow *)window;
// Menú Boig Caster Pro ▸ Licencia…
- (void)showLicenseInfo;
@property (nonatomic, readonly) BOOL valid;
// Licencia guardada en este Mac (nil si no hay) y servidor de licencias (para «Buscar actualizaciones»).
@property (nonatomic, readonly) NSString *licenseKey;
+ (NSString *)serverURL;
// DJ Caster Boig suelto: su propio servidor (djcaster-licencias), su clave pública, su archivo de certificado
// y licencias DJ-XXXX-XXXX-XXXX-XXXX. Una licencia de Boig Caster Pro no lo activa, ni al revés.
// Llamar antes de usar BCLicense.shared. Dentro del Pro, DJ Caster va incluido con la licencia del Pro.
+ (void)useDJCasterProduct;
+ (BOOL)isDJCaster;
+ (NSString *)productName;   // «Boig Caster Pro» o «DJ Caster Boig»
+ (NSString *)buyURL;        // a dónde lleva «Comprar» (en DJ, al precio vigente de su prueba)
// Utilidades (también para pruebas).
+ (NSString *)machineID;
+ (NSString *)machineName;
+ (NSDictionary *)verifyCertificate:(NSString *)datos signature:(NSString *)firma;
// Prueba contra el servidor real: --selftest-license CORREO LICENCIA [revocada]. Devuelve el código de salida.
+ (int)runSelfTest:(NSArray *)args;
// Depuración (BC_DEBUG_OPEN=licencia): rellena la hoja y prueba los mensajes de error.
- (void)debugFill:(NSString *)email license:(NSString *)lic;
@end
