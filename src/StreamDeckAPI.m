#import "BCLanguage.h"
#import "StreamDeckAPI.h"
#import "Engine.h"
#import "Shortcuts.h"
#import "ControlSurface.h"
#import "Teleprompter.h"
#import "Captions.h"
#import <Network/Network.h>
#import <Security/Security.h>
#include <ifaddrs.h>
#include <arpa/inet.h>
#include <net/if.h>

static NSString *const kEnabled = @"BCDeckEnabled", *const kPort = @"BCDeckPort", *const kLAN = @"BCDeckLAN", *const kKey = @"BCDeckKey";

@interface BCDeckAPI () <NSTableViewDataSource, NSTableViewDelegate>
@end
@implementation BCDeckAPI {
    nw_listener_t _listener; NSMutableSet *_clients; NSString *_status;
    NSWindow *_panel; NSButton *_enabled, *_lan; NSTextField *_port, *_keyField, *_statusField, *_hint; NSTableView *_table;
    NSArray<NSArray<NSString *> *> *_rows;   // [título, ruta]
}
+ (instancetype)shared { static BCDeckAPI *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCDeckAPI new]; }); return s; }
- (NSString *)status { return _status ?: BCTr(@"Apagada"); }
- (NSString *)key {
    NSString *k = [NSUserDefaults.standardUserDefaults stringForKey:kKey];
    if (k.length < 8) {
        uint8_t b[8]; if (SecRandomCopyBytes(kSecRandomDefault, sizeof b, b) != errSecSuccess) arc4random_buf(b, sizeof b);
        NSMutableString *s = [NSMutableString string]; for (int i = 0; i < 8; i++) [s appendFormat:@"%02x", b[i]];
        k = s; [NSUserDefaults.standardUserDefaults setObject:k forKey:kKey];
    }
    return k;
}
- (NSInteger)port { NSInteger p = [NSUserDefaults.standardUserDefaults integerForKey:kPort]; return p >= 1024 && p <= 65535 ? p : 8099; }
- (BOOL)enabled { id v = [NSUserDefaults.standardUserDefaults objectForKey:kEnabled]; return v ? [v boolValue] : YES; }
- (BOOL)lan { return [NSUserDefaults.standardUserDefaults boolForKey:kLAN]; }
+ (NSString *)lanAddress {
    struct ifaddrs *list = NULL; NSString *found = nil;
    if (getifaddrs(&list) == 0) {
        for (struct ifaddrs *a = list; a; a = a->ifa_next) {
            if (!a->ifa_addr || a->ifa_addr->sa_family != AF_INET || (a->ifa_flags & IFF_LOOPBACK) || !(a->ifa_flags & IFF_UP)) continue;
            char buf[INET_ADDRSTRLEN]; inet_ntop(AF_INET, &((struct sockaddr_in *)a->ifa_addr)->sin_addr, buf, sizeof buf);
            NSString *ip = @(buf); if ([ip hasPrefix:@"169.254."]) continue;
            if (!found || [@(a->ifa_name) isEqual:@"en0"]) found = ip;
        }
        freeifaddrs(list);
    }
    return found;
}
- (NSString *)baseURL { return [NSString stringWithFormat:@"http://%@:%ld", self.lan ? (BCDeckAPI.lanAddress ?: @"127.0.0.1") : @"127.0.0.1", (long)self.port]; }

#pragma mark Servidor

- (void)stop {
    if (_listener) nw_listener_cancel(_listener); _listener = nil;
    for (nw_connection_t c in _clients.copy) nw_connection_cancel(c);
    [_clients removeAllObjects]; _status = BCTr(@"Apagada");
}
- (void)start {
    [self stop];
    if (!self.enabled) { [self refreshPanel]; return; }
    nw_parameters_t p = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    NSString *port = @(self.port).stringValue;
    if (!self.lan) nw_parameters_set_local_endpoint(p, nw_endpoint_create_host("127.0.0.1", port.UTF8String));
    nw_listener_t l = self.lan ? nw_listener_create_with_port(port.UTF8String, p) : nw_listener_create(p);
    if (!l) { _status = BCTr(@"No se pudo crear el servidor"); [self refreshPanel]; return; }
    _listener = l; _clients = [NSMutableSet set]; _status = BCTr(@"Arrancando…");
    nw_listener_set_queue(l, dispatch_get_main_queue());
    __weak BCDeckAPI *ws = self; __weak nw_listener_t wl = l;
    nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t st, nw_error_t err) {
        BCDeckAPI *me = ws; if (!me || me->_listener != wl) return;
        if (st == nw_listener_state_ready) { me->_status = [NSString stringWithFormat:BCTr(@"Escuchando en %@"), me.baseURL]; MRLog(@"API Stream Deck: %@", me.baseURL); }
        if (st == nw_listener_state_failed) { me->_status = [NSString stringWithFormat:BCTr(@"El puerto %ld está ocupado: elige otro"), (long)me.port]; nw_listener_cancel(wl); me->_listener = nil; }
        [me refreshPanel];
    });
    nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) { BCDeckAPI *me = ws; if (!me || me->_clients.count > 32) { nw_connection_cancel(c); return; } [me accept:c]; });
    nw_listener_start(l);
}
- (void)accept:(nw_connection_t)c {
    [_clients addObject:c]; nw_connection_set_queue(c, dispatch_get_main_queue()); nw_connection_start(c);
    nw_endpoint_t ep = nw_connection_copy_endpoint(c); const char *host = nw_endpoint_get_hostname(ep);
    BOOL remote = !(host && (strcmp(host, "127.0.0.1") == 0 || strcmp(host, "::1") == 0));
    __weak nw_connection_t wc = c;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ nw_connection_t x = wc; if (x && [self->_clients containsObject:x]) [self finish:x]; });
    [self receive:c buffer:[NSMutableData data] remote:remote];
}
- (void)finish:(nw_connection_t)c { [_clients removeObject:c]; nw_connection_cancel(c); }
- (void)receive:(nw_connection_t)c buffer:(NSMutableData *)buf remote:(BOOL)remote {
    nw_connection_receive(c, 1, 8192, ^(dispatch_data_t data, nw_content_context_t ctx, bool complete, nw_error_t error) {
        if (![self->_clients containsObject:c]) return;
        if (error || !data) { [self finish:c]; return; }
        dispatch_data_apply(data, ^bool(dispatch_data_t r, size_t off, const void *ptr, size_t size) { [buf appendBytes:ptr length:size]; return true; });
        NSRange end = [buf rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding] options:0 range:NSMakeRange(0, buf.length)];
        if (end.location == NSNotFound) { if (buf.length > 8192 || complete) [self finish:c]; else [self receive:c buffer:buf remote:remote]; return; }
        NSString *head = [[NSString alloc] initWithData:[buf subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding] ?: @"";
        NSArray *first = [[head componentsSeparatedByString:@"\r\n"].firstObject componentsSeparatedByString:@" "];
        NSDictionary *res = first.count == 3 && ([first[0] isEqual:@"GET"] || [first[0] isEqual:@"POST"]) ? [self handlePath:first[1] remote:remote] : @{@"code":@400, @"ok":@NO, @"error":BCTr(@"Petición no válida")};
        NSInteger code = [res[@"code"] integerValue] ?: 200; NSMutableDictionary *body = [res mutableCopy]; [body removeObjectForKey:@"code"];
        NSData *json = [NSJSONSerialization dataWithJSONObject:body options:NSJSONWritingPrettyPrinted error:nil];
        NSString *hdr = [NSString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: %lu\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
                         (long)code, code == 200 ? @"OK" : code == 401 ? @"Unauthorized" : code == 404 ? @"Not Found" : @"Bad Request", (unsigned long)json.length];
        NSMutableData *out = [[hdr dataUsingEncoding:NSUTF8StringEncoding] mutableCopy]; [out appendData:json];
        dispatch_data_t dd = dispatch_data_create(out.bytes, out.length, dispatch_get_main_queue(), ^{ (void)out; });
        nw_connection_send(c, dd, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t e) { [self finish:c]; });
    });
}

#pragma mark Órdenes

static NSDictionary *okMsg(NSString *m) { return @{@"ok":@YES, @"mensaje":m}; }
static NSDictionary *bad(NSString *m) { return @{@"ok":@NO, @"error":m, @"code":@400}; }
- (MRInput *)inputFor:(NSString *)v {
    if (!v.length) return nil; MREngine *e = MREngine.shared;
    NSInteger n = v.integerValue; if (n > 0 && [v stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet].length == 0) { for (MRInput *i in e.inputs) if (i.number == n) return i; return nil; }
    for (MRInput *i in e.inputs) if ([i.title localizedCaseInsensitiveCompare:v] == NSOrderedSame) return i;
    for (MRInput *i in e.inputs) if ([i.title localizedCaseInsensitiveContainsString:v]) return i;
    return nil;
}
- (NSArray<NSString *> *)allActions {
    NSMutableOrderedSet *s = [NSMutableOrderedSet orderedSetWithArray:BCKeyboardActions()];
    [s addObjectsFromArray:@[@"Diapositiva siguiente", @"Diapositiva anterior", @"STREAM 1", @"STREAM 2", @"STREAM 3"]];
    return s.array;
}
- (NSDictionary *)handlePath:(NSString *)pathAndQuery remote:(BOOL)remote {
    NSURLComponents *u = [NSURLComponents componentsWithString:[@"http://x" stringByAppendingString:pathAndQuery ?: @"/"]];
    NSMutableDictionary *q = [NSMutableDictionary dictionary]; for (NSURLQueryItem *it in u.queryItems) q[it.name.lowercaseString] = it.value ?: @"";
    NSString *path = u.path.lowercaseString ?: @"/";
    if ([path hasSuffix:@"/"] && path.length > 1) path = [path substringToIndex:path.length - 1];
    if (![q[@"clave"] isEqual:self.key] && ![q[@"key"] isEqual:self.key]) return @{@"ok":@NO, @"error":BCTr(@"Falta la clave o no es correcta. Copia la URL desde Paneles → Stream Deck y Companion."), @"code":@401};
    MREngine *e = MREngine.shared;
    NSString *acc = [q[@"accion"] ?: q[@"action"] ?: @"" lowercaseString];
    if ([path isEqual:@"/api/estado"] || [path isEqual:@"/api"]) return @{@"ok":@YES, @"estado":self.stateProvider ? self.stateProvider() : @{}};
    if ([path isEqual:@"/api/acciones"]) return @{@"ok":@YES, @"acciones":self.allActions};
    if ([path isEqual:@"/api/accion"]) {
        NSString *name = q[@"nombre"] ?: q[@"name"];
        if (!name.length) return bad(BCTr(@"Indica «nombre» (consulta /api/acciones)."));
        NSString *match = nil; for (NSString *a in self.allActions) if ([a caseInsensitiveCompare:name] == NSOrderedSame) match = a;
        if (!match) return bad([NSString stringWithFormat:BCTr(@"Acción desconocida: %@"), name]);
        if (!self.perform) return bad(BCTr(@"La mesa aún no está lista."));
        if([BCMarkerActions() containsObject:match] && !e.recording && !e.multicorderActive)return bad(BCTr(@"Inicia REC o MultiCorder para marcar momentos."));
        self.perform(match); return okMsg(match);
    }
    if ([path isEqual:@"/api/entrada"]) {
        MRInput *i = [self inputFor:q[@"n"] ?: q[@"entrada"]]; if (!i) return bad(BCTr(@"No existe esa entrada (usa n=número o nombre)."));
        NSString *d = [q[@"destino"] ?: @"preview" lowercaseString];
        if ([d hasPrefix:@"prog"]) { [e cutTo:i]; return okMsg([NSString stringWithFormat:BCTr(@"Entrada %ld a Programa"), (long)i.number]); }
        [e setPreview:i]; return okMsg([NSString stringWithFormat:BCTr(@"Entrada %ld a Preview"), (long)i.number]);
    }
    if ([path isEqual:@"/api/texto"]) {
        MRInput *i = [self inputFor:q[@"n"] ?: q[@"entrada"]]; if (!i || i.kind != MRInputKindTitle) return bad(BCTr(@"Indica una entrada de rótulo en «n»."));
        [e updateInput:i settings:@{@"text":q[@"texto"] ?: @""}]; return okMsg(BCTr(@"Texto cambiado"));
    }
    if ([path isEqual:@"/api/audio"]) {
        MRInput *i = [self inputFor:q[@"n"] ?: q[@"entrada"]]; if (!i) return bad(BCTr(@"No existe esa entrada."));
        BOOL mute = [acc isEqual:@"silenciar"] ? YES : [acc isEqual:@"activar"] ? NO : ![e isMuted:i];
        [e setMuted:mute input:i]; return okMsg(mute ? BCTr(@"Silenciada") : BCTr(@"Con sonido"));
    }
    if ([path isEqual:@"/api/diapositiva"]) {
        MRInput *i = q[@"entrada"] ? [self inputFor:q[@"entrada"]] : [e activeSlidesInput]; if (!i) return bad(BCTr(@"No hay ninguna entrada de diapositivas."));
        if ([acc isEqual:@"anterior"]) [e slideStep:-1 input:i];
        else if ([acc isEqual:@"primera"]) [e slideGo:0 input:i];
        else if ([acc isEqual:@"ir"]) [e slideGo:MAX(0, [q[@"n"] integerValue] - 1) input:i];
        else [e slideStep:1 input:i];
        return okMsg([NSString stringWithFormat:BCTr(@"Diapositiva %ld"), (long)[i.settingsSnapshot[@"mesaSlideIndex"] integerValue] + 1]);
    }
    if ([path isEqual:@"/api/teleprompter"]) {
        BCTeleprompter *t = BCTeleprompter.shared;
        if ([acc isEqual:@"reproducir"]) { if (!t.playing) [t togglePlay]; }
        else if ([acc isEqual:@"pausar"]) { if (t.playing) [t togglePlay]; }
        else if ([acc isEqual:@"inicio"]) [t restart];
        else if ([acc isEqual:@"subir"]) [t nudge:-MAX(1, [q[@"lineas"] doubleValue])];
        else if ([acc isEqual:@"bajar"]) [t nudge:MAX(1, [q[@"lineas"] doubleValue])];
        else if ([acc isEqual:@"pantalla"]) [t showDisplay];
        else if ([acc isEqual:@"abrir"]) [t showControls];
        else [t togglePlay];
        return @{@"ok":@YES, @"teleprompter":t.statusInfo};
    }
    if ([path isEqual:@"/api/subtitulos"]) {
        BCCaptions *c = BCCaptions.shared;
        [c setActive:[acc isEqual:@"activar"] ? YES : [acc isEqual:@"quitar"] || [acc isEqual:@"desactivar"] ? NO : !c.active];
        return okMsg(c.active ? BCTr(@"Subtítulos en Programa") : BCTr(@"Subtítulos quitados"));
    }
    return @{@"ok":@NO, @"error":@"Ruta desconocida. Rutas: /api/accion, /api/entrada, /api/texto, /api/audio, /api/diapositiva, /api/teleprompter, /api/subtitulos, /api/estado, /api/acciones.", @"code":@404};
}

#pragma mark Panel

- (void)showPanel {
    if (!_panel) [self buildPanel];
    [self reloadRows]; [self refreshPanel]; [_panel makeKeyAndOrderFront:nil];
}
- (void)buildPanel {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 820, 620) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    w.title = BCTr(@"Stream Deck y Companion"); w.releasedWhenClosed = NO; w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.minSize = NSMakeSize(700, 480); [w center];
    NSView *v = w.contentView;
    _enabled = [NSButton checkboxWithTitle:BCTr(@"Activar la API de control") target:self action:@selector(settingsChanged:)]; _enabled.frame = NSMakeRect(16, 584, 220, 22); [v addSubview:_enabled];
    _lan = [NSButton checkboxWithTitle:BCTr(@"Permitir desde la red local (Companion en otro equipo)") target:self action:@selector(settingsChanged:)]; _lan.frame = NSMakeRect(240, 584, 380, 22); [v addSubview:_lan];
    NSTextField *l = [NSTextField labelWithString:BCTr(@"Puerto")]; l.frame = NSMakeRect(640, 586, 50, 18); [v addSubview:l];
    _port = [NSTextField textFieldWithString:@""]; _port.frame = NSMakeRect(690, 582, 70, 24); _port.target = self; _port.action = @selector(settingsChanged:); [v addSubview:_port];
    for (NSView *x in @[_enabled, _lan, l, _port]) x.autoresizingMask = NSViewMinYMargin;
    _statusField = [NSTextField labelWithString:@""]; _statusField.frame = NSMakeRect(16, 556, 500, 20); _statusField.autoresizingMask = NSViewMinYMargin; [v addSubview:_statusField];
    l = [NSTextField labelWithString:BCTr(@"Clave")]; l.frame = NSMakeRect(530, 558, 40, 18); l.autoresizingMask = NSViewMinYMargin | NSViewMinXMargin; [v addSubview:l];
    _keyField = [NSTextField labelWithString:@""]; _keyField.selectable = YES; _keyField.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    _keyField.frame = NSMakeRect(572, 558, 150, 18); _keyField.autoresizingMask = NSViewMinYMargin | NSViewMinXMargin; [v addSubview:_keyField];
    NSButton *nk = [NSButton buttonWithTitle:BCTr(@"Nueva clave") target:self action:@selector(newKey:)]; nk.frame = NSMakeRect(722, 550, 90, 30); nk.autoresizingMask = NSViewMinYMargin | NSViewMinXMargin; [v addSubview:nk];
    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(16, 96, 788, 448)]; sv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; sv.hasVerticalScroller = YES; sv.borderType = NSBezelBorder;
    _table = [[NSTableView alloc] initWithFrame:sv.bounds]; _table.usesAlternatingRowBackgroundColors = YES; _table.rowHeight = 22; _table.dataSource = self; _table.delegate = self;
    _table.doubleAction = @selector(copyRow:); _table.target = self;
    NSTableColumn *c1 = [[NSTableColumn alloc] initWithIdentifier:@"t"]; c1.title = BCTr(@"Botón"); c1.width = 250;
    NSTableColumn *c2 = [[NSTableColumn alloc] initWithIdentifier:@"u"]; c2.title = BCTr(@"URL (doble clic para copiar)"); c2.width = 520;
    [_table addTableColumn:c1]; [_table addTableColumn:c2]; sv.documentView = _table; [v addSubview:sv];
    NSButton *cp = [NSButton buttonWithTitle:BCTr(@"Copiar URL") target:self action:@selector(copyRow:)]; cp.frame = NSMakeRect(10, 56, 130, 32); [v addSubview:cp];
    NSButton *test = [NSButton buttonWithTitle:BCTr(@"Probar") target:self action:@selector(testRow:)]; test.frame = NSMakeRect(144, 56, 100, 32); test.toolTip = BCTr(@"Ejecuta la URL seleccionada, como si la pulsaras en la Stream Deck"); [v addSubview:test];
    NSButton *all = [NSButton buttonWithTitle:BCTr(@"Copiar todas (texto)") target:self action:@selector(copyAll:)]; all.frame = NSMakeRect(248, 56, 170, 32); [v addSubview:all];
    _hint = [NSTextField wrappingLabelWithString:BCTr(@"Stream Deck: añade la acción «Sitio web» (Sistema), pega la URL y marca «Acceder en segundo plano» (GET). Companion: módulo «Generic HTTP», acción «GET», con la misma URL. Las URLs llevan tu clave: no las compartas.")];
    _hint.frame = NSMakeRect(16, 8, 788, 44); _hint.textColor = NSColor.secondaryLabelColor; _hint.autoresizingMask = NSViewWidthSizable; [v addSubview:_hint];
    _panel = w;
}
- (void)refreshPanel {
    if (!_panel) return;
    _enabled.state = self.enabled; _lan.state = self.lan; _port.stringValue = @(self.port).stringValue; _keyField.stringValue = self.key;
    _statusField.stringValue = self.status; _statusField.textColor = _listener ? NSColor.systemGreenColor : NSColor.secondaryLabelColor;
    [self reloadRows];
}
- (void)reloadRows {
    NSMutableArray *rows = [NSMutableArray array];
    NSString *(^enc)(NSString *) = ^NSString *(NSString *s) { return [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet.mutableCopy]; };
    for (NSString *a in self.allActions) [rows addObject:@[BCActionTitle(a), [NSString stringWithFormat:@"/api/accion?nombre=%@", [enc(a) stringByReplacingOccurrencesOfString:@"&" withString:@"%26"]]]];
    for (MRInput *i in MREngine.shared.inputs) {
        [rows addObject:@[[NSString stringWithFormat:@"%ld · %@ → Preview", (long)i.number, i.title], [NSString stringWithFormat:@"/api/entrada?n=%ld", (long)i.number]]];
        [rows addObject:@[[NSString stringWithFormat:BCTr(@"%ld · %@ → Programa"), (long)i.number, i.title], [NSString stringWithFormat:@"/api/entrada?n=%ld&destino=programa", (long)i.number]]];
        if (i.volmeter) [rows addObject:@[[NSString stringWithFormat:BCTr(@"%ld · %@ · silenciar/activar"), (long)i.number, i.title], [NSString stringWithFormat:@"/api/audio?n=%ld", (long)i.number]]];
    }
    for (NSArray *x in @[@[BCTr(@"Diapositiva siguiente"), @"/api/diapositiva?accion=siguiente"], @[BCTr(@"Diapositiva anterior"), @"/api/diapositiva?accion=anterior"], @[BCTr(@"Primera diapositiva"), @"/api/diapositiva?accion=primera"],
                         @[BCTr(@"Teleprompter: reproducir/pausa"), @"/api/teleprompter?accion=alternar"], @[BCTr(@"Teleprompter: al principio"), @"/api/teleprompter?accion=inicio"],
                         @[BCTr(@"Teleprompter: subir 2 líneas"), @"/api/teleprompter?accion=subir&lineas=2"], @[BCTr(@"Teleprompter: bajar 2 líneas"), @"/api/teleprompter?accion=bajar&lineas=2"],
                         @[BCTr(@"Subtítulos: poner/quitar"), @"/api/subtitulos?accion=alternar"], @[BCTr(@"Estado de la mesa (JSON)"), @"/api/estado"]]) [rows addObject:@[BCTr(x[0]), x[1]]];
    _rows = rows; [_table reloadData];
}
- (NSString *)urlFor:(NSString *)route { return [NSString stringWithFormat:@"%@%@%@clave=%@", self.baseURL, route, [route containsString:@"?"] ? @"&" : @"?", self.key]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r { return [c.identifier isEqual:@"t"] ? _rows[r][0] : [self urlFor:_rows[r][1]]; }
- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)r { return NO; }
- (void)copyRow:(id)s {
    NSInteger r = _table.selectedRow; if (r < 0) return;
    [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:[self urlFor:_rows[r][1]] forType:NSPasteboardTypeString];
    _statusField.stringValue = [NSString stringWithFormat:BCTr(@"Copiada: %@"), _rows[r][0]];
}
- (void)copyAll:(id)s {
    NSMutableString *o = [NSMutableString string]; for (NSArray *r in _rows) [o appendFormat:@"%@\t%@\n", r[0], [self urlFor:r[1]]];
    [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:o forType:NSPasteboardTypeString];
    _statusField.stringValue = BCTr(@"Copiadas todas las URLs (botón y URL separados por tabulador).");
}
- (void)testRow:(id)s {
    NSInteger r = _table.selectedRow; if (r < 0) return;
    NSURL *u = [NSURL URLWithString:[self urlFor:_rows[r][1]]];
    [[NSURLSession.sharedSession dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *resp, NSError *err) {
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_statusField.stringValue = err ? [BCTr(@"Sin respuesta: ") stringByAppendingString:err.localizedDescription] : [j[@"ok"] boolValue] ? [NSString stringWithFormat:@"✓ %@", j[@"mensaje"] ?: BCTr(@"Hecho")] : [NSString stringWithFormat:@"✗ %@", j[@"error"] ?: @"Error"];
        });
    }] resume];
}
- (void)settingsChanged:(id)s {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:_enabled.state == NSControlStateValueOn forKey:kEnabled]; [d setBool:_lan.state == NSControlStateValueOn forKey:kLAN];
    NSInteger p = _port.integerValue; if (p >= 1024 && p <= 65535) [d setInteger:p forKey:kPort];
    [self start];
}
- (void)newKey:(id)s {
    NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"¿Crear una clave nueva?"); a.informativeText = BCTr(@"Los botones que ya tengas configurados dejarán de funcionar hasta que pegues las URLs nuevas.");
    [a addButtonWithTitle:BCTr(@"Crear clave nueva")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    [a beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn) return;
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kKey]; [self refreshPanel];
    }];
}
@end
