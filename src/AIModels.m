#import "VolumeSpace.h"
#import "Assistant.h"
#import "Voice.h"
#import <netinet/in.h>
#import <unistd.h>
#import "BCLanguage.h"
// Modelos de la IA local. Ver AIModels.h.
#import "AIModels.h"

NSString *const BCAIModelsChanged = @"BCAIModelsChanged";

// Ficheros oficiales (Hugging Face). Tamaños exactos para comprobar la descarga.
static NSArray<NSDictionary *> *modelFiles(void) {
    return @[@{@"file": @"llm.gguf", @"name": BCTr(@"Asistente (Qwen3 4B Instruct)"), @"bytes": @2497281120LL,
               @"url": @"https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf"},
             @{@"file": @"whisper.bin", @"name": BCTr(@"Voz (Whisper large-v3-turbo)"), @"bytes": @874188075LL,
               @"url": @"https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin"}];
}
static NSString *gb(long long b) { return [[NSString stringWithFormat:@"%.1f GB", b / 1e9] stringByReplacingOccurrencesOfString:@"." withString:@","]; }

@interface BCAIModels () <NSURLSessionDataDelegate>
@end

@implementation BCAIModels {
    NSURLSession *_session; NSURLSessionDataTask *_task; NSFileHandle *_out;
    NSMutableArray<NSDictionary *> *_queue; NSDictionary *_current;
    long long _have, _total, _doneBefore, _allBytes; CFTimeInterval _lastNote, _t0; long long _bytes0;
    NSString *_status; BOOL _downloading; double _progress;
    NSPanel *_panel; NSTextField *_rows[2], *_info; NSProgressIndicator *_bar; NSButton *_go, *_remove;
}

+ (instancetype)shared { static BCAIModels *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCAIModels new]; }); return s; }
- (instancetype)init { if ((self = [super init])) _status = @""; return self; }

+ (int)availablePort {
    int fd=socket(AF_INET,SOCK_STREAM,0);
    if(fd<0) return 0;
    struct sockaddr_in addr={.sin_len=sizeof(addr),.sin_family=AF_INET,.sin_addr.s_addr=htonl(INADDR_LOOPBACK)};
    socklen_t len=sizeof(addr);
    int port=0;
    if(!bind(fd,(struct sockaddr *)&addr,len) && !getsockname(fd,(struct sockaddr *)&addr,&len))port=ntohs(addr.sin_port);
    close(fd);
    return port;
}
+ (NSArray *)delays { return @[@1,@5,@10,@30,@0]; }
+ (NSInteger)idleMinutes {
    NSNumber *v=[NSUserDefaults.standardUserDefaults objectForKey:@"BCAIIdleMinutes"];
    return v && [self.delays containsObject:v] ? v.integerValue : 10;
}
+ (void)prepareIfPinned {
    if (self.idleMinutes!=0) return;
    [BCVoice.shared prepareIfPinned];
    [BCAssistant.shared prepareIfPinned];
}
- (void)memoryChanged:(NSPopUpButton *)menu {
    [NSUserDefaults.standardUserDefaults setInteger:menu.selectedItem.tag forKey:@"BCAIIdleMinutes"];
    [BCAIModels prepareIfPinned];
}
+ (NSString *)ownDirectory {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0];
    return [support stringByAppendingPathComponent:@"Boig Caster Pro/IA"];
}
+ (NSString *)jbPath:(NSString *)file {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0];
    return [support stringByAppendingPathComponent:[@"JBDictado/models" stringByAppendingPathComponent:file]];
}
+ (NSString *)pathFor:(NSString *)file {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *p in @[[self.ownDirectory stringByAppendingPathComponent:file], [self jbPath:file]])
        if ([fm isReadableFileAtPath:p] && [[fm attributesOfItemAtPath:p.stringByResolvingSymlinksInPath error:nil] fileSize] > 50000000) return p;
    return nil;
}
+ (NSString *)llmPath { return [self pathFor:@"llm.gguf"]; }
+ (NSString *)whisperPath { return [self pathFor:@"whisper.bin"]; }
+ (NSString *)binary:(NSString *)name {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *contents = NSBundle.mainBundle.bundlePath;
    for (NSString *p in @[[contents stringByAppendingPathComponent:[@"Contents/Helpers" stringByAppendingPathComponent:name]],
                          [@"/Applications/JB Dictado.app/Contents/Resources/bin" stringByAppendingPathComponent:name],
                          [@"/opt/homebrew/bin" stringByAppendingPathComponent:name], [@"/usr/local/bin" stringByAppendingPathComponent:name]])
        if ([fm isExecutableFileAtPath:p]) return p;
    return nil;
}

+ (NSTask *)launchServer:(NSString *)binary arguments:(NSArray<NSString *> *)arguments {
    NSTask *t = [NSTask new]; t.launchPath = @"/bin/sh";
    NSString *watch = [NSString stringWithFormat:
        @"trap 'kill $S 2>/dev/null; exit 0' TERM INT HUP; \"$0\" \"$@\" & S=$!; "
        @"while kill -0 %d 2>/dev/null && kill -0 $S 2>/dev/null; do sleep 1; done; kill $S 2>/dev/null", NSProcessInfo.processInfo.processIdentifier];
    t.arguments = [@[@"-c", watch, binary] arrayByAddingObjectsFromArray:arguments];
    t.currentDirectoryPath = NSTemporaryDirectory();
    t.standardOutput = NSFileHandle.fileHandleWithNullDevice; t.standardError = NSFileHandle.fileHandleWithNullDevice;
    @try { [t launch]; } @catch (NSException *x) { return nil; }
    return t;
}
- (BOOL)downloading { return _downloading; }
- (double)progress { return _progress; }
- (NSString *)statusText { return _status; }
- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:BCAIModelsChanged object:self]; [self refreshPanel]; }

#pragma mark Descarga (reanudable)

- (NSArray<NSDictionary *> *)missing {
    NSMutableArray *m = [NSMutableArray array];
    for (NSDictionary *f in modelFiles()) if (![BCAIModels pathFor:f[@"file"]]) [m addObject:f];
    return m;
}
- (void)startDownload {
    if (_downloading) return;
    NSArray *missing = [self missing];
    if (!missing.count) { _status = BCTr(@"Los modelos ya están instalados."); [self changed]; return; }
    NSString *dir = BCAIModels.ownDirectory;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    long long need = 0, partial = 0;
    for (NSDictionary *f in missing) {
        need += [f[@"bytes"] longLongValue];
        partial += [[NSFileManager.defaultManager attributesOfItemAtPath:[[dir stringByAppendingPathComponent:f[@"file"]] stringByAppendingString:@".part"] error:nil] fileSize];
    }
    NSNumber *free = BCFreeBytes(dir);
    if (free && free.longLongValue < need - partial + 1000000000LL) {
        _status = [NSString stringWithFormat:BCTr(@"No hay espacio suficiente: hacen falta %@ libres y hay %@."), gb(need - partial + 1000000000LL), gb(free.longLongValue)];
        [self changed]; return;
    }
    _queue = [missing mutableCopy]; _allBytes = need; _doneBefore = 0; _downloading = YES; _progress = 0;
    _t0 = CACurrentMediaTime(); _bytes0 = -1;
    if (!_session) {
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.defaultSessionConfiguration;
        c.timeoutIntervalForRequest = 60; c.HTTPAdditionalHeaders = @{@"User-Agent": @"BoigCasterPro"};
        NSOperationQueue *q = [NSOperationQueue new]; q.maxConcurrentOperationCount = 1;
        _session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:q];
    }
    [self next];
}
- (void)next {
    if (!_queue.count) {
        _downloading = NO; _current = nil; _progress = 1;
        _status = BCTr(@"✓ IA local instalada. Ya puedes usar el asistente y las órdenes por voz.");
        [self changed]; return;
    }
    _current = _queue.firstObject; [_queue removeObjectAtIndex:0];
    NSString *part = [[BCAIModels.ownDirectory stringByAppendingPathComponent:_current[@"file"]] stringByAppendingString:@".part"];
    if (![NSFileManager.defaultManager fileExistsAtPath:part]) [NSData.data writeToFile:part atomically:NO];
    _out = [NSFileHandle fileHandleForWritingAtPath:part];
    _have = [_out seekToEndOfFile]; _total = [_current[@"bytes"] longLongValue];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:_current[@"url"]]];
    if (_have > 0) [r setValue:[NSString stringWithFormat:@"bytes=%lld-", _have] forHTTPHeaderField:@"Range"];
    _task = [_session dataTaskWithRequest:r]; [_task resume];
    _status = [NSString stringWithFormat:BCTr(@"Descargando %@…"), _current[@"name"]];
    [self changed];
}
- (void)cancelDownload {
    if (!_downloading) return;
    [_task cancel]; _task = nil; [_out closeFile]; _out = nil; _downloading = NO; _queue = nil; _current = nil;
    _status = BCTr(@"Descarga en pausa. Al volver a pulsar Descargar continúa donde se quedó.");
    [self changed];
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)resp completionHandler:(void (^)(NSURLSessionResponseDisposition))done {
    NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
    if (code == 200 && _have > 0) { [_out truncateFileAtOffset:0]; _have = 0; }   // el servidor no reanuda: empieza de cero
    if (code != 200 && code != 206) {
        done(NSURLSessionResponseCancel);
        dispatch_async(dispatch_get_main_queue(), ^{ [self fail:[NSString stringWithFormat:BCTr(@"El servidor de descarga respondió %ld."), (long)code]]; });
        return;
    }
    done(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)data {
    if (t != _task) return;
    [_out writeData:data]; _have += data.length;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - _lastNote < 0.25) return;
    _lastNote = now;
    long long done = _doneBefore + _have, all = _allBytes; NSString *name = _current[@"name"];
    if (_bytes0 < 0) { _bytes0 = done; _t0 = now; }
    double rate = (done - _bytes0) / MAX(0.5, now - _t0);
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_progress = all ? (double)done / all : 0;
        NSString *eta = rate > 1e5 ? [NSString stringWithFormat:BCTr(@" · quedan unos %.0f min"), ceil((all - done) / rate / 60)] : @"";
        self->_status = [NSString stringWithFormat:BCTr(@"Descargando %@ · %@ de %@%@"), name, gb(done), gb(all), eta];
        [self changed];
    });
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)error {
    if (t != _task) return;
    [_out closeFile]; _out = nil;
    NSDictionary *f = _current; long long have = _have;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_downloading) return;
        if (error) { [self fail:[NSString stringWithFormat:BCTr(@"Se cortó la descarga (%@). Pulsa Descargar para continuar."), error.localizedDescription]]; return; }
        NSString *final = [BCAIModels.ownDirectory stringByAppendingPathComponent:f[@"file"]], *part = [final stringByAppendingString:@".part"];
        if (have != [f[@"bytes"] longLongValue]) {
            if (have > [f[@"bytes"] longLongValue]) [NSFileManager.defaultManager removeItemAtPath:part error:nil];
            [self fail:BCTr(@"El archivo descargado no tiene el tamaño esperado. Pulsa Descargar para reintentar.")]; return;
        }
        [NSFileManager.defaultManager removeItemAtPath:final error:nil];
        [NSFileManager.defaultManager moveItemAtPath:part toPath:final error:nil];
        self->_doneBefore += have;
        [self next];
    });
}
- (void)fail:(NSString *)why { [_task cancel]; _task = nil; [_out closeFile]; _out = nil; _downloading = NO; _queue = nil; _current = nil; _status = why; [self changed]; }

#pragma mark Primer arranque

- (void)offerAtFirstLaunchIn:(NSWindow *)window {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([d boolForKey:@"BoigAIOffered"]) return;
    [d setBool:YES forKey:@"BoigAIOffered"]; [d synchronize];
    NSArray *missing = [self missing];
    if (!missing.count) return;                     // ya hay modelos (por ejemplo, los de JB Dictado)
    long long need = 0; for (NSDictionary *f in missing) need += [f[@"bytes"] longLongValue];
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"¿Quieres instalar el asistente de IA local?");
    a.informativeText = [NSString stringWithFormat:
        BCTr(@"Es opcional. Boig Caster funciona igual sin él: puedes usar a mano todos los rótulos y gráficos.\n\nCon la IA local puedes pedir cambios con tus palabras o con la voz: retocar rótulos, ordenar y nombrar entradas, revisar la configuración o explicar cualquier función.\n\n· Funciona en este Mac, sin internet y sin enviar nada fuera.\n· Se pausa sola mientras emites o grabas.\n· Descarga: %@ (una sola vez). Se puede pausar y continuar.\n\nSi ahora dices que no, puedes instalarla cuando quieras desde el menú Asistente ▸ IA local."), gb(need)];
    [a addButtonWithTitle:[NSString stringWithFormat:BCTr(@"Descargar la IA (%@)"), gb(need)]];
    [a addButtonWithTitle:BCTr(@"Ahora no")];
    [a beginSheetModalForWindow:window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) { [self startDownload]; [self showWindow]; }
    }];
}

#pragma mark Ventana «IA local»

static NSTextField *label(NSString *s, CGFloat size, BOOL bold) {
    NSTextField *l = [NSTextField wrappingLabelWithString:s]; l.font = bold ? [NSFont systemFontOfSize:size weight:NSFontWeightSemibold] : [NSFont systemFontOfSize:size];
    l.selectable = NO; return l;
}
- (void)showWindow {
    if (!_panel) {
        _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 358) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        _panel.title = BCTr(@"IA local · Boig Caster Pro"); _panel.releasedWhenClosed = NO; _panel.hidesOnDeactivate = NO;
        _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSView *v = _panel.contentView;
        NSTextField *h = label(BCTr(@"Asistente de IA local (opcional)"), 15, YES); h.frame = NSMakeRect(20, 262, 520, 22); [v addSubview:h];
        NSTextField *t = label(BCTr(@"Funciona en este Mac, sin internet, y se pausa mientras emites o grabas. Sin la IA, todo lo demás funciona igual."), 12, NO);
        t.textColor = NSColor.secondaryLabelColor; t.frame = NSMakeRect(20, 222, 520, 34); [v addSubview:t];
        for (int i = 0; i < 2; i++) { _rows[i] = label(@"", 12.5, NO); _rows[i].frame = NSMakeRect(20, 186 - i * 26, 520, 20); [v addSubview:_rows[i]]; }
        _bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 118, 520, 14)]; _bar.indeterminate = NO; _bar.minValue = 0; _bar.maxValue = 1; [v addSubview:_bar];
        _info = label(@"", 11.5, NO); _info.textColor = NSColor.secondaryLabelColor; _info.frame = NSMakeRect(20, 64, 520, 46); [v addSubview:_info];
        _go = [NSButton buttonWithTitle:BCTr(@"Descargar") target:self action:@selector(goPressed:)]; _go.frame = NSMakeRect(370, 16, 176, 32); _go.keyEquivalent = @"\r"; [v addSubview:_go];
        _remove = [NSButton buttonWithTitle:BCTr(@"Eliminar lo descargado…") target:self action:@selector(removePressed:)]; _remove.frame = NSMakeRect(14, 16, 260, 32); [v addSubview:_remove];
        for(NSView *view in v.subviews) [view setFrameOrigin:NSMakePoint(view.frame.origin.x,view.frame.origin.y+58)];
        NSTextField *memory=label(BCTr(@"Memoria de IA"),13,YES);
        memory.frame=NSMakeRect(20,37,170,22); [v addSubview:memory];
        NSPopUpButton *menu=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(188,34,350,28) pullsDown:NO];
        for(NSNumber *delay in BCAIModels.delays) {
            [menu addItemWithTitle:delay.intValue ? [NSString stringWithFormat:BCTr(@"Liberar tras %d min sin uso"),delay.intValue] : BCTr(@"Mantener listos fuera del directo")];
            menu.lastItem.tag=delay.integerValue;
        }
        [menu selectItemWithTag:BCAIModels.idleMinutes];
        menu.target=self; menu.action=@selector(memoryChanged:); menu.accessibilityLabel=memory.stringValue;
        [v addSubview:menu];
        NSTextField *note=label(BCTr(@"Cada modelo se reactiva al usarlo. Grabar o emitir pausa la IA."),11.5,NO);
        note.frame=NSMakeRect(20,8,520,20); [v addSubview:note];
        [_panel center];
    }
    [self refreshPanel];
    [_panel makeKeyAndOrderFront:nil];
}
- (void)refreshPanel {
    if (!_panel) return;
    NSArray *files = modelFiles();
    for (int i = 0; i < 2; i++) {
        NSString *p = [BCAIModels pathFor:files[i][@"file"]];
        NSString *where = !p ? [NSString stringWithFormat:BCTr(@"no instalado (%@)"), gb([files[i][@"bytes"] longLongValue])]
                        : [p hasPrefix:BCAIModels.ownDirectory] ? BCTr(@"✓ instalado en Boig Caster") : BCTr(@"✓ disponible (compartido con JB Dictado)");
        _rows[i].stringValue = [NSString stringWithFormat:@"%@: %@", files[i][@"name"], where];
        _rows[i].textColor = p ? NSColor.systemGreenColor : NSColor.labelColor;
    }
    BOOL missing = [self missing].count > 0;
    NSMutableString *info = [NSMutableString stringWithString:_status ?: @""];
    if (![BCAIModels binary:@"llama-server"]) [info appendString:BCTr(@"\nFalta el motor llama-server dentro de la app.")];
    _info.stringValue = info.length ? info : (missing ? BCTr(@"Pulsa Descargar para instalar lo que falta. Puedes pausar y continuar cuando quieras.") : BCTr(@"Todo listo."));
    // Lo ya descargado (también a medias) cuenta para la barra.
    long long all = 0, have = 0; BOOL own = NO, partial = NO;
    for (NSDictionary *f in files) {
        NSString *p = [BCAIModels.ownDirectory stringByAppendingPathComponent:f[@"file"]];
        long long part = [[NSFileManager.defaultManager attributesOfItemAtPath:[p stringByAppendingString:@".part"] error:nil] fileSize];
        if ([NSFileManager.defaultManager fileExistsAtPath:p]) own = YES;
        if (part) { own = YES; partial = YES; }
        if (![BCAIModels pathFor:f[@"file"]]) { all += [f[@"bytes"] longLongValue]; have += part; }
    }
    _bar.doubleValue = _downloading ? _progress : (missing ? (all ? (double)have / all : 0) : 1); _bar.hidden = !_downloading && missing && !partial;
    _go.title = _downloading ? BCTr(@"Pausar la descarga") : missing ? (partial ? BCTr(@"Continuar la descarga") : BCTr(@"Descargar")) : BCTr(@"Cerrar");
    _remove.enabled = own && !_downloading;
}
- (void)goPressed:(id)sender {
    if (_downloading) [self cancelDownload];
    else if ([self missing].count) [self startDownload];
    else [_panel close];
}
- (void)removePressed:(id)sender {
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"¿Eliminar los modelos de IA descargados?");
    a.informativeText = BCTr(@"Se borran de este Mac los archivos de Application Support/Boig Caster Pro/IA, también las descargas a medias (no se pueden recuperar: habría que volver a descargarlos). Los de JB Dictado no se tocan.");
    [a addButtonWithTitle:BCTr(@"Eliminar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    a.buttons[0].hasDestructiveAction = YES;
    [a beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn) return;
        for (NSDictionary *f in modelFiles()) {
            NSString *p = [BCAIModels.ownDirectory stringByAppendingPathComponent:f[@"file"]];
            [NSFileManager.defaultManager removeItemAtPath:p error:nil];
            [NSFileManager.defaultManager removeItemAtPath:[p stringByAppendingString:@".part"] error:nil];
        }
        self->_status = BCTr(@"Modelos eliminados."); [self changed];
    }];
}
@end
