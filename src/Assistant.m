#import "BCLanguage.h"
// Asistente de IA local. Ver Assistant.h.
#import "Assistant.h"
#import "Engine.h"
#import "AIModels.h"

#define kSharedPort (getenv("BC_DEBUG_SHARED_PORT_LLM") ? atoi(getenv("BC_DEBUG_SHARED_PORT_LLM")) : 8179)   // pruebas: usar el servidor de otra copia
static const int kSharedPortUnused __attribute__((unused)) = 8179;   // servidor de JB Dictado (si está en marcha)
static NSString *const kChanged = @"BCAssistantStatusChanged";

@interface BCAssistant ()
@property(atomic,strong) NSTask *ownedServer;
@end
@implementation BCAssistant {
    int _localPort; BOOL _preparing; CFTimeInterval _nextWarm;
    int _port; NSString *_status; BOOL _busy; BOOL _starting;
    CFTimeInterval _lastUse; NSTimer *_watch;
}

+ (instancetype)shared { static BCAssistant *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCAssistant new]; }); return s; }
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _status = BCTr(@"En reposo · se activa al primer uso");
    // Cada 3 s: si empieza una emisión o grabación, libera la IA; tras el intervalo configurado, también.
    _watch = [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *t) { [self watchdog]; }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) { [self shutdown]; }];
    return self;
}
- (NSString *)statusText { return _status; }
- (BOOL)busy { return _busy; }
- (void)setStatus:(NSString *)s { _status = s; [NSNotificationCenter.defaultCenter postNotificationName:kChanged object:self]; }

+ (BOOL)productionIsLive { MREngine *e = MREngine.shared; return e.streaming || e.recording || e.multicorderActive; }

#pragma mark Dónde está la IA

+ (NSString *)modelPath { return BCAIModels.llmPath; }
+ (NSString *)serverPath { return [BCAIModels binary:@"llama-server"]; }
- (NSString *)unavailableReason {
    if ([BCAssistant productionIsLive]) return BCTr(@"El asistente se pausa mientras emites o grabas, para no restar potencia al directo.");
    if (self.ownedServer.isRunning || (!getenv("BC_AI_NO_SHARED") && [self healthy:kSharedPort])) return nil;
    if (BCAIModels.shared.downloading) return [BCTr(@"La IA local se está descargando. ") stringByAppendingString:BCAIModels.shared.statusText];
    if (![BCAssistant modelPath]) return BCTr(@"La IA local no está instalada. Puedes descargarla (gratis, una sola vez) desde el menú Asistente ▸ IA local.");
    if (![BCAssistant serverPath]) return BCTr(@"No se encuentra el motor llama-server.");
    return nil;
}

#pragma mark Servidor

// Consulta /health (bloqueante, corta): solo fuera del hilo principal salvo comprobaciones rápidas.
- (BOOL)healthy:(int)port {
    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/health", port]];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:0.6];
    __block BOOL ok = NO; dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        ok = !e && [(NSHTTPURLResponse *)resp statusCode] == 200; dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)));
    return ok;
}
// Devuelve el puerto de un servidor listo, arrancando el propio si hace falta (en segundo plano).
// Contexto del servidor compartido (JB Dictado lo arranca con 4096): si la petición no cabe, se usa el propio (8192).
- (NSInteger)sharedContext {
    static NSInteger n = 0; if (n) return n;
    NSData *d = [NSData dataWithContentsOfURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/props", kSharedPort]]];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSInteger c = [j isKindOfClass:NSDictionary.class] ? [j[@"default_generation_settings"][@"n_ctx"] integerValue] : 0;
    if (c > 0) n = c;
    return c > 0 ? c : 4096;
}
- (int)readyPort:(NSString **)error needTokens:(NSInteger)need {
    @synchronized(self) {
    if (self.ownedServer.isRunning && [self healthy:_localPort]) return _localPort;
    if (!getenv("BC_AI_NO_SHARED") && [self healthy:kSharedPort] && need < [self sharedContext] - 64) { dispatch_async(dispatch_get_main_queue(), ^{ [self setStatus:BCTr(@"Listo · Qwen3 4B, compartido con JB Dictado")]; }); return kSharedPort; }
    NSString *model = [BCAssistant modelPath], *bin = [BCAssistant serverPath];
    if (!model || !bin) { *error = [self unavailableReason] ?: BCTr(@"IA no disponible."); return 0; }
    if (!self.ownedServer.isRunning) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self setStatus:BCTr(@"Arrancando la IA local (unos segundos la primera vez)…")]; });
        _localPort=[BCAIModels availablePort];
        if (!_localPort) { *error=BCTr(@"No se pudo reservar un puerto local para la IA."); return 0; }
        NSTask *t = [BCAIModels launchServer:bin arguments:@[@"-m", model, @"--host", @"127.0.0.1", @"--port", @(_localPort).stringValue, @"-ngl", @"99", @"-c", @"8192", @"-np", @"1", @"--jinja"]];
        if (!t) { *error = BCTr(@"No se pudo arrancar llama-server."); return 0; }
        self.ownedServer = t;
    }
    for (int i = 0; i < 120 && self.ownedServer.isRunning; i++) {   // hasta 60 s
        if ([self healthy:_localPort]) { dispatch_async(dispatch_get_main_queue(), ^{ [self setStatus:BCTr(@"Listo · Qwen3 4B en este Mac")]; }); return _localPort; }
        [NSThread sleepForTimeInterval:0.5];
    }
    *error = BCTr(@"La IA local no respondió a tiempo."); return 0;
}
}
- (void)shutdown {
    NSTask *task=self.ownedServer; self.ownedServer=nil; if(task.isRunning) [task terminate];
}
- (void)prepareIfPinned {
    if (BCAIModels.idleMinutes || _preparing || self.ownedServer.isRunning || _busy ||
        [BCAssistant productionIsLive] || CACurrentMediaTime()<_nextWarm || !BCAIModels.llmPath)return;
    _preparing=YES; _nextWarm=CACurrentMediaTime()+30;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSString *err=nil;
        if (![BCAssistant productionIsLive] && !BCAIModels.idleMinutes) (void)[self readyPort:&err needTokens:0];
        dispatch_async(dispatch_get_main_queue(),^{self->_preparing=NO;self->_lastUse=CACurrentMediaTime();});
    });
}
- (void)watchdog {
    [self prepareIfPinned];
    NSInteger delay=BCAIModels.idleMinutes;
    if (!self.ownedServer.isRunning) return;
    BOOL live = [BCAssistant productionIsLive];
    if (live || (delay && !_preparing && !_busy && CACurrentMediaTime() - _lastUse >= delay*60)) {
        [self shutdown];
        [self setStatus:live ? BCTr(@"En pausa: emitiendo o grabando") : BCTr(@"En reposo · se activa al primer uso")];
    }
}

#pragma mark Petición

static NSString *orderedJSON(id o, NSArray *order) {
    if ([o isKindOfClass:NSDictionary.class]) {
        NSArray *keys = [[o allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSUInteger x = [order indexOfObject:a], y = [order indexOfObject:b];
            if (x != y) return x < y ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *k in keys) [parts addObject:[NSString stringWithFormat:@"%@:%@", orderedJSON(k, order), orderedJSON(o[k], order)]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@","]];
    }
    if ([o isKindOfClass:NSArray.class]) {
        NSMutableArray *parts = [NSMutableArray array]; for (id v in o) [parts addObject:orderedJSON(v, order)];
        return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@","]];
    }
    NSData *d = [NSJSONSerialization dataWithJSONObject:o options:NSJSONWritingFragmentsAllowed error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"null";
}
- (void)askSystem:(NSString *)system user:(NSString *)user schema:(NSDictionary *)schema keyOrder:(NSArray<NSString *> *)keyOrder maxTokens:(NSInteger)maxTokens
       completion:(void (^)(NSDictionary *, NSString *))done {
    if ([BCAssistant productionIsLive]) { done(nil, BCTr(@"El asistente se pausa mientras emites o grabas, para no restar potencia al directo.")); return; }
    if (_busy) { done(nil, BCTr(@"El asistente aún está con la petición anterior.")); return; }
    _busy = YES; _lastUse = CACurrentMediaTime();
    void (^finish)(NSDictionary *, NSString *) = ^(NSDictionary *j, NSString *e) {
        dispatch_async(dispatch_get_main_queue(), ^{ self->_busy = NO; self->_lastUse = CACurrentMediaTime(); done(j, e); });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSInteger need = (NSInteger)((system.length + user.length) / 3.0) + maxTokens + 40;   // estimación prudente (el esquema va como gramática, no ocupa contexto)
        int port = [self readyPort:&err needTokens:need];
        if (!port) { finish(nil, err); return; }
        NSDictionary *body = @{@"messages": @[@{@"role": @"system", @"content": system}, @{@"role": @"user", @"content": user}],
                               @"temperature": @0.35, @"top_p": @0.9, @"max_tokens": @(maxTokens), @"cache_prompt": @YES,
                               @"response_format": @{@"type": @"json_schema", @"json_schema": @{@"name": @"respuesta", @"schema": @"__SCHEMA__"}}};
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/v1/chat/completions", port]]];
        r.HTTPMethod = @"POST"; r.timeoutInterval = 120; [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:body options:0 error:nil] encoding:NSUTF8StringEncoding];
        json = [json stringByReplacingOccurrencesOfString:@"\"__SCHEMA__\"" withString:orderedJSON(schema, keyOrder ?: @[])];
        r.HTTPBody = [json dataUsingEncoding:NSUTF8StringEncoding];
        [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            if (e || !d) { finish(nil, BCTr(@"No hubo respuesta de la IA local.")); return; }
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
            NSString *content = [j isKindOfClass:NSDictionary.class] ? j[@"choices"][0][@"message"][@"content"] : nil;
            if (![content isKindOfClass:NSString.class]) { finish(nil, BCTr(@"La IA devolvió una respuesta vacía.")); return; }
            NSRange a = [content rangeOfString:@"{"], b = [content rangeOfString:@"}" options:NSBackwardsSearch];
            if (a.location == NSNotFound || b.location == NSNotFound || b.location < a.location) { finish(nil, BCTr(@"La IA no devolvió datos válidos.")); return; }
            NSData *jd = [[content substringWithRange:NSMakeRange(a.location, b.location - a.location + 1)] dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *out = [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil];
            if (![out isKindOfClass:NSDictionary.class]) { finish(nil, BCTr(@"La IA no devolvió datos válidos.")); return; }
            finish(out, nil);
        }] resume];
    });
}
@end
