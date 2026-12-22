#import "BCLanguage.h"
#import "Captions.h"
#import "Engine.h"
#import "SpeechEar.h"
#import "Voice.h"
#import "BrandKit.h"
#import <CoreText/CoreText.h>
#include <obs.h>
#include <pthread.h>

#pragma mark - Fuente de libobs: dibuja el último bitmap de subtítulos sobre Programa

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static NSData *gPixels; static int gW, gH, gY; static BOOL gDirty;
static gs_texture_t *gTex; static int gTexW, gTexH;

static const char *capName(void *u) { return "Subtítulos en directo"; }
static void *capCreate(obs_data_t *s, obs_source_t *src) { return (void *)1; }
static void capDestroy(void *d) {
    pthread_mutex_lock(&gLock);
    if (gTex) { obs_enter_graphics(); gs_texture_destroy(gTex); obs_leave_graphics(); gTex = NULL; }
    gDirty = YES; pthread_mutex_unlock(&gLock);
}
static uint32_t capWidth(void *d) { return (uint32_t)lround(1920 * BCCanvasScale()); }
static uint32_t capHeight(void *d) { return (uint32_t)lround(1080 * BCCanvasScale()); }
static void capRender(void *d, gs_effect_t *unused) {
    pthread_mutex_lock(&gLock);
    if (gDirty) {
        if (gPixels.length) {
            const uint8_t *bytes = gPixels.bytes;
            if (gTex && (gTexW != gW || gTexH != gH)) { gs_texture_destroy(gTex); gTex = NULL; }
            if (!gTex) gTex = gs_texture_create(gW, gH, GS_BGRA, 1, &bytes, GS_DYNAMIC);
            else gs_texture_set_image(gTex, bytes, gW * 4, false);
            gTexW = gW; gTexH = gH;
        } else if (gTex) { gs_texture_destroy(gTex); gTex = NULL; }
        gDirty = NO;
    }
    gs_texture_t *tex = gTex; int y = gY;
    pthread_mutex_unlock(&gLock);
    if (!tex) return;
    gs_effect_t *eff = obs_get_base_effect(OBS_EFFECT_DEFAULT);
    const bool srgb = gs_framebuffer_srgb_enabled();
    gs_enable_framebuffer_srgb(false);
    gs_blend_state_push();
    gs_blend_function(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);   // el bitmap viene premultiplicado
    gs_effect_set_texture(gs_effect_get_param_by_name(eff, "image"), tex);
    gs_matrix_push(); gs_matrix_translate3f(0, (float)y, 0);
    while (gs_effect_loop(eff, "Draw")) gs_draw_sprite(tex, 0, 0, 0);
    gs_matrix_pop();
    gs_blend_state_pop();
    gs_enable_framebuffer_srgb(srgb);
}
void BCRegisterCaptions(void) {
    struct obs_source_info info = {
        .id = "bc_captions", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW,
        .get_name = capName, .create = capCreate, .destroy = capDestroy, .get_width = capWidth, .get_height = capHeight,
        .video_render = capRender, .icon_type = OBS_ICON_TYPE_TEXT,
    };
    obs_register_source(&info);
}
static void publish(NSData *pixels, int w, int h, int y) {
    pthread_mutex_lock(&gLock); gPixels = pixels; gW = w; gH = h; gY = y; gDirty = YES; pthread_mutex_unlock(&gLock);
}

#pragma mark - Dibujo del subtítulo

static NSColor *hexColor(NSString *hex, NSColor *fb) { return [BCBrandKit color:hex fallback:fb] ?: fb; }
static NSFont *captionFont(NSDictionary *st, CGFloat px) {
    NSFont *f = [NSFontManager.sharedFontManager fontWithFamily:st[@"font"] ?: @"Helvetica Neue" traits:[st[@"bold"] boolValue] ? NSBoldFontMask : 0 weight:5 size:px];
    return f ?: [NSFont systemFontOfSize:px weight:[st[@"bold"] boolValue] ? NSFontWeightBold : NSFontWeightMedium];
}
// Devuelve el bitmap (BGRA premultiplicado, ancho del lienzo) y su posición vertical en el lienzo.
static NSData *renderLines(NSArray<NSString *> *lines, NSDictionary *st, CGFloat scale, int *outW, int *outH, int *outY) {
    int W = (int)lround(1920 * scale), CH = (int)lround(1080 * scale);
    if (!lines.count) { *outW = W; *outH = 0; *outY = 0; return nil; }
    CGFloat px = MAX(16, [st[@"size"] doubleValue]) * scale;
    NSFont *font = captionFont(st, px);
    CGFloat lineH = ceil((font.ascender - font.descender + font.leading) * 1.12), padX = ceil(px * .42), padY = ceil(px * .14);
    int H = (int)ceil(lines.count * lineH + padY * 2 + px * .2);
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)W * H * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(data.mutableBytes, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    CGContextSetShouldAntialias(c, true); CGContextSetAllowsFontSubpixelPositioning(c, true); CGContextSetShouldSmoothFonts(c, false);
    NSColor *fg = hexColor(st[@"fg"], NSColor.whiteColor), *bg = hexColor(st[@"bg"], NSColor.blackColor);
    double bgAlpha = MAX(0, MIN(1, [st[@"bgAlpha"] doubleValue]));
    BOOL outline = [st[@"outline"] boolValue];
    NSInteger align = [st[@"align"] integerValue];   // 0 centro, 1 izquierda
    CGFloat margin = W * .06;
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSDictionary *fill = @{(id)kCTFontAttributeName:font, (id)kCTForegroundColorAttributeName:(id)fg.CGColor};
        CTLineRef L = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:lines[i] attributes:fill]);
        CGFloat lw = ceil(CTLineGetTypographicBounds(L, NULL, NULL, NULL));
        CGFloat x = align == 1 ? margin + padX : floor((W - lw) / 2);
        CGFloat top = padY + i * lineH, baseline = H - (top + (lineH - (font.ascender - font.descender)) / 2 + font.ascender);
        if (bgAlpha > .01) {   // caja por línea, estilo televisión
            CGRect box = CGRectMake(x - padX, H - top - lineH, lw + padX * 2, lineH);
            CGContextSetFillColorWithColor(c, [bg colorWithAlphaComponent:bgAlpha].CGColor);
            CGPathRef p = CGPathCreateWithRoundedRect(box, MIN(px * .16, box.size.height / 2), MIN(px * .16, box.size.height / 2), NULL);
            CGContextAddPath(c, p); CGContextFillPath(c); CGPathRelease(p);
        }
        if (outline || bgAlpha <= .01) {   // contorno y sombra para leerse sobre cualquier imagen
            NSDictionary *stroke = @{(id)kCTFontAttributeName:font, (id)kCTForegroundColorAttributeName:(id)NSColor.blackColor.CGColor,
                                     (id)kCTStrokeColorAttributeName:(id)NSColor.blackColor.CGColor, (id)kCTStrokeWidthAttributeName:@(18)};
            CTLineRef S = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:lines[i] attributes:stroke]);
            CGContextSaveGState(c);
            CGContextSetShadowWithColor(c, CGSizeMake(0, -px * .05), px * .12, [NSColor colorWithWhite:0 alpha:.8].CGColor);
            CGContextSetTextPosition(c, x, baseline); CTLineDraw(S, c);
            CGContextRestoreGState(c); CFRelease(S);
        }
        CGContextSetTextPosition(c, x, baseline); CTLineDraw(L, c); CFRelease(L);
    }
    CGContextRelease(c);
    CGFloat m = MAX(0, MIN(.4, [st[@"margin"] doubleValue])) * CH;
    *outW = W; *outH = H; *outY = [st[@"position"] integerValue] == 1 ? (int)m : (int)(CH - m - H);
    return data;
}
// El reconocedor de Apple puntúa en español pero no pone los signos de apertura: «¿» y «¡» al principio de cada
// frase que termina en «?» o «!» (frase = desde el último . ? ! o desde el principio).
static NSString *spanishMarks(NSString *t) {
    NSMutableString *o = [t mutableCopy]; NSUInteger start = 0;
    for (NSUInteger i = 0; i < o.length; i++) {
        unichar c = [o characterAtIndex:i];
        if (c != '.' && c != '?' && c != '!' && c != 0x2026) continue;
        if (c == '?' || c == '!') {
            unichar open = c == '?' ? 0xBF : 0xA1;
            NSUInteger s = start; while (s < i && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[o characterAtIndex:s]]) s++;
            NSRange seg = NSMakeRange(s, i - s);
            if (seg.length && [o rangeOfString:[NSString stringWithCharacters:&open length:1] options:0 range:seg].location == NSNotFound) {
                // En «Bueno, ¿qué opinas?» la pregunta empieza tras la última coma si lo anterior es una muletilla corta.
                NSRange comma = [o rangeOfString:@", " options:NSBackwardsSearch range:seg];
                NSUInteger at = s;
                if (comma.location != NSNotFound && comma.location - s <= 12) at = NSMaxRange(comma);
                [o insertString:[NSString stringWithCharacters:&open length:1] atIndex:at]; i++;
            }
        }
        start = i + 1;
    }
    return o;
}
// Reparte palabras en líneas de como mucho maxChars caracteres.
static NSArray<NSArray<NSString *> *> *wrapWords(NSArray<NSString *> *words, NSInteger maxChars) {
    NSMutableArray *lines = [NSMutableArray array]; NSMutableArray *cur = [NSMutableArray array]; NSInteger len = 0;
    for (NSString *w in words) {
        if (cur.count && len + 1 + (NSInteger)w.length > maxChars) { [lines addObject:cur]; cur = [NSMutableArray array]; len = 0; }
        len += (cur.count ? 1 : 0) + w.length; [cur addObject:w];
    }
    if (cur.count) [lines addObject:cur];
    return lines;
}

#pragma mark - Subtítulos

@interface BCCaptions () <NSWindowDelegate>
@end
@implementation BCCaptions {
    NSMutableDictionary *_style; BCSpeechEar *_ear; NSInteger _task, _blockStart; NSArray<NSString *> *_words;
    NSArray<NSString *> *_shown; NSTimeInterval _lastText; NSTimer *_timer, *_saveTimer;
    NSMutableArray<NSDictionary *> *_cues;   // start, end (systemUptime), text
    BOOL _wasRecording; NSTimeInterval _recStart; NSString *_recPath; NSString *_status;
    NSWindow *_panel; NSButton *_toggle, *_bold, *_upper, *_outline, *_srtAuto; NSPopUpButton *_mic, *_lang, *_font, *_lines, *_position, *_align;
    NSSlider *_size, *_chars, *_bgAlpha, *_margin; NSColorWell *_fg, *_bg; NSTextField *_state, *_sizeL, *_charsL; NSImageView *_preview;
}
+ (instancetype)shared { static BCCaptions *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCCaptions new]; }); return s; }
+ (NSString *)dir {
    NSString *d = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Boig Caster Pro/Subtitulos"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil]; return d;
}
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _style = [@{@"font":@"Helvetica Neue", @"size":@46, @"bold":@YES, @"fg":@"#FFFFFF", @"bg":@"#000000", @"bgAlpha":@.72, @"outline":@NO,
                @"lines":@2, @"chars":@42, @"position":@0, @"margin":@.07, @"align":@0, @"upper":@NO, @"mic":@"", @"lang":(BCUsesEnglish()?@"en-US":@"es-ES"), @"srtAuto":@YES} mutableCopy];
    NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[BCCaptions.dir stringByAppendingPathComponent:@"ajustes.json"]] ?: NSData.data options:0 error:nil];
    if ([saved isKindOfClass:NSDictionary.class]) [_style addEntriesFromDictionary:saved];
    _cues = [NSMutableArray array]; _words = @[]; _shown = @[]; _status = BCTr(@"Apagados");
    _timer = [NSTimer timerWithTimeInterval:.5 repeats:YES block:^(NSTimer *t) { [self tick]; }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    return self;
}
- (void)saveSoon {
    [_saveTimer invalidate];
    _saveTimer = [NSTimer scheduledTimerWithTimeInterval:.5 repeats:NO block:^(NSTimer *t) {
        [[NSJSONSerialization dataWithJSONObject:self->_style options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[BCCaptions.dir stringByAppendingPathComponent:@"ajustes.json"] atomically:YES];
    }];
}

#pragma mark Encender y apagar

- (void)setActive:(BOOL)on {
    if (on == _active) return;
    _active = on;
    if (on) {
        if (!_ear) {
            _ear = [BCSpeechEar new]; _ear.punctuation = YES; __weak BCCaptions *ws = self;
            _ear.onText = ^(NSString *t, NSInteger task) { [ws heard:t task:task]; };
            _ear.onFinal = ^(NSArray *segs, NSTimeInterval start) { [ws finalSegments:segs start:start]; };
            _ear.onStatus = ^(NSString *s, BOOL ok) { BCCaptions *me = ws; if (!me) return; me->_status = s; me->_state.stringValue = s;
                me->_state.textColor = ok ? NSColor.systemGreenColor : NSColor.systemOrangeColor; if (!ok) { me->_active = NO; [me refreshToggle]; } };
        }
        _status = BCTr(@"Preparando el reconocimiento…"); _state.stringValue = _status; _state.textColor = NSColor.secondaryLabelColor;
        [_ear startWithDevice:_style[@"mic"] locale:_style[@"lang"]];
        MRLog(@"Subtítulos en directo: activados (%@)", _style[@"lang"]);
    } else {
        [_ear finishThenStop];
        _words = @[]; _blockStart = 0; [self show:@[]];
        _status = BCTr(@"Apagados"); _state.stringValue = _status; _state.textColor = NSColor.secondaryLabelColor;
        MRLog(@"Subtítulos en directo: desactivados");
    }
    [self refreshToggle];
}
- (void)refreshToggle {
    _toggle.title = _active ? BCTr(@"■  Quitar subtítulos de Programa") : BCTr(@"●  Poner subtítulos en Programa");
    _toggle.bezelColor = _active ? NSColor.systemRedColor : NSColor.systemGreenColor;
}

#pragma mark Texto en pantalla

- (void)heard:(NSString *)text task:(NSInteger)task {
    if (!_active) return;
    text = [BCVoice applyDictionary:text];
    if ([_style[@"lang"] hasPrefix:@"es"]) text = spanishMarks(text);
    if ([_style[@"upper"] boolValue]) text = [text uppercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"es"]];
    NSArray *words = [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    words = [words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (task != _task) { _task = task; _blockStart = 0; }
    _blockStart = MIN(_blockStart, MAX(0, (NSInteger)words.count - 1));
    _words = words; _lastText = NSProcessInfo.processInfo.systemUptime;
    NSInteger L = MAX(1, MIN(2, [_style[@"lines"] integerValue])), maxChars = MAX(16, [_style[@"chars"] integerValue]);
    NSArray *lines = wrapWords([words subarrayWithRange:NSMakeRange(_blockStart, words.count - _blockStart)], maxChars);
    while ((NSInteger)lines.count > L) {   // las líneas suben: la de arriba se va y entra una nueva debajo
        _blockStart += [lines.firstObject count];
        lines = [lines subarrayWithRange:NSMakeRange(1, lines.count - 1)];
    }
    NSMutableArray *out = [NSMutableArray array]; for (NSArray *l in lines) [out addObject:[l componentsJoinedByString:@" "]];
    [self show:out];
}
- (void)show:(NSArray<NSString *> *)lines {
    if ([lines isEqualToArray:_shown]) return;
    _shown = lines;
    int w, h, y; NSData *d = renderLines(lines, _style, BCCanvasScale(), &w, &h, &y);
    publish(d, w, h, y);
}
- (void)tick {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (_active && _shown.count && now - _lastText > 3.5) { _blockStart = _words.count; [self show:@[]]; }   // tras un silencio, se limpia
    // Grabación: al empezar se recuerda dónde y cuándo; al terminar se guarda el .srt al lado.
    MREngine *e = MREngine.shared; BOOL rec = e.recording;
    if (rec && !_wasRecording) { _recStart = e.recordStart; _recPath = e.lastRecordingPath; }
    if (!rec && _wasRecording && _recPath && [_style[@"srtAuto"] boolValue] && _cues.count + (_active ? 1 : 0)) {
        NSTimeInterval from = _recStart, to = now; NSString *path = [_recPath.stringByDeletingPathExtension stringByAppendingPathExtension:@"srt"];
        [_ear flush];   // la frase en curso llega como resultado final en un momento
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *srt = [self srtFrom:from to:to];
            if (srt.length && [srt writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) MRLog(@"Subtítulos: %@", path.lastPathComponent);
        });
    }
    _wasRecording = rec;
}

#pragma mark SRT

- (void)finalSegments:(NSArray<NSDictionary *> *)segs start:(NSTimeInterval)start {
    NSInteger maxChars = MAX(16, [_style[@"chars"] integerValue]) * MAX(1, MIN(2, [_style[@"lines"] integerValue]));
    NSMutableArray *cur = [NSMutableArray array]; __block double cs = 0, ce = 0; __block NSInteger len = 0;
    void (^flush)(void) = ^{
        if (!cur.count) return;
        NSString *t = [BCVoice applyDictionary:[cur componentsJoinedByString:@" "]];
        if ([self->_style[@"lang"] hasPrefix:@"es"]) t = spanishMarks(t);
        [self->_cues addObject:@{@"start":@(start + cs), @"end":@(start + MAX(ce, cs + .8)), @"text":t}];
        [cur removeAllObjects]; len = 0;
    };
    for (NSDictionary *s in segs) {
        double t = [s[@"t"] doubleValue], d = [s[@"d"] doubleValue]; NSString *w = s[@"text"];
        BOOL sentenceEnded = cur.count && [[cur.lastObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".?!…"] options:NSBackwardsSearch].location == [cur.lastObject length] - 1 && t + d - cs > 1.2;
        if (cur.count && (len + 1 + (NSInteger)w.length > maxChars || t - ce > .9 || t + d - cs > 6 || sentenceEnded)) flush();
        if (!cur.count) cs = t;
        [cur addObject:w]; len += w.length + 1; ce = t + d;
    }
    flush();
}
static NSString *srtTime(double s) {
    s = MAX(0, s); long ms = lround(s * 1000);
    return [NSString stringWithFormat:@"%02ld:%02ld:%02ld,%03ld", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000];
}
- (NSString *)srtFrom:(NSTimeInterval)from to:(NSTimeInterval)to {
    NSMutableString *o = [NSMutableString string]; NSInteger n = 0;
    for (NSDictionary *c in [_cues sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES]]]) {
        double a = [c[@"start"] doubleValue], b = [c[@"end"] doubleValue];
        if (b < from || a > to) continue;
        [o appendFormat:@"%ld\n%@ --> %@\n%@\n\n", (long)++n, srtTime(a - from), srtTime(MIN(b, to) - from), [self wrapForSRT:c[@"text"]]];
    }
    return o;
}
- (NSString *)wrapForSRT:(NSString *)t {
    NSArray *lines = wrapWords([t componentsSeparatedByString:@" "], MAX(16, [_style[@"chars"] integerValue]));
    NSMutableArray *out = [NSMutableArray array]; for (NSArray *l in lines) [out addObject:[l componentsJoinedByString:@" "]];
    return [out componentsJoinedByString:@"\n"];
}
- (NSString *)exportSRTTo:(NSString *)path {
    if (!_cues.count) return BCTr(@"Todavía no hay frases terminadas en esta sesión.");
    NSTimeInterval from = [[_cues valueForKeyPath:@"@min.start"] doubleValue];
    NSError *err = nil;
    return [[self srtFrom:from to:DBL_MAX] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err] ? nil : err.localizedDescription;
}
- (NSDictionary *)statusInfo {
    return @{@"activos":@(_active), @"estado":_status ?: @"", @"lineas_en_pantalla":_shown ?: @[], @"frases_guardadas":@(_cues.count), @"idioma":_style[@"lang"] ?: @""};
}

#pragma mark Panel

static NSTextField *label(NSView *v, NSString *t, NSRect r) { NSTextField *l = [NSTextField labelWithString:t]; l.frame = r; l.textColor = NSColor.secondaryLabelColor; [v addSubview:l]; return l; }
- (NSPopUpButton *)popup:(NSView *)v frame:(NSRect)r items:(NSArray *)items {
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:r pullsDown:NO]; [p addItemsWithTitles:items]; p.target = self; p.action = @selector(changed:); [v addSubview:p]; return p;
}
- (NSSlider *)slider:(NSView *)v frame:(NSRect)r min:(double)a max:(double)b {
    NSSlider *s = [NSSlider sliderWithValue:a minValue:a maxValue:b target:self action:@selector(changed:)]; s.frame = r; s.continuous = YES; [v addSubview:s]; return s;
}
- (NSButton *)check:(NSView *)v title:(NSString *)t frame:(NSRect)r {
    NSButton *b = [NSButton checkboxWithTitle:t target:self action:@selector(changed:)]; b.frame = r; [v addSubview:b]; return b;
}
- (NSColorWell *)well:(NSView *)v frame:(NSRect)r {
    NSColorWell *w = [[NSColorWell alloc] initWithFrame:r]; w.target = self; w.action = @selector(changed:);
    if (@available(macOS 13.0, *)) w.colorWellStyle = NSColorWellStyleMinimal;
    [v addSubview:w]; return w;
}
- (void)showPanel {
    if (!_panel) [self buildPanel];
    [self loadPanel]; [_panel makeKeyAndOrderFront:nil];
}
- (void)buildPanel {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 600) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    w.level=NSFloatingWindowLevel; w.hidesOnDeactivate=YES; w.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary;
    w.title = BCTr(@"Subtítulos en directo"); w.releasedWhenClosed = NO; w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; [w center]; w.delegate = self;
    NSView *v = w.contentView;
    _toggle = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleClicked:)]; _toggle.frame = NSMakeRect(16, 546, 300, 36); [v addSubview:_toggle];
    _state = label(v, BCTr(@"Apagados"), NSMakeRect(330, 554, 414, 20));
    _preview = [[NSImageView alloc] initWithFrame:NSMakeRect(16, 330, 728, 205)]; _preview.imageScaling = NSImageScaleProportionallyUpOrDown;
    _preview.wantsLayer = YES; _preview.layer.backgroundColor = [NSColor colorWithWhite:.22 alpha:1].CGColor; _preview.layer.cornerRadius = 6; [v addSubview:_preview];
    CGFloat y = 290;
    label(v, BCTr(@"Micrófono"), NSMakeRect(16, y + 4, 100, 18)); _mic = [self popup:v frame:NSMakeRect(110, y, 250, 26) items:@[BCTr(@"El del sistema")]]; _mic.lastItem.representedObject = @"";
    for (NSDictionary *d in [MREngine.shared availableDevicesForKind:MRInputKindAudio]) { [_mic addItemWithTitle:d[@"name"]]; _mic.lastItem.representedObject = d[@"id"]; }
    label(v, BCTr(@"Idioma"), NSMakeRect(390, y + 4, 60, 18)); _lang = [self popup:v frame:NSMakeRect(450, y, 294, 26) items:@[]];
    for (NSArray *l in @[@[@"es-ES",BCTr(@"Español (España)")], @[@"es-MX",BCTr(@"Español (México)")], @[@"es-US",BCTr(@"Español (EE. UU.)")], @[@"es-CO",BCTr(@"Español (Colombia)")],
                         @[@"es-AR",BCTr(@"Español (Argentina)")], @[@"en-US",BCTr(@"Inglés (EE. UU.)")], @[@"en-GB",BCTr(@"Inglés (Reino Unido)")], @[@"ca-ES",BCTr(@"Catalán")], @[@"pt-BR",BCTr(@"Portugués (Brasil)")]]) {
        [_lang addItemWithTitle:l[1]]; _lang.lastItem.representedObject = l[0];
    }
    y -= 38;
    label(v, BCTr(@"Líneas"), NSMakeRect(16, y + 4, 100, 18)); _lines = [self popup:v frame:NSMakeRect(110, y, 120, 26) items:@[BCTr(@"1 línea"), BCTr(@"2 líneas")]];
    label(v, BCTr(@"Caracteres por línea"), NSMakeRect(250, y + 4, 140, 18)); _chars = [self slider:v frame:NSMakeRect(390, y + 2, 300, 22) min:20 max:64]; _charsL = label(v, @"", NSMakeRect(700, y + 4, 44, 18));
    y -= 38;
    label(v, (BCUsesEnglish()?@"Font":@"Fuente"), NSMakeRect(16, y + 4, 100, 18)); _font = [self popup:v frame:NSMakeRect(110, y, 220, 26) items:@[]];
    for (NSString *f in [NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) [_font addItemWithTitle:f];
    _bold = [self check:v title:BCTr(@"Negrita") frame:NSMakeRect(345, y + 2, 90, 22)];
    _upper = [self check:v title:BCTr(@"MAYÚSCULAS") frame:NSMakeRect(440, y + 2, 140, 22)];
    _outline = [self check:v title:BCTr(@"Contorno") frame:NSMakeRect(590, y + 2, 120, 22)];
    y -= 38;
    label(v, BCTr(@"Tamaño"), NSMakeRect(16, y + 4, 100, 18)); _size = [self slider:v frame:NSMakeRect(110, y + 2, 300, 22) min:24 max:96]; _sizeL = label(v, @"", NSMakeRect(420, y + 4, 40, 18));
    label(v, BCTr(@"Alineación"), NSMakeRect(480, y + 4, 80, 18)); _align = [self popup:v frame:NSMakeRect(560, y, 184, 26) items:@[BCTr(@"Centrada"), BCTr(@"A la izquierda")]];
    y -= 38;
    label(v, BCTr(@"Colores"), NSMakeRect(16, y + 4, 100, 18));
    label(v, @"texto", NSMakeRect(110, y + 5, 40, 16)); _fg = [self well:v frame:NSMakeRect(150, y, 44, 24)];
    label(v, @"caja", NSMakeRect(214, y + 5, 36, 16)); _bg = [self well:v frame:NSMakeRect(250, y, 44, 24)];
    label(v, BCTr(@"opacidad de la caja"), NSMakeRect(310, y + 4, 130, 18)); _bgAlpha = [self slider:v frame:NSMakeRect(440, y + 2, 140, 22) min:0 max:1];
    NSButton *brand = [NSButton buttonWithTitle:BCTr(@"Colores de mi marca") target:self action:@selector(brandColors:)]; brand.frame = NSMakeRect(588, y - 4, 160, 32); [v addSubview:brand];
    y -= 38;
    label(v, BCTr(@"Posición"), NSMakeRect(16, y + 4, 100, 18)); _position = [self popup:v frame:NSMakeRect(110, y, 120, 26) items:@[BCTr(@"Abajo"), BCTr(@"Arriba")]];
    label(v, BCTr(@"Separación del borde"), NSMakeRect(250, y + 4, 140, 18)); _margin = [self slider:v frame:NSMakeRect(390, y + 2, 300, 22) min:.02 max:.3];
    y -= 42;
    _srtAuto = [self check:v title:BCTr(@"Guardar un .srt junto a cada grabación (mismo nombre)") frame:NSMakeRect(16, y + 2, 420, 22)];
    NSButton *b = [NSButton buttonWithTitle:BCTr(@"Guardar .srt de la sesión…") target:self action:@selector(exportClicked:)]; b.frame = NSMakeRect(500, y - 4, 248, 32); [v addSubview:b];
    label(v, BCTr(@"Se reconoce en este Mac. Lo que aparece queda grabado en Programa, en la grabación y en las emisiones. Tras unos segundos de silencio, el subtítulo se borra."),
          NSMakeRect(16, 12, 728, 34)).maximumNumberOfLines = 2;
    _panel = w;
}
- (void)loadPanel {
    [_font selectItemWithTitle:_style[@"font"]]; if (_font.indexOfSelectedItem < 0) [_font selectItemWithTitle:@"Helvetica Neue"];
    _bold.state = [_style[@"bold"] boolValue]; _upper.state = [_style[@"upper"] boolValue]; _outline.state = [_style[@"outline"] boolValue]; _srtAuto.state = [_style[@"srtAuto"] boolValue];
    [_lines selectItemAtIndex:[_style[@"lines"] integerValue] == 1 ? 0 : 1];
    _chars.doubleValue = [_style[@"chars"] doubleValue]; _size.doubleValue = [_style[@"size"] doubleValue];
    [_align selectItemAtIndex:[_style[@"align"] integerValue] == 1 ? 1 : 0]; [_position selectItemAtIndex:[_style[@"position"] integerValue] == 1 ? 1 : 0];
    _fg.color = hexColor(_style[@"fg"], NSColor.whiteColor); _bg.color = hexColor(_style[@"bg"], NSColor.blackColor);
    _bgAlpha.doubleValue = [_style[@"bgAlpha"] doubleValue]; _margin.doubleValue = [_style[@"margin"] doubleValue];
    for (NSMenuItem *it in _mic.itemArray) if ([it.representedObject isEqual:_style[@"mic"]]) [_mic selectItem:it];
    for (NSMenuItem *it in _lang.itemArray) if ([it.representedObject isEqual:_style[@"lang"]]) [_lang selectItem:it];
    _state.stringValue = _status ?: @"";
    [self refreshToggle]; [self refreshLabels];
}
- (void)refreshLabels {
    _sizeL.stringValue = [NSString stringWithFormat:@"%.0f", _size.doubleValue]; _charsL.stringValue = [NSString stringWithFormat:@"%.0f", _chars.doubleValue];
    // Vista previa sobre un fotograma gris, a escala 1080p.
    NSArray *sample = [_style[@"lines"] integerValue] == 1 ? @[BCTr(@"Así se verán tus subtítulos en directo")] : @[BCTr(@"Así se verán tus subtítulos en directo,"), BCTr(@"con dos líneas como máximo")];
    if ([_style[@"upper"] boolValue]) { NSMutableArray *u = [NSMutableArray array]; for (NSString *s in sample) [u addObject:s.uppercaseString]; sample = u; }
    int w, h, y; NSData *d = renderLines(sample, _style, 1, &w, &h, &y);
    NSImage *img = [NSImage imageWithSize:NSMakeSize(1920, 1080) flipped:YES drawingHandler:^BOOL(NSRect r) {
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithRed:.25 green:.32 blue:.42 alpha:1] endingColor:[NSColor colorWithRed:.55 green:.45 blue:.35 alpha:1]];
        [g drawInRect:r angle:-60];
        if (d.length) {
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGDataProviderRef prov = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
            CGImageRef im = CGImageCreate(w, h, 8, 32, w * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, prov, NULL, false, kCGRenderingIntentDefault);
            [[[NSImage alloc] initWithCGImage:im size:NSMakeSize(w, h)] drawInRect:NSMakeRect(0, y, w, h)];
            CGImageRelease(im); CGDataProviderRelease(prov); CGColorSpaceRelease(cs);
        }
        return YES;
    }];
    _preview.image = img;
}
- (void)changed:(id)sender {
    _style[@"font"] = _font.titleOfSelectedItem ?: @"Helvetica Neue";
    _style[@"bold"] = @(_bold.state == NSControlStateValueOn); _style[@"upper"] = @(_upper.state == NSControlStateValueOn);
    _style[@"outline"] = @(_outline.state == NSControlStateValueOn); _style[@"srtAuto"] = @(_srtAuto.state == NSControlStateValueOn);
    _style[@"lines"] = @(_lines.indexOfSelectedItem == 0 ? 1 : 2); _style[@"chars"] = @(round(_chars.doubleValue)); _style[@"size"] = @(round(_size.doubleValue));
    _style[@"align"] = @(_align.indexOfSelectedItem == 1 ? 1 : 0); _style[@"position"] = @(_position.indexOfSelectedItem == 1 ? 1 : 0);
    _style[@"fg"] = [BCBrandKit hexFromColor:_fg.color]; _style[@"bg"] = [BCBrandKit hexFromColor:_bg.color];
    _style[@"bgAlpha"] = @(_bgAlpha.doubleValue); _style[@"margin"] = @(_margin.doubleValue);
    NSString *mic = _mic.selectedItem.representedObject ?: @"", *lang = _lang.selectedItem.representedObject ?: @"es-ES";
    BOOL restart = _active && (![mic isEqual:_style[@"mic"]] || ![lang isEqual:_style[@"lang"]]);
    _style[@"mic"] = mic; _style[@"lang"] = lang;
    if (restart) { [_ear startWithDevice:mic locale:lang]; }
    [self refreshLabels];
    NSArray *keep = _shown; _shown = nil; [self show:keep ?: @[]];   // vuelve a dibujar lo que haya en el aire con el estilo nuevo
    [self saveSoon];
}
- (void)brandColors:(id)sender {
    NSDictionary *kit = [BCBrandKit activeKit];
    if (!kit) { NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"No hay ningún kit de marca activo"); a.informativeText = BCTr(@"Elige uno en Kit de marca y vuelve a pulsar."); [a beginSheetModalForWindow:_panel completionHandler:nil]; return; }
    NSString *bg = [BCBrandKit kitColor:kit key:@"primary"];
    _bg.color = hexColor(bg, NSColor.blackColor); _fg.color = hexColor([BCBrandKit readableTextOn:bg kit:kit], NSColor.whiteColor);
    if (_bgAlpha.doubleValue < .5) _bgAlpha.doubleValue = .85;
    [self changed:sender];
}
- (void)toggleClicked:(id)s { [self setActive:!_active]; }
- (void)exportClicked:(id)s {
    NSSavePanel *p = NSSavePanel.savePanel; p.nameFieldStringValue = [NSString stringWithFormat:BCTr(@"Subtítulos %@.srt"), [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]];
    p.nameFieldStringValue = [p.nameFieldStringValue stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    [p beginSheetModalForWindow:_panel completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSString *err = [self exportSRTTo:p.URL.path];
        if (err) { NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"No se pudo guardar el .srt"); a.informativeText = err; [a runModal]; }
    }];
}
@end
