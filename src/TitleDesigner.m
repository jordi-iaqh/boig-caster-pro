#import "BCLanguage.h"
#import "ColorWell.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
// Diseñador de rótulos animados: galería con previo y editor básico. Ver TitleDesigner.h.
#import "TitleDesigner.h"
#import "BrandKit.h"
#import "BrandKitWindow.h"
#import "Motion.h"
#import "Engine.h"
#import "Assistant.h"
#import "Voice.h"
#import <CommonCrypto/CommonDigest.h>

#pragma mark - Utilidades

@interface BCDFlipView : NSView @end
@implementation BCDFlipView - (BOOL)isFlipped { return YES; } @end

static NSColor *bcdColor(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || ![hex hasPrefix:@"#"]) return NSColor.whiteColor;
    unsigned long long v = 0; [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&v];
    double a = hex.length == 9 ? ((v >> 24) & 255) / 255.0 : 1;
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:a];
}
static NSString *bcdHex(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.whiteColor;
    int a = (int)lround(s.alphaComponent * 255), r = (int)lround(s.redComponent * 255), g = (int)lround(s.greenComponent * 255), b = (int)lround(s.blueComponent * 255);
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X", a, MAX(0, MIN(255, r)), MAX(0, MIN(255, g)), MAX(0, MIN(255, b))];
}
// Recorre todo el modelo (diccionarios y arrays mutables).
static void bcdWalk(id o, void (^f)(NSMutableDictionary *d)) {
    if ([o isKindOfClass:NSDictionary.class]) { f(o); for (id v in [o allValues]) bcdWalk(v, f); }
    else if ([o isKindOfClass:NSArray.class]) for (id v in [o copy]) bcdWalk(v, f);
}
static NSMutableDictionary *bcdMutable(NSDictionary *d) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d ?: @{} options:0 error:nil];
    return [NSJSONSerialization JSONObjectWithData:j options:NSJSONReadingMutableContainers error:nil];
}
// Colores del modelo, en orden de aparición (rellenos, trazos, degradados y sombras).
static NSArray<NSString *> *bcdPalette(NSDictionary *model) {
    NSMutableArray *out = [NSMutableArray array];
    void (^add)(id) = ^(id s) { if ([s isKindOfClass:NSString.class] && [s hasPrefix:@"#"] && ![out containsObject:[s uppercaseString]]) [out addObject:[s uppercaseString]]; };
    bcdWalk(model[@"layers"], ^(NSMutableDictionary *d) {
        add(d[@"color"]);
        if ([d[@"stops"] isKindOfClass:NSArray.class]) for (NSArray *st in d[@"stops"]) if ([st isKindOfClass:NSArray.class] && st.count > 1) add(st[1]);
    });
    return out;
}
static void bcdReplaceColor(NSMutableDictionary *model, NSString *from, NSString *to) {
    bcdWalk(model[@"layers"], ^(NSMutableDictionary *d) {
        if ([d[@"color"] isKindOfClass:NSString.class] && [[d[@"color"] uppercaseString] isEqual:from]) d[@"color"] = to;
        if ([d[@"stops"] isKindOfClass:NSMutableArray.class]) for (NSMutableArray *st in d[@"stops"])
            if ([st isKindOfClass:NSMutableArray.class] && st.count > 1 && [st[1] isKindOfClass:NSString.class] && [[st[1] uppercaseString] isEqual:from]) st[1] = to;
    });
}
// Capas de texto y ticker con nombre: lo que el usuario edita.
static NSArray<NSMutableDictionary *> *bcdTextLayers(NSDictionary *model) {
    NSMutableArray *out = [NSMutableArray array];
    __block void (^visit)(NSArray *);
    void (^body)(NSArray *) = ^(NSArray *layers) {
        for (NSMutableDictionary *l in layers) {
            if (![l isKindOfClass:NSDictionary.class]) continue;
            if ([l[@"name"] length] && [@[@"text", @"ticker"] containsObject:l[@"type"] ?: @""]) [out addObject:l];
            if ([l[@"children"] isKindOfClass:NSArray.class]) visit(l[@"children"]);
        }
    };
    visit = body; visit(model[@"layers"]); visit = nil;
    return out;
}
// Localize the factory sample before editing, never a saved input, user file or draft.
// Preserve all layer identifiers for CSV, automation and preset round trips.
static void localizeSample(NSMutableDictionary *model) {
    for (NSMutableDictionary *layer in bcdTextLayers(model)) {
        if ([layer[@"text"] isKindOfClass:NSString.class]) layer[@"text"] = BCTr(layer[@"text"]);
        if ([layer[@"items"] isKindOfClass:NSArray.class]) {
            NSMutableArray *items = [NSMutableArray array];
            for (id item in layer[@"items"]) [items addObject:[item isKindOfClass:NSString.class] ? BCTr(item) : item];
            layer[@"items"] = items;
        }
    }
}
// Capas con dato automático: hora, fecha y cronómetro no se escriben; la cuenta atrás guarda su duración.
static NSString *bcdDataLabel(NSDictionary *l) {
    NSString *k = l[@"data"];
    return [k isEqual:@"clock"] ? BCTr(@"Hora automática") : [k isEqual:@"date"] ? BCTr(@"Fecha automática") : [k isEqual:@"stopwatch"] ? BCTr(@"Cronómetro automático") : nil;
}
static NSString *bcdLayerText(NSDictionary *l) {
    if ([l[@"data"] isEqual:@"countdown"]) return [l[@"until"] length] ? [BCTr(@"hasta ") stringByAppendingString:l[@"until"]] : (l[@"duration"] ?: @"05:00");
    if (bcdDataLabel(l)) return bcdDataLabel(l);
    if ([l[@"type"] isEqual:@"ticker"]) return [l[@"items"] isKindOfClass:NSArray.class] ? [l[@"items"] componentsJoinedByString:@" | "] : @"";
    return [l[@"text"] description] ?: @"";
}
static void bcdSetLayerText(NSMutableDictionary *l, NSString *v) {
    if (bcdDataLabel(l)) return;
    if ([l[@"data"] isEqual:@"countdown"]) {   // «05:00» dura cinco minutos; «hasta 21:30» cuenta hasta esa hora
        NSString *t = [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([t.lowercaseString hasPrefix:@"hasta"] || [t.lowercaseString hasPrefix:@"until"]) { l[@"until"] = [[t substringFromIndex:5] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; [l removeObjectForKey:@"duration"]; }
        else { l[@"duration"] = t; [l removeObjectForKey:@"until"]; }
        return;
    }
    if ([l[@"type"] isEqual:@"ticker"]) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSString *s in [[v stringByReplacingOccurrencesOfString:@"\n" withString:@"|"] componentsSeparatedByString:@"|"]) {
            NSString *t = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; if (t.length) [items addObject:t];
        }
        l[@"items"] = items;
    } else l[@"text"] = v ?: @"";
}

// Columnas de «Personas y datos»: los textos con nombre que se escriben (sin hora, fecha ni cuenta atrás).
static NSMutableArray<NSString *> *bcdColumns(NSDictionary *model) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *l in bcdTextLayers(model))
        if (!bcdDataLabel(l) && ![l[@"data"] isEqual:@"countdown"] && ![out containsObject:l[@"name"]]) [out addObject:l[@"name"]];
    return out;
}
static id bcdJSON(NSString *s) {
    if (![s isKindOfClass:NSString.class] || !s.length) return nil;
    return [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingMutableContainers error:nil];
}
static NSString *bcdJSONString(id o) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:o options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"";
}
// CSV: separador detectado en la primera línea (; , o tabulador) y comillas dobles.
static NSArray<NSArray<NSString *> *> *bcdParseCSV(NSString *text) {
    if ([text hasPrefix:@"\uFEFF"]) text = [text substringFromIndex:1];
    NSString *first = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject ?: @"";
    unichar sep = ';'; NSUInteger best = 0;
    for (NSString *c in @[@";", @",", @"\t"]) { NSUInteger n = [first componentsSeparatedByString:c].count - 1; if (n > best) { best = n; sep = [c characterAtIndex:0]; } }
    NSMutableArray *rows = [NSMutableArray array], *row = [NSMutableArray array]; NSMutableString *cell = [NSMutableString string];
    BOOL quoted = NO; NSUInteger n = text.length;
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [text characterAtIndex:i];
        if (quoted) {
            if (c == '"') { if (i + 1 < n && [text characterAtIndex:i + 1] == '"') { [cell appendString:@"\""]; i++; } else quoted = NO; }
            else [cell appendFormat:@"%C", c];
        } else if (c == '"') quoted = YES;
        else if (c == sep) { [row addObject:[cell copy]]; [cell setString:@""]; }
        else if (c == '\n' || c == '\r') {
            if (c == '\r' && i + 1 < n && [text characterAtIndex:i + 1] == '\n') i++;
            [row addObject:[cell copy]]; [cell setString:@""];
            BOOL empty = YES; for (NSString *v in row) if ([v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) empty = NO;
            if (!empty) [rows addObject:row];
            row = [NSMutableArray array];
        } else [cell appendFormat:@"%C", c];
    }
    [row addObject:cell];
    BOOL empty = YES; for (NSString *v in row) if ([v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) empty = NO;
    if (!empty) [rows addObject:row];
    return rows;
}
static NSString *bcdCSVCell(NSString *v) {
    v = v ?: @"";
    if ([v rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@";\"\n\r"]].location == NSNotFound) return v;
    return [NSString stringWithFormat:@"\"%@\"", [v stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
}

#pragma mark - Previo animado

@interface BCDPreview : NSView
@property (nonatomic, strong, nullable) BCMotionTitle *title;
@property (nonatomic) NSInteger mode;        // 0 ciclo, 1 reposo
@property (nonatomic) NSInteger background;  // 0 oscuro, 1 cuadros, 2 claro
- (void)restart;
- (void)playPhase:(BCMotionPhase)phase;
- (void)stop;
@end

@implementation BCDPreview {
    NSTimer *_timer; CFTimeInterval _phaseStart, _clockStart; BCMotionPhase _phase; CGImageRef _frame;
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc { if (_frame) CGImageRelease(_frame); }
- (void)setTitle:(BCMotionTitle *)title { _title = title; [self tick]; }
- (void)restart { _clockStart = CACurrentMediaTime(); [self playPhase:_mode == 1 ? BCMotionShown : BCMotionIn]; }
- (void)playPhase:(BCMotionPhase)phase {
    _phase = phase; _phaseStart = CACurrentMediaTime();
    if (!_timer) { _timer = [NSTimer timerWithTimeInterval:1.0 / 30 target:self selector:@selector(tick) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes]; }
    [self tick];
}
- (void)stop { [_timer invalidate]; _timer = nil; }
- (void)tick {
    if (!_title) return;
    double now = CACurrentMediaTime(), t = now - _phaseStart;
    // Ciclo: entrada → reposo 3 s → salida → vacío 0,7 s → otra vez.
    if (_mode == 0) {
        if (_phase == BCMotionIn && t > _title.inDuration) { _phase = BCMotionShown; _phaseStart = now; t = 0; }
        else if (_phase == BCMotionShown && t > 3) { _phase = BCMotionOut; _phaseStart = now; t = 0; }
        else if (_phase == BCMotionOut && t > _title.outDuration) { _phase = BCMotionHidden; _phaseStart = now; t = 0; }
        else if (_phase == BCMotionHidden && t > .7) { _phase = BCMotionIn; _phaseStart = now; t = 0; }
    } else if (_phase == BCMotionIn && t > _title.inDuration) { _phase = BCMotionShown; _phaseStart = now; t = 0; }
    else if (_phase == BCMotionOut && t > _title.outDuration + .8) { _phase = BCMotionShown; _phaseStart = now; t = 0; }
    BCMotionPhase ph = _phase; double tt = t;
    if (_mode == 1 && _phase == BCMotionOut && t > _title.outDuration) ph = BCMotionHidden;
    if (_frame) CGImageRelease(_frame);
    _frame = [_title copyFrameAt:tt phase:ph clock:now - _clockStart];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    CGContextRef c = NSGraphicsContext.currentContext.CGContext; NSRect b = self.bounds;
    if (_background == 2) { [[NSColor colorWithWhite:.92 alpha:1] setFill]; NSRectFill(b); }
    else if (_background == 1) {
        [[NSColor colorWithWhite:.32 alpha:1] setFill]; NSRectFill(b); [[NSColor colorWithWhite:.22 alpha:1] setFill];
        for (CGFloat y = 0; y < b.size.height; y += 16) for (CGFloat x = ((int)(y / 16) % 2) * 16; x < b.size.width; x += 32) NSRectFill(NSMakeRect(x, y, 16, 16));
    } else {
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:.16 green:.19 blue:.26 alpha:1] endingColor:[NSColor colorWithSRGBRed:.05 green:.06 blue:.09 alpha:1]];
        [g drawInRect:b angle:90];
    }
    if (_frame) {
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 0, b.size.height); CGContextScaleCTM(c, 1, -1);   // vista volteada: la imagen va derecha
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, NSRectToCGRect(b), _frame);
        CGContextRestoreGState(c);
    }
    [[NSColor colorWithWhite:1 alpha:.14] setStroke]; NSFrameRectWithWidth(b, 1);
}
@end

#pragma mark - Panel de personas (clic derecho en la caja)

@interface BCDPeoplePicker : NSViewController <NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, strong) MRInput *input; @property (nonatomic, copy) void (^more)(void);
@property (nonatomic, strong) NSArray *rows; @property (nonatomic) NSInteger current; @property (nonatomic, weak) NSPopover *popover;
@end
@implementation BCDPeoplePicker { NSTableView *_list; }
- (void)loadView {
    NSInteger n = (NSInteger)_rows.count; CGFloat listH = n ? MIN(360, MAX(1, n) * 28 + 4) : 46;
    CGFloat W = 440, H = 44 + listH + 50;
    NSView *v = [[BCDFlipView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    NSTextField *t = [NSTextField labelWithString:[NSString stringWithFormat:BCTr(@"Entrada %ld · %@"), (long)_input.number, _input.title]];
    t.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold]; t.frame = NSMakeRect(14, 10, W - 28, 17); t.lineBreakMode = NSLineBreakByTruncatingTail; [v addSubview:t];
    NSTextField *h = [NSTextField labelWithString:n ? BCTr(@"Elige quién sale: pasa a Previo. Dispáralo con un overlay.") : BCTr(@"Este rótulo tiene una sola persona.")];
    h.font = [NSFont systemFontOfSize:11]; h.textColor = NSColor.secondaryLabelColor; h.frame = NSMakeRect(14, 27, W - 28, 15); [v addSubview:h];
    if (n) {
        NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(10, 46, W - 20, listH)]; sc.hasVerticalScroller = YES; sc.borderType = NSNoBorder; sc.drawsBackground = NO;
        _list = [[NSTableView alloc] initWithFrame:sc.bounds]; _list.headerView = nil; _list.rowHeight = 24; _list.backgroundColor = NSColor.clearColor;
        _list.style = NSTableViewStyleFullWidth; _list.intercellSpacing = NSMakeSize(0, 4);
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"p"]; c.width = W - 40; c.editable = NO; [_list addTableColumn:c];
        _list.dataSource = self; _list.delegate = self; _list.target = self; _list.action = @selector(pick:);
        sc.documentView = _list; [v addSubview:sc];
        if (_current >= 0 && _current < n) [_list scrollRowToVisible:_current];
    } else {
        NSTextField *e = [NSTextField wrappingLabelWithString:BCTr(@"Ábrelo en Boig Titler y usa «Personas y datos» para añadir varias o importar un CSV.")];
        e.font = [NSFont systemFontOfSize:12]; e.frame = NSMakeRect(14, 48, W - 28, 40); [v addSubview:e];
    }
    NSButton *edit = [NSButton buttonWithTitle:BCTr(@"Editar en Boig Titler…") target:self action:@selector(edit:)]; edit.frame = NSMakeRect(10, H - 42, 190, 30); [v addSubview:edit];
    NSButton *more = [NSButton buttonWithTitle:BCTr(@"Más opciones…") target:self action:@selector(moreOptions:)]; more.frame = NSMakeRect(W - 150, H - 42, 140, 30); [v addSubview:more];
    self.view = v; self.preferredContentSize = v.frame.size;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_rows.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    NSString *s = [NSString stringWithFormat:@"%@  %ld   %@", r == _current ? @"●" : @"  ", (long)r + 1, [BCTitleDesigner summaryOfRow:_rows[r]]];
    NSFont *f = [NSFont systemFontOfSize:13 weight:r == _current ? NSFontWeightSemibold : NSFontWeightRegular];
    return [[NSAttributedString alloc] initWithString:s attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.labelColor}];
}
- (void)pick:(id)sender {
    NSInteger r = _list.clickedRow; if (r < 0) return;
    [BCTitleDesigner selectRow:r forInput:_input];
    [MREngine.shared setPreview:_input];
    [_popover close];
}
- (void)edit:(id)sender { [_popover close]; [BCTitleDesigner.shared editInput:_input]; }
- (void)moreOptions:(id)sender { void (^m)(void) = _more; [_popover close]; if (m) dispatch_async(dispatch_get_main_queue(), m); }
@end

#pragma mark - Diseñador

@implementation BCTitleDesigner {
    NSPopUpButton *_filter; NSScrollView *_galleryScroll; BCDFlipView *_gallery; NSMutableArray<NSDictionary *> *_templates; NSMutableDictionary<NSString *, NSImage *> *_thumbs;
    BCDPreview *_preview; NSSegmentedControl *_mode; NSPopUpButton *_background;
    NSTextField *_heading, *_status; NSScrollView *_editorScroll; BCDFlipView *_editor; BCDFlipView *_side;
    NSSlider *_offX, *_offY; NSTextField *_offXLabel, *_offYLabel;
    NSButton *_primary;
    NSMutableDictionary *_model, *_original; NSString *_path, *_dir; BOOL _dirty, _bundled;
    NSTimer *_draftTimer;                             // guardado automático del borrador
    NSArray *_variantModels; NSAlert *_variantAlert;  // hoja «3 versiones»
    NSMutableArray<NSString *> *_palette;            // valor actual de cada color del tema
    MRInput *_input;                                  // entrada en edición (o nil: galería)
    NSUndoManager *_undo; BOOL _editingText;
    // Personas y datos
    NSSegmentedControl *_tab; BCDFlipView *_dataView; NSTableView *_table; NSTextField *_dataHint;
    NSMutableArray<NSString *> *_columns; NSMutableArray<NSMutableArray<NSString *> *> *_rows; NSInteger _row; BOOL _rowsDirty;
    // Aviso de «Agregado»
    NSButton *_addNew; NSTextField *_badge; BOOL _addedHere; NSInteger _badgeToken;
    // Asistente IA
    BCDFlipView *_aiView; NSTextView *_aiLog; NSTextField *_aiInput, *_aiStatus; NSButton *_aiSend, *_aiUndo; NSProgressIndicator *_aiSpin;
    NSDictionary *_aiBefore;   // estado antes del último cambio de la IA (para «Deshacer lo de la IA»)
}

+ (instancetype)shared { static BCTitleDesigner *s; if (!s) s = [BCTitleDesigner new]; return s; }
+ (NSString *)userTemplatesDir {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Boig Caster Pro/Rotulos"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

#pragma mark Borradores
// Cada plantilla que tocas se guarda sola como borrador (sin preguntar al cambiar de plantilla). Al volver a ella
// aparece tal como la dejaste; «Volver al original» borra el borrador. Viven en Boig Caster Pro/Rotulos-borradores.
+ (NSString *)draftsDir {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"Boig Caster Pro/Rotulos-borradores"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
+ (NSString *)draftPathFor:(NSString *)templatePath {
    NSData *d = [templatePath dataUsingEncoding:NSUTF8StringEncoding]; unsigned char h[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(d.bytes, (CC_LONG)d.length, h);
    NSMutableString *hex = [NSMutableString string]; for (int i = 0; i < 10; i++) [hex appendFormat:@"%02x", h[i]];
    return [[self draftsDir] stringByAppendingPathComponent:[hex stringByAppendingPathExtension:@"json"]];
}
+ (nullable NSDictionary *)draftFor:(NSString *)templatePath {
    if (!templatePath.length) return nil;
    NSData *d = [NSData dataWithContentsOfFile:[self draftPathFor:templatePath]];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [j isKindOfClass:NSDictionary.class] && [j[@"model"] isKindOfClass:NSDictionary.class] && [j[@"path"] isEqual:templatePath] ? j : nil;
}
+ (void)removeDraftFor:(NSString *)templatePath {
    if (templatePath.length) [NSFileManager.defaultManager removeItemAtPath:[self draftPathFor:templatePath] error:nil];
}
+ (NSString *)bundledDir { return [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"]; }

- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1260, 790)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    w.title = BCTr(@"Boig Titler · rótulos y gráficos animados"); w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.releasedWhenClosed = NO; w.contentView = [[BCDFlipView alloc] initWithFrame:w.contentView.bounds];
    if (!(self = [super initWithWindow:w])) return nil;
    w.delegate = self; _undo = [NSUndoManager new]; _thumbs = [NSMutableDictionary dictionary];
    [self buildChrome];
    return self;
}

#pragma mark Estructura de la ventana

static NSTextField *bcdLabel(NSString *s, CGFloat size, BOOL bold) {
    NSTextField *l = [NSTextField labelWithString:s]; l.font = bold ? [NSFont systemFontOfSize:size weight:NSFontWeightSemibold] : [NSFont systemFontOfSize:size];
    l.textColor = bold ? NSColor.labelColor : NSColor.secondaryLabelColor; return l;
}

- (void)buildChrome {
    NSView *root = self.window.contentView;
    // Galería
    NSTextField *g = bcdLabel(BCTr(@"PLANTILLAS"), 11, YES); g.frame = NSMakeRect(18, 14, 110, 16); [root addSubview:g];
    _filter = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(120, 8, 186, 26) pullsDown:NO];
    [_filter addItemsWithTitles:@[@"Todas", @"Marca", @"Marca · Inferiores", @"Marca · Titulares", @"Marca · Pantallas", @"Marca · Elementos", @"Marca · Tickers", @"Premium", @"Inferiores", @"Tickers", @"Gráficos", @"Mis plantillas"]];
    BCLocalizeOptions(_filter); _filter.target = self; _filter.action = @selector(filterChanged:); [root addSubview:_filter];
    _galleryScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(10, 40, 300, 686)];
    _galleryScroll.hasVerticalScroller = YES; _galleryScroll.drawsBackground = NO; _galleryScroll.borderType = NSNoBorder;
    _gallery = [[BCDFlipView alloc] initWithFrame:NSMakeRect(0, 0, 286, 100)]; _galleryScroll.documentView = _gallery; [root addSubview:_galleryScroll];
    NSButton *open = [NSButton buttonWithTitle:BCTr(@"Abrir archivo…") target:self action:@selector(openFile:)];
    open.frame = NSMakeRect(14, 740, 140, 30); [root addSubview:open];
    NSButton *folder = [NSButton buttonWithTitle:BCTr(@"Carpeta") target:self action:@selector(revealFolder:)];
    folder.frame = NSMakeRect(160, 740, 100, 30); [root addSubview:folder];

    // Previo
    _heading = bcdLabel(@"", 15, YES); _heading.frame = NSMakeRect(330, 12, 640, 22); _heading.lineBreakMode = NSLineBreakByTruncatingTail; [root addSubview:_heading];
    _preview = [[BCDPreview alloc] initWithFrame:NSMakeRect(330, 40, 640, 360)]; [root addSubview:_preview];

    // Columna derecha: reproducción, fondo, posición y colores.
    _side = [[BCDFlipView alloc] initWithFrame:NSMakeRect(986, 36, 262, 372)]; [root addSubview:_side];
    NSTextField *pl = bcdLabel(BCTr(@"VISTA PREVIA"), 11, YES); pl.frame = NSMakeRect(0, 4, 250, 16); [_side addSubview:pl];
    _mode = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"En bucle"), BCTr(@"En reposo")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(modeChanged:)];
    _mode.selectedSegment = 0; _mode.frame = NSMakeRect(0, 24, 250, 24); [_side addSubview:_mode];
    NSButton *bin = [NSButton buttonWithTitle:BCTr(@"▶ Entrada") target:self action:@selector(playIn:)]; bin.frame = NSMakeRect(-4, 52, 128, 28); [_side addSubview:bin];
    NSButton *bout = [NSButton buttonWithTitle:BCTr(@"Salida ▶") target:self action:@selector(playOut:)]; bout.frame = NSMakeRect(122, 52, 132, 28); [_side addSubview:bout];
    _background = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(-2, 84, 254, 26) pullsDown:NO];
    [_background addItemsWithTitles:@[BCTr(@"Fondo oscuro"), BCTr(@"Fondo de cuadros"), BCTr(@"Fondo claro")]]; _background.target = self; _background.action = @selector(backgroundChanged:); [_side addSubview:_background];

    NSTextField *pos = bcdLabel(BCTr(@"POSICIÓN"), 11, YES); pos.frame = NSMakeRect(0, 122, 250, 16); [_side addSubview:pos];
    _offXLabel = bcdLabel(@"Horizontal 0", 11, NO); _offXLabel.frame = NSMakeRect(0, 140, 250, 15); [_side addSubview:_offXLabel];
    _offX = [NSSlider sliderWithValue:0 minValue:-960 maxValue:960 target:self action:@selector(offsetChanged:)]; _offX.frame = NSMakeRect(0, 156, 250, 22); [_side addSubview:_offX];
    _offYLabel = bcdLabel(@"Vertical 0", 11, NO); _offYLabel.frame = NSMakeRect(0, 180, 250, 15); [_side addSubview:_offYLabel];
    _offY = [NSSlider sliderWithValue:0 minValue:-540 maxValue:540 target:self action:@selector(offsetChanged:)]; _offY.frame = NSMakeRect(0, 196, 250, 22); [_side addSubview:_offY];
    NSButton *center = [NSButton buttonWithTitle:BCTr(@"Volver a su sitio") target:self action:@selector(resetOffset:)]; center.frame = NSMakeRect(-4, 220, 150, 28); [_side addSubview:center];

    // Marca: viste el rótulo con colores, tipografías y logotipo del kit activo.
    NSTextField *brandTitle = bcdLabel(BCTr(@"MARCA"), 11, YES); brandTitle.frame = NSMakeRect(0, 262, 250, 16); [_side addSubview:brandTitle];
    NSButton *brand = [NSButton buttonWithTitle:BCTr(@"🎨 Mi marca") target:self action:@selector(applyBrand:)]; brand.frame = NSMakeRect(-4, 280, 130, 30);
    NSButton *vars = [NSButton buttonWithTitle:BCTr(@"3 versiones…") target:self action:@selector(brandVariants:)]; vars.frame = NSMakeRect(124, 280, 130, 30);
    vars.toolTip = BCTr(@"Tres versiones con tus colores (fondo claro, color de marca y oscuro) para elegir la que mejor queda"); [_side addSubview:vars];
    brand.toolTip = BCTr(@"Cambia colores, tipografías y logotipo por los de la marca activa (se puede deshacer con Comando+Z)"); [_side addSubview:brand];
    NSButton *kitB = [NSButton buttonWithTitle:BCTr(@"Kit de marca…") target:self action:@selector(openBrandKit:)]; kitB.frame = NSMakeRect(-4, 312, 258, 28); [_side addSubview:kitB];

    // Editor de textos
    _tab = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Diseño: textos y colores"), BCTr(@"Personas y datos"), BCTr(@"✦ Asistente IA")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(tabChanged:)];
    _tab.selectedSegment = 0; _tab.frame = NSMakeRect(330, 406, 540, 24); [root addSubview:_tab];
    _editorScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(326, 434, 924, 292)];
    _editorScroll.hasVerticalScroller = YES; _editorScroll.drawsBackground = NO; _editorScroll.borderType = NSNoBorder;
    _editor = [[BCDFlipView alloc] initWithFrame:NSMakeRect(0, 0, 906, 100)]; _editorScroll.documentView = _editor; [root addSubview:_editorScroll];
    [self buildDataView:root];
    [self buildAssistantView:root];

    // Barra inferior
    _status = bcdLabel(@"", 11, NO); _status.frame = NSMakeRect(330, 748, 420, 16); _status.lineBreakMode = NSLineBreakByTruncatingTail; [root addSubview:_status];
    _status.frame = NSMakeRect(330, 748, 296, 16);
    NSButton *reset = [NSButton buttonWithTitle:BCTr(@"Volver al original") target:self action:@selector(resetModel:)]; reset.frame = NSMakeRect(630, 740, 110, 30); [root addSubview:reset];
    NSButton *save = [NSButton buttonWithTitle:BCTr(@"Guardar como plantilla…") target:self action:@selector(saveAs:)]; save.frame = NSMakeRect(744, 740, 180, 30); [root addSubview:save];
    _addNew = [NSButton buttonWithTitle:BCTr(@"Agregar otra entrada") target:self action:@selector(addAsNew:)]; _addNew.frame = NSMakeRect(928, 740, 150, 30);
    _addNew.toolTip = BCTr(@"Crea una entrada más con este diseño. Normalmente no hace falta: una entrada guarda todas las personas.");
    _addNew.hidden = YES; [root addSubview:_addNew];
    _primary = [NSButton buttonWithTitle:BCTr(@"Agregar a la mesa") target:self action:@selector(primary:)]; _primary.keyEquivalent = @"\r";
    _primary.frame = NSMakeRect(1078, 740, 172, 30); [root addSubview:_primary];
    // Aviso grande sobre el previo: «✓ Agregado como entrada N».
    _badge = bcdLabel(@"", 15, YES); _badge.alignment = NSTextAlignmentCenter; _badge.textColor = NSColor.whiteColor;
    _badge.wantsLayer = YES; _badge.drawsBackground = YES; _badge.backgroundColor = [NSColor colorWithSRGBRed:.13 green:.62 blue:.33 alpha:.96];
    _badge.layer.cornerRadius = 8; _badge.layer.masksToBounds = YES; _badge.frame = NSMakeRect(450, 190, 400, 30); _badge.hidden = YES; [root addSubview:_badge];
}

- (void)buildDataView:(NSView *)root {
    _dataView = [[BCDFlipView alloc] initWithFrame:_editorScroll.frame]; _dataView.hidden = YES; [root addSubview:_dataView];
    NSArray *buttons = @[@[BCTr(@"Añadir persona"), @"addRow:"], @[@"Duplicar", @"duplicateRow:"], @[@"Eliminar", @"deleteRow:"], @[BCTr(@"Importar CSV…"), @"importCSV:"], @[BCTr(@"Exportar CSV…"), @"exportCSV:"]];
    CGFloat x = 0;
    for (NSArray *b in buttons) {
        NSButton *btn = [NSButton buttonWithTitle:BCTr(b[0]) target:self action:NSSelectorFromString(b[1])]; [btn sizeToFit];
        btn.frame = NSMakeRect(x, 0, MAX(btn.frame.size.width + 10, 92), 28); [_dataView addSubview:btn]; x += btn.frame.size.width + 4;
        if ([b[0] isEqual:@"Eliminar"]) x += 14;
    }
    _dataHint = bcdLabel(@"", 11, NO); _dataHint.frame = NSMakeRect(x + 8, 7, 920 - x - 8, 15); _dataHint.lineBreakMode = NSLineBreakByTruncatingTail; [_dataView addSubview:_dataHint];
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(4, 34, 916, 256)];
    sc.hasVerticalScroller = YES; sc.hasHorizontalScroller = YES; sc.borderType = NSBezelBorder; sc.autohidesScrollers = YES;
    _table = [[NSTableView alloc] initWithFrame:sc.bounds];
    _table.dataSource = self; _table.delegate = self; _table.usesAlternatingRowBackgroundColors = YES; _table.rowHeight = 22;
    _table.allowsEmptySelection = NO; _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _table.doubleAction = @selector(tableDoubleClick:); _table.target = self;
    sc.documentView = _table; [_dataView addSubview:sc];
}

#pragma mark Galería

- (void)reloadGallery {
    _templates = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSArray *src in @[@[[BCTitleDesigner bundledDir], @YES], @[[BCTitleDesigner userTemplatesDir], @NO]]) {
        NSArray *files = [[fm contentsOfDirectoryAtPath:src[0] error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        NSMutableArray *group = [NSMutableArray array];
        for (NSString *f in files) if ([f.pathExtension.lowercaseString isEqual:@"bctitle"]) {
            NSString *path = [src[0] stringByAppendingPathComponent:f], *section = @"Mis plantillas";
            if ([src[1] boolValue]) {   // incluidas: por categoría (Inferiores, Tickers, Gráficos)
                NSData *d = [NSData dataWithContentsOfFile:path]; NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                section = [j isKindOfClass:NSDictionary.class] && [j[@"category"] length] ? j[@"category"] : @"Otros";
            } else if ([f hasPrefix:@"Marca · "]) {   // creadas desde el kit de marca, por categoría
                NSData *d = [NSData dataWithContentsOfFile:path]; NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                NSString *cat = [j isKindOfClass:NSDictionary.class] && [j[@"category"] isKindOfClass:NSString.class] ? j[@"category"] : @"";
                section = cat.length ? [@"Marca · " stringByAppendingString:cat] : @"Marca";
            }
            [group addObject:@{@"path": path, @"bundled": src[1], @"name": f.stringByDeletingPathExtension, @"section": section}];
        }
        NSArray *order = @[@"Marca", @"Marca · Inferiores", @"Marca · Titulares", @"Marca · Pantallas", @"Marca · Elementos", @"Marca · Tickers", @"Premium", @"Inferiores", @"Tickers", @"Gráficos", @"Otros", @"Mis plantillas"];
        [group sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
            NSUInteger a = [order indexOfObject:x[@"section"]], b = [order indexOfObject:y[@"section"]];
            if (a != b) return a < b ? NSOrderedAscending : NSOrderedDescending;
            return [x[@"name"] localizedStandardCompare:y[@"name"]];
        }];
        [_templates addObjectsFromArray:group];
    }
    // Los rótulos de marca, arriba del todo.
    NSIndexSet *brandSet = [_templates indexesOfObjectsPassingTest:^BOOL(NSDictionary *t, NSUInteger i, BOOL *stop) { return [t[@"section"] hasPrefix:@"Marca"]; }];
    NSArray *brandItems = [_templates objectsAtIndexes:brandSet]; [_templates removeObjectsAtIndexes:brandSet];
    [_templates insertObjects:brandItems atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, brandItems.count)]];
    for (NSView *v in _gallery.subviews.copy) [v removeFromSuperview];
    CGFloat y = 0; NSString *lastSection = nil;
    NSString *only = _filter.indexOfSelectedItem > 0 ? _filter.selectedItem.representedObject : nil;
    for (NSUInteger i = 0; i < _templates.count; i++) {
        NSDictionary *t = _templates[i]; BOOL bundled = [t[@"bundled"] boolValue];
        if (only && ![t[@"section"] isEqual:only] && !([only isEqual:@"Marca"] && [t[@"section"] hasPrefix:@"Marca · "])) continue;
        if (![t[@"section"] isEqual:lastSection]) {
            NSTextField *h = bcdLabel(BCTr(t[@"section"]), 12, YES); h.frame = NSMakeRect(6, y + (lastSection ? 10 : 4), 260, 16); [_gallery addSubview:h]; y += lastSection ? 30 : 24;
            lastSection = t[@"section"];
        }
        NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(4, y, 272, 153)];
        b.bordered = NO; b.imageScaling = NSImageScaleProportionallyUpOrDown; b.tag = (NSInteger)i; b.target = self; b.action = @selector(pickTemplate:);
        b.wantsLayer = YES; b.layer.cornerRadius = 6; b.layer.masksToBounds = YES;
        b.layer.borderWidth = [t[@"path"] isEqual:_path] ? 3 : 1;
        b.layer.borderColor = ([t[@"path"] isEqual:_path] ? NSColor.systemYellowColor : [NSColor colorWithWhite:1 alpha:.15]).CGColor;
        b.image = _thumbs[t[@"path"]]; NSString *displayName = [t[@"bundled"] boolValue] ? BCTr([t[@"name"] precomposedStringWithCanonicalMapping]) : t[@"name"]; b.toolTip = displayName; b.title = @""; b.imagePosition = NSImageOnly; [b setAccessibilityLabel:displayName];
        BOOL hasDraft = [BCTitleDesigner draftFor:t[@"path"]] != nil;
        if (hasDraft && ![t[@"path"] isEqual:_path]) { b.layer.borderWidth = 2; b.layer.borderColor = NSColor.systemOrangeColor.CGColor; }
        if (hasDraft) b.toolTip = [displayName stringByAppendingString:BCTr(@" · con tus cambios (clic derecho › Volver al original)")];
        if (bundled && hasDraft) {
            NSMenu *m = [NSMenu new];
            NSMenuItem *rv = [m addItemWithTitle:BCTr(@"Volver al original") action:@selector(revertTemplate:) keyEquivalent:@""]; rv.target = self; rv.tag = (NSInteger)i;
            b.menu = m;
        }
        if (!bundled) {
            NSMenu *m = [NSMenu new];
            if (hasDraft) { NSMenuItem *rv = [m addItemWithTitle:BCTr(@"Volver al original") action:@selector(revertTemplate:) keyEquivalent:@""]; rv.target = self; rv.tag = (NSInteger)i; }
            NSMenuItem *show = [m addItemWithTitle:BCTr(@"Mostrar en el Finder") action:@selector(revealTemplate:) keyEquivalent:@""]; show.target = self; show.tag = (NSInteger)i;
            NSMenuItem *del = [m addItemWithTitle:BCTr(@"Mover a la Papelera") action:@selector(trashTemplate:) keyEquivalent:@""]; del.target = self; del.tag = (NSInteger)i;
            b.menu = m;
        }
        [_gallery addSubview:b];
        NSString *shown = [t[@"name"] hasPrefix:@"Marca · "] ? [t[@"name"] substringFromIndex:8] : displayName;
        NSTextField *n = bcdLabel(hasDraft ? [@"✎ " stringByAppendingString:shown] : shown, 12, NO); n.textColor = NSColor.labelColor; n.frame = NSMakeRect(6, y + 156, 268, 16); n.lineBreakMode = NSLineBreakByTruncatingTail; [_gallery addSubview:n];
        y += 182;
        if (!_thumbs[t[@"path"]]) [self makeThumb:t[@"path"] button:b];
    }
    _gallery.frame = NSMakeRect(0, 0, 286, MAX(y, _galleryScroll.contentSize.height));
}
- (void)filterChanged:(id)sender { [self reloadGallery]; [_galleryScroll.contentView scrollToPoint:NSZeroPoint]; }
- (void)makeThumb:(NSString *)path button:(NSButton *)button {
    __weak NSButton *weakButton = button;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *draft = [BCTitleDesigner draftFor:path];   // con borrador, la miniatura muestra tus cambios
        BCMotionTitle *t = draft ? [[BCMotionTitle alloc] initWithModel:draft[@"model"] baseDir:path.stringByDeletingLastPathComponent]
                                 : [BCMotionTitle titleWithFile:path error:nil];
        if (BCUsesEnglish() && !draft && t && [path.stringByDeletingLastPathComponent isEqual:[BCTitleDesigner bundledDir]]) {
            NSMutableDictionary *sample = bcdMutable(t.model);
            localizeSample(sample);
            t = [[BCMotionTitle alloc] initWithModel:sample baseDir:path.stringByDeletingLastPathComponent];
        }
        CGImageRef frame = [t copyFrameAt:0 phase:BCMotionShown clock:12];   // con el ticker ya en marcha
        NSImage *img = [NSImage imageWithSize:NSMakeSize(544, 306) flipped:NO drawingHandler:^BOOL(NSRect r) {
            NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:.17 green:.2 blue:.27 alpha:1] endingColor:[NSColor colorWithSRGBRed:.05 green:.06 blue:.09 alpha:1]];
            [g drawInRect:r angle:90];
            if (frame) CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, NSRectToCGRect(r), frame);
            return YES;
        }];
        [img lockFocus]; [img unlockFocus];   // dibuja ya, mientras el fotograma existe
        if (frame) CGImageRelease(frame);
        dispatch_async(dispatch_get_main_queue(), ^{ self->_thumbs[path] = img; weakButton.image = img; });
    });
}
- (void)pickTemplate:(NSButton *)b {
    if (b.tag < 0 || b.tag >= (NSInteger)_templates.count) return;
    if (_dirty && ![self confirmDiscard]) return;
    if (_addedHere) { _input = nil; _addedHere = NO; }
    if ([self loadFile:_templates[b.tag][@"path"] fields:nil]) [self restoreDraft];
}
- (void)revertTemplate:(NSMenuItem *)m {
    NSString *p = _templates[m.tag][@"path"];
    [BCTitleDesigner removeDraftFor:p]; [_thumbs removeObjectForKey:p];
    if ([p isEqual:_path]) { _dirty = NO; [self loadFile:p fields:nil]; } else [self reloadGallery];
}
- (void)revealTemplate:(NSMenuItem *)m { [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:_templates[m.tag][@"path"]]]]; }
- (void)trashTemplate:(NSMenuItem *)m {
    NSString *p = _templates[m.tag][@"path"];
    NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"¿Mover «%@» a la Papelera?"), p.lastPathComponent.stringByDeletingPathExtension];
    a.informativeText = BCTr(@"Las entradas de la mesa que la usen dejarán de encontrarla. Puedes recuperarla desde la Papelera.");
    [a addButtonWithTitle:BCTr(@"Mover a la Papelera")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:p] resultingItemURL:nil error:nil];
    [_thumbs removeObjectForKey:p];
    if ([p isEqual:_path]) { _dirty = NO; [self loadFirst]; } else [self reloadGallery];
}
- (void)revealFolder:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[BCTitleDesigner userTemplatesDir]]]; }
- (void)openFile:(id)sender {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.message = BCTr(@"Elige un rótulo (.bctitle) o un paquete .gtzip tuyo");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    p.allowedFileTypes = @[@"bctitle", @"gtzip"];
#pragma clang diagnostic pop
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK && (!self->_dirty || [self confirmDiscard])) [self loadFile:p.URL.path fields:nil];
    }];
}

#pragma mark Carga

- (void)loadFirst {
    [self reloadGallery];
    if (_templates.count && [self loadFile:_templates.firstObject[@"path"] fields:nil]) [self restoreDraft];
}
- (BOOL)loadFile:(NSString *)path fields:(NSDictionary *)fields { return [self loadFile:path fields:fields people:nil row:0]; }
- (BOOL)loadFile:(NSString *)path fields:(NSDictionary *)fields people:(NSDictionary *)people row:(NSInteger)row {
    NSString *err = nil; NSDictionary *model = nil; NSString *dir = path.stringByDeletingLastPathComponent;
    if ([path.pathExtension.lowercaseString isEqual:@"gtzip"]) {
        dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"BoigTitles/%lx", (unsigned long)path.hash]];
        model = [BCMotionTitle importGT:path assetsDir:dir error:&err];
    } else model = [BCMotionTitle titleWithFile:path error:&err].model;
    if (!model) { _status.stringValue = err ?: BCTr(@"No se pudo abrir el rótulo."); return NO; }
    _model = bcdMutable(model); _dir = dir; _path = path;
    if (BCUsesEnglish() && !fields && !people && !_input && [dir isEqual:[BCTitleDesigner bundledDir]]) localizeSample(_model);
    _bundled = [path hasPrefix:[BCTitleDesigner bundledDir]] || ![path.pathExtension.lowercaseString isEqual:@"bctitle"];
    if (!_model[@"name"]) _model[@"name"] = path.lastPathComponent.stringByDeletingPathExtension;
    for (NSMutableDictionary *l in bcdTextLayers(_model)) if (fields[l[@"name"]]) bcdSetLayerText(l, [fields[l[@"name"]] description]);
    // Filas: las de la entrada; si no, las guardadas con la plantilla; si no, una con los textos actuales.
    NSDictionary *saved = [_model[@"rows"] isKindOfClass:NSDictionary.class] ? _model[@"rows"] : nil; [_model removeObjectForKey:@"rows"];
    _columns = bcdColumns(_model); _rows = [NSMutableArray array];
    NSDictionary *src = [people[@"rows"] isKindOfClass:NSArray.class] && [people[@"rows"] count] ? people : (fields ? nil : saved);
    for (NSArray *r in src[@"rows"]) if ([r isKindOfClass:NSArray.class]) [_rows addObject:[self row:r fromColumns:src[@"columns"]]];
    if (!_rows.count) { [_rows addObject:[self currentValues]]; row = 0; }
    _row = MAX(0, MIN(row, (NSInteger)_rows.count - 1)); _rowsDirty = NO;
    [self applyRowToModel:_row];
    _original = bcdMutable(_model); _dirty = NO; [_undo removeAllActions];
    _palette = [bcdPalette(_model) mutableCopy];
    [self rebuildEditor]; [self rebuildTable]; [self refresh]; [_preview restart]; [self reloadGallery];
    return YES;
}

#pragma mark Personas y datos

// Reordena una fila guardada con otras columnas a las columnas de este diseño (por nombre).
- (NSMutableArray<NSString *> *)row:(NSArray *)r fromColumns:(NSArray *)cols {
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger c = 0; c < _columns.count; c++) {
        NSUInteger k = [cols isKindOfClass:NSArray.class] ? [cols indexOfObject:_columns[c]] : c;
        if (k == NSNotFound) k = c;
        [out addObject:k < r.count ? [r[k] description] : @""];
    }
    return out;
}
- (NSMutableArray<NSString *> *)currentValues {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *c in _columns) {
        NSString *v = @"";
        for (NSDictionary *l in bcdTextLayers(_model)) if ([l[@"name"] isEqual:c]) { v = bcdLayerText(l); break; }
        [out addObject:v];
    }
    return out;
}
- (void)applyRowToModel:(NSInteger)r {
    if (r < 0 || r >= (NSInteger)_rows.count) return;
    NSArray *vals = _rows[r];
    for (NSMutableDictionary *l in bcdTextLayers(_model)) {
        NSUInteger c = [_columns indexOfObject:l[@"name"] ?: @""];
        if (c != NSNotFound && c < vals.count) bcdSetLayerText(l, vals[c]);
    }
}
// Tras editar en la pestaña Diseño (o deshacer), la fila actual sigue a los textos.
- (void)syncRowFromModel {
    if (_row < 0 || _row >= (NSInteger)_rows.count) return;
    NSMutableArray *v = [self currentValues];
    if (![v isEqual:_rows[_row]]) { _rows[_row] = v; _rowsDirty = YES; [_table reloadData]; }
}
- (NSDictionary *)peopleDict { return @{@"columns": _columns ?: @[], @"rows": _rows ?: @[]}; }
- (void)showRow:(NSInteger)r {
    if (r < 0 || r >= (NSInteger)_rows.count) return;
    _row = r; [self applyRowToModel:r]; [self rebuildEditor]; [self refresh];
    if (_table.selectedRow != r) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)r] byExtendingSelection:NO];
    [_table scrollRowToVisible:r];
}
- (void)rebuildTable {
    for (NSTableColumn *c in _table.tableColumns.copy) [_table removeTableColumn:c];
    NSTableColumn *num = [[NSTableColumn alloc] initWithIdentifier:@"#"]; num.title = @"#"; num.width = 34; num.minWidth = 30; num.maxWidth = 40; num.editable = NO;
    [_table addTableColumn:num];
    CGFloat w = MAX(140, (880 - 34) / MAX(1.0, (double)_columns.count));
    for (NSUInteger i = 0; i < _columns.count; i++) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:[NSString stringWithFormat:@"%lu", (unsigned long)i]];
        c.title = [_dir isEqual:[BCTitleDesigner bundledDir]] ? BCTr(_columns[i]) : _columns[i]; c.width = w; c.minWidth = 80; c.editable = YES; [_table addTableColumn:c];
    }
    [_table reloadData];
    if (_rows.count) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)_row] byExtendingSelection:NO];
    [self updateDataHint];
}
- (void)updateDataHint {
    _dataHint.stringValue = _columns.count
        ? [NSString stringWithFormat:BCTr(@"%lu %@ · doble clic en una celda para escribir"),
           (unsigned long)_rows.count, _rows.count == 1 ? BCTr(@"persona") : BCTr(@"personas")]
        : BCTr(@"Este diseño no tiene textos que cambien por persona.");
    _dataHint.toolTip = BCTr(@"En la mesa, clic derecho en la caja de este rótulo para elegir quién sale (pasa a Previo).");
    [_tab setLabel:[NSString stringWithFormat:BCTr(@"Personas y datos (%lu)"), (unsigned long)_rows.count] forSegment:1];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_rows.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(NSInteger)r {
    if ([col.identifier isEqual:@"#"]) return @(r + 1);
    NSInteger c = col.identifier.integerValue; NSArray *v = _rows[r];
    return c < (NSInteger)v.count ? v[c] : @"";
}
- (void)tableView:(NSTableView *)t setObjectValue:(id)value forTableColumn:(NSTableColumn *)col row:(NSInteger)r {
    if ([col.identifier isEqual:@"#"] || r >= (NSInteger)_rows.count) return;
    NSInteger c = col.identifier.integerValue; NSString *v = [value description] ?: @"";
    if (c >= (NSInteger)_rows[r].count || [_rows[r][c] isEqual:v]) return;
    _rows[r][c] = v; _rowsDirty = YES;
    if (r == _row) { [self applyRowToModel:r]; [self rebuildEditor]; }
    [self refresh];
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger r = _table.selectedRow; if (r < 0 || r == _row) return;
    [self showRow:r];
}
- (void)tableDoubleClick:(id)sender {
    NSInteger r = _table.clickedRow, c = _table.clickedColumn;
    if (r >= 0 && c > 0) [_table editColumn:c row:r withEvent:nil select:YES];
}
- (void)tabChanged:(id)sender {
    NSInteger t = _tab.selectedSegment;
    [self.window makeFirstResponder:nil];
    _editorScroll.hidden = t != 0; _dataView.hidden = t != 1; _aiView.hidden = t != 2;
    if (t == 1) [self.window makeFirstResponder:_table];
    if (t == 2) { [self updateAssistantStatus]; [self.window makeFirstResponder:_aiInput]; }
}
- (void)peopleChanged:(NSInteger)select {
    _rowsDirty = YES; [_table reloadData]; [self updateDataHint];
    [self showRow:MAX(0, MIN(select, (NSInteger)_rows.count - 1))];
}
- (void)addRow:(id)sender {
    [self.window makeFirstResponder:nil];
    NSMutableArray *blank = [NSMutableArray array];
    for (NSUInteger i = 0; i < _columns.count; i++) [blank addObject:@""];
    [_rows addObject:blank]; [self peopleChanged:(NSInteger)_rows.count - 1];
    if (_columns.count) [_table editColumn:1 row:_row withEvent:nil select:YES];
}
- (void)duplicateRow:(id)sender {
    [self.window makeFirstResponder:nil];
    if (_row < 0 || _row >= (NSInteger)_rows.count) return;
    [_rows insertObject:[_rows[_row] mutableCopy] atIndex:(NSUInteger)_row + 1]; [self peopleChanged:_row + 1];
    if (_columns.count) [_table editColumn:1 row:_row withEvent:nil select:YES];
}
- (void)deleteRow:(id)sender {
    [self.window makeFirstResponder:nil];
    if (_rows.count <= 1 || _row < 0 || _row >= (NSInteger)_rows.count) { NSBeep(); return; }
    NSInteger r = _row; [_rows removeObjectAtIndex:(NSUInteger)r]; _row = -1; [self peopleChanged:MIN(r, (NSInteger)_rows.count - 1)];
}
- (void)exportCSV:(id)sender {
    [self.window makeFirstResponder:nil];
    NSSavePanel *p = NSSavePanel.savePanel; p.nameFieldStringValue = [NSString stringWithFormat:BCTr(@"%@ · personas.csv"), _model[@"name"] ?: BCTr(@"Rótulo")];
    p.message = BCTr(@"CSV con punto y coma, en UTF-8: se abre bien en Excel y Numbers.");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse res) {
        if (res != NSModalResponseOK) return;
        NSMutableString *out = [NSMutableString stringWithString:@"\uFEFF"];
        NSMutableArray *h = [NSMutableArray array]; for (NSString *c in self->_columns) [h addObject:bcdCSVCell(c)];
        [out appendFormat:@"%@\r\n", [h componentsJoinedByString:@";"]];
        for (NSArray *r in self->_rows) { NSMutableArray *v = [NSMutableArray array]; for (NSString *x in r) [v addObject:bcdCSVCell(x)]; [out appendFormat:@"%@\r\n", [v componentsJoinedByString:@";"]]; }
        NSError *e = nil;
        if ([out writeToURL:p.URL atomically:YES encoding:NSUTF8StringEncoding error:&e]) self->_status.stringValue = [NSString stringWithFormat:BCTr(@"Exportadas %lu personas a %@."), (unsigned long)self->_rows.count, p.URL.lastPathComponent];
        else self->_status.stringValue = BCTr(@"No se pudo exportar el CSV.");
    }];
}
- (void)importCSV:(id)sender {
    [self.window makeFirstResponder:nil];
    if (!_columns.count) { NSBeep(); return; }
    NSOpenPanel *p = NSOpenPanel.openPanel; p.message = BCTr(@"Elige un CSV: la primera fila puede llevar los nombres de las columnas.");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    p.allowedFileTypes = @[@"csv", @"txt", @"tsv"];
#pragma clang diagnostic pop
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse res) {
        if (res != NSModalResponseOK) return;
        NSData *d = [NSData dataWithContentsOfURL:p.URL];
        NSString *text = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        if (!text && d) text = [[NSString alloc] initWithData:d encoding:NSWindowsCP1252StringEncoding];
        NSArray *rows = text ? bcdParseCSV(text) : nil;
        if (!rows.count) { self->_status.stringValue = BCTr(@"El CSV está vacío o no se pudo leer."); return; }
        dispatch_async(dispatch_get_main_queue(), ^{ [self finishImport:rows name:p.URL.lastPathComponent]; });
    }];
}
- (void)finishImport:(NSArray<NSArray<NSString *> *> *)rows name:(NSString *)name {
    // ¿La primera fila son cabeceras? Sí, si alguna coincide con una columna del diseño.
    NSArray *first = rows.firstObject; NSMutableArray *map = [NSMutableArray array]; BOOL header = NO;
    for (NSString *c in _columns) {
        NSUInteger k = NSNotFound;
        for (NSUInteger j = 0; j < first.count; j++)
            if ([[first[j] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] caseInsensitiveCompare:c] == NSOrderedSame) { k = j; header = YES; break; }
        [map addObject:@(k)];
    }
    NSMutableArray *people = [NSMutableArray array];
    for (NSUInteger i = header ? 1 : 0; i < rows.count; i++) {
        NSArray *r = rows[i]; NSMutableArray *v = [NSMutableArray array];
        for (NSUInteger c = 0; c < _columns.count; c++) {
            NSUInteger k = header ? [map[c] unsignedIntegerValue] : c;
            [v addObject:k != NSNotFound && k < r.count ? [r[k] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : @""];
        }
        [people addObject:v];
    }
    if (!people.count) { _status.stringValue = BCTr(@"El CSV no tiene filas de datos."); return; }
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:BCTr(@"Importar %lu %@ de «%@»"), (unsigned long)people.count, people.count == 1 ? BCTr(@"persona") : BCTr(@"personas"), name];
    a.informativeText = header ? BCTr(@"Las columnas se asignan por su nombre.") : BCTr(@"El CSV no trae cabeceras con los nombres del diseño: las columnas se asignan en orden.");
    [a addButtonWithTitle:BCTr(@"Reemplazar la lista")]; [a addButtonWithTitle:BCTr(@"Añadir al final")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    NSModalResponse r = [a runModal];
    if (r == NSAlertThirdButtonReturn) return;
    NSInteger select = 0;
    if (r == NSAlertFirstButtonReturn) [_rows removeAllObjects]; else select = (NSInteger)_rows.count;
    [_rows addObjectsFromArray:people]; _row = -1; [self peopleChanged:select];
    _status.stringValue = [NSString stringWithFormat:BCTr(@"Importadas %lu personas. Pulsa «%@» para llevarlas a la mesa."), (unsigned long)people.count, _primary.title];
}

#pragma mark Asistente IA

- (void)buildAssistantView:(NSView *)root {
    _aiView = [[BCDFlipView alloc] initWithFrame:_editorScroll.frame]; _aiView.hidden = YES; [root addSubview:_aiView];
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(4, 0, 600, 248)];
    sc.hasVerticalScroller = YES; sc.borderType = NSBezelBorder; sc.drawsBackground = YES; sc.backgroundColor = [NSColor colorWithWhite:.1 alpha:1];
    _aiLog = [[NSTextView alloc] initWithFrame:sc.bounds]; _aiLog.editable = NO; _aiLog.richText = YES; _aiLog.drawsBackground = NO;
    _aiLog.textContainerInset = NSMakeSize(8, 8); _aiLog.autoresizingMask = NSViewWidthSizable;
    sc.documentView = _aiLog; [_aiView addSubview:sc];
    [self aiSay:BCTr(@"Pídeme cambios para este rótulo con tus palabras: «ponlo en rojo y con letra elegante», «más sobrio», «haz 5 personas de ejemplo», «cámbialo a una plantilla deportiva»… Los cambios se ven en el previo y no llegan a la mesa hasta que pulses «Aplicar».") who:nil];
    _aiInput = [NSTextField textFieldWithString:@""]; _aiInput.frame = NSMakeRect(4, 256, 458, 28);
    _aiInput.placeholderString = BCTr(@"Escribe lo que quieres cambiar y pulsa Intro, o pulsa 🎙 y habla"); _aiInput.target = self; _aiInput.action = @selector(aiSend:);
    [_aiView addSubview:_aiInput];
    BCVoiceButton *mic = [[BCVoiceButton alloc] initWithFrame:NSMakeRect(466, 255, 46, 30)]; [_aiView addSubview:mic];
    __weak BCTitleDesigner *wsAI = self;
    // La voz escribe en la caja (en vivo) para poder corregirla antes de enviarla con Intro.
    mic.onPartial = ^(NSString *text) { BCTitleDesigner *me = wsAI; if (!me) return; me->_aiInput.stringValue = text; };
    mic.onText = ^(NSString *text) {
        BCTitleDesigner *me = wsAI; if (!me) return; me->_aiInput.stringValue = text;
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"BCVoiceAutoSend"]) { [me aiSend:nil]; return; }
        me->_aiInput.placeholderString = BCTr(@"Revisa el texto y pulsa Intro para enviarlo");
        [me->_aiInput.window makeFirstResponder:me->_aiInput]; [me->_aiInput.currentEditor moveToEndOfDocument:nil];
    };
    mic.onError = ^(NSString *error) { [wsAI aiSay:error who:BCTr(@"IA")]; };
    mic.onState = ^(NSString *state) { BCTitleDesigner *me = wsAI; if (!me) return; me->_aiInput.placeholderString = state ?: BCTr(@"Escribe lo que quieres cambiar y pulsa Intro, o pulsa 🎙 y habla"); };
    _aiSend = [NSButton buttonWithTitle:BCTr(@"Enviar") target:self action:@selector(aiSend:)]; _aiSend.frame = NSMakeRect(514, 255, 92, 30); [_aiView addSubview:_aiSend];
    _aiSpin = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(586, 262, 16, 16)]; _aiSpin.style = NSProgressIndicatorStyleSpinning; _aiSpin.controlSize = NSControlSizeSmall;
    _aiSpin.displayedWhenStopped = NO; [_aiView addSubview:_aiSpin];

    CGFloat x = 622;
    NSTextField *h = bcdLabel(BCTr(@"IDEAS RÁPIDAS"), 11, YES); h.frame = NSMakeRect(x, 0, 290, 16); [_aiView addSubview:h];
    NSArray *ideas = @[@[BCTr(@"Más elegante"), BCTr(@"Hazlo más elegante y sobrio")], @[BCTr(@"Más llamativo"), BCTr(@"Hazlo más llamativo, con colores vivos y energía")],
                       @[BCTr(@"Informativo serio"), BCTr(@"Dale un estilo de informativo serio")], @[BCTr(@"Deportivo"), BCTr(@"Dale un estilo deportivo")],
                       @[BCTr(@"Letra moderna"), BCTr(@"Pon una tipografía moderna en todos los textos")], @[BCTr(@"5 personas de ejemplo"), BCTr(@"Rellena 5 personas de ejemplo")]];
    for (NSUInteger i = 0; i < ideas.count; i++) {
        NSButton *b = [NSButton buttonWithTitle:ideas[i][0] target:self action:@selector(aiIdea:)]; b.toolTip = ideas[i][1];
        b.frame = NSMakeRect(x - 4 + (i % 2) * 148, 20 + (i / 2) * 32, 146, 30); b.font = [NSFont systemFontOfSize:11]; [_aiView addSubview:b];
    }
    _aiUndo = [NSButton buttonWithTitle:BCTr(@"↶ Deshacer lo de la IA") target:self action:@selector(aiUndo:)]; _aiUndo.frame = NSMakeRect(x - 4, 124, 220, 30); _aiUndo.enabled = NO;
    [_aiView addSubview:_aiUndo];
    _aiStatus = bcdLabel(@"", 11, NO); _aiStatus.frame = NSMakeRect(x, 166, 292, 80); _aiStatus.maximumNumberOfLines = 5;
    _aiStatus.lineBreakMode = NSLineBreakByWordWrapping; _aiStatus.cell.wraps = YES; [_aiView addSubview:_aiStatus];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateAssistantStatus) name:@"BCAssistantStatusChanged" object:nil];
}
- (void)updateAssistantStatus {
    NSString *why = [BCAssistant.shared unavailableReason];
    _aiStatus.stringValue = [NSString stringWithFormat:BCTr(@"IA local, sin internet. %@"), why ?: BCAssistant.shared.statusText];
    _aiStatus.textColor = why ? NSColor.systemOrangeColor : NSColor.secondaryLabelColor;
}
- (void)aiSay:(NSString *)text who:(NSString *)who {
    NSMutableAttributedString *m = [NSMutableAttributedString new];
    NSDictionary *body = @{NSFontAttributeName: [NSFont systemFontOfSize:12.5], NSForegroundColorAttributeName: who ? NSColor.labelColor : NSColor.secondaryLabelColor};
    if (_aiLog.textStorage.length) [m appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n\n" attributes:body]];
    if (who) [m appendAttributedString:[[NSAttributedString alloc] initWithString:[who stringByAppendingString:@"  "] attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [who isEqual:@"Tú"] ? NSColor.systemBlueColor : NSColor.systemGreenColor}]];
    [m appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:body]];
    [_aiLog.textStorage appendAttributedString:m]; [_aiLog scrollToEndOfDocument:nil];
}
- (void)aiIdea:(NSButton *)b { _aiInput.stringValue = b.toolTip ?: b.title; [self aiSend:nil]; }

// Usos de cada color del diseño, para que la IA sepa qué es fondo, acento o texto.
static void bcdColorUses(id o, NSString *ctx, NSMutableDictionary<NSString *, NSMutableOrderedSet *> *out) {
    if ([o isKindOfClass:NSArray.class]) { for (id v in o) bcdColorUses(v, ctx, out); return; }
    if (![o isKindOfClass:NSDictionary.class]) return;
    NSDictionary *d = o; NSString *t = d[@"type"];
    NSString *here = [t isEqual:@"text"] || [t isEqual:@"ticker"] ? @"texto" : [t isEqual:@"icon"] ? @"icono" : [t isEqual:@"shadow"] ? @"sombra"
                   : [@[@"rect", @"ellipse", @"image", @"group"] containsObject:t ?: @""] ? @"forma o fondo" : ctx;
    void (^add)(id, NSString *) = ^(id c, NSString *use) {
        if (![c isKindOfClass:NSString.class] || ![c hasPrefix:@"#"]) return;
        NSString *k = [c uppercaseString]; if (!out[k]) out[k] = [NSMutableOrderedSet orderedSet]; [out[k] addObject:use];
    };
    add(d[@"color"], here);
    if ([d[@"stops"] isKindOfClass:NSArray.class]) for (NSArray *st in d[@"stops"]) if ([st isKindOfClass:NSArray.class] && st.count > 1) add(st[1], @"degradado");
    for (NSString *k in d) if (![k isEqual:@"color"] && ![k isEqual:@"stops"]) bcdColorUses(d[k], here, out);
}
// «naranja vivo», «azul muy oscuro», «blanco translúcido»: la IA razona mejor con nombres que con códigos.
static NSString *bcdColorName(NSString *hex, BOOL *accent) {
    NSColor *c = [bcdColor(hex) colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGFloat r = c.redComponent, g = c.greenComponent, b = c.blueComponent, mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b));
    CGFloat l = (mx + mn) / 2, d = mx - mn, sat = d < 1e-6 ? 0 : d / (1 - fabs(2 * l - 1)), h = 0;
    if (d > 1e-6) { h = mx == r ? fmod((g - b) / d, 6) : mx == g ? (b - r) / d + 2 : (r - g) / d + 4; h *= 60; if (h < 0) h += 360; }
    NSString *name; *accent = NO;
    if (sat < .15 || l < .06 || l > .95) name = l < .12 ? @"negro" : l > .9 ? @"blanco" : l < .4 ? @"gris oscuro" : l > .7 ? @"gris claro" : @"gris";
    else {
        NSArray *hues = @[@[@15, @"rojo"], @[@40, @"naranja"], @[@65, @"amarillo"], @[@160, @"verde"], @[@195, @"turquesa"], @[@250, @"azul"], @[@290, @"violeta"], @[@330, @"rosa"], @[@361, @"rojo"]];
        name = @"rojo"; for (NSArray *x in hues) if (h < [x[0] doubleValue]) { name = x[1]; break; }
        NSString *tone = l < .2 ? @" muy oscuro" : l < .38 ? @" oscuro" : l > .75 ? @" claro" : sat > .6 ? @" vivo" : @"";
        name = [name stringByAppendingString:tone]; *accent = l >= .38;
    }
    if (c.alphaComponent < .95) name = [name stringByAppendingString:@" translúcido"];
    return name;
}
- (NSString *)aiContext {
    NSMutableString *c = [NSMutableString string];
    [c appendFormat:@"Diseño abierto: «%@»%@. Lienzo 1920×1080.\n", _model[@"name"] ?: BCTr(@"Rótulo"), [_model[@"category"] length] ? [NSString stringWithFormat:BCTr(@" (categoría %@)"), _model[@"category"]] : @""];
    [c appendString:@"Capas de texto (capa: texto · tipografía · tamaño · negrita · color):\n"];
    for (NSDictionary *l in bcdTextLayers(_model)) {
        NSDictionary *fill = [l[@"fill"] isKindOfClass:NSDictionary.class] ? l[@"fill"] : nil;
        [c appendFormat:@"- %@: «%@» · %@ · %g · %@ · %@%@\n", l[@"name"], bcdLayerText(l), l[@"font"] ?: @"Helvetica Neue", [l[@"size"] ?: @48 doubleValue],
            [l[@"bold"] boolValue] ? @"negrita" : @"normal", fill[@"color"] ?: @"#FFFFFFFF", bcdDataLabel(l) || [l[@"data"] isEqual:@"countdown"] ? @" (dato automático: no cambies su texto)" : @""];
    }
    NSMutableDictionary *uses = [NSMutableDictionary dictionary]; bcdColorUses(_model[@"layers"], @"forma o fondo", uses);
    [c appendString:@"Colores del diseño (código exacto · dónde se usa):\n"];
    for (NSString *p in _palette) {
        BOOL accent = NO; NSString *name = bcdColorName(p, &accent), *where = [[uses[p] array] componentsJoinedByString:@", "] ?: @"varios";
        if ([where isEqual:@"sombra"] || [where isEqual:@"texto"]) accent = NO;
        [c appendFormat:@"- %@ · %@%@ · %@\n", p, name, accent ? @" (color de acento)" : @"", where];
    }
    if (_columns.count) {
        [c appendFormat:@"Personas: columnas %@; %lu filas.", [_columns componentsJoinedByString:@" | "], (unsigned long)_rows.count];
        if (_rows.count) [c appendFormat:@" Primera: %@.", [_rows.firstObject componentsJoinedByString:@" | "]];
        [c appendString:@"\n"];
    }
    NSMutableArray *names = [NSMutableArray array]; for (NSDictionary *t in _templates) [names addObject:t[@"name"]];
    [c appendFormat:@"Plantillas disponibles: %@.\n", [names componentsJoinedByString:@"; "]];
    [c appendFormat:@"Tipografías disponibles: %@.\n", [[self aiFonts] componentsJoinedByString:@", "]];
    return c;
}
- (NSArray<NSString *> *)aiFonts {
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *f in [self fontFamilies]) { if ([f isEqual:@"-"]) break; [a addObject:f]; }
    for (NSString *f in @[@"Optima", @"Hoefler Text", @"Palatino", @"Rockwell", @"American Typewriter", @"Arial Black", @"Copperplate", @"Trebuchet MS", @"Verdana", @"Avenir"])
        if ([[self fontFamilies] containsObject:f] && ![a containsObject:f]) [a addObject:f];
    return a;
}
- (NSDictionary *)aiSchema {
    // Un objeto por tipo de acción, con sus campos obligatorios y solo valores que existen en este diseño.
    NSMutableArray *names = [NSMutableArray array]; for (NSDictionary *l in bcdTextLayers(_model)) if (![names containsObject:l[@"name"]]) [names addObject:l[@"name"]];
    NSMutableArray *writable = [NSMutableArray array];
    for (NSDictionary *l in bcdTextLayers(_model)) if (!bcdDataLabel(l) && ![writable containsObject:l[@"name"]]) [writable addObject:l[@"name"]];
    NSArray *anyLayer = [@[@"*"] arrayByAddingObjectsFromArray:names];
    NSMutableArray *templates = [NSMutableArray array]; for (NSDictionary *t in _templates) [templates addObject:t[@"name"]];
    NSDictionary *hex = @{@"type": @"string", @"pattern": @"^#[0-9A-Fa-f]{6}$"};
    NSDictionary *(^obj)(NSString *, NSDictionary *) = ^NSDictionary *(NSString *tipo, NSDictionary *props) {
        NSMutableDictionary *p = [props mutableCopy]; p[@"tipo"] = @{@"type": @"string", @"enum": @[tipo]};
        return @{@"type": @"object", @"properties": p, @"required": [@[@"tipo"] arrayByAddingObjectsFromArray:props.allKeys], @"additionalProperties": @NO};
    };
    NSMutableArray *kinds = [NSMutableArray array];
    if (writable.count) [kinds addObject:obj(@"texto", @{@"capa": @{@"type": @"string", @"enum": writable}, @"valor": @{@"type": @"string"}})];
    if (names.count) {
        [kinds addObject:obj(@"fuente", @{@"capa": @{@"type": @"string", @"enum": anyLayer}, @"valor": @{@"type": @"string", @"enum": [self aiFonts]}})];
        [kinds addObject:obj(@"tamano", @{@"capa": @{@"type": @"string", @"enum": anyLayer}, @"numero": @{@"type": @"integer"}})];
        [kinds addObject:obj(@"negrita", @{@"capa": @{@"type": @"string", @"enum": anyLayer}, @"valor": @{@"type": @"string", @"enum": @[@"si", @"no"]}})];
        [kinds addObject:obj(@"mayusculas", @{@"capa": @{@"type": @"string", @"enum": anyLayer}, @"valor": @{@"type": @"string", @"enum": @[@"si", @"no"]}})];
        [kinds addObject:obj(@"color_texto", @{@"capa": @{@"type": @"string", @"enum": anyLayer}, @"a": hex})];
    }
    if (_palette.count) [kinds addObject:obj(@"color_diseno", @{@"de": @{@"type": @"string", @"enum": _palette}, @"a": hex})];
    [kinds addObject:obj(@"posicion", @{@"x": @{@"type": @"integer"}, @"y": @{@"type": @"integer"}})];
    if (_columns.count) {
        NSMutableDictionary *cols = [NSMutableDictionary dictionary]; for (NSString *c in _columns) cols[c] = @{@"type": @"string"};
        [kinds addObject:obj(@"personas", @{@"modo": @{@"type": @"string", @"enum": @[@"reemplazar", @"anadir"]},
            @"filas": @{@"type": @"array", @"maxItems": @40, @"items": @{@"type": @"object", @"properties": cols, @"required": _columns, @"additionalProperties": @NO}}})];
    }
    if (templates.count) [kinds addObject:obj(@"plantilla", @{@"valor": @{@"type": @"string", @"enum": templates}})];
    return @{@"type": @"object", @"properties": @{@"respuesta": @{@"type": @"string"}, @"acciones": @{@"type": @"array", @"maxItems": @14, @"items": @{@"anyOf": kinds}}},
             @"required": @[@"respuesta", @"acciones"], @"additionalProperties": @NO};
}
static NSString *const kAISystem =
    @"Eres el asistente de diseño de Boig Titler, el editor de rótulos animados de Boig Caster Pro (directos y podcasts). El usuario te pide cambios en el rótulo abierto. Contestas SOLO con JSON: {\"respuesta\": una o dos frases en español diciendo qué cambias, \"acciones\": [...]}.\n"
    @"\n"
    @"Acciones:\n"
    @"- color_diseno {de, a}: cambia un color del diseño (de = código exacto de la lista «Colores del diseño», a = #RRGGBB) en todo el rótulo. Es LA forma de cambiar el color de un rótulo: «ponlo en rojo» = cambia los colores de acento (y si hace falta los fondos) a tonos rojos.\n"
    @"- color_texto {capa, a}: color de una capa de texto. Úsalo solo si piden expresamente el color de un texto.\n"
    @"- fuente {capa, valor}: tipografía (una de la lista). capa \"*\" = todas.\n"
    @"- tamano {capa, numero}: tamaño en píxeles sobre 1920×1080.\n"
    @"- negrita {capa, valor \"si\"/\"no\"}.\n"
    @"- mayusculas {capa, valor \"si\"/\"no\"}: muestra el texto en mayúsculas sin reescribirlo.\n"
    @"- texto {capa, valor}: cambia lo que dice un texto. Solo si piden cambiar el contenido.\n"
    @"- posicion {x, y}: desplazamiento en píxeles desde su sitio (y negativo = más arriba).\n"
    @"- personas {modo, filas}: lista de personas (una fila por persona, un valor por columna). modo \"reemplazar\" salvo que pidan añadir.\n"
    @"- plantilla {valor}: cambia a otra plantilla de la lista conservando los textos. Solo si piden otro diseño o plantilla.\n"
    @"\n"
    @"Criterio:\n"
    @"- Haz solo lo que se pide. No toques tamaños, negritas ni textos que no se mencionan.\n"
    @"- Una acción por capa como mucho; usa capa \"*\" para todas.\n"
    @"- Al cambiar de color, mantén contraste: textos claros sobre fondos oscuros. Los colores oscuros de fondo se pueden tintar del nuevo color pero oscuros.\n"
    @"- «elegante»: Didot o Baskerville para el texto principal, Avenir Next para el resto, sin negrita, colores sobrios. «moderno»: Avenir Next o Helvetica Neue. «deportivo»: DIN Condensed o Impact en mayúsculas. «serio/informativo»: Helvetica Neue, azules y blancos.\n"
    @"- Ejemplos de personas: nombres ficticios variados y cargos verosímiles. No uses nombres de personas reales.\n"
    @"- Si algo no se puede hacer (animaciones nuevas, añadir capas), dilo en respuesta y deja acciones vacía.\n"
    @"\n"
    @"Ejemplo. Petición: «ponlo en azul y más elegante». Respuesta: {\"respuesta\":\"Cambio el acento naranja a azul y uso Didot sin negrita en el título.\",\"acciones\":[{\"tipo\":\"color_diseno\",\"de\":\"#FFFF8A00\",\"a\":\"#2F6BFF\"},{\"tipo\":\"fuente\",\"capa\":\"Título\",\"valor\":\"Didot\"},{\"tipo\":\"negrita\",\"capa\":\"*\",\"valor\":\"no\"}]}\n";

- (void)aiSend:(id)sender {
    NSString *q = [_aiInput.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!q.length || BCAssistant.shared.busy || !_model) return;
    NSString *why = [BCAssistant.shared unavailableReason];
    [self aiSay:q who:BCTr(@"Tú")]; _aiInput.stringValue = @"";
    if (why) { [self aiSay:why who:BCTr(@"IA")]; [self updateAssistantStatus]; return; }
    _aiSend.enabled = NO; _aiInput.enabled = NO; [_aiSpin startAnimation:nil]; _aiSend.title = @"";
    NSString *user = [NSString stringWithFormat:BCTr(@"%@\nPetición: %@"), [self aiContext], q];
    if (NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI_DUMP"]) {
        NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"system": kAISystem, @"user": user, @"schema": [self aiSchema]} options:NSJSONWritingPrettyPrinted error:nil];
        [d writeToFile:NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI_DUMP"] atomically:YES];
    }
    CFTimeInterval t0 = CACurrentMediaTime();
    [BCAssistant.shared askSystem:(BCUsesEnglish() ? [kAISystem stringByReplacingOccurrencesOfString:@"en español" withString:@"en inglés"] : kAISystem) user:user schema:[self aiSchema] keyOrder:[@[@"tipo", @"respuesta", @"acciones", @"de", @"capa"] arrayByAddingObjectsFromArray:_columns ?: @[]] maxTokens:1400 completion:^(NSDictionary *json, NSString *error) {
        [self->_aiSpin stopAnimation:nil]; self->_aiSend.enabled = YES; self->_aiInput.enabled = YES; self->_aiSend.title = BCTr(@"Enviar");
        [self.window makeFirstResponder:self->_aiInput]; [self updateAssistantStatus];
        if (error) { [self aiSay:error who:BCTr(@"IA")]; return; }
        if (NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI"]) NSLog(@"[ia] %@ → %@", q, [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:json options:0 error:nil] encoding:NSUTF8StringEncoding]);
        NSArray *done = [self aiApply:[json[@"acciones"] isKindOfClass:NSArray.class] ? json[@"acciones"] : @[]];
        NSMutableString *msg = [NSMutableString stringWithString:[json[@"respuesta"] description] ?: @""];
        if (done.count) [msg appendFormat:@"\n· %@", [done componentsJoinedByString:@"\n· "]];
        else if ([json[@"acciones"] count]) [msg appendString:BCTr(@"\n(No pude aplicar ninguno de los cambios propuestos.)")];
        [msg appendFormat:@"   (%.1f s)", CACurrentMediaTime() - t0];
        [self aiSay:msg who:BCTr(@"IA")];
    }];
}
static NSString *bcdAIColor(id v) {
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *s = [[v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString];
    if (![s hasPrefix:@"#"]) s = [@"#" stringByAppendingString:s];
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEF"] invertedSet];
    NSString *hex = [s substringFromIndex:1];
    if ([hex rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    if (hex.length == 6) return [@"#FF" stringByAppendingString:hex];
    return hex.length == 8 ? s : nil;
}
// Aplica las acciones como un único paso de deshacer y devuelve la lista de lo que se hizo, en palabras.
- (NSArray<NSString *> *)aiApply:(NSArray *)actions {
    NSMutableArray *done = [NSMutableArray array];
    NSDictionary *before = @{@"model": bcdMutable(_model), @"palette": [_palette copy], @"rows": [[NSArray alloc] initWithArray:_rows copyItems:YES],
                             @"row": @(_row), @"path": _path ?: @"", @"dirty": @(_dirty), @"rowsDirty": @(_rowsDirty)};
    // 1) Cambio de plantilla primero: conserva los textos actuales.
    for (NSDictionary *a in actions) {
        if (![a isKindOfClass:NSDictionary.class] || ![a[@"tipo"] isEqual:@"plantilla"]) continue;
        NSString *want = [[a[@"valor"] description] lowercaseString]; NSDictionary *hit = nil;
        for (NSDictionary *t in _templates) if ([[t[@"name"] lowercaseString] isEqual:want]) hit = t;
        if (!hit) for (NSDictionary *t in _templates) if (want.length > 3 && [[t[@"name"] lowercaseString] containsString:want]) { hit = t; break; }
        if (!hit) continue;
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        for (NSDictionary *l in bcdTextLayers(_model)) if (!bcdDataLabel(l) && ![l[@"data"] isEqual:@"countdown"]) fields[l[@"name"]] = bcdLayerText(l);
        NSDictionary *people = _rows.count > 1 ? [self peopleDict] : nil; NSInteger row = _row;
        if ([self loadFile:hit[@"path"] fields:fields people:people row:row]) { _dirty = YES; [done addObject:[NSString stringWithFormat:BCTr(@"Plantilla: %@"), hit[@"name"]]]; }
        break;
    }
    NSArray *fonts = [self fontFamilies];
    __block BOOL rowsChanged = NO;
    NSArray *(^targets)(NSDictionary *) = ^NSArray *(NSDictionary *a) {
        NSString *cap = [a[@"capa"] description];
        NSMutableArray *out = [NSMutableArray array];
        for (NSMutableDictionary *l in bcdTextLayers(self->_model)) if (!cap.length || [cap isEqual:@"*"] || [l[@"name"] isEqual:cap]) [out addObject:l];
        return out;
    };
    [self change:^{
        for (NSDictionary *a in actions) {
            if (![a isKindOfClass:NSDictionary.class]) continue;
            NSString *tipo = a[@"tipo"], *cap = [a[@"capa"] description] ?: @"*", *where = [cap isEqual:@"*"] ? BCTr(@"todas las capas") : cap;
            if ([tipo isEqual:@"texto"]) {
                NSString *v = [a[@"valor"] description]; if (!v || [cap isEqual:@"*"]) continue;
                for (NSMutableDictionary *l in targets(a)) if (!bcdDataLabel(l)) { bcdSetLayerText(l, v); [done addObject:[NSString stringWithFormat:@"%@: «%@»", cap, v]]; }
            } else if ([tipo isEqual:@"fuente"]) {
                NSString *v = [a[@"valor"] description], *f = nil;
                for (NSString *x in fonts) if ([x caseInsensitiveCompare:v ?: @""] == NSOrderedSame) f = x;
                if (!f) continue;
                for (NSMutableDictionary *l in targets(a)) l[@"font"] = f;
                [done addObject:[NSString stringWithFormat:BCTr(@"Tipografía %@ en %@"), f, where]];
            } else if ([tipo isEqual:@"tamano"]) {
                double v = [a[@"numero"] ?: a[@"valor"] doubleValue]; if (v < 6 || v > 400) continue;
                for (NSMutableDictionary *l in targets(a)) l[@"size"] = @(round(v));
                [done addObject:[NSString stringWithFormat:BCTr(@"Tamaño %.0f en %@"), v, where]];
            } else if ([tipo isEqual:@"negrita"]) {
                NSString *v = [[a[@"valor"] description] lowercaseString]; BOOL on = [v hasPrefix:@"s"] || [v isEqual:@"true"] || [v isEqual:@"1"];
                for (NSMutableDictionary *l in targets(a)) l[@"bold"] = @(on);
                [done addObject:[NSString stringWithFormat:BCTr(@"%@ en %@"), on ? BCTr(@"Negrita") : BCTr(@"Sin negrita"), where]];
            } else if ([tipo isEqual:@"mayusculas"]) {
                NSString *v = [[a[@"valor"] description] lowercaseString]; BOOL on = [v hasPrefix:@"s"] || [v isEqual:@"true"];
                for (NSMutableDictionary *l in targets(a)) l[@"upper"] = @(on);
                [done addObject:[NSString stringWithFormat:BCTr(@"%@ en %@"), on ? BCTr(@"Mayúsculas") : BCTr(@"Sin mayúsculas"), where]];
            } else if ([tipo isEqual:@"color_texto"]) {
                NSString *c = bcdAIColor(a[@"a"] ?: a[@"valor"]); if (!c) continue;
                for (NSMutableDictionary *l in targets(a)) l[@"fill"] = [@{@"color": c} mutableCopy];
                [done addObject:[NSString stringWithFormat:BCTr(@"Color de texto %@ en %@"), [@"#" stringByAppendingString:[c substringFromIndex:3]], where]];
            } else if ([tipo isEqual:@"color_diseno"]) {
                NSString *from = [[a[@"de"] description] uppercaseString], *to = bcdAIColor(a[@"a"] ?: a[@"valor"]);
                if (!to || ![self->_palette containsObject:from ?: @""]) continue;
                // Un fondo oscuro sigue oscuro (solo toma el tono nuevo), para no perder el contraste con los textos claros.
                NSColor *fc = [bcdColor(from) colorUsingColorSpace:NSColorSpace.sRGBColorSpace], *tc = [bcdColor(to) colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                if (fc.brightnessComponent < .3 && tc.brightnessComponent > fc.brightnessComponent + .15)
                    to = bcdHex([NSColor colorWithHue:tc.hueComponent saturation:MIN(tc.saturationComponent, .75) brightness:MAX(fc.brightnessComponent, .1) alpha:1]);
                // Conserva la transparencia original del color sustituido.
                to = [[from substringToIndex:3] stringByAppendingString:[to substringFromIndex:3]];
                if ([from isEqual:to]) continue;
                bcdReplaceColor(self->_model, from, to);
                for (NSUInteger k = 0; k < self->_palette.count; k++) if ([self->_palette[k] isEqual:from]) self->_palette[k] = to;
                [done addObject:[NSString stringWithFormat:BCTr(@"Color %@ → %@"), [@"#" stringByAppendingString:[from substringFromIndex:3]], [@"#" stringByAppendingString:[to substringFromIndex:3]]]];
            } else if ([tipo isEqual:@"posicion"]) {
                double x = MAX(-960, MIN(960, [a[@"x"] doubleValue])), y = MAX(-540, MIN(540, [a[@"y"] doubleValue]));
                self->_model[@"offsetX"] = @(round(x)); self->_model[@"offsetY"] = @(round(y));
                [done addObject:[NSString stringWithFormat:BCTr(@"Posición %+.0f, %+.0f px"), x, y]];
            } else if ([tipo isEqual:@"personas"] && self->_columns.count) {
                NSMutableArray *people = [NSMutableArray array];
                for (id r in [a[@"filas"] isKindOfClass:NSArray.class] ? a[@"filas"] : @[]) {
                    NSMutableArray *v = [NSMutableArray array];
                    for (NSUInteger c = 0; c < self->_columns.count; c++) {
                        id x = [r isKindOfClass:NSDictionary.class] ? r[self->_columns[c]] : [r isKindOfClass:NSArray.class] && c < [r count] ? r[c] : nil;
                        [v addObject:[x description] ?: @""];
                    }
                    [people addObject:v];
                }
                if (!people.count) continue;
                if (![a[@"modo"] isEqual:@"anadir"]) [self->_rows removeAllObjects];
                [self->_rows addObjectsFromArray:people]; rowsChanged = YES;
                [done addObject:[NSString stringWithFormat:BCTr(@"%lu personas %@"), (unsigned long)people.count, [a[@"modo"] isEqual:@"anadir"] ? BCTr(@"añadidas") : @"en la lista"]];
            }
        }
    } rebuild:YES];
    if (rowsChanged) { _row = -1; [self peopleChanged:0]; } else [self syncRowFromModel];
    if (done.count) { _aiBefore = before; _aiUndo.enabled = YES; [_preview restart]; }
    return done;
}
- (void)aiUndo:(id)sender {
    NSDictionary *b = _aiBefore; if (!b) return;
    if ([b[@"path"] length] && ![b[@"path"] isEqual:_path]) [self loadFile:b[@"path"] fields:nil];
    _model = bcdMutable(b[@"model"]); _palette = [b[@"palette"] mutableCopy];
    _rows = [NSMutableArray array]; for (NSArray *r in b[@"rows"]) [_rows addObject:[r mutableCopy]];
    _row = [b[@"row"] integerValue]; _dirty = [b[@"dirty"] boolValue]; _rowsDirty = [b[@"rowsDirty"] boolValue];
    _columns = bcdColumns(_model);
    _aiBefore = nil; _aiUndo.enabled = NO;
    [self rebuildEditor]; [self rebuildTable]; [self refresh]; [_preview restart];
    [self aiSay:@"He deshecho el último cambio de la IA." who:BCTr(@"IA")];
}

#pragma mark Personas desde la mesa

+ (BOOL)isTitlerInput:(MRInput *)input { NSString *p = input.settingsSnapshot[@"bcMotion"]; return [p isKindOfClass:NSString.class] && p.length > 0; }
+ (NSDictionary *)peopleForInput:(MRInput *)input {
    NSDictionary *d = bcdJSON(input.settingsSnapshot[@"bcMotionRows"]);
    return [d isKindOfClass:NSDictionary.class] && [d[@"rows"] isKindOfClass:NSArray.class] && [d[@"rows"] count] ? d : nil;
}
+ (NSInteger)rowIndexForInput:(MRInput *)input { return [input.settingsSnapshot[@"bcMotionRow"] integerValue]; }
+ (NSString *)summaryOfRow:(NSArray *)row {
    NSMutableArray *parts = [NSMutableArray array];
    for (id v in row) { NSString *t = [[v description] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; if (t.length) [parts addObject:t]; if (parts.count == 3) break; }
    return parts.count ? [parts componentsJoinedByString:@" · "] : BCTr(@"(vacía)");
}
+ (void)showPeoplePickerForInput:(MRInput *)input inView:(NSView *)view at:(NSPoint)point more:(nullable void (^)(void))more {
    static NSPopover *open; [open close];
    BCDPeoplePicker *vc = [BCDPeoplePicker new]; vc.input = input; vc.more = more;
    vc.rows = [self peopleForInput:input][@"rows"] ?: @[]; vc.current = vc.rows.count ? [self rowIndexForInput:input] : -1;
    NSPopover *p = [NSPopover new]; p.behavior = NSPopoverBehaviorTransient; p.contentViewController = vc; vc.popover = p; open = p;
    [p showRelativeToRect:NSMakeRect(point.x - 2, point.y - 2, 4, 4) ofView:view preferredEdge:NSRectEdgeMaxY];
}
+ (void)selectRow:(NSInteger)row forInput:(MRInput *)input {
    NSDictionary *people = [self peopleForInput:input]; NSArray *rows = people[@"rows"], *cols = people[@"columns"];
    if (row < 0 || row >= (NSInteger)rows.count) return;
    NSMutableDictionary *fields = [bcdJSON(input.settingsSnapshot[@"bcMotionFields"]) mutableCopy] ?: [NSMutableDictionary dictionary];
    if (![fields isKindOfClass:NSMutableDictionary.class]) fields = [NSMutableDictionary dictionary];
    NSArray *vals = rows[row];
    for (NSUInteger c = 0; c < cols.count && c < vals.count; c++) fields[cols[c]] = [vals[c] description];
    [MREngine.shared updateInput:input settings:@{@"bcMotionFields": bcdJSONString(fields), @"bcMotionRow": @(row)}];
    BCTitleDesigner *s = [self shared];
    if (s->_input == input && s.window.isVisible && row < (NSInteger)s->_rows.count && !s->_rowsDirty) [s showRow:row];
}
- (void)refresh {
    BCMotionTitle *t = [[BCMotionTitle alloc] initWithModel:_model baseDir:_dir ?: NSTemporaryDirectory()];
    _preview.title = t;
    NSString *name = _model[@"name"] ?: BCTr(@"Rótulo"); if (_bundled) name = BCTr(name.precomposedStringWithCanonicalMapping);
    _heading.stringValue = _input ? [NSString stringWithFormat:BCTr(@"Entrada %ld · %@"), (long)_input.number, name] : name;
    NSMutableArray *notes = [NSMutableArray array];
    if (_dirty) [notes addObject:_input ? BCTr(@"Cambios sin aplicar a la entrada") : BCTr(@"✎ Cambios guardados solos")];
    if (_rowsDirty && _input) [notes addObject:BCTr(@"Personas sin aplicar")];
    if (t.unsupported.count) [notes addObject:[BCTr(@"Aún sin soporte: ") stringByAppendingString:[t.unsupported componentsJoinedByString:@", "]]];
    _status.stringValue = [notes componentsJoinedByString:@" · "];
    self.window.documentEdited = _dirty;
}

#pragma mark Editor

- (void)rebuildEditor {
    for (NSView *v in _editor.subviews.copy) [v removeFromSuperview];
    NSArray *layers = bcdTextLayers(_model); CGFloat y = 4;
    NSArray *head = @[@[BCTr(@"Capa"), @0], @[BCTr(@"Texto"), @130], @[BCTr(@"Tipografía"), @494], @[BCTr(@"Tamaño"), @704], @[BCTr(@"Negrita"), @766], @[@"Color", @830]];
    for (NSArray *h in head) { NSTextField *l = bcdLabel(h[0], 11, NO); l.frame = NSMakeRect([h[1] doubleValue] + 4, y, 120, 15); [_editor addSubview:l]; }
    y += 20;
    NSArray *families = [self fontFamilies];
    for (NSUInteger i = 0; i < layers.count; i++) {
        NSMutableDictionary *l = layers[i]; BOOL ticker = [l[@"type"] isEqual:@"ticker"];
        NSTextField *name = bcdLabel([NSString stringWithFormat:@"%@%@", [_dir isEqual:[BCTitleDesigner bundledDir]] ? BCTr(l[@"name"]) : l[@"name"], ticker ? @" (ticker)" : @""], 12, NO);
        name.textColor = NSColor.labelColor; name.frame = NSMakeRect(4, y + 4, 124, 16); name.lineBreakMode = NSLineBreakByTruncatingTail; [_editor addSubview:name];
        NSTextField *text = [NSTextField textFieldWithString:bcdLayerText(l)]; text.frame = NSMakeRect(130, y, 356, 24);
        text.placeholderString = ticker ? BCTr(@"Noticias separadas por  |") : @""; text.tag = (NSInteger)i; text.delegate = self; text.identifier = @"text";
        if (bcdDataLabel(l)) { text.enabled = NO; text.textColor = NSColor.secondaryLabelColor; }
        if ([l[@"data"] isEqual:@"countdown"]) { text.placeholderString = BCTr(@"mm:ss, o «hasta 21:30»"); text.toolTip = BCTr(@"Duración de la cuenta atrás (empieza al salir en Programa) o «hasta hh:mm»."); }
        [_editor addSubview:text];
        NSPopUpButton *font = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(492, y - 1, 206, 26) pullsDown:NO];
        NSString *current = l[@"font"] ?: @"Helvetica Neue";
        for (NSString *f in families) { if ([f isEqual:@"-"]) [font.menu addItem:NSMenuItem.separatorItem]; else [font addItemWithTitle:f]; }
        if (![font itemWithTitle:current]) { [font insertItemWithTitle:current atIndex:0]; }
        [font selectItemWithTitle:current]; font.tag = (NSInteger)i; font.target = self; font.action = @selector(fontChanged:); [_editor addSubview:font];
        NSTextField *size = [NSTextField textFieldWithString:[NSString stringWithFormat:@"%g", [l[@"size"] ?: @48 doubleValue]]];
        size.frame = NSMakeRect(704, y, 56, 24); size.tag = (NSInteger)i; size.delegate = self; size.identifier = @"size"; size.alignment = NSTextAlignmentRight; [_editor addSubview:size];
        NSButton *bold = [NSButton checkboxWithTitle:@"" target:self action:@selector(boldChanged:)]; bold.state = [l[@"bold"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        bold.frame = NSMakeRect(784, y + 2, 24, 20); bold.tag = (NSInteger)i; [_editor addSubview:bold];
        NSColorWell *well = [[BCColorWell alloc] initWithFrame:NSMakeRect(830, y - 1, 50, 26)];
        if (@available(macOS 13.0, *)) well.colorWellStyle = NSColorWellStyleMinimal;
        NSDictionary *fill = l[@"fill"]; well.color = bcdColor([fill isKindOfClass:NSDictionary.class] ? fill[@"color"] : @"#FFFFFFFF");
        well.tag = (NSInteger)i; well.target = self; well.action = @selector(textColorChanged:); well.identifier = @"textColor"; [_editor addSubview:well];
        y += 32;
    }
    if (!layers.count) { NSTextField *l = bcdLabel(BCTr(@"Este rótulo no tiene textos con nombre."), 12, NO); l.frame = NSMakeRect(4, y, 400, 16); [_editor addSubview:l]; y += 24; }
    // Imágenes y logotipos
    y += 10; NSTextField *it = bcdLabel(BCTr(@"IMÁGENES Y LOGOTIPOS"), 11, YES); it.frame = NSMakeRect(4, y, 400, 16); [_editor addSubview:it]; y += 22;
    NSArray *images = [self imageLayers];
    NSDictionary *kit = BCBrandKit.activeKit;
    NSArray *slotNames = @[@[@"main", BCTr(@"Logotipo principal")], @[@"light", BCTr(@"Versión clara (fondos oscuros)")], @[@"dark", BCTr(@"Versión oscura (fondos claros)")], @[@"icon", BCTr(@"Símbolo o icono")], @[@"background", BCTr(@"Imagen de fondo 16:9")]];
    for (NSUInteger i = 0; i < images.count; i++) {
        NSDictionary *l = images[i]; NSString *path = [self resolvedImagePath:l[@"image"]];
        NSImageView *iv = [NSImageView imageViewWithImage:(path ? [[NSImage alloc] initWithContentsOfFile:path] : nil) ?: [NSImage imageWithSystemSymbolName:@"photo" accessibilityDescription:nil]];
        iv.frame = NSMakeRect(4, y, 64, 36); iv.imageScaling = NSImageScaleProportionallyDown; iv.wantsLayer = YES;
        iv.layer.backgroundColor = [NSColor colorWithWhite:.5 alpha:.25].CGColor; iv.layer.cornerRadius = 4; [_editor addSubview:iv];
        NSTextField *n = bcdLabel(l[@"name"] ?: BCTr(@"Imagen"), 12, NO); n.textColor = NSColor.labelColor; n.frame = NSMakeRect(76, y + 10, 150, 16); n.lineBreakMode = NSLineBreakByTruncatingTail;
        n.toolTip = path ?: BCTr(@"Sin imagen"); [_editor addSubview:n];
        NSButton *ch = [NSButton buttonWithTitle:BCTr(@"Cambiar imagen…") target:self action:@selector(chooseImage:)]; ch.frame = NSMakeRect(230, y + 4, 140, 28); ch.tag = (NSInteger)i; [_editor addSubview:ch];
        NSPopUpButton *brand = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(376, y + 5, 230, 26) pullsDown:YES];
        [brand addItemWithTitle:BCTr(@"Usar de la marca")];
        for (NSArray *sn in slotNames) {
            NSString *p = kit ? [BCBrandKit logoPath:kit slot:sn[0] fallback:NO] : nil; if (!p) continue;
            NSMenuItem *mi = [brand.menu addItemWithTitle:sn[1] action:@selector(brandImageChosen:) keyEquivalent:@""]; mi.target = self; mi.tag = (NSInteger)i; mi.representedObject = p;
            NSImage *thumb = [[NSImage alloc] initWithContentsOfFile:p]; if (thumb) { thumb.size = NSMakeSize(28 * thumb.size.width / MAX(1, thumb.size.height), 28); if (thumb.size.width > 60) thumb.size = NSMakeSize(60, 60 * thumb.size.height / MAX(1, thumb.size.width)); mi.image = thumb; }
        }
        if (brand.numberOfItems == 1) { NSMenuItem *mi = [brand.menu addItemWithTitle:kit ? BCTr(@"Este kit no tiene imágenes: añádelas en el kit de marca…") : BCTr(@"Crea tu kit de marca…") action:@selector(openBrandKit:) keyEquivalent:@""]; mi.target = self; }
        [_editor addSubview:brand];
        NSPopUpButton *fit = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(612, y + 5, 150, 26) pullsDown:NO];
        [fit addItemsWithTitles:@[BCTr(@"Encajar"), BCTr(@"Rellenar"), BCTr(@"Estirar")]];
        [fit selectItemAtIndex:[l[@"fit"] isEqual:@"fill"] ? 1 : [l[@"fit"] isEqual:@"stretch"] ? 2 : 0]; fit.tag = (NSInteger)i; fit.target = self; fit.action = @selector(imageFitChanged:);
        [_editor addSubview:fit];
        NSButton *rm = [NSButton buttonWithTitle:BCTr(@"Quitar") target:self action:@selector(removeImage:)]; rm.frame = NSMakeRect(768, y + 4, 90, 28); rm.tag = (NSInteger)i; [_editor addSubview:rm];
        y += 44;
    }
    if (!images.count) { NSTextField *l = bcdLabel(BCTr(@"Este diseño no tiene imágenes. Puedes añadir un logotipo:"), 12, NO); l.frame = NSMakeRect(4, y + 6, 420, 16); [_editor addSubview:l]; }
    NSPopUpButton *addLogo = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(images.count ? 0 : 430, y, 250, 26) pullsDown:YES];
    [addLogo addItemWithTitle:BCTr(@"＋ Añadir logotipo")];
    for (NSString *pos in @[BCTr(@"Arriba a la izquierda"), BCTr(@"Arriba a la derecha"), BCTr(@"Abajo a la izquierda"), BCTr(@"Abajo a la derecha"), BCTr(@"En el centro")]) {
        NSMenuItem *mi = [addLogo.menu addItemWithTitle:pos action:@selector(addLogo:) keyEquivalent:@""]; mi.target = self;
    }
    [_editor addSubview:addLogo]; y += 36;
    // Colores del tema
    y += 10; NSTextField *ct = bcdLabel(BCTr(@"COLORES DEL DISEÑO"), 11, YES); ct.frame = NSMakeRect(4, y, 400, 16); [_editor addSubview:ct]; y += 20;
    NSTextField *hint = bcdLabel(BCTr(@"Cada muestra cambia ese color en todas las capas: fondos, degradados, filetes y sombras."), 11, NO);
    hint.frame = NSMakeRect(4, y, 880, 15); [_editor addSubview:hint]; y += 20;
    for (NSUInteger i = 0; i < _palette.count && i < 32; i++) {
        NSColorWell *well = [[BCColorWell alloc] initWithFrame:NSMakeRect(4 + (i % 16) * 56, y + (i / 16) * 34, 50, 28)];
        if (@available(macOS 13.0, *)) well.colorWellStyle = NSColorWellStyleMinimal;
        well.color = bcdColor(_palette[i]); well.tag = (NSInteger)i; well.target = self; well.action = @selector(paletteChanged:); well.toolTip = _palette[i];
        [_editor addSubview:well];
    }
    y += ((MIN(_palette.count, 32) + 15) / 16) * 34 + 8;
    _editor.frame = NSMakeRect(0, 0, 906, MAX(y, _editorScroll.contentSize.height));
    _offX.doubleValue = [_model[@"offsetX"] doubleValue]; _offY.doubleValue = [_model[@"offsetY"] doubleValue]; [self updateOffsetLabels];
    _primary.title = _input ? [NSString stringWithFormat:BCTr(@"Aplicar a la entrada %ld"), (long)_input.number] : BCTr(@"Agregar a la mesa");
    _addNew.hidden = !_input;
}
#pragma mark Imágenes

- (NSArray<NSMutableDictionary *> *)imageLayers {
    NSMutableArray *out = [NSMutableArray array];
    bcdWalk(_model[@"layers"], ^(NSMutableDictionary *d) { if ([d[@"type"] isEqual:@"image"]) [out addObject:d]; });
    return out;
}
- (NSString *)resolvedImagePath:(NSString *)p {
    if (![p isKindOfClass:NSString.class] || !p.length) return nil;
    NSString *full = p.isAbsolutePath ? p : [(_dir ?: _path.stringByDeletingLastPathComponent ?: @"") stringByAppendingPathComponent:p];
    return [NSFileManager.defaultManager fileExistsAtPath:full] ? full : nil;
}
// Una imagen elegida por el usuario se copia junto a sus rótulos: así el diseño no se rompe si mueve el original.
- (NSString *)storeImage:(NSString *)source {
    NSString *dir = [BCTitleDesigner.userTemplatesDir stringByAppendingPathComponent:BCTr(@"Imágenes")];
    if ([source hasPrefix:dir] || [source containsString:@"/Marca/"]) return source;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dst = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@.%@", source.lastPathComponent.stringByDeletingPathExtension,
                                                         [NSUUID.UUID.UUIDString substringToIndex:6].lowercaseString, source.pathExtension.lowercaseString ?: @"png"]];
    return [NSFileManager.defaultManager copyItemAtPath:source toPath:dst error:nil] ? dst : source;
}
- (void)setImage:(NSString *)path atIndex:(NSInteger)i {
    NSArray *images = [self imageLayers]; if (i < 0 || i >= (NSInteger)images.count) return;
    NSString *name = images[i][@"name"];
    [self change:^{
        NSArray *now = [self imageLayers];
        NSMutableDictionary *l = i < (NSInteger)now.count ? now[i] : nil; if (!l) return;
        l[@"image"] = path ?: @"";
        if (path && !l[@"fit"]) l[@"fit"] = @"uniform";
    } rebuild:YES];
    [self flash:path ? [NSString stringWithFormat:BCTr(@"🖼 Imagen de «%@» cambiada"), name] : BCTr(@"Imagen quitada")];
}
- (void)chooseImage:(NSButton *)b {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.allowedContentTypes = @[UTTypeImage, UTTypePDF]; p.message = BCTr(@"Elige la imagen o el logotipo para este diseño");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !p.URL) return;
        NSString *src = p.URL.path;
        if ([@[@"svg", @"pdf", @"heic", @"heif"] containsObject:src.pathExtension.lowercaseString]) {   // a PNG, que el rótulo lo lee siempre
            NSImage *img = [[NSImage alloc] initWithContentsOfFile:src]; if (!img) return;
            CGFloat sc = 1600 / MAX(img.size.width, img.size.height); NSSize sz = NSMakeSize(round(img.size.width * sc), round(img.size.height * sc));
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)sz.width pixelsHigh:(NSInteger)sz.height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState]; NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            [img drawInRect:NSMakeRect(0, 0, sz.width, sz.height)]; [NSGraphicsContext restoreGraphicsState];
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[src.lastPathComponent.stringByDeletingPathExtension stringByAppendingPathExtension:@"png"]];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:tmp atomically:YES]; src = tmp;
        }
        [self setImage:[self storeImage:src] atIndex:b.tag];
    }];
}
- (void)brandImageChosen:(NSMenuItem *)m { [self setImage:m.representedObject atIndex:m.tag]; }
- (void)removeImage:(NSButton *)b { [self setImage:nil atIndex:b.tag]; }
- (void)imageFitChanged:(NSPopUpButton *)p {
    NSInteger i = p.tag; NSString *fit = @[@"uniform", @"fill", @"stretch"][MAX(0, p.indexOfSelectedItem)];
    [self change:^{ NSArray *now = [self imageLayers]; if (i < (NSInteger)now.count) now[i][@"fit"] = fit; } rebuild:NO];
}
- (void)addLogo:(NSMenuItem *)m {
    NSDictionary *kit = BCBrandKit.activeKit;
    NSString *logo = kit ? [BCBrandKit logoForDarkBackground:YES kit:kit] : nil;
    NSInteger pos = [m.menu indexOfItem:m] - 1;
    NSRect r = [@[[NSValue valueWithRect:NSMakeRect(60, 46, 290, 110)], [NSValue valueWithRect:NSMakeRect(1570, 46, 290, 110)],
                 [NSValue valueWithRect:NSMakeRect(60, 924, 290, 110)], [NSValue valueWithRect:NSMakeRect(1570, 924, 290, 110)],
                 [NSValue valueWithRect:NSMakeRect(660, 390, 600, 300)]][MAX(0, MIN(4, pos))] rectValue];
    void (^insert)(NSString *) = ^(NSString *path) {
        __block NSString *name = BCTr(@"Logotipo");
        [self change:^{
            NSMutableArray *layers = [self->_model[@"layers"] isKindOfClass:NSMutableArray.class] ? self->_model[@"layers"] : [NSMutableArray array];
            NSMutableSet *names = [NSMutableSet set]; bcdWalk(layers, ^(NSMutableDictionary *d) { if (d[@"name"]) [names addObject:d[@"name"]]; });
            for (int n = 2; [names containsObject:name]; n++) name = [NSString stringWithFormat:BCTr(@"Logotipo %d"), n];
            [layers addObject:[@{@"type":@"image", @"name":name, @"x":@(r.origin.x), @"y":@(r.origin.y), @"w":@(r.size.width), @"h":@(r.size.height),
                                 @"image":path, @"fit":@"uniform"} mutableCopy]];
            self->_model[@"layers"] = layers;
            for (NSString *ph in @[@"in", @"out"]) {
                NSMutableArray *a = [self->_model[ph] isKindOfClass:NSMutableArray.class] ? self->_model[ph] : [NSMutableArray array];
                [a addObject:[@{@"type":@"fade", @"target":name, @"duration":@0.5, @"ease":[ph isEqual:@"in"] ? @"in" : @"out"} mutableCopy]];
                self->_model[ph] = a;
            }
        } rebuild:YES];
        [self flash:BCTr(@"🖼 Logotipo añadido: cámbialo o muévelo desde «Imágenes y logotipos»")];
    };
    if (logo) { insert(logo); return; }
    NSOpenPanel *p = NSOpenPanel.openPanel; p.allowedContentTypes = @[UTTypeImage]; p.message = BCTr(@"Elige tu logotipo (o créalo una vez en el kit de marca)");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse resp) { if (resp == NSModalResponseOK && p.URL) insert([self storeImage:p.URL.path]); }];
}

- (NSArray<NSString *> *)fontFamilies {
    static NSArray *list;
    if (!list) {
        NSArray *all = NSFontManager.sharedFontManager.availableFontFamilies;
        NSMutableArray *a = [NSMutableArray array];
        for (NSString *f in @[@"Avenir Next", @"Avenir Next Condensed", @"Helvetica Neue", @"SF Pro Display", @"Futura", @"DIN Condensed", @"DIN Alternate",
                              @"Gill Sans", @"Montserrat", @"Oswald", @"Bebas Neue", @"Impact", @"Georgia", @"Baskerville", @"Didot", @"Menlo"])
            if ([all containsObject:f]) [a addObject:f];
        [a addObject:@"-"];
        for (NSString *f in [all sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) if (![a containsObject:f] && ![f hasPrefix:@"."]) [a addObject:f];
        list = a;
    }
    return list;
}

// Toda modificación pasa por aquí: guarda el paso para Comando+Z y redibuja.
- (void)change:(void (^)(void))block rebuild:(BOOL)rebuild {
    NSDictionary *before = bcdMutable(_model); NSArray *palBefore = [_palette copy]; BOOL dirtyBefore = _dirty;
    block();
    if (!_editingText) [self registerUndo:before palette:palBefore dirty:dirtyBefore];
    _dirty = YES;
    if (rebuild) [self rebuildEditor];
    [self refresh];
    if (!_input) [self scheduleDraftSave];   // en la galería, cada cambio queda guardado solo
}
- (void)registerUndo:(NSDictionary *)model palette:(NSArray *)palette dirty:(BOOL)dirty {
    __weak BCTitleDesigner *weakSelf = self;
    [_undo registerUndoWithTarget:self handler:^(id target) {
        BCTitleDesigner *s = weakSelf; if (!s) return;
        [s.window makeFirstResponder:nil]; s->_editingText = NO;
        [s registerUndo:bcdMutable(s->_model) palette:[s->_palette copy] dirty:s->_dirty];   // para Rehacer
        s->_model = bcdMutable(model); s->_palette = [palette mutableCopy]; s->_dirty = dirty;
        [s syncRowFromModel]; [s rebuildEditor]; [s refresh];
    }];
}
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window {
    // En un campo de texto, Comando+Z deshace lo escrito; fuera, el último cambio del rótulo.
    return [window.firstResponder isKindOfClass:NSTextView.class] ? nil : _undo;
}

- (void)controlTextDidBeginEditing:(NSNotification *)n { if ([n.object isKindOfClass:NSTableView.class]) return;
    // Un paso de deshacer por campo editado, no por tecla.
    [self registerUndo:bcdMutable(_model) palette:[_palette copy] dirty:_dirty]; _editingText = YES;
}
- (void)controlTextDidEndEditing:(NSNotification *)n { if ([n.object isKindOfClass:NSTableView.class]) return; _editingText = NO; [self applyField:n.object]; }
- (void)controlTextDidChange:(NSNotification *)n { if ([n.object isKindOfClass:NSTableView.class]) return; [self applyField:n.object]; }
- (void)applyField:(NSTextField *)f {
    NSArray *layers = bcdTextLayers(_model); if (f.tag < 0 || f.tag >= (NSInteger)layers.count) return;
    NSMutableDictionary *l = layers[f.tag];
    BOOL wasEditing = _editingText; _editingText = YES;
    if ([f.identifier isEqual:@"text"]) { [self change:^{ bcdSetLayerText(l, f.stringValue); } rebuild:NO]; [self syncRowFromModel]; }
    else if ([f.identifier isEqual:@"size"]) { double v = f.doubleValue; if (v >= 6 && v <= 400) [self change:^{ l[@"size"] = @(v); } rebuild:NO]; }
    _editingText = wasEditing;
}
- (void)fontChanged:(NSPopUpButton *)p {
    NSMutableDictionary *l = bcdTextLayers(_model)[p.tag]; NSString *f = p.titleOfSelectedItem;
    [self change:^{ l[@"font"] = f; } rebuild:NO];
}
- (void)boldChanged:(NSButton *)b {
    NSMutableDictionary *l = bcdTextLayers(_model)[b.tag]; BOOL on = b.state == NSControlStateValueOn;
    [self change:^{ l[@"bold"] = @(on); } rebuild:NO];
}
- (void)textColorChanged:(NSColorWell *)w {
    NSMutableDictionary *l = bcdTextLayers(_model)[w.tag]; NSString *hex = bcdHex(w.color);
    [self change:^{ l[@"fill"] = [@{@"color": hex} mutableCopy]; } rebuild:NO];
}
- (void)paletteChanged:(NSColorWell *)w {
    if (w.tag < 0 || w.tag >= (NSInteger)_palette.count) return;
    NSString *from = _palette[w.tag], *to = bcdHex(w.color); if ([from isEqual:to]) return;
    [self change:^{
        bcdReplaceColor(self->_model, from, to);
        for (NSUInteger k = 0; k < self->_palette.count; k++) if ([self->_palette[k] isEqual:from]) self->_palette[k] = to;
    } rebuild:NO];
    w.toolTip = to;
}
- (void)updateOffsetLabels {
    _offXLabel.stringValue = [NSString stringWithFormat:@"Horizontal %+.0f px", _offX.doubleValue];
    _offYLabel.stringValue = [NSString stringWithFormat:@"Vertical %+.0f px", _offY.doubleValue];
}
- (void)offsetChanged:(NSSlider *)s {
    double x = round(_offX.doubleValue), y = round(_offY.doubleValue);
    BOOL start = NSApp.currentEvent.type == NSEventTypeLeftMouseDown;
    if (start) [self registerUndo:bcdMutable(_model) palette:[_palette copy] dirty:_dirty];
    BOOL e = _editingText; _editingText = YES;   // un arrastre = un solo paso
    [self change:^{ self->_model[@"offsetX"] = @(x); self->_model[@"offsetY"] = @(y); } rebuild:NO];
    _editingText = e; [self updateOffsetLabels];
}
- (void)resetOffset:(id)sender { [self change:^{ [self->_model removeObjectForKey:@"offsetX"]; [self->_model removeObjectForKey:@"offsetY"]; } rebuild:YES]; }
- (void)resetModel:(id)sender {
    if (!_original) return;
    [self change:^{ self->_model = bcdMutable(self->_original); self->_palette = [bcdPalette(self->_model) mutableCopy]; [self applyRowToModel:self->_row]; } rebuild:YES];
    [_draftTimer invalidate]; _draftTimer = nil;
    [BCTitleDesigner removeDraftFor:_path]; [_thumbs removeObjectForKey:_path];
    _dirty = NO; [self refresh]; [self reloadGallery];
}
- (void)modeChanged:(id)sender { _preview.mode = _mode.selectedSegment; [_preview restart]; }
- (void)backgroundChanged:(id)sender { _preview.background = _background.indexOfSelectedItem; _preview.needsDisplay = YES; }
- (void)playIn:(id)sender { [_preview playPhase:BCMotionIn]; }
- (void)playOut:(id)sender { [_preview playPhase:BCMotionOut]; }

#pragma mark Guardar y usar

// Ya no pregunta: guarda el borrador de la plantilla actual y deja seguir.
- (BOOL)confirmDiscard { [self stashDraft]; return YES; }
- (void)stashDraft {
    [_draftTimer invalidate]; _draftTimer = nil;
    if (!_path.length || !_model) return;
    if (!_dirty) return;
    NSDictionary *d = @{@"path": _path, @"model": _model, @"people": [self peopleDict], @"row": @(_row),
                        @"saved": @((long long)NSDate.date.timeIntervalSince1970)};
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (j) [j writeToFile:[BCTitleDesigner draftPathFor:_path] atomically:YES];
    [_thumbs removeObjectForKey:_path];
}
- (void)scheduleDraftSave {
    [_draftTimer invalidate]; __weak BCTitleDesigner *ws = self;
    _draftTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:NO block:^(NSTimer *t) { [ws stashDraft]; [ws reloadGallery]; }];
}
// Al abrir una plantilla desde la galería: si tiene borrador, aparece como la dejaste.
- (void)restoreDraft {
    NSDictionary *d = [BCTitleDesigner draftFor:_path]; if (!d) return;
    NSDictionary *people = [d[@"people"] isKindOfClass:NSDictionary.class] ? d[@"people"] : nil;
    _rows = [NSMutableArray array];
    for (NSArray *r in people[@"rows"]) if ([r isKindOfClass:NSArray.class]) [_rows addObject:[self row:r fromColumns:people[@"columns"]]];
    if (!_rows.count) [_rows addObject:[self currentValues]];
    _row = MAX(0, MIN([d[@"row"] integerValue], (NSInteger)_rows.count - 1));
    _model = bcdMutable(d[@"model"]); _palette = [bcdPalette(_model) mutableCopy]; _dirty = YES;
    [self rebuildEditor]; [self rebuildTable]; [self refresh]; [_preview restart];
    [self flash:BCTr(@"✎ Tus cambios en este rótulo · «Volver al original» para deshacerlos")];
}
- (NSString *)uniquePathFor:(NSString *)name {
    NSString *dir = [BCTitleDesigner userTemplatesDir];
    NSString *safe = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\"]] componentsJoinedByString:@"-"];
    safe = [safe stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; if (!safe.length) safe = BCTr(@"Rótulo");
    NSString *p = [dir stringByAppendingPathComponent:[safe stringByAppendingPathExtension:@"bctitle"]];
    for (int i = 2; [NSFileManager.defaultManager fileExistsAtPath:p]; i++)
        p = [dir stringByAppendingPathComponent:[[NSString stringWithFormat:@"%@ %d", safe, i] stringByAppendingPathExtension:@"bctitle"]];
    return p;
}
// Escribe el modelo en path. Las imágenes se copian junto al archivo para que la plantilla no dependa de dónde vino.
- (BOOL)writeTo:(NSString *)path {
    NSMutableDictionary *m = bcdMutable(_model); m[@"name"] = path.lastPathComponent.stringByDeletingPathExtension;
    if (_rows.count > 1) m[@"rows"] = [self peopleDict];
    NSString *assets = [path.stringByDeletingPathExtension stringByAppendingString:@" recursos"];
    NSFileManager *fm = NSFileManager.defaultManager; NSString *srcDir = _dir;
    bcdWalk(m[@"layers"], ^(NSMutableDictionary *d) {
        NSString *img = d[@"image"]; if (![img isKindOfClass:NSString.class] || !img.length) return;
        NSString *abs = img.isAbsolutePath ? img : [srcDir stringByAppendingPathComponent:img];
        if (![fm fileExistsAtPath:abs]) return;
        if ([abs.stringByDeletingLastPathComponent isEqual:assets]) { d[@"image"] = [assets.lastPathComponent stringByAppendingPathComponent:abs.lastPathComponent]; return; }
        [fm createDirectoryAtPath:assets withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *dst = [assets stringByAppendingPathComponent:abs.lastPathComponent];
        if (![fm fileExistsAtPath:dst]) [fm copyItemAtPath:abs toPath:dst error:nil];
        d[@"image"] = [assets.lastPathComponent stringByAppendingPathComponent:abs.lastPathComponent];
    });
    NSData *j = [NSJSONSerialization dataWithJSONObject:m options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    if (![j writeToFile:path atomically:YES]) { _status.stringValue = BCTr(@"No se pudo guardar el rótulo."); return NO; }
    [m removeObjectForKey:@"rows"]; _model = m; _model[@"name"] = m[@"name"]; _path = path; _dir = path.stringByDeletingLastPathComponent; _bundled = NO;
    [BCTitleDesigner removeDraftFor:path];
    _original = bcdMutable(_model); _dirty = NO; [_thumbs removeObjectForKey:path];
    _palette = [bcdPalette(_model) mutableCopy];
    [self rebuildEditor]; [self reloadGallery]; [self refresh];
    return YES;
}
- (NSString *)askName:(NSString *)suggestion {
    NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Guardar como plantilla propia"); a.informativeText = BCTr(@"Aparecerá en «Mis plantillas» del diseñador y del selector de entradas.");
    NSTextField *f = [NSTextField textFieldWithString:suggestion]; f.frame = NSMakeRect(0, 0, 300, 24); a.accessoryView = f;
    [a addButtonWithTitle:BCTr(@"Guardar")]; [a addButtonWithTitle:BCTr(@"Cancelar")]; a.window.initialFirstResponder = f;
    if ([a runModal] != NSAlertFirstButtonReturn) return nil;
    NSString *n = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    return n.length ? n : nil;
}
- (void)saveAs:(id)sender {
    NSString *base = _model[@"name"] ?: BCTr(@"Rótulo");
    NSString *n = [self askName:_bundled ? [base stringByAppendingString:BCTr(@" personalizado")] : base]; if (!n) return;
    NSString *p = [self uniquePathFor:n];
    if ([self writeTo:p]) _status.stringValue = [NSString stringWithFormat:BCTr(@"Guardado en Mis plantillas: %@"), p.lastPathComponent.stringByDeletingPathExtension];
}
// Archivo que usará la entrada: si es una plantilla incluida sin cambios, la propia; si no, una copia propia.
- (NSString *)fileForUse {
    if (!_dirty && [_path.pathExtension.lowercaseString isEqual:@"bctitle"]) return _path;
    if (!_bundled && [_path.pathExtension.lowercaseString isEqual:@"bctitle"]) return [self writeTo:_path] ? _path : nil;
    NSString *base = _model[@"name"] ?: BCTr(@"Rótulo");
    NSString *p = [self uniquePathFor:[base stringByAppendingString:BCTr(@" personalizado")]];
    return [self writeTo:p] ? p : nil;
}
- (NSString *)fieldsJSON {
    NSMutableDictionary *f = [NSMutableDictionary dictionary];
    for (NSDictionary *l in bcdTextLayers(_model)) if (!bcdDataLabel(l) && ![l[@"data"] isEqual:@"countdown"]) f[l[@"name"]] = bcdLayerText(l);
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:f options:0 error:nil] encoding:NSUTF8StringEncoding];
}
- (void)primary:(id)sender { [self useOnTable:NO]; }
- (void)addAsNew:(id)sender { [self useOnTable:YES]; }
- (void)useOnTable:(BOOL)forceNew {
    [self.window makeFirstResponder:nil];
    NSString *file = [self fileForUse]; if (!file) return;
    MREngine *e = MREngine.shared;
    NSDictionary *settings = @{@"bcMotion": file, @"bcMotionFields": [self fieldsJSON], @"bcMotionStamp": @((long long)(NSDate.date.timeIntervalSince1970 * 1000)),
                               @"bcMotionRows": bcdJSONString([self peopleDict]), @"bcMotionRow": @(_row)};
    NSString *people = _rows.count > 1 ? [NSString stringWithFormat:BCTr(@" · %lu personas"), (unsigned long)_rows.count] : @"";
    if (!forceNew && _input && [e.inputs containsObject:_input]) {
        [e updateInput:_input settings:settings];
        _rowsDirty = NO;
        [self flash:[NSString stringWithFormat:BCTr(@"✓ Aplicado a la entrada %ld%@"), (long)_input.number, people]];
    } else {
        NSString *title = _model[@"name"] ?: BCTr(@"Rótulo animado"); if ([_dir isEqual:[BCTitleDesigner bundledDir]]) title = BCTr(title.precomposedStringWithCanonicalMapping);
        MRInput *made = [e addInputKind:MRInputKindTitle title:title settings:settings];
        if (!made) { _status.stringValue = BCTr(@"No se pudo crear la entrada."); return; }
        [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        // A partir de aquí el botón aplica a esa entrada: pulsarlo otra vez no crea duplicados.
        _input = made; _addedHere = YES; _rowsDirty = NO;
        [self flash:[NSString stringWithFormat:BCTr(@"✓ Agregado como entrada %ld%@"), (long)made.number, people]];
    }
    [self rebuildEditor]; [self refresh];
}
// Confirmación visible: cartel verde sobre el previo, botón y barra de estado.
- (void)flash:(NSString *)text {
    _badge.stringValue = text; _badge.hidden = NO; _badge.alphaValue = 1;
    NSInteger token = ++_badgeToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != self->_badgeToken) return;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = .4; self->_badge.animator.alphaValue = 0; }
                            completionHandler:^{ if (token == self->_badgeToken) self->_badge.hidden = YES; }];
    });
    dispatch_async(dispatch_get_main_queue(), ^{ self->_status.stringValue = [text substringFromIndex:2]; });
}

#pragma mark Abrir

- (void)present {
    if (!self.window.isVisible) [self.window center];
    [self showWindow:nil]; [self.window makeKeyAndOrderFront:nil];
}
- (void)showGallerySection:(NSString *)section {
    // Las plantillas propias pueden haberse regenerado: miniaturas nuevas.
    for (NSString *k in _thumbs.allKeys) if ([k hasPrefix:BCTitleDesigner.userTemplatesDir]) [_thumbs removeObjectForKey:k];
    [self showGallery];
    if (section && [_filter itemWithTitle:BCTr(section)]) { [_filter selectItemWithTitle:BCTr(section)]; [self filterChanged:nil]; }
    NSUInteger first = [_templates indexOfObjectPassingTest:^BOOL(NSDictionary *t, NSUInteger i, BOOL *stop) { return [t[@"section"] hasPrefix:section]; }];
    if (first != NSNotFound && !_dirty) [self loadFile:_templates[first][@"path"] fields:nil];
}
- (void)openBrandKit:(id)sender { [BCBrandKitWindow.shared show]; }
- (void)applyBrand:(id)sender {
    NSDictionary *kit = BCBrandKit.activeKit;
    if (!kit) {
        NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Todavía no tienes un kit de marca");
        a.informativeText = BCTr(@"Crea uno con tus colores, tipografías y logotipos, y este botón vestirá cualquier rótulo con tu marca.");
        [a addButtonWithTitle:BCTr(@"Crear mi kit de marca")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
        if ([a runModal] == NSAlertFirstButtonReturn) [BCBrandKitWindow.shared show];
        return;
    }
    if (!_model) return;
    [self change:^{
        self->_model = [BCBrandKit applyKit:kit toTitleModel:self->_model];
        self->_palette = [bcdPalette(self->_model) mutableCopy];
    } rebuild:YES];
    [self flash:[NSString stringWithFormat:BCTr(@"🎨 Marca «%@» aplicada"), kit[@"name"]]];
}
// Tres versiones del rótulo con la marca: fondo claro, fondo del color de marca y fondo oscuro.
- (NSArray<NSDictionary *> *)variantKitsFrom:(NSDictionary *)kit {
    NSString *P = [BCBrandKit kitColor:kit key:@"primary"], *S = [BCBrandKit kitColor:kit key:@"secondary"], *A = [BCBrandKit kitColor:kit key:@"accent"];
    NSString *(^darkest)(NSArray *) = ^NSString *(NSArray *cs) { NSString *best = cs.firstObject; for (NSString *c in cs) if (BCColorLuminance(c) < BCColorLuminance(best)) best = c; return best; };
    NSMutableArray *out = [NSMutableArray array];
    NSMutableDictionary *(^with)(NSDictionary *) = ^NSMutableDictionary *(NSDictionary *colors) {
        NSMutableDictionary *k = [kit mutableCopy]; NSMutableDictionary *c = [kit[@"colors"] isKindOfClass:NSDictionary.class] ? [kit[@"colors"] mutableCopy] : [NSMutableDictionary dictionary];
        [c addEntriesFromDictionary:colors]; k[@"colors"] = c; return k;
    };
    // Claro: placas blancas, texto oscuro, el color de marca como protagonista.
    [out addObject:@{@"name": BCTr(@"Fondo claro"), @"kit": with(@{@"background": @"#FFFFFF", @"surface": @"#FFFFFF", @"text": @"#111111"})}];
    // Color de marca: la placa es el primario; los detalles pasan al color más oscuro de la marca (o negro).
    NSString *onP = BCColorContrast(P, @"#111111") >= BCColorContrast(P, @"#FFFFFF") ? @"#111111" : @"#FFFFFF";
    NSString *detail = BCColorContrast(P, darkest(@[S, A, @"#111111"])) >= 3 ? darkest(@[S, A, @"#111111"]) : onP;
    [out addObject:@{@"name": BCTr(@"Color de marca"), @"kit": with(@{@"background": P, @"surface": P, @"text": onP, @"primary": detail, @"accent": A, @"secondary": S})}];
    // Oscuro: placas casi negras, texto blanco.
    [out addObject:@{@"name": BCTr(@"Fondo oscuro"), @"kit": with(@{@"background": @"#0B0B0D", @"surface": @"#16171A", @"text": @"#FFFFFF"})}];
    return out;
}
- (void)brandVariants:(id)sender {
    NSDictionary *kit = BCBrandKit.activeKit;
    if (!kit) { [self applyBrand:sender]; return; }
    if (!_model) return;
    NSArray *vk = [self variantKitsFrom:kit]; NSMutableArray *models = [NSMutableArray array];
    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 3 * 300 + 2 * 12, 200)];
    for (NSUInteger i = 0; i < vk.count; i++) {
        NSMutableDictionary *m = [BCBrandKit applyKit:vk[i][@"kit"] toTitleModel:_model]; [models addObject:m];
        BCMotionTitle *t = [[BCMotionTitle alloc] initWithModel:m baseDir:_dir ?: NSTemporaryDirectory()];
        CGImageRef frame = [t copyFrameAt:0 phase:BCMotionShown clock:12];
        NSImage *img = [NSImage imageWithSize:NSMakeSize(300, 169) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [[NSColor colorWithSRGBRed:.42 green:.45 blue:.5 alpha:1] setFill]; NSRectFill(r);   // gris medio: se ven claros y oscuros
            if (frame) CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, NSRectToCGRect(r), frame);
            return YES;
        }];
        [img lockFocus]; [img unlockFocus]; if (frame) CGImageRelease(frame);
        NSButton *b = [[NSButton alloc] initWithFrame:NSMakeRect(i * 312, 26, 300, 169)];
        b.bordered = NO; b.image = img; b.imageScaling = NSImageScaleProportionallyUpOrDown; b.tag = (NSInteger)i;
        b.target = self; b.action = @selector(variantPicked:);
        b.title = @""; b.imagePosition = NSImageOnly; [b setAccessibilityLabel:vk[i][@"name"]];
        b.wantsLayer = YES; b.layer.cornerRadius = 6; b.layer.masksToBounds = YES; b.layer.borderWidth = 1; b.layer.borderColor = [NSColor colorWithWhite:1 alpha:.2].CGColor;
        [box addSubview:b];
        NSTextField *l = [NSTextField labelWithString:vk[i][@"name"]]; l.alignment = NSTextAlignmentCenter; l.frame = NSMakeRect(i * 312, 2, 300, 18); [box addSubview:l];
    }
    _variantModels = models;
    NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Elige la versión que más te guste");
    a.informativeText = BCTr(@"Haz clic en una para aplicarla. Puedes volver atrás con Comando+Z o con «Volver al original».");
    a.accessoryView = box; [a addButtonWithTitle:BCTr(@"Cancelar")];
    _variantAlert = a;
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { self->_variantAlert = nil; self->_variantModels = nil; }];
}
- (void)variantPicked:(NSButton *)b {
    NSArray *models = _variantModels; if (b.tag < 0 || b.tag >= (NSInteger)models.count) return;
    NSDictionary *m = models[b.tag];
    if (_variantAlert) [self.window endSheet:_variantAlert.window];
    [self change:^{ self->_model = bcdMutable(m); self->_palette = [bcdPalette(self->_model) mutableCopy]; } rebuild:YES];
    [self flash:BCTr(@"🎨 Versión aplicada")];
}
// Prueba automática (BC_DEBUG_OPEN=titlerdrafts): borradores al cambiar de plantilla, volver al original y 3 versiones.
- (void)debugDraftSelfTest:(NSString *)outDir {
    NSMutableArray *log = [NSMutableArray array]; BOOL ok = YES;
    [self showGallery];
    if (_templates.count < 2) { NSLog(@"[titler-test] FALLO: menos de 2 plantillas"); return; }
    NSString *p0 = _templates[0][@"path"], *p1 = _templates[1][@"path"];
    [BCTitleDesigner removeDraftFor:p0]; [BCTitleDesigner removeDraftFor:p1];
    NSButton *b0 = [NSButton new]; b0.tag = 0; NSButton *b1 = [NSButton new]; b1.tag = 1;
    [self pickTemplate:b0];
    NSMutableDictionary *l = bcdTextLayers(_model).firstObject;
    [self change:^{ bcdSetLayerText(l, @"PRUEBA BORRADOR"); } rebuild:YES];
    [self pickTemplate:b1];   // antes salía «Hay cambios sin guardar»; ahora guarda y sigue
    BOOL saved = [BCTitleDesigner draftFor:p0] != nil; ok &= saved; [log addObject:[NSString stringWithFormat:@"borrador guardado al cambiar: %@", saved ? @"sí" : @"NO"]];
    BOOL switched = [_path isEqual:p1]; ok &= switched; [log addObject:[NSString stringWithFormat:@"cambió de plantilla sin preguntar: %@", switched ? @"sí" : @"NO"]];
    [self pickTemplate:b0];
    NSString *txt = [bcdTextLayers(_model).firstObject[@"text"] description] ?: @"";
    BOOL back = [[NSJSONSerialization dataWithJSONObject:_model options:0 error:nil].description length] > 0 && [[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:_model options:0 error:nil] encoding:NSUTF8StringEncoding] containsString:@"PRUEBA BORRADOR"];
    ok &= back; [log addObject:[NSString stringWithFormat:BCTr(@"al volver aparece como lo dejé: %@ (%@)"), back ? @"sí" : @"NO", txt]];
    [self resetModel:nil];
    BOOL reverted = [BCTitleDesigner draftFor:p0] == nil && ![[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:_model options:0 error:nil] encoding:NSUTF8StringEncoding] containsString:@"PRUEBA BORRADOR"];
    ok &= reverted; [log addObject:[NSString stringWithFormat:@"volver al original borra el borrador: %@", reverted ? @"sí" : @"NO"]];
    NSDictionary *kit = BCBrandKit.activeKit ?: [BCBrandKit newKitNamed:@"Prueba"];
    NSArray *vk = [self variantKitsFrom:kit]; NSInteger i = 0; NSMutableSet *distinct = [NSMutableSet set];
    for (NSDictionary *v in vk) {
        NSMutableDictionary *m = [BCBrandKit applyKit:v[@"kit"] toTitleModel:_model];
        [distinct addObject:[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:m options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding]];
        BCMotionTitle *t = [[BCMotionTitle alloc] initWithModel:m baseDir:_dir ?: NSTemporaryDirectory()];
        CGImageRef f = [t copyFrameAt:0 phase:BCMotionShown clock:12];
        if (f && outDir) { NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:f];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:[NSString stringWithFormat:@"version-%ld.png", (long)++i]] atomically:YES]; }
        if (f) CGImageRelease(f);
    }
    BOOL three = distinct.count == 3; ok &= three; [log addObject:[NSString stringWithFormat:@"3 versiones distintas: %@", three ? @"sí" : @"NO"]];
    NSLog(@"[titler-test] %@ · %@", ok ? @"TODO OK" : @"FALLO", [log componentsJoinedByString:@" · "]);
}
- (void)showGallery {
    if (self.window.isVisible && _dirty && ![self confirmDiscard]) { [self present]; return; }
    _input = nil; _addedHere = NO; [self loadFirst]; [self present];
}
- (void)editInput:(MRInput *)input {
    if (self.window.isVisible && _dirty && ![self confirmDiscard]) { [self present]; return; }
    NSDictionary *s = input.settingsSnapshot; NSString *path = s[@"bcMotion"];
    NSDictionary *fields = nil; NSString *fj = s[@"bcMotionFields"];
    if ([fj isKindOfClass:NSString.class] && fj.length) fields = [NSJSONSerialization JSONObjectWithData:[fj dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    _input = input; _addedHere = NO;
    if (![path isKindOfClass:NSString.class] || ![self loadFile:path fields:[fields isKindOfClass:NSDictionary.class] ? fields : nil
                                                             people:[BCTitleDesigner peopleForInput:input] row:[BCTitleDesigner rowIndexForInput:input]]) { [self loadFirst]; }
    [self present];
}
- (void)windowWillClose:(NSNotification *)n { if (!_input) [self stashDraft]; [_preview stop]; }
- (BOOL)windowShouldClose:(NSWindow *)w { return !_dirty || [self confirmDiscard] ? (_dirty = NO, YES) : NO; }
@end
