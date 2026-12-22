#import "BCLanguage.h"
#import "Highlights.h"
#import "BCLanguage.h"
#import "MCPServer.h"
#import "BrandKit.h"
#import "TitleDesigner.h"
#import "Engine.h"
#import "GuestInput.h"
#import <AVFoundation/AVFoundation.h>
#import "Compositions.h"
#import "Slides.h"
#import "Teleprompter.h"
#import "ControlSurface.h"
#import "Whiteboard.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <math.h>

static NSDictionary *ok(NSString *text) { return @{@"text":text, @"error":@NO}; }
static NSDictionary *fail(NSString *text) { return @{@"text":text, @"error":@YES}; }
static NSString *jsonText(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"{}";
}
static NSString *kindName(MRInputKind k) {
    switch (k) {
        case MRInputKindCamera: return @"cámara";
        case MRInputKindVideoFile: return @"vídeo";
        case MRInputKindImage: return @"imagen";
        case MRInputKindColour: return @"color";
        case MRInputKindScreen: return @"pantalla";
        case MRInputKindBrowser: return @"navegador";
        case MRInputKindAudio: return @"audio";
        case MRInputKindTitle: return @"rótulo";
        case MRInputKindSRT: return @"SRT";
        default: return @"otra";
    }
}
static NSString *phaseName(MRStreamPhase p) {
    switch (p) {
        case MRConnecting: return @"conectando";
        case MRLive: return @"en vivo";
        case MRReconnecting: return @"reconectando";
        case MRStopping: return @"deteniéndose";
        case MRFailed: return @"falló";
        default: return @"parada";
    }
}
static void textLayerNames(NSArray *layers, NSMutableArray *out) {
    for (NSDictionary *l in layers) {
        if (![l isKindOfClass:NSDictionary.class]) continue;
        if ([l[@"type"] isEqual:@"text"] && ![l[@"data"] length] && [l[@"name"] length]) [out addObject:l[@"name"]];
        if ([l[@"children"] isKindOfClass:NSArray.class]) textLayerNames(l[@"children"], out);
    }
}
static BOOL flag(id v) { return [v respondsToSelector:@selector(boolValue)] && [v boolValue]; }

// JPEG de 960 × 540 de lo que dibuja `draw` en un lienzo de baseW × baseH.
static NSString *renderJPEG(uint32_t baseW, uint32_t baseH, void (^draw)(void)) {
    if (!baseW || !baseH) return nil;
    const uint32_t W = 960, H = 540;
    __block NSString *result = nil;
    obs_enter_graphics();
    gs_texrender_t *tr = gs_texrender_create(GS_BGRA, GS_ZS_NONE);
    if (gs_texrender_begin(tr, W, H)) {
        struct vec4 bg; vec4_set(&bg, 0, 0, 0, 1);
        gs_clear(GS_CLEAR_COLOR, &bg, 0, 0);
        gs_ortho(0, (float)baseW, 0, (float)baseH, -100, 100);
        draw();
        gs_texrender_end(tr);
        gs_stagesurf_t *st = gs_stagesurface_create(W, H, GS_BGRA);
        gs_stage_texture(st, gs_texrender_get_texture(tr));
        uint8_t *data; uint32_t line;
        if (gs_stagesurface_map(st, &data, &line)) {
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef c = CGBitmapContextCreate(data, W, H, 8, line, cs, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
            CGImageRef img = c ? CGBitmapContextCreateImage(c) : NULL;
            if (img) {
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
                NSData *jpg = [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@0.8}];
                result = [jpg base64EncodedStringWithOptions:0];
                CGImageRelease(img);
            }
            if (c) CGContextRelease(c);
            CGColorSpaceRelease(cs);
            gs_stagesurface_unmap(st);
        }
        gs_stagesurface_destroy(st);
    }
    gs_texrender_destroy(tr);
    obs_leave_graphics();
    return result;
}


// Elige un dispositivo por nombre (exacto o parcial). Sin nombre: el primero que no sea virtual.
static NSDictionary *BCMCPPickDevice(NSArray<NSDictionary *> *list, id want)
{
    NSString *w = [want isKindOfClass:NSString.class] ? [want stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString : @"";
    if (w.length) {
        for (NSDictionary *d in list) if ([[d[@"name"] lowercaseString] isEqual:w]) return d;
        NSDictionary *mixed = nil;   // con varias coincidencias («wave»), mejor el micrófono de verdad que una mezcla virtual
        for (NSDictionary *d in list) { NSString *n = [d[@"name"] lowercaseString]; if (![n containsString:w]) continue;
            if ([n containsString:@" mix"] || [n containsString:@"virtual"]) { mixed = mixed ?: d; continue; } return d; }
        return mixed;
    }
    // Sin nombre: mejor un micrófono o una cámara de verdad que un iPhone, una mezcla virtual o un dispositivo de Zoom/Teams.
    NSArray *skip = @[@"virtual", @"obs", @"boig", @"iphone", @"ipad", @" mix", @"zoom", @"teams", @"blackhole", @"loopback", @"soundflower"];
    for (NSDictionary *d in list) { NSString *n = [d[@"name"] lowercaseString]; BOOL bad = NO; for (NSString *k in skip) if ([n containsString:k]) bad = YES; if (!bad) return d; }
    return list.firstObject;
}

@implementation BCMCPServer {
    int _fd;
    dispatch_source_t _accept;
    NSString *_path;
}
+ (instancetype)shared { static BCMCPServer *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [self new]; }); return s; }
+ (NSString *)socketPath {
    NSString *env = NSProcessInfo.processInfo.environment[@"BC_MCP_SOCKET"];
    if (env.length) return env;
    char buf[PATH_MAX]; size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, buf, sizeof(buf));
    NSString *dir = n > 0 && n <= sizeof(buf) ? @(buf) : NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:@"boigcaster-mcp.sock"];
}
+ (NSString *)helperPath { return [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/BoigCasterMCP"]; }

#pragma mark - Socket

- (void)start {
    if (_accept) return;
    NSString *path = self.class.socketPath;
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlen(path.fileSystemRepresentation) >= sizeof(addr.sun_path)) { NSLog(@"[mcp] ruta del socket demasiado larga: %@", path); return; }
    strlcpy(addr.sun_path, path.fileSystemRepresentation, sizeof(addr.sun_path));
    // Si otra copia de la app ya atiende ese socket, no se le quita.
    int probe = socket(AF_UNIX, SOCK_STREAM, 0);
    if (probe >= 0) {
        BOOL busy = connect(probe, (struct sockaddr *)&addr, sizeof(addr)) == 0; close(probe);
        if (busy) { NSLog(@"[mcp] otra copia de Boig Caster Pro ya atiende a los asistentes"); return; }
    }
    unlink(addr.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    mode_t old = umask(0077);
    int r = bind(fd, (struct sockaddr *)&addr, sizeof(addr));
    umask(old);
    if (r != 0 || listen(fd, 8) != 0) { NSLog(@"[mcp] no se pudo abrir el socket: %s", strerror(errno)); close(fd); return; }
    chmod(addr.sun_path, 0600);
    _fd = fd; _path = path;
    dispatch_queue_t q = dispatch_queue_create("boig.mcp.accept", DISPATCH_QUEUE_SERIAL);
    _accept = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, q);
    __weak BCMCPServer *weakSelf = self;
    dispatch_source_set_event_handler(_accept, ^{
        int c = accept(fd, NULL, NULL);
        if (c < 0) return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [weakSelf serveClient:c]; });
    });
    dispatch_resume(_accept);
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        BCMCPServer *me = weakSelf; if (me && me->_path) unlink(me->_path.fileSystemRepresentation);
    }];
    NSLog(@"[mcp] escuchando en %@", path);
}

- (void)serveClient:(int)c {
    struct timeval tv = {15, 0}; setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    int one = 1; setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    NSMutableData *buf = [NSMutableData data]; char chunk[16384];
    while (buf.length < (1 << 20)) {
        ssize_t n = read(c, chunk, sizeof(chunk));
        if (n <= 0) break;
        [buf appendBytes:chunk length:(NSUInteger)n];
        if (memchr(chunk, '\n', (size_t)n)) break;
    }
    NSDictionary *req = [NSJSONSerialization JSONObjectWithData:buf options:0 error:nil];
    __block NSDictionary *res = nil;
    if (![req isKindOfClass:NSDictionary.class] || ![req[@"tool"] isKindOfClass:NSString.class]) res = fail(@"Petición no válida.");
    else {
        NSDictionary *args = [req[@"args"] isKindOfClass:NSDictionary.class] ? req[@"args"] : @{};
        dispatch_sync(dispatch_get_main_queue(), ^{ res = [self call:req[@"tool"] args:args]; });
    }
    NSMutableData *out = [[NSJSONSerialization dataWithJSONObject:res options:0 error:nil] mutableCopy] ?: [NSMutableData data];
    [out appendBytes:"\n" length:1];
    const uint8_t *p = out.bytes; size_t left = out.length;
    while (left > 0) { ssize_t w = write(c, p, left); if (w <= 0) break; p += w; left -= (size_t)w; }
    close(c);
}

#pragma mark - Herramientas

- (void)log:(NSString *)tool args:(NSDictionary *)args result:(NSDictionary *)res {
    NSString *file = [MREngine.shared.supportDir stringByAppendingPathComponent:@"mcp.log"];
    NSMutableDictionary *shown = [args mutableCopy]; if ([shown[@"texto"] length] > 120) shown[@"texto"] = [[shown[@"texto"] substringToIndex:120] stringByAppendingString:@"…"];
    NSData *a = [NSJSONSerialization dataWithJSONObject:shown options:NSJSONWritingSortedKeys error:nil];
    NSString *line = [NSString stringWithFormat:@"%@\t%@\t%@\t%@\n", [NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone formatOptions:NSISO8601DateFormatWithInternetDateTime],
                      tool, a ? [[NSString alloc] initWithData:a encoding:NSUTF8StringEncoding] : @"{}", flag(res[@"error"]) ? [@"ERROR " stringByAppendingString:res[@"text"] ?: @""] : @"ok"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:file];
    if (!h) { [NSFileManager.defaultManager createFileAtPath:file contents:nil attributes:@{NSFilePosixPermissions:@0600}]; h = [NSFileHandle fileHandleForWritingAtPath:file]; }
    [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
}

- (BOOL)live { MREngine *e = MREngine.shared; return e.streaming || e.recording || e.multicorderActive; }

// Entrada por número (1, "3") o por nombre (exacto o parte de él, sin distinguir mayúsculas).
- (MRInput *)input:(id)ref error:(NSString **)err {
    MREngine *e = MREngine.shared;
    if ([ref isKindOfClass:NSString.class]) {
        NSString *s = [ref stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([s.lowercaseString isEqual:@"preview"]) { if (e.previewInput) return e.previewInput; }
        else if ([s.lowercaseString isEqual:@"programa"] || [s.lowercaseString isEqual:@"program"]) { if (e.programInput) return e.programInput; }
        else if (s.length && [s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) ref = @(s.integerValue);
        else {
            for (MRInput *i in e.inputs) if ([i.title caseInsensitiveCompare:s] == NSOrderedSame) return i;
            NSMutableArray *hits = [NSMutableArray array];
            for (MRInput *i in e.inputs) if ([i.title rangeOfString:s options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) [hits addObject:i];
            if (hits.count == 1) return hits[0];
            if (err) *err = hits.count ? [NSString stringWithFormat:@"Hay %lu entradas que contienen «%@»: usa el número.", (unsigned long)hits.count, s]
                                       : [NSString stringWithFormat:@"No hay ninguna entrada llamada «%@». Consulta «estado».", s];
            return nil;
        }
    }
    if ([ref isKindOfClass:NSNumber.class]) for (MRInput *i in e.inputs) if (i.number == [ref integerValue]) return i;
    if (err) *err = ref ? [NSString stringWithFormat:@"No existe la entrada %@. Consulta «estado».", ref] : @"Falta la entrada (número o nombre).";
    return nil;
}

- (NSDictionary *)inputInfo:(MRInput *)i {
    MREngine *e = MREngine.shared;
    NSMutableDictionary *d = [@{@"numero":@(i.number), @"nombre":i.title ?: @"", @"tipo":kindName(i.kind)} mutableCopy];
    if (i.groupName.length) d[@"grupo"] = i.groupName;
    if (i.kind == MRInputKindTitle) d[@"texto"] = i.settingsSnapshot[@"text"] ?: @"";
    if (i.kind == MRInputKindBrowser && i.settingsSnapshot[@"url"]) d[@"url"] = i.settingsSnapshot[@"url"];
    if (i.volmeter) {
        float v = [e volumeOf:i];
        d[@"volumen_db"] = v > 0.00001f ? @(round(20 * log10(v) * 10) / 10) : @(-100);
        d[@"silenciada"] = @([e isMuted:i]);
    }
    NSDictionary *c = BCCompositionInfo(i);
    if (c) {
        NSDictionary *t = BCCompositionTemplate(c[@"template"]); NSUInteger k = [c[@"shot"] unsignedIntegerValue];
        d[@"composicion"] = @{@"plantilla":c[@"template"] ?: @"", @"toma":k < [t[@"shots"] count] ? t[@"shots"][k][@"name"] : @"", @"huecos":c[@"slots"] ?: @{}};
    }
    if ([BCWhiteboard hasDrawing:i]) d[@"tiene_dibujo"] = @YES;
    return d;
}

- (NSDictionary *)state {
    MREngine *e = MREngine.shared;
    NSMutableArray *inputs = [NSMutableArray array]; for (MRInput *i in e.inputs) [inputs addObject:[self inputInfo:i]];
    NSMutableArray *streams = [NSMutableArray array];
    for (MRStreamOutput *s in e.streams) [streams addObject:@{@"destino":@(s.number), @"estado":phaseName(s.phase), @"plataforma":s.settings[@"provider"] ?: @""}];
    NSMutableDictionary *overlays = [NSMutableDictionary dictionary];
    for (int n = 1; n <= 8; n++) { MRInput *o = [e overlayInput:n]; if (o) overlays[[@(n) stringValue]] = @{@"numero":@(o.number), @"nombre":o.title ?: @""}; }
    NSMutableDictionary *s = [@{@"en_directo":@(self.live), @"grabando":@(e.recording), @"multigrabacion":@(e.multicorderActive),
                                @"fundido_a_negro":@(e.ftbActive), @"emisiones":streams, @"overlays":overlays, @"entradas":inputs,
                                @"transicion_ms":@(e.transitionMs)} mutableCopy];
    if (e.previewInput) s[@"preview"] = @{@"numero":@(e.previewInput.number), @"nombre":e.previewInput.title ?: @""};
    if (e.programInput) s[@"programa"] = @{@"numero":@(e.programInput.number), @"nombre":e.programInput.title ?: @""};
    return s;
}

- (NSDictionary *)call:(NSString *)tool args:(NSDictionary *)a {
    if([tool hasPrefix:@"shorts_"]){
        if([tool isEqual:@"shorts_guia"]){
            NSString *file=[NSBundle.mainBundle pathForResource:@"Shorts" ofType:@"md"];
            NSString *guide=file?[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil]:nil;
            return guide.length?ok(guide):fail(BCTr(@"Guía de Shorts no disponible."));
        }
        if(self.live)return fail(BCTr(@"Disponible al terminar de grabar y emitir."));
        return [BCHighlights shorts:tool args:a];
    }
    NSDictionary *res = [self run:tool args:a];
    if (![tool isEqual:@"estado"] && ![tool isEqual:@"ver_imagen"] && ![tool hasPrefix:@"listar"]) [self log:tool args:a result:res];
    return res;
}

- (NSDictionary *)run:(NSString *)tool args:(NSDictionary *)a {
    MREngine *e = MREngine.shared; NSString *err = nil;
    BOOL confirmed = flag(a[@"confirmar"]);
    NSDictionary *(^needsConfirm)(NSString *) = ^NSDictionary *(NSString *what) {
        return fail([NSString stringWithFormat:@"%@Antes de %@, pregunta al usuario; si dice que sí, repite la llamada con \"confirmar\": true.",
                     self.live ? @"Estás EN DIRECTO (emitiendo o grabando). " : @"Esta acción necesita la confirmación del usuario. ", what]);
    };

    if ([tool isEqual:@"estado"]) return ok(jsonText(self.state));

    if ([tool isEqual:@"listar_acciones"]) {
        NSMutableArray *acts = [BCControlSurface.actions mutableCopy]; [acts removeObjectsInArray:@[@"Record", @"MultiCorder"]];
        return ok(jsonText(@{@"acciones":acts, @"nota":@"Cut/Fade/Merge/Slide/Swipe/Luma Wipe/Stinger pasan Preview a Programa. Overlay N pone o quita la entrada de Preview como overlay N. FTB = fundido a negro."}));
    }
    if ([tool isEqual:@"listar_plantillas"]) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSDictionary *t in BCCompositionTemplates()) [list addObject:@{@"id":t[@"id"], @"nombre":t[@"name"], @"huecos":t[@"slots"], @"descripcion":t[@"about"], @"tomas":[t[@"shots"] valueForKey:@"name"]}];
        return ok(jsonText(@{@"plantillas":list, @"estilos":BCCompositionStyles()}));
    }

    if ([tool isEqual:@"ver_imagen"]) {
        id ref = a[@"entrada"] ?: @"programa";
        NSString *b64 = nil, *what = nil;
        if ([ref isKindOfClass:NSString.class] && [[ref lowercaseString] isEqual:@"programa"] && e.programCanvas) {
            obs_canvas_t *pc = e.programCanvas; struct obs_video_info ovi = {0};
            if (obs_canvas_get_video_info(pc, &ovi)) b64 = renderJPEG(ovi.base_width, ovi.base_height, ^{ obs_canvas_render(pc); });
            what = @"Programa (lo que sale en directo, con overlays)";
        } else {
            MRInput *i = [self input:ref error:&err]; if (!i) return fail(err);
            obs_source_t *src = i.sceneSource;
            b64 = renderJPEG(obs_source_get_width(src), obs_source_get_height(src), ^{ obs_source_video_render(src); });
            what = [NSString stringWithFormat:@"Entrada %ld · %@", (long)i.number, i.title];
        }
        if (!b64) return fail(@"No se pudo capturar la imagen.");
        return @{@"text":what, @"image":b64, @"error":@NO};
    }

    if ([tool isEqual:@"preparar_preview"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        [e setPreview:i];
        return ok([NSString stringWithFormat:@"Entrada %ld «%@» en Preview.", (long)i.number, i.title]);
    }

    if ([tool isEqual:@"pasar_a_programa"]) {
        if (self.live && !confirmed) return needsConfirm(@"cambiar lo que sale en Programa");
        NSDictionary *map = @{@"corte":@"Cut", @"cut":@"Cut", @"fundido":@"Fade", @"fade":@"Fade", @"merge":@"Merge", @"slide":@"Slide", @"deslizar":@"Slide",
                              @"swipe":@"Swipe", @"barrido":@"Swipe", @"luma wipe":@"Luma Wipe", @"stinger 1":@"Stinger 1", @"stinger 2":@"Stinger 2"};
        NSString *tr = [a[@"transicion"] isKindOfClass:NSString.class] ? map[[a[@"transicion"] lowercaseString]] : @"Fade";
        if (!tr) return fail(@"Transición desconocida. Usa: corte, fundido, merge, slide, swipe, luma wipe, stinger 1 o stinger 2.");
        if (a[@"entrada"]) { MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err); [e setPreview:i]; }
        if (!e.previewInput) return fail(@"No hay nada en Preview.");
        MRInput *going = e.previewInput;
        if (!self.liveAction) return fail(@"La ventana principal no está lista.");
        self.liveAction(tr);
        return ok([NSString stringWithFormat:@"%@ a Programa: entrada %ld «%@».", tr, (long)going.number, going.title]);
    }

    if ([tool isEqual:@"accion"]) {
        NSString *name = a[@"nombre"];
        NSArray *acts = BCControlSurface.actions;
        NSString *found = nil; if ([name isKindOfClass:NSString.class]) for (NSString *x in acts) if ([x caseInsensitiveCompare:name] == NSOrderedSame) found = x;
        if (!found || [found isEqual:@"Record"] || [found isEqual:@"MultiCorder"]) return fail(@"Acción desconocida. Consulta «listar_acciones» (para grabar usa «grabacion»).");
        if (self.live && !confirmed) return needsConfirm([NSString stringWithFormat:@"ejecutar «%@»", found]);
        if (!self.liveAction) return fail(@"La ventana principal no está lista.");
        self.liveAction(found);
        return ok([NSString stringWithFormat:@"Hecho: %@.", found]);
    }

    if ([tool isEqual:@"cambiar_texto"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        NSString *t = a[@"texto"];
        if (i.kind != MRInputKindTitle) return fail(@"Esa entrada no es un rótulo de texto.");
        if (![t isKindOfClass:NSString.class] || t.length > 2000) return fail(@"Falta el texto (máximo 2000 caracteres).");
        [e updateInput:i settings:@{@"text":t}];
        return ok([NSString stringWithFormat:@"Texto de la entrada %ld cambiado.", (long)i.number]);
    }

    if ([tool isEqual:@"audio"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        if (!i.volmeter) return fail(@"Esa entrada no tiene audio.");
        NSMutableArray *done = [NSMutableArray array];
        NSString *dev = [a[@"microfono"] isKindOfClass:NSString.class] ? [a[@"microfono"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : nil;
        if (dev.length) {   // micrófono de una cámara: «integrado», «silencio» o el nombre de un dispositivo de audio
            if (i.kind != MRInputKindCamera) return fail(@"El micrófono solo se elige en entradas de cámara.");
            NSString *uid = nil, *name = dev;
            NSString *low = dev.lowercaseString;
            if ([low isEqual:@"integrado"] || [low isEqual:@"silencio"]) uid = low;
            else {
                NSArray *list = [e availableDevicesForKind:MRInputKindAudio];
                for (NSDictionary *d in list) if ([[d[@"name"] lowercaseString] isEqual:low]) { uid = d[@"id"]; name = d[@"name"]; }
                if (!uid) for (NSDictionary *d in list) if ([[d[@"name"] lowercaseString] containsString:low]) { uid = d[@"id"]; name = d[@"name"]; break; }
                if (!uid) return fail([NSString stringWithFormat:@"No encuentro el micrófono «%@». Disponibles: %@.", dev, [[list valueForKey:@"name"] componentsJoinedByString:@", "]]);
            }
            if (![e setCameraAudio:uid input:i]) return fail(@"No se pudo cambiar el micrófono (¿está activa la multigrabación?).");
            [done addObject:[NSString stringWithFormat:@"micrófono «%@»", name]];
        }
        if ([a[@"volumen_db"] isKindOfClass:NSNumber.class]) {
            double db = MIN(0, MAX(-100, [a[@"volumen_db"] doubleValue]));
            [e setVolume:db <= -99.9 ? 0 : (float)pow(10, db / 20) input:i]; [done addObject:[NSString stringWithFormat:@"volumen %.1f dB", db]];
        }
        if (a[@"silenciar"]) { [e setMuted:flag(a[@"silenciar"]) input:i]; [done addObject:flag(a[@"silenciar"]) ? @"silenciada" : @"con sonido"]; }
        if (!done.count) return fail(@"Indica «microfono», «volumen_db» (de -100 a 0) o «silenciar».");
        return ok([NSString stringWithFormat:@"Entrada %ld: %@.", (long)i.number, [done componentsJoinedByString:@", "]]);
    }

    if ([tool isEqual:@"grabacion"]) {
        if(e.closingRecording)return fail(BCTr(@"Guardando los archivos de grabación…"));
        NSString *act = [a[@"accion"] lowercaseString];
        if ([act isEqual:@"iniciar"]) {
            if (e.recording) return ok(@"Ya se está grabando.");
            if (e.multiOwnsProgram) return fail(@"La multigrabación está usando la grabación de Programa.");
            NSString *why = nil; return [e startRecording:&why] ? ok(@"Grabación iniciada.") : fail(why ?: @"No se pudo iniciar la grabación.");
        }
        if ([act isEqual:@"detener"]) {
            if (!e.recording) return ok(@"No se estaba grabando.");
            if (!confirmed) return needsConfirm(@"detener la grabación");
            if(e.multiOwnsProgram)return fail(@"MultiCorder controla la grabación de Programa.");
            [e finishCaptureInBackground:NO]; return ok(BCTr(@"Guardando los archivos de grabación…"));
        }
        return fail(@"«accion» debe ser «iniciar» o «detener».");
    }

    if ([tool isEqual:@"emision"]) {
        NSInteger n = [a[@"destino"] integerValue]; NSString *act = [a[@"accion"] lowercaseString];
        if (n < 1 || n > (NSInteger)e.streams.count) return fail([NSString stringWithFormat:@"«destino» va de 1 a %lu.", (unsigned long)e.streams.count]);
        MRStreamOutput *s = e.streams[n - 1];
        if (!self.toggleStream) return fail(@"La ventana principal no está lista.");
        if ([act isEqual:@"iniciar"]) {
            if (s.busy) return ok([NSString stringWithFormat:@"El destino %ld ya está %@.", (long)n, phaseName(s.phase)]);
            if (!confirmed) return needsConfirm([NSString stringWithFormat:@"empezar a emitir en el destino %ld", (long)n]);
            self.toggleStream(n - 1); return ok([NSString stringWithFormat:@"Emisión del destino %ld en marcha (consulta «estado» en unos segundos).", (long)n]);
        }
        if ([act isEqual:@"detener"]) {
            if (!s.busy) return ok([NSString stringWithFormat:@"El destino %ld no estaba emitiendo.", (long)n]);
            if (!confirmed) return needsConfirm([NSString stringWithFormat:@"cortar la emisión del destino %ld", (long)n]);
            self.toggleStream(n - 1); return ok([NSString stringWithFormat:@"Emisión del destino %ld detenida.", (long)n]);
        }
        return fail(@"«accion» debe ser «iniciar» o «detener».");
    }

    if ([tool isEqual:@"diapositivas"]) {
        NSString *accion = [a[@"accion"] isKindOfClass:NSString.class] ? [a[@"accion"] lowercaseString] : @"siguiente";
        MREngine *e = MREngine.shared;
        if ([accion isEqual:@"cargar"]) {
            NSArray *files = [a[@"archivos"] isKindOfClass:NSArray.class] ? a[@"archivos"] : [a[@"archivos"] isKindOfClass:NSString.class] ? @[a[@"archivos"]] : @[];
            NSMutableArray *paths = [NSMutableArray array];
            for (id f in files) if ([f isKindOfClass:NSString.class]) {
                NSString *p = [f stringByExpandingTildeInPath];
                if (![NSFileManager.defaultManager fileExistsAtPath:p]) return fail([@"No existe: " stringByAppendingString:p]);
                [paths addObject:p];
            }
            if (!paths.count) return fail(@"Indica en «archivos» la ruta de un PDF, PowerPoint, Keynote, imágenes o una carpeta.");
            NSString *title = [a[@"titulo"] isKindOfClass:NSString.class] && [a[@"titulo"] length] ? a[@"titulo"] : [paths.firstObject lastPathComponent].stringByDeletingPathExtension;
            BCSlidesImport(paths, title, ^(NSString *m) {}, ^(NSArray<NSString *> *slides, NSString *error) {
                if (!slides) { MRLog(@"Diapositivas: %@", error); return; }
                MRInput *i = [e addInputKind:MRInputKindImage title:title settings:@{@"file":slides.firstObject, @"mesaSlides":slides, @"mesaSlideIndex":@0, @"mesaSlideDir":[slides.firstObject stringByDeletingLastPathComponent], @"mesaSlideSourcesText":[paths componentsJoinedByString:@"\n"]}];
                if (i) [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
                MRLog(@"Entrada %ld: diapositivas «%@» (%lu)", (long)i.number, title, (unsigned long)slides.count);
            });
            return ok([NSString stringWithFormat:@"Preparando las diapositivas de «%@». En unos segundos aparece la entrada (consulta «estado»).", title]);
        }
        MRInput *i = nil;
        if (a[@"entrada"]) { i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err); }
        else i = [e activeSlidesInput];
        if (!BCIsSlidesInput(i.settingsSnapshot)) return fail(@"No hay ninguna entrada de diapositivas (usa accion «cargar»).");
        NSInteger cur = [i.settingsSnapshot[@"mesaSlideIndex"] integerValue], total = BCSlidePaths(i.settingsSnapshot).count;
        if ([accion isEqual:@"anterior"]) [e slideStep:-1 input:i];
        else if ([accion isEqual:@"primera"]) [e slideGo:0 input:i];
        else if ([accion isEqual:@"ultima"] || [accion isEqual:@"última"]) [e slideGo:total - 1 input:i];
        else if ([accion isEqual:@"ir"]) { if (![a[@"numero"] respondsToSelector:@selector(integerValue)]) return fail(@"Indica «numero» (1 = la primera)."); [e slideGo:[a[@"numero"] integerValue] - 1 input:i]; }
        else if ([accion isEqual:@"siguiente"]) [e slideStep:1 input:i];
        else if (![accion isEqual:@"ver"]) return fail(@"accion: siguiente, anterior, primera, ultima, ir, ver o cargar.");
        cur = [i.settingsSnapshot[@"mesaSlideIndex"] integerValue];
        return ok([NSString stringWithFormat:@"Entrada %ld «%@»: diapositiva %ld de %ld.", (long)i.number, i.title, (long)cur + 1, (long)total]);
    }
    if ([tool isEqual:@"teleprompter"]) {
        BCTeleprompter *tp = BCTeleprompter.shared;
        NSString *accion = [a[@"accion"] isKindOfClass:NSString.class] ? [a[@"accion"] lowercaseString] : @"estado";
        // «guion»: número (1…) o título; sin él, el activo.
        NSInteger idx = tp.currentScript; id g = a[@"guion"];
        if ([g isKindOfClass:NSNumber.class]) idx = [g integerValue] - 1;
        else if ([g isKindOfClass:NSString.class] && [g length]) {
            if ([g integerValue] > 0 && [[g stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet] length] == 0) idx = [g integerValue] - 1;
            else { idx = -1; for (NSDictionary *d in tp.scriptSummaries) if ([d[@"titulo"] localizedCaseInsensitiveCompare:g] == NSOrderedSame) idx = [d[@"numero"] integerValue] - 1;
                if (idx < 0) for (NSDictionary *d in tp.scriptSummaries) if ([d[@"titulo"] localizedCaseInsensitiveContainsString:g]) { idx = [d[@"numero"] integerValue] - 1; break; } }
        }
        NSString *titulo = [a[@"titulo"] isKindOfClass:NSString.class] ? a[@"titulo"] : nil, *texto = [a[@"texto"] isKindOfClass:NSString.class] ? a[@"texto"] : nil;
        BOOL needScript = [@[@"leer", @"editar", @"borrar", @"activar", @"limpiar"] containsObject:accion];
        if (needScript && ![tp scriptAt:idx]) return fail(@"No existe ese guion. Usa accion «listar» para ver números y títulos.");
        if ([accion isEqual:@"estado"]) return ok(jsonText(tp.statusInfo));
        if ([accion isEqual:@"listar"]) return ok(jsonText(tp.scriptSummaries));
        if ([accion isEqual:@"leer"]) { NSMutableDictionary *d = [[tp scriptAt:idx] mutableCopy]; d[@"numero"] = @(idx + 1); return ok(jsonText(d)); }
        if ([accion isEqual:@"crear"]) {
            NSInteger n = [tp addScriptTitle:titulo ?: @"" text:texto ?: @""];
            if (flag(a[@"activar"])) [tp selectScript:n];
            return ok([NSString stringWithFormat:@"Guion %ld «%@» creado (%lu palabras)%@.", (long)n + 1, [tp scriptAt:n][@"titulo"], (unsigned long)[[tp scriptSummaries][n][@"palabras"] integerValue], flag(a[@"activar"]) ? @" y cargado en el prompter" : @""]);
        }
        if ([accion isEqual:@"editar"]) {
            if (!titulo && !texto) return fail(@"Indica «texto» y/o «titulo».");
            if (texto && flag(a[@"anadir"])) texto = [[tp scriptAt:idx][@"texto"] stringByAppendingFormat:@"\n\n%@", texto];
            [tp updateScript:idx title:titulo text:texto];
            return ok([NSString stringWithFormat:@"Guion %ld «%@» actualizado.", (long)idx + 1, [tp scriptAt:idx][@"titulo"]]);
        }
        if ([accion isEqual:@"limpiar"]) { [tp updateScript:idx title:nil text:[BCTeleprompter cleanText:[tp scriptAt:idx][@"texto"]]]; return ok(@"Texto limpio: espacios dobles, saltos sobrantes y restos de PDF quitados."); }
        if ([accion isEqual:@"borrar"]) {
            if (!flag(a[@"confirmar"])) return fail([NSString stringWithFormat:@"Vas a borrar el guion %ld «%@». Pregunta al usuario; si dice que sí, repite con \"confirmar\": true.", (long)idx + 1, [tp scriptAt:idx][@"titulo"]]);
            NSString *t = [tp scriptAt:idx][@"titulo"]; [tp removeScript:idx]; return ok([NSString stringWithFormat:@"Guion «%@» borrado.", t]);
        }
        if ([accion isEqual:@"activar"]) { [tp selectScript:idx]; return ok([NSString stringWithFormat:@"Cargado en el prompter: «%@».", [tp scriptAt:idx][@"titulo"]]); }
        if ([accion isEqual:@"abrir"]) { [tp showControls]; return ok(@"Ventana del teleprompter abierta."); }
        if ([accion isEqual:@"pantalla"]) { [tp showDisplay]; return ok(@"Pantalla del prompter abierta."); }
        if ([accion isEqual:@"reproducir"]) { if (!tp.playing) [tp togglePlay]; return ok(@"Prompter en marcha."); }
        if ([accion isEqual:@"pausar"]) { if (tp.playing) [tp togglePlay]; return ok(@"Prompter en pausa."); }
        if ([accion isEqual:@"inicio"]) { [tp restart]; return ok(@"Prompter al principio."); }
        if ([accion isEqual:@"modo"]) {
            NSArray *modes = @[@"manual", @"velocidad", @"duracion", @"saltos", @"voz"];
            NSString *m = [a[@"modo"] isKindOfClass:NSString.class] ? [[a[@"modo"] lowercaseString] stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil] : @"";
            NSUInteger k = [modes indexOfObject:m]; if (k == NSNotFound) return fail(@"modo: manual, velocidad, duracion, saltos o voz.");
            if ([a[@"palabras_por_minuto"] respondsToSelector:@selector(doubleValue)]) [tp setWordsPerMinute:[a[@"palabras_por_minuto"] doubleValue]];
            if ([a[@"duracion_s"] respondsToSelector:@selector(doubleValue)]) [tp setDurationSeconds:[a[@"duracion_s"] doubleValue]];
            [tp setMode:(BCPrompterMode)k]; return ok(jsonText(tp.statusInfo));
        }
        return fail(@"accion: estado, listar, leer, crear, editar, limpiar, borrar, activar, abrir, pantalla, reproducir, pausar, inicio o modo.");
    }
    if ([tool isEqual:@"crear_composicion"]) {
        NSString *tid = a[@"plantilla"]; NSDictionary *t = [tid isKindOfClass:NSString.class] ? BCCompositionTemplate(tid) : nil;
        if (!t) for (NSDictionary *x in BCCompositionTemplates()) if ([tid isKindOfClass:NSString.class] && [x[@"name"] caseInsensitiveCompare:tid] == NSOrderedSame) t = x;
        if (!t) return fail(@"Plantilla desconocida. Consulta «listar_plantillas».");
        NSDictionary *given = [a[@"entradas"] isKindOfClass:NSDictionary.class] ? a[@"entradas"] : @{};
        NSUInteger count = [t[@"slots"] unsignedIntegerValue]; NSMutableDictionary *slots = [NSMutableDictionary dictionary];
        for (NSString *k in given) {
            NSString *L = k.uppercaseString; NSUInteger idx = [BCCompositionLetters() indexOfObject:L];
            if (idx == NSNotFound || idx >= count) return fail([NSString stringWithFormat:@"La plantilla «%@» tiene los huecos A–%@.", t[@"name"], BCCompositionLetters()[count - 1]]);
            NSString *g = [given[k] isKindOfClass:NSString.class] ? [given[k] lowercaseString] : @"";
            if ([g hasPrefix:@"pantalla"] || [g hasPrefix:@"escritorio"]) {   // «pantalla», «pantalla 2», «escritorio»…
                NSInteger which = MAX(1, [[g componentsSeparatedByString:@" "].lastObject integerValue]);
                NSInteger n = BCCompositionResolveSlot(-which);
                if (!n) return fail(@"No se pudo abrir la captura de esa pantalla (¿permiso de grabación de pantalla?).");
                slots[L] = @(n); continue;
            }
            MRInput *i = [self input:given[k] error:&err]; if (!i) return fail(err);
            slots[L] = @(i.number);
        }
        NSString *style = [BCCompositionStyles() containsObject:a[@"estilo"] ?: @""] ? a[@"estilo"] : @"Noche";
        NSArray *made = BCCompositionCreate(t[@"id"], style, slots, @[], [a[@"titulo"] isKindOfClass:NSString.class] ? a[@"titulo"] : nil);
        if (!made.count) return fail(@"No se pudo crear la composición.");
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        NSMutableArray *list = [NSMutableArray array]; for (MRInput *m in made) [list addObject:@{@"numero":@(m.number), @"nombre":m.title}];
        return ok(jsonText(@{@"creada":t[@"name"], @"tomas":list}));
    }

    if ([tool isEqual:@"anadir_entrada"]) {
        NSString *type = [a[@"tipo"] lowercaseString]; NSString *title = [a[@"titulo"] isKindOfClass:NSString.class] && [a[@"titulo"] length] ? a[@"titulo"] : nil;
        MRInputKind kind; NSMutableDictionary *settings = [NSMutableDictionary dictionary];
        if ([type isEqual:@"navegador"] || [type isEqual:@"web"]) {
            NSString *u = a[@"url"]; if (![u isKindOfClass:NSString.class] || !u.length) return fail(@"Falta la «url».");
            if (![u containsString:@"://"]) u = [@"https://" stringByAppendingString:u];
            NSURL *url = [NSURL URLWithString:u]; if (!url.host.length && ![url.scheme isEqual:@"file"]) return fail(@"La dirección no es válida.");
            kind = MRInputKindBrowser; settings[@"url"] = url.absoluteString; settings[@"width"] = @1920; settings[@"height"] = @1080; settings[@"mesaWebKit"] = @YES;
            title = title ?: url.host ?: @"Navegador";
        } else if ([type isEqual:@"imagen"] || [type isEqual:@"video"] || [type isEqual:@"vídeo"]) {
            NSString *f = [a[@"archivo"] isKindOfClass:NSString.class] ? [a[@"archivo"] stringByExpandingTildeInPath] : nil;
            if (!f.length || ![NSFileManager.defaultManager isReadableFileAtPath:f]) return fail(@"No encuentro ese «archivo» (ruta completa en este Mac).");
            BOOL image = [type isEqual:@"imagen"];
            kind = image ? MRInputKindImage : MRInputKindVideoFile;
            settings[image ? @"file" : @"local_file"] = f; if (!image) settings[@"looping"] = @(flag(a[@"bucle"]));
            title = title ?: f.lastPathComponent.stringByDeletingPathExtension;
        } else if ([type isEqual:@"color"]) {
            NSString *hex = [[a[@"color"] description] stringByReplacingOccurrencesOfString:@"#" withString:@""];
            unsigned v = 0; if (hex.length != 6 || ![[NSScanner scannerWithString:hex] scanHexInt:&v]) return fail(@"«color» debe ser #RRGGBB.");
            kind = MRInputKindColour; settings[@"color"] = @(0xFF000000u | ((v & 0xFF) << 16) | (v & 0xFF00) | ((v >> 16) & 0xFF));
            title = title ?: [@"Color #" stringByAppendingString:hex.uppercaseString];
        } else if ([type isEqual:@"rotulo"] || [type isEqual:@"rótulo"] || [type isEqual:@"texto"]) {
            NSString *txt = a[@"texto"]; if (![txt isKindOfClass:NSString.class] || !txt.length) return fail(@"Falta el «texto».");
            kind = MRInputKindTitle; settings[@"text"] = txt; settings[@"size"] = @72;
            title = title ?: @"Rótulo";
        } else if ([type isEqual:@"camara"] || [type isEqual:@"cámara"]) {
            NSArray *list = [e availableDevicesForKind:MRInputKindCamera];
            if (!list.count) return fail(@"No hay ninguna cámara conectada a este Mac.");
            NSDictionary *dev = BCMCPPickDevice(list, a[@"dispositivo"]);
            if (!dev) return fail([NSString stringWithFormat:@"No encuentro la cámara «%@». Conectadas: %@.", a[@"dispositivo"], [[list valueForKey:@"name"] componentsJoinedByString:@", "]]);
            kind = MRInputKindCamera; title = title ?: dev[@"name"];
            [settings addEntriesFromDictionary:@{@"device":dev[@"id"], @"device_name":dev[@"name"], @"enable_audio":@NO, @"use_preset":@YES, @"preset":AVCaptureSessionPresetHigh}];
        } else if ([type isEqual:@"audio"] || [type isEqual:@"microfono"] || [type isEqual:@"micrófono"]) {
            NSArray *list = [e availableDevicesForKind:MRInputKindAudio];
            if (!list.count) return fail(@"No hay ningún micrófono ni interfaz de audio conectados.");
            NSDictionary *dev = BCMCPPickDevice(list, a[@"dispositivo"]);
            if (!dev) return fail([NSString stringWithFormat:@"No encuentro el micrófono «%@». Conectados: %@.", a[@"dispositivo"], [[list valueForKey:@"name"] componentsJoinedByString:@", "]]);
            kind = MRInputKindAudio; title = title ?: dev[@"name"]; settings[@"device_id"] = dev[@"id"];
        } else if ([type isEqual:@"invitado"] || [type isEqual:@"llamada"]) {
            title = title ?: @"Invitado";
            NSDictionary *gs = BCCallNewGuestSettings(title); if (!gs) return fail(@"No se pudo preparar la llamada del invitado.");
            kind = MRInputKindBrowser; [settings addEntriesFromDictionary:gs];
        } else return fail(@"«tipo» debe ser camara, audio, invitado, navegador, imagen, video, color o rotulo.");
        MRInput *i = [e addInputKind:kind title:title settings:settings];
        if (!i) return fail(@"No se pudo crear la entrada.");
        if (kind == MRInputKindCamera) {
            NSString *mic = [a[@"microfono"] isKindOfClass:NSString.class] ? a[@"microfono"] : @"silencio";
            NSString *low = mic.lowercaseString, *uid = nil;
            if ([low isEqual:@"integrado"] || [low isEqual:@"silencio"]) uid = low;
            else { NSDictionary *d = BCMCPPickDevice([e availableDevicesForKind:MRInputKindAudio], mic); uid = d ? d[@"id"] : @"silencio"; }
            [e setCameraAudio:uid input:i];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        if (settings[@"mesaInvite"]) {
            [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:settings[@"mesaInvite"] forType:NSPasteboardTypeString];
            return ok(jsonText(@{@"creada":@(i.number), @"nombre":i.title, @"enlace_invitado":settings[@"mesaInvite"],
                                 @"nota":@"Envía este enlace al invitado (ya está copiado en el portapapeles). Lo abre en Chrome o Safari, también desde el móvil, sin instalar nada."}));
        }
        return ok([NSString stringWithFormat:@"Entrada %ld «%@» creada.", (long)i.number, i.title]);
    }

    if ([tool isEqual:@"marca"]) {
        NSString *want = [a[@"kit"] isKindOfClass:NSString.class] ? a[@"kit"] : nil;
        NSDictionary *kit = BCBrandKit.activeKit;
        if (want.length) { kit = nil; for (NSDictionary *k in BCBrandKit.allKits) if ([k[@"name"] caseInsensitiveCompare:want] == NSOrderedSame || [k[@"id"] isEqual:want]) kit = k; }
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *k in BCBrandKit.allKits) [names addObject:@{@"nombre":k[@"name"], @"activo":@([k[@"id"] isEqual:BCBrandKit.activeKitId])}];
        if (!kit) return ok(jsonText(@{@"kits":names, @"aviso":want.length ? @"No hay un kit con ese nombre." : @"El usuario aún no tiene kit de marca. Sugiérele crearlo en el menú Paneles › «Kit de marca…» (colores, tipografías y logotipos)."}));
        NSMutableArray *rotulos = [NSMutableArray array];
        NSString *prefix = [BCBrandKit templatePrefixForKit:kit];
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:BCTitleDesigner.userTemplatesDir error:nil])
            if ([f hasPrefix:prefix] && [f.pathExtension isEqual:@"bctitle"]) [rotulos addObject:[f.stringByDeletingPathExtension substringFromIndex:prefix.length]];
        return ok(jsonText(@{@"kit":[BCBrandKit descriptionForAI:kit], @"kits":names, @"rotulos_de_marca":rotulos,
                             @"css":[BCBrandKit cssForKit:kit assetsDir:nil],
                             @"como_usarla":@"Para gráficos propios (inferiores, cartelas, marcadores, líneas gráficas) usa «crear_grafico» con HTML y CSS que usen SOLO las variables --marca-… (colores, fuentes, radio, sombra) y los logotipos con background-image: var(--marca-logo-main) (o light/dark/icon). El lienzo es 1920×1080 con fondo transparente: deja libre el centro y coloca los inferiores en el tercio de abajo con márgenes de al menos 80 px. Anima con @keyframes CSS (entrada de 0,4–0,8 s). Para rótulos listos con la marca usa «rotulo_marca». Para composiciones usa crear_composicion con estilo «Marca»."}));
    }

    if ([tool isEqual:@"rotulo_marca"]) {
        NSDictionary *kit = BCBrandKit.activeKit;
        if (!kit) return fail(@"No hay kit de marca. Pide al usuario que lo cree en Paneles › «Kit de marca…».");
        NSArray *paths = [BCBrandKit generateTemplatesForKit:kit];
        NSString *prefix = [BCBrandKit templatePrefixForKit:kit];
        NSMutableArray *names = [NSMutableArray array]; for (NSString *p in paths) [names addObject:[p.lastPathComponent.stringByDeletingPathExtension substringFromIndex:prefix.length]];
        NSString *want = [a[@"plantilla"] isKindOfClass:NSString.class] ? a[@"plantilla"] : nil;
        if (!want.length) return ok(jsonText(@{@"plantillas":names, @"nota":@"Llama otra vez con «plantilla» (y «textos» si quieres cambiar los textos) para añadirla a la mesa."}));
        NSString *path = nil;
        for (NSString *p in paths) if ([[p.lastPathComponent.stringByDeletingPathExtension substringFromIndex:prefix.length] caseInsensitiveCompare:want] == NSOrderedSame) path = p;
        if (!path) for (NSString *p in paths) if ([p.lastPathComponent.lowercaseString containsString:want.lowercaseString]) { path = p; break; }
        if (!path) return fail([NSString stringWithFormat:@"No hay un rótulo de marca «%@». Disponibles: %@.", want, [names componentsJoinedByString:@", "]]);
        // Textos: nombre de capa → texto. Se validan contra las capas de texto del diseño.
        NSDictionary *model = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: NSData.data options:0 error:nil];
        NSMutableArray *layers = [NSMutableArray array]; textLayerNames(model[@"layers"], layers);
        NSDictionary *given = [a[@"textos"] isKindOfClass:NSDictionary.class] ? a[@"textos"] : @{};
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        for (NSString *k in given) {
            NSString *match = nil; for (NSString *n in layers) if ([n caseInsensitiveCompare:k] == NSOrderedSame) match = n;
            if (!match) return fail([NSString stringWithFormat:@"El rótulo «%@» tiene estos textos: %@.", want, [layers componentsJoinedByString:@", "]]);
            fields[match] = [given[k] description];
        }
        NSString *fj = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:fields options:0 error:nil] encoding:NSUTF8StringEncoding];
        NSString *title = [a[@"titulo"] isKindOfClass:NSString.class] && [a[@"titulo"] length] ? a[@"titulo"] : [path.lastPathComponent.stringByDeletingPathExtension substringFromIndex:@"Marca · ".length];
        MRInput *i = [e addInputKind:MRInputKindTitle title:title settings:@{@"bcMotion":path, @"bcMotionFields":fj, @"bcMotionStamp":@((long long)(NSDate.date.timeIntervalSince1970 * 1000))}];
        if (!i) return fail(@"No se pudo crear la entrada del rótulo.");
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        return ok(jsonText(@{@"creada":@(i.number), @"nombre":i.title, @"textos_editables":layers, @"nota":@"Ponla en Preview para verla («preparar_preview») y compruébala con «ver_imagen». Para sacarla sobre la imagen al aire usa la acción «Overlay N»."}));
    }

    if ([tool isEqual:@"crear_grafico"]) {
        NSString *html = [a[@"html"] isKindOfClass:NSString.class] ? a[@"html"] : nil;
        if (!html.length) return fail(@"Falta «html» (el contenido del gráfico).");
        if (html.length > 400000) return fail(@"El HTML es demasiado grande.");
        NSDictionary *kit = BCBrandKit.activeKit;
        MRInput *existing = nil;
        if (a[@"entrada"]) { existing = [self input:a[@"entrada"] error:&err]; if (!existing) return fail(err); }
        NSString *gid = nil;
        if (existing) {
            NSString *f = existing.settingsSnapshot[@"local_file"];
            if (existing.kind != MRInputKindBrowser || ![f isKindOfClass:NSString.class] || ![f containsString:@"/Graficos/"]) return fail(@"Esa entrada no es un gráfico creado con «crear_grafico».");
            gid = f.stringByDeletingLastPathComponent.lastPathComponent;
        } else gid = [NSUUID.UUID.UUIDString substringToIndex:8].lowercaseString;
        NSString *dir = [[e.supportDir stringByAppendingPathComponent:@"Graficos"] stringByAppendingPathComponent:gid];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *brandCSS = kit ? [BCBrandKit cssForKit:kit assetsDir:dir]
            : @"html, body { margin: 0; width: 1920px; height: 1080px; overflow: hidden; background: transparent; font-family: \"Avenir Next\", sans-serif; }\n";
        NSString *css = [a[@"css"] isKindOfClass:NSString.class] ? a[@"css"] : @"";
        NSString *title = [a[@"titulo"] isKindOfClass:NSString.class] && [a[@"titulo"] length] ? a[@"titulo"] : @"Gráfico";
        BOOL fullDoc = [html.lowercaseString containsString:@"<html"];
        NSString *page = fullDoc ? [html stringByReplacingOccurrencesOfString:@"</head>" withString:[NSString stringWithFormat:@"<link rel=\"stylesheet\" href=\"marca.css\"></head>"] options:NSCaseInsensitiveSearch range:NSMakeRange(0, html.length)]
            : [NSString stringWithFormat:@"<!DOCTYPE html>\n<html lang=\"es\"><head><meta charset=\"utf-8\"><title>%@</title>\n<link rel=\"stylesheet\" href=\"marca.css\">\n<style>\n%@\n</style></head>\n<body>\n%@\n</body></html>\n",
               [[title stringByReplacingOccurrencesOfString:@"<" withString:@""] stringByReplacingOccurrencesOfString:@">" withString:@""], css, html];
        [brandCSS writeToFile:[dir stringByAppendingPathComponent:@"marca.css"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        // Cada versión, un archivo nuevo: así el navegador de la entrada la recarga seguro.
        NSString *file = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"grafico-%lld.html", (long long)(NSDate.date.timeIntervalSince1970 * 1000)]];
        if (![page writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil]) return fail(@"No se pudo guardar el gráfico.");
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
            if ([f hasPrefix:@"grafico-"] && ![f isEqual:file.lastPathComponent]) [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:f] error:nil];
        if (existing) {
            [e updateInput:existing settings:@{@"local_file":file, @"is_local_file":@YES}];
            return ok(jsonText(@{@"actualizado":@(existing.number), @"archivo":file, @"nota":@"Compruébalo con «ver_imagen» (dale un segundo para que cargue)."}));
        }
        MRInput *i = [e addInputKind:MRInputKindBrowser title:title settings:@{@"is_local_file":@YES, @"local_file":file, @"width":@1920, @"height":@1080,
                                                                             @"fps_custom":@YES, @"fps":@30, @"shutdown":@NO, @"restart_when_active":@YES, @"mesaGraphic":@YES}];
        if (!i) return fail(@"No se pudo crear la entrada del gráfico.");
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        return ok(jsonText(@{@"creada":@(i.number), @"nombre":i.title, @"archivo":file, @"marca":kit ? kit[@"name"] : @"(sin kit de marca)",
                             @"nota":@"Fondo transparente 1920×1080. Ponlo en Preview y míralo con «ver_imagen»; para corregirlo llama otra vez con «entrada» igual a este número. Para mostrarlo sobre el directo usa la acción «Overlay N»."}));
    }

    if ([tool isEqual:@"quitar_entrada"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        if (i == e.programInput) return fail(@"Esa entrada está en Programa: primero pasa otra a Programa.");
        if (!confirmed) return fail([NSString stringWithFormat:@"Vas a quitar la entrada %ld «%@». Pregunta al usuario; si dice que sí, repite con \"confirmar\": true.", (long)i.number, i.title]);
        NSString *name = i.title; NSInteger n = i.number;
        [e removeInput:i];
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        return ok([NSString stringWithFormat:@"Entrada %ld «%@» quitada.", (long)n, name]);
    }

    if ([tool isEqual:@"mover_entrada"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        NSInteger pos = [a[@"posicion"] integerValue];
        if (pos < 1) return fail([NSString stringWithFormat:@"«posicion» va de 1 a %lu.", (unsigned long)e.inputs.count]);
        if (!self.moveInput) return fail(@"La ventana principal no está lista.");
        NSString *name = i.title; NSInteger before = i.number;
        if (!self.moveInput(i, pos)) return fail(@"No se pudo mover la entrada.");
        return ok([NSString stringWithFormat:@"«%@» pasa de la posición %ld a la %ld; las demás se han desplazado y renumerado.", name, (long)before, (long)i.number]);
    }

    if ([tool isEqual:@"pizarra"]) {
        MRInput *i = [self input:a[@"entrada"] error:&err]; if (!i) return fail(err);
        NSString *act = [a[@"accion"] lowercaseString];
        if ([act isEqual:@"borrar"]) { [BCWhiteboard clearInput:i]; return ok([NSString stringWithFormat:@"Pizarra de la entrada %ld borrada.", (long)i.number]); }
        if ([act isEqual:@"abrir"]) { [BCWhiteboard showForInput:i near:nil]; return ok([NSString stringWithFormat:@"Ventana grande de la entrada %ld abierta.", (long)i.number]); }
        return fail(@"«accion» debe ser «borrar» o «abrir».");
    }

    return fail([NSString stringWithFormat:@"Herramienta desconocida: %@", tool]);
}

#pragma mark - Conectar con Claude

+ (void)showConnectDialog {
    NSString *helper = self.helperPath;
    NSAlert *al = [NSAlert new];
    al.messageText = BCTr(@"Conectar con Claude");
    al.informativeText = BCTr(@"Claude (la app de escritorio o Claude Code) podrá ver el estado de la mesa y manejarla: Preview y Programa, transiciones, overlays, rótulos, audio, composiciones, pizarra, grabación y emisión.\n\nEn directo, antes de cambiar Programa, grabar o emitir, Claude tiene que pedirte confirmación. Todo lo que haga queda anotado en mcp.log.\n\nLa conexión es local: solo funciona en este Mac y con este usuario.");
    [al addButtonWithTitle:BCTr(@"Añadir a Claude Desktop")];
    [al addButtonWithTitle:BCTr(@"Copiar orden para Claude Code")];
    [al addButtonWithTitle:BCTr(@"Cerrar")];
    NSModalResponse r = [al runModal];
    if (r == NSAlertFirstButtonReturn) {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Claude"];
        NSString *file = [dir stringByAppendingPathComponent:@"claude_desktop_config.json"];
        NSMutableDictionary *cfg = [NSMutableDictionary dictionary];
        NSData *old = [NSData dataWithContentsOfFile:file];
        if (old.length) {
            id parsed = [NSJSONSerialization JSONObjectWithData:old options:NSJSONReadingMutableContainers error:nil];
            if (![parsed isKindOfClass:NSDictionary.class]) {
                NSAlert *bad = [NSAlert new]; bad.messageText = BCTr(@"No se pudo leer la configuración de Claude");
                bad.informativeText = [NSString stringWithFormat:BCTr(@"El archivo %@ no es JSON válido. No se ha tocado."), file]; [bad runModal]; return;
            }
            cfg = parsed;
            [old writeToFile:[file stringByAppendingString:@".antes-boigcaster"] atomically:YES];
        }
        NSMutableDictionary *servers = [cfg[@"mcpServers"] isKindOfClass:NSDictionary.class] ? [cfg[@"mcpServers"] mutableCopy] : [NSMutableDictionary dictionary];
        servers[@"boig-caster"] = @{@"command":helper, @"args":@[]};
        cfg[@"mcpServers"] = servers;
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *out = [NSJSONSerialization dataWithJSONObject:cfg options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil];
        BOOL written = [out writeToFile:file atomically:YES];
        NSAlert *done = [NSAlert new];
        done.messageText = written ? BCTr(@"Boig Caster Pro añadido a Claude Desktop") : BCTr(@"No se pudo guardar la configuración de Claude");
        done.informativeText = written ? BCTr(@"Cierra Claude Desktop del todo (⌘Q) y vuelve a abrirlo. En una conversación nueva verás «boig-caster» entre las herramientas. Prueba: «¿Qué hay ahora en Programa en Boig Caster?»") : file;
        [done runModal];
    } else if (r == NSAlertSecondButtonReturn) {
        NSString *cmd = [NSString stringWithFormat:@"claude mcp add --scope user boig-caster -- \"%@\"", helper];
        [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
        NSAlert *done = [NSAlert new]; done.messageText = BCTr(@"Orden copiada");
        done.informativeText = [NSString stringWithFormat:BCTr(@"Pégala en Terminal:\n\n%@"), cmd]; [done runModal];
    }
}
@end
