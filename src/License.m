#import "BCLanguage.h"
#import "License.h"
#import "BCTrialOffer.h"
#import "Engine.h"
#import "Theme.h"
#import <IOKit/IOKitLib.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

// Integridad: en la versión de venta la app comprueba que su propio código sigue firmado con
// nuestro certificado. Si alguien la modifica (por ejemplo, para saltarse la licencia) tiene que
// volver a firmarla con otro certificado, y esta comprobación lo detecta.
#ifdef BC_RELEASE
static NSString *const kSigningLeafSHA1 = @"B24D645C6E1136463C2DF68C9EF753451492D4EA";   // "Mesa de Realizacion (local)"
#endif
static BOOL BCCodeIntact(void)   // vale para Boig Caster Pro y para la app suelta DJ Caster Boig (make-dj-app.sh)
{
#ifdef BC_RELEASE
    SecCodeRef me = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &me) != errSecSuccess || !me) return NO;
#ifdef BC_TEAM_ID   // firmada con Developer ID de Apple: certificado de Apple de nuestro equipo (o el local, para pruebas)
    NSString *rq = [NSString stringWithFormat:@"(identifier \"com.iahoraquehago.mesa\" or identifier \"com.iahoraquehago.djcaster\") and (certificate leaf = H\"%@\" or (anchor apple generic and certificate leaf[subject.OU] = \"%s\"))", kSigningLeafSHA1, BC_TEAM_ID];
#else
    NSString *rq = [NSString stringWithFormat:@"(identifier \"com.iahoraquehago.mesa\" or identifier \"com.iahoraquehago.djcaster\") and certificate leaf = H\"%@\"", kSigningLeafSHA1];
#endif
    SecRequirementRef req = NULL;
    OSStatus st = SecRequirementCreateWithString((__bridge CFStringRef)rq, kSecCSDefaultFlags, &req);
    if (st == errSecSuccess) st = SecCodeCheckValidity(me, kSecCSDefaultFlags, req);
    if (req) CFRelease(req);
    CFRelease(me);
    if (st != errSecSuccess) NSLog(@"[licencia] integridad: %d", (int)st);
    return st == errSecSuccess;
#else
    return YES;
#endif
}

// Implementado en LicenseCrypto.swift (CryptoKit).
extern int bc_ed25519_verify(const unsigned char *pub, const unsigned char *msg, long len, const unsigned char *sig);

static BOOL gDJ;   // DJ Caster Boig suelto (ver +useDJCasterProduct)
static NSString *BCServer(void)
{
#ifndef BC_RELEASE   // pruebas contra el servidor local (wrangler dev); no existe en la versión de venta
    NSString *s = NSProcessInfo.processInfo.environment[@"BC_LICENSE_SERVER"];
    if (s.length) return s;
#endif
    return gDJ ? @"https://djcaster-licencias.bold-sun-36ed.workers.dev" : @"https://boigcaster-licencias.bold-sun-36ed.workers.dev";
}
static NSString *const kBuyURLPro = @"https://boigcaster.iahoraquehago.com/#precio";
static NSString *const kBuyURLDJ = @"https://djcaster.iahoraquehago.com/#precio";
// Claves públicas Ed25519 (SPKI DER en base64) · mesa-realizacion/licencias/licencia_publica.b64 y djcaster-licencias/licencia_publica.b64
static NSString *const kPublicKeyPro = @"MCowBQYDK2VwAyEAMEwUp04WOhnYyg/wQeekzcPOQjcqmXbYG1UE04w0M4o=";
static NSString *const kPublicKeyDJ = @"MCowBQYDK2VwAyEARwAYQUnXMsjN33vGTz82NxDNDbjuTfrR5BAoIqk4TzU=";
#define kPublicKeySPKI (gDJ ? kPublicKeyDJ : kPublicKeyPro)
#define kProduct (gDJ ? @"DJ Caster Boig" : @"Boig Caster Pro")
#define kPrefix (gDJ ? @"DJ" : @"BC")
// Claves de preferencias: las del DJ suelto van aparte para no mezclarse con las del Pro.
static NSString *BCKey(NSString *k) { return gDJ ? [k stringByAppendingString:@"DJ"] : k; }
static const NSTimeInterval kRenewBefore = 10 * 86400;   // renovar cuando falten menos de 10 días
static const NSTimeInterval kCheckEvery = 3600;          // revisar cada hora (caducidad, renovación)

static NSString *BCLicenseErrorText(NSString *code, NSDictionary *r)
{
    if ([code isEqual:@"licencia_o_correo_incorrectos"])
        return BCTr(@"El correo o la licencia no coinciden. Usa el mismo correo con el que compraste y copia la licencia tal como aparece en tu correo de entrega.");
    if ([code isEqual:@"licencia_revocada"])
        return BCTr(@"Esta licencia ya no está activa (por ejemplo, tras un reembolso). Si crees que es un error, escríbenos y lo revisamos.");
    if ([code isEqual:@"limite_equipos"])
        return BCTr(@"Esta licencia ya está activada en otro Mac. Cada licencia vale para un solo Mac: libera el otro para activarla en este.");
    if ([code isEqual:@"prueba_terminada"])
        return BCTr(@"Tu prueba gratis ha terminado. Compra tu licencia de por vida con este mismo correo y pulsa Activar: se activa sola, sin reinstalar nada.");
    if ([code isEqual:@"prueba_usada"])
        return BCTr(@"Este Mac ya ha usado su prueba gratis. Para seguir, compra tu licencia de por vida y actívala aquí.");
    if ([code isEqual:@"formato"])
        return gDJ ? BCTr(@"La licencia tiene este formato: DJ-XXXX-XXXX-XXXX-XXXX (o BC-XXXX-XXXX-XXXX-XXXX si tienes Boig Caster Pro). Cópiala tal como aparece en tu correo de entrega.")
                   : [NSString stringWithFormat:BCTr(@"La licencia tiene este formato: %@-XXXX-XXXX-XXXX-XXXX. Cópiala tal como aparece en tu correo de entrega."), kPrefix];
    if ([code isEqual:@"correo"])
        return BCTr(@"Escribe el correo con el que hiciste la compra.");
    if ([code isEqual:@"firma_invalida"])
        return BCTr(@"La respuesta del servidor de licencias no es válida. Inténtalo de nuevo en unos minutos.");
    if ([code isEqual:@"sin_conexion"])
        return BCTr(@"No se ha podido conectar con el servidor de licencias. Comprueba tu conexión a internet e inténtalo de nuevo.");
    return BCTr(@"No se ha podido completar la activación. Inténtalo de nuevo en unos minutos; si sigue fallando, escríbenos.");
}

static NSString *BCNormalizeLicense(NSString *s)
{
    NSMutableString *raw = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) [raw appendFormat:@"%C", c];
    }
    NSString *u = raw.uppercaseString;
    // El DJ suelto acepta también la licencia de Boig Caster Pro (BC-…): el Pro incluye DJ Caster Boig.
    NSString *pre = gDJ && [u hasPrefix:@"BC"] && u.length == 18 ? @"BC" : kPrefix;
    if ([u hasPrefix:pre] && u.length == 18) u = [u substringFromIndex:2];
    if (u.length != 16) return nil;
    return [NSString stringWithFormat:@"%@-%@-%@-%@-%@", pre, [u substringWithRange:NSMakeRange(0, 4)], [u substringWithRange:NSMakeRange(4, 4)],
            [u substringWithRange:NSMakeRange(8, 4)], [u substringWithRange:NSMakeRange(12, 4)]];
}

@interface BCLicense () <NSTextFieldDelegate>
@property (nonatomic, weak) NSWindow *window;
@property (nonatomic, strong) NSDictionary *cert;          // datos verificados del certificado
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) NSDate *lastRenewAttempt;
@property (nonatomic) BOOL skip;
// Hoja de activación
@property (nonatomic, strong) NSWindow *sheet;
@property (nonatomic, strong) NSTextField *emailField, *licenseField, *errorLabel;
@property (nonatomic, strong) NSStackView *machinesStack;
@property (nonatomic, strong) NSButton *activateButton, *buyButton;
@property (nonatomic, strong) NSProgressIndicator *spinner;
@property (nonatomic, strong) NSArray *machines;
- (NSDictionary *)storedCertificate;
- (BOOL)certIsCurrent:(NSDictionary *)c;
- (BOOL)saveDatos:(NSString *)datos firma:(NSString *)firma;
- (void)forgetCertificate;
- (void)activateLicense:(NSString *)lic email:(NSString *)email equipo:(NSString *)equipo save:(BOOL)save
             completion:(void (^)(NSDictionary *cert, NSString *error, NSDictionary *response))done;
- (void)releaseMachine:(NSString *)equipo license:(NSString *)lic email:(NSString *)email completion:(void (^)(BOOL ok, NSString *error))done;
@end

@implementation BCLicense

+ (instancetype)shared
{
    static BCLicense *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [BCLicense new]; });
    return s;
}

#pragma mark Identidad del Mac

+ (NSString *)machineID
{
    static NSString *cached;
    if (cached) return cached;
    NSString *uuid = nil;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (svc) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR(kIOPlatformUUIDKey), kCFAllocatorDefault, 0);
        if (v) uuid = (__bridge_transfer NSString *)v;
        IOObjectRelease(svc);
    }
    if (!uuid.length) return nil;
    NSData *d = [uuid dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", h[i]];
    return cached = hex;
}

+ (NSString *)machineName
{
    NSString *n = NSHost.currentHost.localizedName;
    return n.length ? n : @"Mac";
}

#pragma mark Certificado

+ (NSDictionary *)verifyCertificate:(NSString *)datos signature:(NSString *)firma
{
    if (![datos isKindOfClass:NSString.class] || ![firma isKindOfClass:NSString.class]) return nil;
    NSData *spki = [[NSData alloc] initWithBase64EncodedString:kPublicKeySPKI options:0];
    NSData *sig = [[NSData alloc] initWithBase64EncodedString:firma options:0];
    NSData *msg = [datos dataUsingEncoding:NSUTF8StringEncoding];
    if (spki.length != 44 || sig.length != 64 || !msg) return nil;
    const unsigned char *pub = (const unsigned char *)spki.bytes + 12;
    if (!bc_ed25519_verify(pub, msg.bytes, (long)msg.length, sig.bytes)) return nil;
    NSDictionary *c = [NSJSONSerialization JSONObjectWithData:msg options:0 error:nil];
    if (![c isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *k in @[@"lic", @"email", @"equipo"]) if (![c[k] isKindOfClass:NSString.class]) return nil;
    if (![c[@"caduca"] isKindOfClass:NSNumber.class]) return nil;
    return c;
}

- (NSString *)certPath
{
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MesaRealizacion"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:gDJ ? @"licencia-djcaster.json" : @"licencia.json"];
}

+ (NSString *)serverURL { return BCServer(); }
+ (void)useDJCasterProduct { gDJ = YES; }
+ (BOOL)isDJCaster { return gDJ; }
+ (NSString *)productName { return kProduct; }
+ (NSString *)buyURL
{
    // DJ: el servidor sabe en qué punto de la prueba está cada licencia (57 $ los 15 primeros días, 147 $ después).
    NSString *lic = gDJ ? BCLicense.shared.licenseKey : nil;
    if (lic.length) return [NSString stringWithFormat:@"%@/comprar?l=%@", BCServer(), [lic stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]];
    if (gDJ) return kBuyURLDJ;
    BOOL english = BCUsesEnglish();
    return BCTrialOfferURL([BCLicense.shared storedCertificate], english,
                           english ? @"https://boigcaster.iahoraquehago.com/en/#precio" : kBuyURLPro);
}
- (NSString *)licenseKey { id l = [self storedCertificate][@"lic"]; return [l isKindOfClass:NSString.class] ? l : nil; }

// Certificado guardado, con firma correcta y de este Mac (puede estar caducado).
- (NSDictionary *)storedCertificate
{
    NSData *d = [NSData dataWithContentsOfFile:self.certPath];
    NSDictionary *f = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![f isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *c = [BCLicense verifyCertificate:f[@"datos"] signature:f[@"firma"]];
    if (!c || ![c[@"equipo"] isEqual:BCLicense.machineID]) return nil;
    return c;
}

// «Ahora» a efectos de licencia: nunca anterior a la última vez que la app se usó ni a la emisión
// del certificado. Así, atrasar el reloj del Mac no alarga un certificado caducado.
- (NSTimeInterval)effectiveNow:(NSDictionary *)c
{
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval seen = [NSUserDefaults.standardUserDefaults doubleForKey:BCKey(@"BCLicenciaVista")];
    NSTimeInterval issued = [c[@"emitido"] doubleValue];
    return MAX(now, MAX(seen, issued));
}

- (void)rememberNow
{
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now > [NSUserDefaults.standardUserDefaults doubleForKey:BCKey(@"BCLicenciaVista")])
        [NSUserDefaults.standardUserDefaults setDouble:now forKey:BCKey(@"BCLicenciaVista")];
}

- (BOOL)certIsCurrent:(NSDictionary *)c
{
    return c && [c[@"caduca"] doubleValue] > [self effectiveNow:c];
}

- (BOOL)valid { return self.skip || [self certIsCurrent:self.cert]; }

- (BOOL)saveDatos:(NSString *)datos firma:(NSString *)firma
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"datos": datos, @"firma": firma} options:NSJSONWritingPrettyPrinted error:nil];
    BOOL ok = [d writeToFile:self.certPath atomically:YES];
    if (ok) [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:self.certPath error:nil];
    return ok;
}

- (void)forgetCertificate
{
    [NSFileManager.defaultManager removeItemAtPath:self.certPath error:nil];
    self.cert = nil;
}

#pragma mark Servidor

- (void)post:(NSString *)path body:(NSDictionary *)body completion:(void (^)(NSDictionary *r))done
{
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[BCServer() stringByAppendingString:path]]];
    rq.HTTPMethod = @"POST";
    rq.timeoutInterval = 20;
    rq.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSString *ver = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0";
    [rq setValue:[NSString stringWithFormat:@"BoigCasterPro/%@", ver] forHTTPHeaderField:@"User-Agent"];
    rq.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *r = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![r isKindOfClass:NSDictionary.class]) r = @{@"ok": @NO, @"error": err ? @"sin_conexion" : @"error_interno"};
        dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
    }] resume];
}

// Activa (o renueva) en este Mac. equipo = nil usa el de este Mac; otro valor solo sirve para pruebas.
- (void)activateLicense:(NSString *)lic email:(NSString *)email equipo:(NSString *)equipo save:(BOOL)save
             completion:(void (^)(NSDictionary *cert, NSString *error, NSDictionary *response))done
{
    NSString *eq = equipo ?: BCLicense.machineID;
    if (!eq) { done(nil, @"error_interno", nil); return; }
    NSDictionary *body = @{@"licencia": lic, @"email": email.lowercaseString, @"equipo": eq, @"nombre": BCLicense.machineName};
    [self post:@"/api/activar" body:body completion:^(NSDictionary *r) {
        if (![r[@"ok"] boolValue]) { done(nil, [r[@"error"] isKindOfClass:NSString.class] ? r[@"error"] : @"error_interno", r); return; }
        NSDictionary *c = [BCLicense verifyCertificate:r[@"datos"] signature:r[@"firma"]];
        if (!c || ![c[@"equipo"] isEqual:eq] || ![self certIsCurrent:c]) { done(nil, @"firma_invalida", r); return; }
        if (save && !equipo) {
            [self saveDatos:r[@"datos"] firma:r[@"firma"]];
            self.cert = c;
            [NSUserDefaults.standardUserDefaults setObject:c[@"email"] forKey:@"BCLicenseLastEmail"];
        }
        done(c, nil, r);
    }];
}

- (void)releaseMachine:(NSString *)equipo license:(NSString *)lic email:(NSString *)email completion:(void (^)(BOOL ok, NSString *error))done
{
    [self post:@"/api/liberar" body:@{@"licencia": lic, @"email": email.lowercaseString, @"equipo": equipo} completion:^(NSDictionary *r) {
        done([r[@"ok"] boolValue], [r[@"error"] isKindOfClass:NSString.class] ? r[@"error"] : nil);
    }];
}

#pragma mark Arranque y revisión periódica

- (BOOL)busyOnAir
{
    MREngine *e = MREngine.shared;
    return e.recording || e.streaming;
}

- (void)startWithWindow:(NSWindow *)window
{
    self.window = window;
#ifndef BC_RELEASE   // en la versión de venta (BC_CFLAGS=-DBC_RELEASE=1) no existe el atajo
    if ([NSProcessInfo.processInfo.environment[@"BC_SKIP_LICENSE"] isEqual:@"1"]) {
        self.skip = YES;
        NSLog(@"[licencia] BC_SKIP_LICENSE=1: comprobación omitida (modo de pruebas)");
        return;
    }
#endif
    if (!BCCodeIntact()) { [self refuseTamperedCopy]; return; }
    [self evaluate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:kCheckEvery repeats:YES block:^(NSTimer *t) { [BCLicense.shared evaluate]; }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue
                                                            usingBlock:^(NSNotification *n) { [BCLicense.shared evaluate]; }];
}

- (void)refuseTamperedCopy
{
    NSAlert *a = [NSAlert new];
    a.alertStyle = NSAlertStyleCritical;
    a.messageText = [NSString stringWithFormat:BCTr(@"Esta copia de %@ está modificada o dañada"), kProduct];
    a.informativeText = BCTr(@"Por seguridad no se puede abrir. Descárgala de nuevo desde tu enlace personal de compra. Si el problema sigue, escríbenos.");
    [a addButtonWithTitle:BCTr(@"Salir")];
    [a runModal];
    extern BOOL BCQuitConfirmed; BCQuitConfirmed = YES;
    [NSApp terminate:nil];
}

- (void)evaluate
{
    if (self.skip) return;
    if (!BCCodeIntact()) { [self refuseTamperedCopy]; return; }
    NSDictionary *c = [self storedCertificate];
    self.cert = c;
    BOOL current = [self certIsCurrent:c];
    [self rememberNow];
    [self updateTrialBadge];
    if (current) {
        // En prueba se consulta al servidor en cada revisión: si ya ha comprado, pasa a licencia de por vida al momento.
        if (c[@"prueba"] || [c[@"caduca"] doubleValue] - NSDate.date.timeIntervalSince1970 < kRenewBefore) [self renewQuietly];
        if (c[@"prueba"]) [self warnTrialEndingIfNeeded:c];
        return;
    }
    // Caducado o inexistente: con conexión, un certificado caducado se renueva sin molestar.
    if (c) [self renewQuietly];
    [self presentActivation];
}

- (void)renewQuietly
{
    NSDictionary *c = self.cert;
    if (!c || (self.lastRenewAttempt && -self.lastRenewAttempt.timeIntervalSinceNow < 600)) return;
    self.lastRenewAttempt = NSDate.date;
    [self activateLicense:c[@"lic"] email:c[@"email"] equipo:nil save:YES completion:^(NSDictionary *cert, NSString *error, NSDictionary *r) {
        if (cert) {
            NSLog(@"[licencia] renovada hasta %@%@", [NSDate dateWithTimeIntervalSince1970:[cert[@"caduca"] doubleValue]], cert[@"prueba"] ? @" (prueba)" : @"");
            [self updateTrialBadge];
            if (self.sheet) [self closeSheet];
            return;
        }
        NSLog(@"[licencia] renovación fallida: %@", error);
        // El servidor dice que ya no vale (reembolso, correo cambiado o Mac liberado desde otro equipo).
        if ([error isEqual:@"prueba_terminada"]) {   // se conserva el certificado (ya caducado) para rellenar correo y licencia
            if (![self certIsCurrent:self.cert]) { [self presentActivation]; if (self.sheet) [self showError:BCLicenseErrorText(error, r) machines:nil]; }
            return;
        }
        if ([@[@"licencia_revocada", @"licencia_o_correo_incorrectos", @"limite_equipos"] containsObject:error]) {
            [self forgetCertificate];
            [self presentActivation];
            if (self.sheet) [self showError:BCLicenseErrorText(error, r) machines:r[@"equipos"]];
        }
        // Sin conexión: se sigue trabajando hasta la fecha de caducidad.
    }];
}

#pragma mark Hoja de activación

- (NSTextField *)label:(NSString *)s size:(CGFloat)size bold:(BOOL)bold
{
    NSTextField *l = [NSTextField wrappingLabelWithString:s];
    l.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    l.selectable = NO;
    return l;
}

- (void)presentActivation
{
    if (self.skip || self.sheet || !self.window) return;
    // Nunca interrumpir una grabación o emisión: se vuelve a intentar en la siguiente revisión.
    if ([self busyOnAir]) { NSLog(@"[licencia] sin certificado válido; se pedirá al terminar la grabación o emisión"); return; }

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 300) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    // Sin el tema de teclas: convierte los botones cambiándoles la clase y, como van en NSStackView (observados por KVO),
    // la app caía al cerrar la hoja tras activar («Cannot remove an observer … for the key path hidden»).
    BCThemeSkipWindow(w);
    NSStackView *v = [NSStackView new];
    v.orientation = NSUserInterfaceLayoutOrientationVertical;
    v.alignment = NSLayoutAttributeLeading;
    v.spacing = 10;
    v.edgeInsets = NSEdgeInsetsMake(24, 28, 22, 28);
    v.translatesAutoresizingMaskIntoConstraints = NO;

    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [icon.widthAnchor constraintEqualToConstant:56].active = YES;
    [icon.heightAnchor constraintEqualToConstant:56].active = YES;
    NSTextField *title = [self label:[BCTr(@"Activa tu ") stringByAppendingString:kProduct] size:20 bold:YES];
    NSTextField *sub = [self label:gDJ ? BCTr(@"Escribe el correo con el que compraste y tu licencia. Las encontrarás en el correo de entrega y en tu página de acceso. Si tienes Boig Caster Pro, vale tu licencia del Pro.")
                                       : BCTr(@"Escribe el correo con el que compraste y tu licencia. Las encontrarás en el correo de entrega y en tu página de acceso.") size:13 bold:NO];
    sub.textColor = NSColor.secondaryLabelColor;
    NSStackView *head = [NSStackView stackViewWithViews:@[icon, [NSStackView stackViewWithViews:@[title, sub]]]];
    ((NSStackView *)head.views[1]).orientation = NSUserInterfaceLayoutOrientationVertical;
    ((NSStackView *)head.views[1]).alignment = NSLayoutAttributeLeading;
    ((NSStackView *)head.views[1]).spacing = 4;
    head.alignment = NSLayoutAttributeTop;
    head.spacing = 14;
    [v addArrangedSubview:head];
    [v setCustomSpacing:18 afterView:head];

    NSDictionary *old = [self storedCertificate];
    self.emailField = [NSTextField textFieldWithString:old[@"email"] ?: ([NSUserDefaults.standardUserDefaults stringForKey:@"BCLicenseLastEmail"] ?: @"")];
    self.emailField.placeholderString = BCTr(@"tu@correo.com");
    self.licenseField = [NSTextField textFieldWithString:old[@"lic"] ?: @""];
    self.licenseField.placeholderString = [kPrefix stringByAppendingString:@"-XXXX-XXXX-XXXX-XXXX"];
    self.licenseField.font = [NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightMedium];
    for (NSTextField *f in @[self.emailField, self.licenseField]) f.delegate = self;
    NSTextField *le = [self label:BCTr(@"Correo") size:12 bold:YES], *ll = [self label:BCTr(@"Licencia") size:12 bold:YES];
    [v addArrangedSubview:le]; [v addArrangedSubview:self.emailField];
    [v setCustomSpacing:14 afterView:self.emailField];
    [v addArrangedSubview:ll]; [v addArrangedSubview:self.licenseField];
    for (NSView *x in @[self.emailField, self.licenseField]) [x.widthAnchor constraintEqualToAnchor:v.widthAnchor constant:-56].active = YES;

    self.errorLabel = [self label:@"" size:12.5 bold:NO];
    self.errorLabel.textColor = NSColor.systemRedColor;
    self.errorLabel.hidden = YES;
    [v addArrangedSubview:self.errorLabel];
    [self.errorLabel.widthAnchor constraintEqualToAnchor:v.widthAnchor constant:-56].active = YES;

    self.machinesStack = [NSStackView new];
    self.machinesStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.machinesStack.alignment = NSLayoutAttributeLeading;
    self.machinesStack.spacing = 8;
    self.machinesStack.hidden = YES;
    [v addArrangedSubview:self.machinesStack];
    [self.machinesStack.widthAnchor constraintEqualToAnchor:v.widthAnchor constant:-56].active = YES;

    NSButton *buy = [NSButton buttonWithTitle:BCTr(@"¿No tienes licencia?") target:self action:@selector(openBuy:)];
    self.buyButton = buy;
    [self setBuyTitle:BCTr(@"¿No tienes licencia?")];
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    NSButton *quit = [NSButton buttonWithTitle:BCTr(@"Salir") target:NSApp action:@selector(terminate:)];
    self.activateButton = [NSButton buttonWithTitle:BCTr(@"Activar") target:self action:@selector(activate:)];
    self.activateButton.keyEquivalent = @"\r";
    NSView *flex = [NSView new];
    [flex setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *bar = [NSStackView stackViewWithViews:@[buy, flex, self.spinner, quit, self.activateButton]];
    bar.spacing = 10;
    [v addArrangedSubview:bar];
    [v setCustomSpacing:20 afterView:self.machinesStack];
    [bar.widthAnchor constraintEqualToAnchor:v.widthAnchor constant:-56].active = YES;

    w.contentView = [NSView new];
    [w.contentView addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.leadingAnchor constraintEqualToAnchor:w.contentView.leadingAnchor], [v.trailingAnchor constraintEqualToAnchor:w.contentView.trailingAnchor],
        [v.topAnchor constraintEqualToAnchor:w.contentView.topAnchor], [v.bottomAnchor constraintEqualToAnchor:w.contentView.bottomAnchor],
        [v.widthAnchor constraintEqualToConstant:480]]];
    w.initialFirstResponder = self.emailField.stringValue.length ? self.licenseField : self.emailField;
    self.sheet = w;
    if (old && ![self certIsCurrent:old])
        [self showError:old[@"prueba"] ? BCLicenseErrorText(@"prueba_terminada", nil)
                                       : BCTr(@"Tu licencia necesita conectarse a internet para renovarse. Conéctate y pulsa Activar.") machines:nil];
    if (old[@"prueba"]) [self setBuyTitle:BCTr(@"Comprar mi licencia de por vida")];
    [self.window makeKeyAndOrderFront:nil];
    [self.window beginSheet:w completionHandler:nil];
}

- (void)closeSheet
{
    if (!self.sheet) return;
    [self.window endSheet:self.sheet];
    [self.sheet orderOut:nil];
    self.sheet = nil;
}

- (void)openBuy:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:BCLicense.buyURL]]; }

- (void)setBuyTitle:(NSString *)t
{
    self.buyButton.bordered = NO;
    self.buyButton.attributedTitle = [[NSAttributedString alloc] initWithString:t attributes:@{
        NSForegroundColorAttributeName: NSColor.linkColor, NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle), NSFontAttributeName: [NSFont systemFontOfSize:12.5]}];
}

#pragma mark Prueba gratis

- (NSInteger)trialDaysLeft:(NSDictionary *)c
{
    return MAX(0, (NSInteger)ceil(([c[@"caduca"] doubleValue] - [self effectiveNow:c]) / 86400.0));
}

// Subtítulo de la ventana principal mientras dura la prueba: «Prueba gratis · quedan 9 días».
- (void)updateTrialBadge
{
    NSDictionary *c = self.cert;
    if (!self.window) return;
    if (c[@"prueba"] && [self certIsCurrent:c]) {
        NSInteger d = [self trialDaysLeft:c];
        self.window.subtitle = [NSString stringWithFormat:BCTr(@"Prueba gratis · %@ · menú %@ ▸ Mi licencia para comprar"), d == 1 ? BCTr(@"último día") : [NSString stringWithFormat:BCTr(@"quedan %ld días"), (long)d], kProduct];
    } else self.window.subtitle = @"";
}

// Los 3 últimos días, un aviso al día (nunca durante una grabación o emisión).
- (void)warnTrialEndingIfNeeded:(NSDictionary *)c
{
    NSInteger d = [self trialDaysLeft:c];
    if (d > 3 || [self busyOnAir] || self.sheet) return;
    NSString *today = [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterNoStyle];
    if ([[NSUserDefaults.standardUserDefaults stringForKey:BCKey(@"BCAvisoPrueba")] isEqual:today]) return;
    [NSUserDefaults.standardUserDefaults setObject:today forKey:BCKey(@"BCAvisoPrueba")];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSAlert *a = [NSAlert new];
        a.messageText = d <= 1 ? BCTr(@"Hoy es el último día de tu prueba gratis") : [NSString stringWithFormat:BCTr(@"Te quedan %ld días de prueba gratis"), (long)d];
        a.informativeText = [NSString stringWithFormat:BCTr(@"Si %@ te convence, compra tu licencia de por vida con este mismo correo (%@). La app se activa sola, sin reinstalar nada ni perder tu configuración."), kProduct, c[@"email"]];
        [a addButtonWithTitle:BCTr(@"Comprar ahora")];
        [a addButtonWithTitle:BCTr(@"Más tarde")];
        if ([a runModal] == NSAlertFirstButtonReturn) [self openBuy:nil];
    });
}

- (void)setBusy:(BOOL)busy
{
    self.activateButton.enabled = !busy;
    self.emailField.enabled = self.licenseField.enabled = !busy;
    if (busy) [self.spinner startAnimation:nil]; else [self.spinner stopAnimation:nil];
}

- (void)showError:(NSString *)text machines:(NSArray *)machines
{
    self.errorLabel.stringValue = text ?: @"";
    self.errorLabel.hidden = !text.length;
    for (NSView *x in self.machinesStack.arrangedSubviews.copy) [x removeFromSuperview];
    self.machines = [machines isKindOfClass:NSArray.class] ? machines : nil;
    self.machinesStack.hidden = !self.machines.count;
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:(BCUsesEnglish() ? @"en_US" : @"es_ES")];
    df.dateStyle = NSDateFormatterMediumStyle;
    [self.machines enumerateObjectsUsingBlock:^(NSDictionary *m, NSUInteger i, BOOL *stop) {
        if (![m isKindOfClass:NSDictionary.class]) return;
        NSString *name = [m[@"nombre"] isKindOfClass:NSString.class] && [m[@"nombre"] length] ? m[@"nombre"] : BCTr(@"Mac sin nombre");
        NSString *seen = [m[@"vista"] isKindOfClass:NSNumber.class] ? [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[m[@"vista"] doubleValue]]] : @"";
        NSTextField *l = [self label:seen.length ? [NSString stringWithFormat:BCTr(@"%@\nÚltimo uso: %@"), name, seen] : name size:12.5 bold:NO];
        NSButton *b = [NSButton buttonWithTitle:BCTr(@"Liberar este Mac") target:self action:@selector(releaseListed:)];
        b.tag = (NSInteger)i;
        NSView *flex = [NSView new];
        [flex setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *row = [NSStackView stackViewWithViews:@[[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"laptopcomputer" accessibilityDescription:nil]], l, flex, b]];
        row.spacing = 10;
        [self.machinesStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:self.machinesStack.widthAnchor].active = YES;
    }];
}

- (BOOL)readFields:(NSString **)lic email:(NSString **)email
{
    NSString *e = [self.emailField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *l = BCNormalizeLicense(self.licenseField.stringValue);
    if (![e containsString:@"@"] || ![e containsString:@"."]) { [self showError:BCLicenseErrorText(@"correo", nil) machines:nil]; [self.sheet makeFirstResponder:self.emailField]; return NO; }
    if (!l) { [self showError:BCLicenseErrorText(@"formato", nil) machines:nil]; [self.sheet makeFirstResponder:self.licenseField]; return NO; }
    self.licenseField.stringValue = l;
    *lic = l; *email = e;
    return YES;
}

- (void)activate:(id)sender
{
    NSString *lic, *email;
    if (![self readFields:&lic email:&email]) return;
    [self setBusy:YES];
    [self activateLicense:lic email:email equipo:nil save:YES completion:^(NSDictionary *cert, NSString *error, NSDictionary *r) {
        [self setBusy:NO];
        if (cert) { NSLog(@"[licencia] activada a nombre de %@", cert[@"email"]); [self closeSheet]; return; }
        [self showError:BCLicenseErrorText(error, r) machines:[error isEqual:@"limite_equipos"] ? r[@"equipos"] : nil];
        if ([@[@"prueba_terminada", @"prueba_usada"] containsObject:error]) [self setBuyTitle:BCTr(@"Comprar mi licencia de por vida")];
    }];
}

- (void)releaseListed:(NSButton *)sender
{
    NSDictionary *m = sender.tag < (NSInteger)self.machines.count ? self.machines[sender.tag] : nil;
    NSString *lic, *email;
    if (![m[@"equipo"] isKindOfClass:NSString.class] || ![self readFields:&lic email:&email]) return;
    [self setBusy:YES];
    [self releaseMachine:m[@"equipo"] license:lic email:email completion:^(BOOL ok, NSString *error) {
        [self setBusy:NO];
        if (!ok) { [self showError:BCLicenseErrorText(error ?: @"sin_conexion", nil) machines:self.machines]; return; }
        [self activate:nil];   // con el hueco libre, se activa este Mac
    }];
}

#pragma mark Menú «Licencia…»

- (void)showLicenseInfo
{
    NSAlert *a = [NSAlert new];
    a.messageText = [BCTr(@"Licencia de ") stringByAppendingString:kProduct];
    if (self.skip) {
        a.informativeText = @"Modo de pruebas: la comprobación de licencia está desactivada (BC_SKIP_LICENSE=1).";
        [a runModal];
        return;
    }
    NSDictionary *c = [self storedCertificate];
    if (!c) { [self presentActivation]; return; }
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:(BCUsesEnglish() ? @"en_US" : @"es_ES")];
    df.dateStyle = NSDateFormatterLongStyle;
    NSString *who = [c[@"nombre"] isKindOfClass:NSString.class] && [c[@"nombre"] length] ? c[@"nombre"] : c[@"email"];
    NSString *until = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[c[@"caduca"] doubleValue]]];
    BOOL trial = c[@"prueba"] != nil, current = [self certIsCurrent:c];
    NSString *state;
    if (trial) {
        NSInteger d = [self trialDaysLeft:c];
        state = current ? [NSString stringWithFormat:BCTr(@"Prueba gratis · %@ (hasta el %@).\nCompra con este mismo correo y se convierte en tu licencia de por vida, sin reinstalar nada."),
                           d == 1 ? BCTr(@"último día") : [NSString stringWithFormat:BCTr(@"quedan %ld días"), (long)d], until]
                        : BCTr(@"Tu prueba gratis ha terminado.");
        a.messageText = [BCTr(@"Tu prueba de ") stringByAppendingString:kProduct];
    } else {
        state = current ? BCTr(@"Licencia de por vida · activada en este Mac.")
                        : BCTr(@"Licencia de por vida. Conéctate a internet un momento para confirmarla.");
        a.messageText = [BCTr(@"Tu licencia de ") stringByAppendingString:kProduct];
    }
    a.informativeText = [NSString stringWithFormat:BCTr(@"%@\n\nA nombre de: %@\nCorreo: %@\nLicencia: %@\nEste Mac: %@"),
                         state, who, c[@"email"], c[@"lic"], BCLicense.machineName];
    if (trial) [a addButtonWithTitle:BCTr(@"Comprar licencia de por vida")];
    [a addButtonWithTitle:BCTr(@"Cerrar")];
    [a addButtonWithTitle:BCTr(@"Desactivar este Mac…")];
    NSModalResponse resp = [a runModal];
    if (trial && resp == NSAlertFirstButtonReturn) { [self openBuy:nil]; return; }
    if (resp != (trial ? NSAlertThirdButtonReturn : NSAlertSecondButtonReturn)) return;
    [self confirmDeactivate:c];
}

- (void)confirmDeactivate:(NSDictionary *)c
{
    if ([self busyOnAir]) {
        NSAlert *b = [NSAlert new];
        b.messageText = BCTr(@"Ahora no se puede desactivar");
        b.informativeText = BCTr(@"Termina la grabación o la emisión antes de desactivar este Mac.");
        [b runModal];
        return;
    }
    NSAlert *q = [NSAlert new];
    q.messageText = BCTr(@"¿Desactivar este Mac?");
    q.informativeText = [NSString stringWithFormat:BCTr(@"Liberarás una de las activaciones de tu licencia para usarla en otro Mac. Para volver a usar %@ aquí tendrás que escribir de nuevo tu correo y tu licencia."), kProduct];
    [q addButtonWithTitle:BCTr(@"Desactivar")];
    [q addButtonWithTitle:BCTr(@"Cancelar")];
    q.buttons.firstObject.hasDestructiveAction = YES;
    if ([q runModal] != NSAlertFirstButtonReturn) return;
    [self releaseMachine:BCLicense.machineID license:c[@"lic"] email:c[@"email"] completion:^(BOOL ok, NSString *error) {
        if (!ok) {
            NSAlert *e = [NSAlert new];
            e.messageText = BCTr(@"No se ha podido desactivar");
            e.informativeText = BCLicenseErrorText(error ?: @"sin_conexion", nil);
            [e runModal];
            return;
        }
        [self forgetCertificate];
        NSLog(@"[licencia] este Mac se ha desactivado");
        [self presentActivation];
    }];
}

#pragma mark Pruebas

static id BCWait(void (^start)(void (^finish)(id)))
{
    __block id out = nil; __block BOOL done = NO;
    start(^(id r) { out = r; done = YES; });
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:40];
    while (!done && limit.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    return out;
}

+ (int)runSelfTest:(NSArray *)args
{
    NSUInteger i = [args indexOfObject:@"--selftest-license"];
    if (i == NSNotFound || i + 2 >= args.count) { fprintf(stderr, "LICENCIA uso: --selftest-license CORREO LICENCIA [revocada]\n"); return 2; }
    NSString *email = args[i + 1], *lic = args[i + 2];
    BOOL revoked = i + 3 < args.count && [args[i + 3] isEqual:@"revocada"];
    BCLicense *L = BCLicense.shared;
    __block int fails = 0;
    void (^check)(BOOL, NSString *) = ^(BOOL ok, NSString *what) { fprintf(stderr, "LICENCIA %s %s\n", ok ? "OK  " : "FALLO", what.UTF8String); if (!ok) fails++; };
    NSDictionary *(^act)(NSString *, NSString *, NSString *, BOOL) = ^NSDictionary *(NSString *l, NSString *e, NSString *eq, BOOL save) {
        return BCWait(^(void (^fin)(id)) {
            [L activateLicense:l email:e equipo:eq save:save completion:^(NSDictionary *c, NSString *err, NSDictionary *r) {
                fin(@{@"cert": c ?: NSNull.null, @"error": err ?: @"", @"r": r ?: @{}}); }];
        });
    };
    NSString *(^rel)(NSString *) = ^NSString *(NSString *eq) {
        return BCWait(^(void (^fin)(id)) {
            [L releaseMachine:eq license:lic email:email completion:^(BOOL ok, NSString *err) { fin(ok ? @"ok" : (err ?: @"error")); }];
        });
    };
    fprintf(stderr, "LICENCIA equipo=%s nombre=%s\n", BCLicense.machineID.UTF8String, BCLicense.machineName.UTF8String);
    check(BCLicense.machineID.length == 64 && [BCLicense.machineID isEqual:BCLicense.machineID], @"identificador estable del Mac (SHA-256)");
    check(BCNormalizeLicense([kPrefix.lowercaseString stringByAppendingString:@"-abcd efgh-ijkl–mnop "]) != nil && BCNormalizeLicense([kPrefix stringByAppendingString:@"-123"]) == nil, @"normalización del formato de licencia");
    if (gDJ) check([BCNormalizeLicense(@"bc-abcd efgh-ijkl–mnop") isEqual:@"BC-ABCD-EFGH-IJKL-MNOP"] && [BCNormalizeLicense(@"dj-abcd-efgh-ijkl-mnop") hasPrefix:@"DJ-"], @"el DJ suelto acepta también la licencia del Pro (BC-)");

    if (revoked) {
        NSDictionary *r = act(lic, email, nil, YES);
        check([r[@"error"] isEqual:@"licencia_revocada"], [NSString stringWithFormat:@"licencia revocada rechazada (%@): %@", r[@"error"], BCLicenseErrorText(r[@"error"], r[@"r"])]);
        return fails ? 1 : 0;
    }

    [L forgetCertificate];
    check(![L certIsCurrent:[L storedCertificate]], @"sin certificado al principio");
    NSDictionary *r = act(lic, email, nil, YES);
    NSDictionary *c = [r[@"cert"] isKindOfClass:NSDictionary.class] ? r[@"cert"] : nil;
    check(c != nil, [NSString stringWithFormat:BCTr(@"activación en este Mac (%@)"), r[@"error"]]);
    check([[L storedCertificate][@"lic"] isEqual:lic] && L.valid, @"certificado guardado, firma Ed25519 correcta y vigente");
    double days = ([c[@"caduca"] doubleValue] - NSDate.date.timeIntervalSince1970) / 86400;
    check(days > 29 && days <= 30.01, [NSString stringWithFormat:BCTr(@"caduca en %.1f días a nombre de %@"), days, c[@"nombre"]]);

    // Manipulación: cambiar un byte de los datos o de la firma invalida el certificado.
    NSString *datos = r[@"r"][@"datos"], *firma = r[@"r"][@"firma"];
    check([BCLicense verifyCertificate:datos signature:firma] != nil, @"firma auténtica aceptada");
    check([BCLicense verifyCertificate:[datos stringByReplacingOccurrencesOfString:@"\"caduca\":" withString:@"\"caduca\":9"] signature:firma] == nil, @"datos manipulados rechazados");
    NSMutableData *bad = [[NSData alloc] initWithBase64EncodedString:firma options:0].mutableCopy; ((unsigned char *)bad.mutableBytes)[5] ^= 1;
    check([BCLicense verifyCertificate:datos signature:[bad base64EncodedStringWithOptions:0]] == nil, @"firma alterada rechazada");
    if (gDJ) {   // DJ Caster Boig: una licencia, un Mac
        fprintf(stderr, "LICENCIA producto: %s · %s\n", kProduct.UTF8String, BCServer().UTF8String);
        NSDictionary *full = act(lic, email, @"prueba-otro-mac-0001", NO);
        check([full[@"error"] isEqual:@"limite_equipos"] && [full[@"r"][@"equipos"] count] == 1, [NSString stringWithFormat:@"segundo Mac rechazado: %@", BCLicenseErrorText(full[@"error"], full[@"r"])]);
        NSDictionary *w = act(lic, [@"x" stringByAppendingString:email], nil, NO);
        check([w[@"error"] isEqual:@"licencia_o_correo_incorrectos"], @"correo incorrecto rechazado");
        // Liberar este Mac, activar el otro y comprobar que su certificado no vale aquí; después, volver.
        check([rel(BCLicense.machineID) isEqual:@"ok"], @"liberar este Mac");
        NSDictionary *o = act(lic, email, @"prueba-otro-mac-0001", NO);
        check(o[@"cert"] != NSNull.null, @"activado en el otro Mac tras liberar");
        [L saveDatos:o[@"r"][@"datos"] firma:o[@"r"][@"firma"]];
        check([L storedCertificate] == nil, @"certificado copiado de otro Mac rechazado");
        check([rel(@"prueba-otro-mac-0001") isEqual:@"ok"], @"liberar el otro Mac");
        check(act(lic, email, nil, YES)[@"cert"] != NSNull.null && L.valid, @"este Mac activado de nuevo");
        goto renovar;
    }
    // Un certificado de otro Mac no vale aquí.
    {
    NSDictionary *o = act(lic, email, @"prueba-otro-mac-0001", NO);
    check(o[@"cert"] != NSNull.null, @"segundo Mac (simulado) activado");
    [L saveDatos:o[@"r"][@"datos"] firma:o[@"r"][@"firma"]];
    check([L storedCertificate] == nil, @"certificado copiado de otro Mac rechazado");
    [L saveDatos:datos firma:firma];

    NSDictionary *w = act(lic, [@"x" stringByAppendingString:email], nil, NO);
    check([w[@"error"] isEqual:@"licencia_o_correo_incorrectos"], [NSString stringWithFormat:@"correo incorrecto: %@", BCLicenseErrorText(w[@"error"], w[@"r"])]);
    NSDictionary *full = act(lic, email, @"prueba-otro-mac-0002", NO);
    NSArray *eqs = full[@"r"][@"equipos"];
    check([full[@"error"] isEqual:@"limite_equipos"] && eqs.count == 2, [NSString stringWithFormat:@"tercer Mac: %@ (%lu Mac en la lista)", BCLicenseErrorText(full[@"error"], full[@"r"]), (unsigned long)eqs.count]);
    for (NSDictionary *m in eqs) fprintf(stderr, "LICENCIA      · %s (%s)\n", [m[@"nombre"] description].UTF8String, [[m[@"equipo"] description] substringToIndex:MIN(12u, [m[@"equipo"] description].length)].UTF8String);
    check([rel(@"prueba-otro-mac-0001") isEqual:@"ok"], @"liberar el segundo Mac");
    check(act(lic, email, @"prueba-otro-mac-0002", NO)[@"cert"] != NSNull.null, @"tercer Mac activado tras liberar");
    check([rel(@"prueba-otro-mac-0002") isEqual:@"ok"], @"liberar el tercer Mac");
    }
renovar:;

    // Renovación: vuelve a pedir el certificado con los datos guardados.
    L.cert = [L storedCertificate]; L.lastRenewAttempt = nil;
    double before = [L.cert[@"emitido"] doubleValue];
    [NSThread sleepForTimeInterval:1.2];
    BCWait(^(void (^fin)(id)) {
        [L activateLicense:L.cert[@"lic"] email:L.cert[@"email"] equipo:nil save:YES completion:^(NSDictionary *cc, NSString *e, NSDictionary *rr) { fin(@1); }];
    });
    check([[L storedCertificate][@"emitido"] doubleValue] > before, @"renovación guarda un certificado nuevo");

    if ([args containsObject:@"--keep"]) { fprintf(stderr, "LICENCIA se conserva la activación de este Mac\n"); return fails ? 1 : 0; }
    check([rel(BCLicense.machineID) isEqual:@"ok"], @"desactivar este Mac en el servidor");
    [L forgetCertificate];
    check(!L.valid, @"sin certificado tras desactivar");
    return fails ? 1 : 0;
}

- (void)debugFill:(NSString *)email license:(NSString *)lic
{
    self.emailField.stringValue = email ?: @"";
    self.licenseField.stringValue = lic ?: @"";
}

@end
