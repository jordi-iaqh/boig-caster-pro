#import "BCLanguage.h"
#import "Updater.h"
#import "License.h"

@interface BCUpdater ()
@property (nonatomic, readwrite) NSString *available;
@property (nonatomic, strong) NSTimer *timer;
@end

@implementation BCUpdater

+ (instancetype)shared { static BCUpdater *u; static dispatch_once_t o; dispatch_once(&o, ^{ u = [BCUpdater new]; }); return u; }

+ (NSString *)current { return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0"; }

+ (BOOL)version:(NSString *)a isNewerThan:(NSString *)b
{
    NSArray *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger p = i < x.count ? [x[i] integerValue] : 0, q = i < y.count ? [y[i] integerValue] : 0;
        if (p != q) return p > q;
    }
    return NO;
}

- (NSURL *)downloadURL
{
    NSString *lic = BCLicense.shared.licenseKey;
    NSString *s = lic.length ? [NSString stringWithFormat:@"%@/actualizar?l=%@", BCLicense.serverURL,
                                [lic stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]]
                             : BCLicense.buyURL;
    if (lic.length && !BCLicense.isDJCaster) s = [s stringByAppendingString:BCUsesEnglish() ? @"&lang=en" : @"&lang=es"];
    return [NSURL URLWithString:s];
}

- (void)fetch:(void (^)(NSString *latest))done
{
    NSURL *u = [NSURL URLWithString:[BCLicense.serverURL stringByAppendingString:@"/api/version"]];
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    [rq setValue:[[BCLicense.productName stringByReplacingOccurrencesOfString:@" " withString:@""] stringByAppendingFormat:@"/%@", BCUpdater.current] forHTTPHeaderField:@"User-Agent"];
    [[NSURLSession.sharedSession dataTaskWithRequest:rq completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSString *v = [j isKindOfClass:NSDictionary.class] && [j[@"version"] isKindOfClass:NSString.class] ? j[@"version"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (v) {
                self.available = [BCUpdater version:v isNewerThan:BCUpdater.current] ? v : nil;
                self.menuItem.title = self.available ? [NSString stringWithFormat:BCTr(@"⬆︎ Actualizar a la versión %@…"), self.available] : BCTr(@"Buscar actualizaciones…");
            }
            if (done) done(v);
        });
    }] resume];
}

- (void)start
{
    // Al abrir: si hay versión nueva, avisa una sola vez por versión (la app aún no está emitiendo).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [self fetch:^(NSString *latest) {
            NSString *k = BCLicense.isDJCaster ? @"BCUpdaterAvisadaDJ" : @"BCUpdaterAvisada";
            if (self.available && ![[NSUserDefaults.standardUserDefaults stringForKey:k] isEqual:self.available]) {
                [NSUserDefaults.standardUserDefaults setObject:self.available forKey:k];
                [self showResult:latest];
            }
        }];
    });
    // Después, una vez al día solo cambia el texto del menú (no interrumpe nunca).
    self.timer = [NSTimer scheduledTimerWithTimeInterval:24 * 3600 repeats:YES block:^(NSTimer *t) { [self fetch:nil]; }];
}

- (void)checkNow { [self fetch:^(NSString *latest) { [self showResult:latest]; }]; }

- (void)showResult:(NSString *)latest
{
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *a = [NSAlert new];
    if (self.available) {
        a.messageText = [NSString stringWithFormat:BCTr(@"Hay una versión nueva de %@: %@"), BCLicense.productName, self.available];
        a.informativeText = [NSString stringWithFormat:BCTr(@"Tienes la %@. Descárgala desde tu página personal, abre el archivo descargado y arrastra %@ a Aplicaciones (elige Reemplazar). Tu licencia y tus ajustes se conservan."), BCUpdater.current, BCLicense.productName];
        [a addButtonWithTitle:BCTr(@"Descargar")]; [a addButtonWithTitle:BCTr(@"Más tarde")];
        if ([a runModal] == NSAlertFirstButtonReturn) [NSWorkspace.sharedWorkspace openURL:self.downloadURL];
    } else if (latest) {
        a.messageText = BCTr(@"Tienes la última versión");
        a.informativeText = [NSString stringWithFormat:BCTr(@"%@ %@ está al día."), BCLicense.productName, BCUpdater.current];
        [a runModal];
    } else {
        a.messageText = BCTr(@"No se pudo comprobar");
        a.informativeText = BCTr(@"Revisa tu conexión a internet y vuelve a intentarlo.");
        [a runModal];
    }
}

@end
