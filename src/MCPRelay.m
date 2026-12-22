#import "BCLanguage.h"
#import "MCPRelay.h"
#import "MCPServer.h"
#import "Engine.h"
#import <Security/Security.h>

static NSString *const kDefaultRelay = @"https://boigcaster-relay.bold-sun-36ed.workers.dev";

static NSString *randomToken(NSUInteger bytes) {
    NSMutableData *d = [NSMutableData dataWithLength:bytes];
    if (SecRandomCopyBytes(kSecRandomDefault, bytes, d.mutableBytes) != errSecSuccess) return nil;
    NSString *s = [d base64EncodedStringWithOptions:0];
    s = [s stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    s = [s stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [s stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

@interface BCMCPRelay () <NSURLSessionWebSocketDelegate>
@end

@implementation BCMCPRelay {
    NSString *_status, *_link, *_key, *_relay;
    NSURLSession *_session;
    NSURLSessionWebSocketTask *_ws;
    NSTask *_helper;
    NSFileHandle *_toHelper;
    NSMutableData *_fromHelper;
    NSTimer *_ping;
    NSInteger _attempt, _generation;
    BOOL _open;
}
+ (instancetype)shared { static BCMCPRelay *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [self new]; }); return s; }

- (NSString *)status { return _status ?: BCTr(BCTr(@"Desactivado")); }
- (BOOL)enabled { return [NSUserDefaults.standardUserDefaults boolForKey:@"BCRelayEnabled"] || NSProcessInfo.processInfo.environment[@"BC_RELAY_ENABLE"].length > 0; }   // la variable, solo para pruebas
- (NSString *)file { return [MREngine.shared.supportDir stringByAppendingPathComponent:@"relay.json"]; }
- (NSString *)relay {
    NSString *env = NSProcessInfo.processInfo.environment[@"BC_RELAY_URL"];
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"BCRelayURL"];
    return env.length ? env : saved.length ? saved : kDefaultRelay;
}
- (NSString *)chatGPTURL { [self loadSecrets]; return _link ? [NSString stringWithFormat:@"%@/mcp/%@", self.relay, _link] : nil; }

- (void)loadSecrets {
    if (_link && _key) return;
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:self.file] ?: NSData.data options:0 error:nil];
    if ([d isKindOfClass:NSDictionary.class] && [d[@"link"] length] >= 32 && [d[@"key"] length] >= 32) { _link = d[@"link"]; _key = d[@"key"]; return; }
    [self createSecrets];
}
- (void)createSecrets {
    _link = randomToken(30); _key = randomToken(32);
    if (!_link || !_key) { _link = _key = nil; return; }
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"link":_link, @"key":_key} options:0 error:nil];
    [NSFileManager.defaultManager createFileAtPath:self.file contents:d attributes:@{NSFilePosixPermissions:@0600}];
}

- (void)setStatus:(NSString *)s {
    _status = s;
    dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCRelayChanged" object:nil]; });
}

- (void)start { if (self.enabled) [self connect]; }
- (void)setEnabled:(BOOL)on {
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"BCRelayEnabled"];
    if (on) [self connect]; else [self stop];
}
- (void)newLink {
    [self stop];
    [NSFileManager.defaultManager removeItemAtPath:self.file error:nil];
    _link = _key = nil; [self loadSecrets];
    if (self.enabled) [self connect];
}

#pragma mark - Programa puente (MCP por stdio)

- (BOOL)startHelper {
    if (_helper.running) return YES;
    NSString *path = BCMCPServer.helperPath;
    if (![NSFileManager.defaultManager isExecutableFileAtPath:path]) return NO;
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:path];
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy]; env[@"BC_MCP_SOCKET"] = BCMCPServer.socketPath; t.environment = env;
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe];
    t.standardInput = in; t.standardOutput = out; t.standardError = [NSFileHandle fileHandleWithNullDevice];
    _fromHelper = [NSMutableData data];
    __weak BCMCPRelay *weakSelf = self;
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *chunk = h.availableData;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf helperOutput:chunk]; });
    };
    t.terminationHandler = ^(NSTask *task) { out.fileHandleForReading.readabilityHandler = nil; };
    NSError *err = nil;
    if (![t launchAndReturnError:&err]) { NSLog(@"[relay] no se pudo abrir el puente: %@", err); return NO; }
    _helper = t; _toHelper = in.fileHandleForWriting;
    return YES;
}
- (void)stopHelper {
    if (_helper.running) [_helper terminate];
    _helper = nil; _toHelper = nil; _fromHelper = nil;
}
- (void)toHelper:(NSDictionary *)msg {
    if (![self startHelper]) return;
    NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:msg options:0 error:nil] mutableCopy]; if (!d) return;
    [d appendBytes:"\n" length:1];
    @try { [_toHelper writeData:d]; } @catch (NSException *e) { [self stopHelper]; }
}
- (void)helperOutput:(NSData *)chunk {
    if (!chunk.length || !_fromHelper) return;
    [_fromHelper appendData:chunk];
    for (;;) {
        NSRange nl = [_fromHelper rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, _fromHelper.length)];
        if (nl.location == NSNotFound) break;
        NSData *line = [_fromHelper subdataWithRange:NSMakeRange(0, nl.location)];
        [_fromHelper replaceBytesInRange:NSMakeRange(0, NSMaxRange(nl)) withBytes:NULL length:0];
        id msg = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
        if (![msg isKindOfClass:NSDictionary.class]) continue;
        if ([msg[@"id"] isEqual:@"boig-tools"]) { NSArray *tools = msg[@"result"][@"tools"]; if (tools) [self sendJSON:@{@"t":@"tools", @"tools":tools}]; continue; }
        [self sendJSON:@{@"t":@"rpc", @"msg":msg}];
    }
}

#pragma mark - WebSocket con el puente

- (void)connect {
    [self loadSecrets];
    if (!_link) { self.status = BCTr(@"No se pudo crear el enlace."); return; }
    [self closeSocket];
    NSInteger gen = ++_generation;
    NSString *base = [[self.relay stringByReplacingOccurrencesOfString:@"https://" withString:@"wss://"] stringByReplacingOccurrencesOfString:@"http://" withString:@"ws://"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/agent/%@", base, _link]]];
    [req setValue:_key forHTTPHeaderField:@"x-boig-key"];
    if (!_session) _session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:self delegateQueue:NSOperationQueue.mainQueue];
    _ws = [_session webSocketTaskWithRequest:req];
    _ws.maximumMessageSize = 16 << 20;
    self.status = BCTr(@"Conectando…");
    [_ws resume];
    [self receive:_ws generation:gen];
}
- (void)closeSocket {
    [_ping invalidate]; _ping = nil;
    if (_ws) [_ws cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
    _ws = nil; _open = NO;
}
- (void)stop {
    _generation++;
    [self closeSocket]; [self stopHelper];
    self.status = BCTr(@"Desactivado");
}
- (void)sendJSON:(NSDictionary *)obj {
    if (!_ws || !_open) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil]; if (!d) return;
    [_ws sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]] completionHandler:^(NSError *e) {}];
}
- (void)receive:(NSURLSessionWebSocketTask *)task generation:(NSInteger)gen {
    __weak BCMCPRelay *weakSelf = self;
    [task receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *m, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            BCMCPRelay *me = weakSelf; if (!me || gen != me->_generation) return;
            if (error) { [me dropped:error.localizedDescription generation:gen]; return; }
            NSData *d = m.type == NSURLSessionWebSocketMessageTypeString ? [m.string dataUsingEncoding:NSUTF8StringEncoding] : m.data;
            NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:d ?: NSData.data options:0 error:nil];
            if ([obj isKindOfClass:NSDictionary.class] && [obj[@"t"] isEqual:@"rpc"] && [obj[@"msg"] isKindOfClass:NSDictionary.class]) [me toHelper:obj[@"msg"]];
            [me receive:task generation:gen];
        });
    }];
}
- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task didOpenWithProtocol:(NSString *)protocol {
    if (task != _ws) return;
    _open = YES; _attempt = 0; self.status = BCTr(@"Conectado");
    NSLog(@"[relay] conectado al puente");
    [self toHelper:@{@"jsonrpc":@"2.0", @"id":@"boig-tools", @"method":@"tools/list"}];   // el puente guarda la lista de herramientas
    __weak BCMCPRelay *weakSelf = self;
    _ping = [NSTimer scheduledTimerWithTimeInterval:25 repeats:YES block:^(NSTimer *t) { [weakSelf sendJSON:@{@"t":@"ping"}]; }];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (task != _ws) return;
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
    NSString *why = r.statusCode == 403 ? BCTr(@"El puente rechazó la clave de esta mesa (usa «Nuevo enlace»).") : error.localizedDescription ?: BCTr(@"Conexión cerrada");
    [self dropped:why generation:_generation];
}
- (void)dropped:(NSString *)why generation:(NSInteger)gen {
    if (gen != _generation || !self.enabled) return;
    [self closeSocket];
    NSInteger wait = MIN(30, 2 << MIN(_attempt, 4)); _attempt++;
    self.status = [NSString stringWithFormat:BCTr(@"Sin conexión (%@). Reintento en %ld s…"), why, (long)wait];
    NSLog(@"[relay] %@", self.status);
    __weak BCMCPRelay *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BCMCPRelay *me = weakSelf; if (me && gen == me->_generation && me.enabled) [me connect];
    });
}

#pragma mark - Ventana

+ (void)showConnectDialog {
    BCMCPRelay *r = self.shared;
    NSAlert *al = [NSAlert new];
    al.messageText = BCTr(@"Conectar con ChatGPT");
    NSString *state = r.enabled ? [NSString stringWithFormat:BCTr(@"Estado: %@"), r.status] : BCTr(@"Estado: desactivado");
    al.informativeText = [NSString stringWithFormat:BCTr(@"%@\n\nChatGPT podrá ver y manejar la mesa a través de un puente seguro en internet. Tu Mac no abre ningún puerto: es la app la que se conecta al puente.\n\nEn ChatGPT (web): Ajustes → Apps y conectores → Ajustes avanzados → activa «Modo de desarrollador». Luego «Crear» conector: nombre «Boig Caster Pro», pega este enlace como «URL del servidor MCP» y elige autenticación «Sin autenticación».\n\nEl enlace es secreto: quien lo tenga puede manejar tu mesa mientras la app esté abierta. Si se filtra, pulsa «Nuevo enlace»."), state];
    NSTextField *field = [NSTextField textFieldWithString:r.enabled ? (r.chatGPTURL ?: @"") : BCTr(@"(Actívalo para ver el enlace)")];
    field.editable = NO; field.selectable = YES; field.frame = NSMakeRect(0, 0, 460, 22); field.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    al.accessoryView = field;
    [al addButtonWithTitle:r.enabled ? BCTr(@"Copiar enlace") : BCTr(@"Activar y copiar enlace")];
    [al addButtonWithTitle:r.enabled ? BCTr(@"Desactivar") : BCTr(@"Cerrar")];
    if (r.enabled) [al addButtonWithTitle:BCTr(@"Nuevo enlace")];
    [al addButtonWithTitle:BCTr(@"Cerrar")];
    NSModalResponse res = [al runModal];
    if (res == NSAlertFirstButtonReturn) {
        if (!r.enabled) [r setEnabled:YES];
        NSString *u = r.chatGPTURL; if (!u) return;
        [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:u forType:NSPasteboardTypeString];
        NSAlert *ok = [NSAlert new]; ok.messageText = BCTr(@"Enlace copiado");
        ok.informativeText = BCTr(@"Pégalo en ChatGPT como «URL del servidor MCP» del conector (Modo de desarrollador). Deja Boig Caster Pro abierto mientras lo uses."); [ok runModal];
    } else if (res == NSAlertSecondButtonReturn && r.enabled) [r setEnabled:NO];
    else if (res == NSAlertThirdButtonReturn && r.enabled) {
        NSAlert *sure = [NSAlert new]; sure.messageText = BCTr(@"¿Crear un enlace nuevo?");
        sure.informativeText = BCTr(@"El enlace actual dejará de funcionar y tendrás que pegar el nuevo en ChatGPT."); [sure addButtonWithTitle:BCTr(@"Crear enlace nuevo")]; [sure addButtonWithTitle:BCTr(@"Cancelar")];
        if ([sure runModal] == NSAlertFirstButtonReturn) { [r newLink]; [self showConnectDialog]; }
    }
}
@end
