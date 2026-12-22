#import "BCLanguage.h"
#import "Theme.h"
#import "BrandKitWindow.h"
#import "BrandKit.h"
#import "ColorWell.h"
#import "TitleDesigner.h"
#import "BrandDesigns.h"
#import "BrandExtract.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface BCBKFlip : NSView @end
@implementation BCBKFlip - (BOOL)isFlipped { return YES; } @end

static NSTextField *label(NSString *s, CGFloat size, BOOL bold) {
    NSTextField *t = [NSTextField labelWithString:s ?: @""];
    t.font = bold ? [NSFont systemFontOfSize:size weight:NSFontWeightSemibold] : [NSFont systemFontOfSize:size];
    return t;
}
static NSString *S(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }

#pragma mark - Casilla de logotipo (arrastrar y soltar o clic para elegir)

@interface BCLogoWell : NSView
@property (nonatomic, copy) NSString *slot, *title, *hint;
@property (nonatomic, copy, nullable) NSString *path;
@property (nonatomic) BOOL darkBackdrop;
@property (nonatomic, copy) void (^onFile)(NSString *_Nullable path);
@end
@implementation BCLogoWell { BOOL _hot; NSImage *_img; }
- (instancetype)initWithFrame:(NSRect)r {
    if ((self = [super initWithFrame:r])) [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)setPath:(NSString *)path {
    _path = [path copy]; _img = path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
    self.toolTip = path ? BCTr(@"Clic para cambiarlo · clic derecho para quitarlo") : BCTr(@"Arrastra aquí el logotipo (PNG, SVG, PDF, JPG) o haz clic para elegirlo");
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSRect box = NSMakeRect(0, 0, self.bounds.size.width, self.bounds.size.height - 18);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1) xRadius:10 yRadius:10];
    [(self.darkBackdrop ? [NSColor colorWithSRGBRed:.10 green:.11 blue:.14 alpha:1] : [NSColor colorWithSRGBRed:.94 green:.95 blue:.97 alpha:1]) setFill]; [p fill];
    if (_img) {
        NSRect inner = NSInsetRect(box, 14, 12);
        CGFloat k = MIN(inner.size.width / _img.size.width, inner.size.height / _img.size.height);
        NSSize s = NSMakeSize(_img.size.width * k, _img.size.height * k);
        [_img drawInRect:NSMakeRect(NSMidX(inner) - s.width / 2, NSMidY(inner) - s.height / 2, s.width, s.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    } else {
        NSDictionary *a = @{NSFontAttributeName:[NSFont systemFontOfSize:11], NSForegroundColorAttributeName:self.darkBackdrop ? [NSColor colorWithWhite:1 alpha:.45] : [NSColor colorWithWhite:0 alpha:.4]};
        NSString *t = BCTr(@"Arrastra o haz clic");
        NSSize ts = [t sizeWithAttributes:a];
        [t drawAtPoint:NSMakePoint(NSMidX(box) - ts.width / 2, NSMidY(box) - ts.height / 2) withAttributes:a];
    }
    p.lineWidth = _hot ? 2.5 : 1;
    if (!_img) { CGFloat dash[2] = {5, 4}; [p setLineDash:dash count:2 phase:0]; }
    [(_hot ? NSColor.controlAccentColor : [NSColor colorWithWhite:.5 alpha:.5]) setStroke]; [p stroke];
    NSDictionary *ta = @{NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightMedium], NSForegroundColorAttributeName:NSColor.secondaryLabelColor};
    [self.title drawAtPoint:NSMakePoint(2, self.bounds.size.height - 15) withAttributes:ta];
}
- (NSString *)fileFrom:(id<NSDraggingInfo>)info {
    NSArray *urls = [info.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    NSURL *u = urls.firstObject; if (!u) return nil;
    return [[NSImage alloc] initWithContentsOfURL:u] ? u.path : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { _hot = [self fileFrom:info] != nil; self.needsDisplay = YES; return _hot ? NSDragOperationCopy : NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info { _hot = NO; self.needsDisplay = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    _hot = NO; self.needsDisplay = YES;
    NSString *f = [self fileFrom:info]; if (!f) return NO;
    if (self.onFile) self.onFile(f);
    return YES;
}
- (void)mouseDown:(NSEvent *)e {
    NSOpenPanel *p = NSOpenPanel.openPanel;
    p.allowedContentTypes = @[UTTypeImage, UTTypePDF];
    p.message = [NSString stringWithFormat:BCTr(@"Elige el logotipo: %@"), self.title];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK && self.onFile) self.onFile(p.URL.path);
    }];
}
- (NSMenu *)menuForEvent:(NSEvent *)e {
    if (!self.path) return nil;
    NSMenu *m = [NSMenu new];
    NSMenuItem *rm = [m addItemWithTitle:BCTr(@"Quitar este logotipo") action:@selector(removeLogo:) keyEquivalent:@""]; rm.target = self;
    NSMenuItem *rv = [m addItemWithTitle:BCTr(@"Mostrar en el Finder") action:@selector(reveal:) keyEquivalent:@""]; rv.target = self;
    return m;
}
- (void)removeLogo:(id)s { if (self.onFile) self.onFile(nil); }
- (void)reveal:(id)s { if (self.path) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:self.path]]]; }
@end

#pragma mark - Hoja de marca (vista previa en vivo)

@interface BCBrandSheet : NSView
@property (nonatomic, strong, nullable) NSDictionary *kit;
@end
@implementation BCBrandSheet
- (BOOL)isFlipped { return YES; }
static NSFont *fontNamed(NSString *family, CGFloat size, BOOL bold) {
    NSFont *f = [NSFontManager.sharedFontManager fontWithFamily:family ?: @"Avenir Next" traits:bold ? NSBoldFontMask : 0 weight:bold ? 9 : 5 size:size];
    return f ?: [NSFont systemFontOfSize:size weight:bold ? NSFontWeightBold : NSFontWeightRegular];
}
static void drawText(NSString *s, NSRect r, NSFont *f, NSColor *c, NSTextAlignment align) {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = align; ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *a = @{NSFontAttributeName:f, NSForegroundColorAttributeName:c, NSParagraphStyleAttributeName:ps};
    CGFloat h = [s sizeWithAttributes:a].height;
    [s drawInRect:NSMakeRect(r.origin.x, NSMidY(r) - h / 2, r.size.width, h + 2) withAttributes:a];
}
static void drawImageFit(NSImage *img, NSRect r) {
    if (!img || img.size.width < 1) return;
    CGFloat k = MIN(r.size.width / img.size.width, r.size.height / img.size.height);
    NSSize s = NSMakeSize(img.size.width * k, img.size.height * k);
    [img drawInRect:NSMakeRect(NSMidX(r) - s.width / 2, NSMidY(r) - s.height / 2, s.width, s.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
- (void)drawRect:(NSRect)dirty {
    NSDictionary *k = self.kit; if (!k) return;
    NSColor *(^C)(NSString *) = ^NSColor *(NSString *key) { return [BCBrandKit color:[BCBrandKit kitColor:k key:key] fallback:NSColor.grayColor]; };
    NSColor *(^on)(NSString *) = ^NSColor *(NSString *key) { return [BCBrandKit color:[BCBrandKit readableTextOn:[BCBrandKit kitColor:k key:key] kit:k] fallback:NSColor.whiteColor]; };
    NSString *hf = k[@"fonts"][@"heading"], *bf = k[@"fonts"][@"body"];
    NSString *corners = k[@"style"][@"corners"]; CGFloat rad = [corners isEqual:@"rectas"] ? 0 : [corners isEqual:@"redondas"] ? 14 : 6;
    CGFloat W = self.bounds.size.width, pad = 18, y = 0;
    NSString *brand = [S(k[@"info"][@"brand"]) length] ? k[@"info"][@"brand"] : k[@"name"];

    // 1 · Pantalla de muestra 16:9 (fondo de marca, logotipo, inferior y mosca)
    CGFloat sw = W, sh = round(W * 9 / 16);
    NSRect screen = NSMakeRect(0, y, sw, sh);
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:screen xRadius:12 yRadius:12];
    [NSGraphicsContext saveGraphicsState]; [clip addClip];
    NSColor *bg = C(@"background"), *primary = C(@"primary"), *accent = C(@"accent"), *secondary = C(@"secondary"), *surface = C(@"surface");
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:bg, 0.0, [bg blendedColorWithFraction:.28 ofColor:primary], 0.55, [bg blendedColorWithFraction:.35 ofColor:secondary], 1.0, nil];
    [g drawInRect:screen angle:-35];
    NSGradient *glowA = [[NSGradient alloc] initWithStartingColor:[primary colorWithAlphaComponent:.45] endingColor:[primary colorWithAlphaComponent:0]];
    [glowA drawFromCenter:NSMakePoint(sw * .12, sh * .05) radius:0 toCenter:NSMakePoint(sw * .12, sh * .05) radius:sw * .45 options:0];
    NSGradient *glowB = [[NSGradient alloc] initWithStartingColor:[accent colorWithAlphaComponent:.28] endingColor:[accent colorWithAlphaComponent:0]];
    [glowB drawFromCenter:NSMakePoint(sw * .9, sh * .95) radius:0 toCenter:NSMakePoint(sw * .9, sh * .95) radius:sw * .5 options:0];
    BOOL dark = [bg colorUsingColorSpace:NSColorSpace.sRGBColorSpace].brightnessComponent < .5;
    NSString *logo = [BCBrandKit logoForDarkBackground:dark kit:k];
    NSImage *logoImg = logo ? [[NSImage alloc] initWithContentsOfFile:logo] : nil;
    if (logoImg) drawImageFit(logoImg, NSMakeRect(sw * .3, sh * .12, sw * .4, sh * .2));
    else drawText(brand.uppercaseString, NSMakeRect(0, sh * .12, sw, sh * .2), fontNamed(hf, 26, YES), on(@"background"), NSTextAlignmentCenter);
    drawText(@"Empezamos en breve", NSMakeRect(0, sh * .34, sw, sh * .14), fontNamed(hf, 30, YES), on(@"background"), NSTextAlignmentCenter);
    if ([S(k[@"info"][@"slogan"]) length]) drawText(k[@"info"][@"slogan"], NSMakeRect(sw * .1, sh * .48, sw * .8, sh * .07), fontNamed(bf, 13, NO), [on(@"background") colorWithAlphaComponent:.7], NSTextAlignmentCenter);
    // Inferior
    CGFloat lx = sw * .06, ly = sh * .66, lw = sw * .56, lh = sh * .11;
    [accent setFill]; NSRectFill(NSMakeRect(lx, ly, 5, lh + sh * .065));
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(lx + 5, ly, lw, lh) xRadius:rad yRadius:rad];
    if ([k[@"style"][@"shadow"] boolValue]) { NSShadow *sd = [NSShadow new]; sd.shadowBlurRadius = 8; sd.shadowOffset = NSMakeSize(0, -3); sd.shadowColor = [NSColor colorWithWhite:0 alpha:.4]; [NSGraphicsContext saveGraphicsState]; [sd set]; [primary setFill]; [plate fill]; [NSGraphicsContext restoreGraphicsState]; }
    [primary setFill]; [plate fill];
    drawText(@"Nombre Apellido", NSMakeRect(lx + 18, ly, lw - 24, lh), fontNamed(hf, 17, YES), on(@"primary"), NSTextAlignmentLeft);
    NSBezierPath *sub = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(lx + 5, ly + lh, lw * .72, sh * .065) xRadius:rad yRadius:rad];
    [surface setFill]; [sub fill];
    drawText(@"Cargo o tema", NSMakeRect(lx + 18, ly + lh, lw * .7, sh * .065), fontNamed(bf, 11, NO), on(@"surface"), NSTextAlignmentLeft);
    // Mosca
    NSBezierPath *live = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(14, 12, 86, 22) xRadius:11 yRadius:11];
    [accent setFill]; [live fill];
    [on(@"accent") setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(23, 19, 8, 8)] fill];
    drawText(@"EN DIRECTO", NSMakeRect(35, 12, 62, 22), fontNamed(hf, 9, YES), on(@"accent"), NSTextAlignmentLeft);
    NSImage *corner = logo ? logoImg : nil;
    if (corner) drawImageFit(corner, NSMakeRect(sw - 92, 10, 80, 28));
    // Ticker
    [[bg colorWithAlphaComponent:.94] setFill]; NSRectFillUsingOperation(NSMakeRect(0, sh - 20, sw, 20), NSCompositingOperationSourceOver);
    [accent setFill]; NSRectFill(NSMakeRect(0, sh - 20, sw, 1.5));
    [primary setFill]; NSRectFill(NSMakeRect(0, sh - 18.5, sw * .18, 18.5));
    drawText(brand.uppercaseString, NSMakeRect(0, sh - 18.5, sw * .18, 18.5), fontNamed(hf, 8.5, YES), on(@"primary"), NSTextAlignmentCenter);
    NSMutableArray *tick = [NSMutableArray array]; for (NSString *key in @[@"web", @"social", @"hashtag"]) if ([S(k[@"info"][key]) length]) [tick addObject:k[@"info"][key]];
    drawText(tick.count ? [tick componentsJoinedByString:@"   •   "] : BCTr(@"Noticias que pasan por la franja inferior"), NSMakeRect(sw * .2, sh - 18.5, sw * .78, 18.5), fontNamed(bf, 9, NO), on(@"background"), NSTextAlignmentLeft);
    [NSGraphicsContext restoreGraphicsState];
    y += sh + pad;

    // 2 · Paleta
    drawText(BCTr(@"PALETA"), NSMakeRect(0, y, W, 14), [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold], NSColor.secondaryLabelColor, NSTextAlignmentLeft); y += 20;
    NSArray *keys = @[@"primary", @"secondary", @"accent", @"background", @"surface", @"text"];
    NSArray *names = @[BCTr(@"Primario"), BCTr(@"Secundario"), BCTr(@"Acento"), BCTr(@"Fondo"), BCTr(@"Superficie"), BCTr(@"Texto")];
    CGFloat cw = (W - 5 * 8) / 6;
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSRect r = NSMakeRect(i * (cw + 8), y, cw, 54);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
        [C(keys[i]) setFill]; [p fill];
        [[NSColor colorWithWhite:.5 alpha:.35] setStroke]; p.lineWidth = .5; [p stroke];
        drawText([BCBrandKit kitColor:k key:keys[i]], NSMakeRect(r.origin.x, r.origin.y + 34, cw, 16), [NSFont monospacedSystemFontOfSize:9 weight:NSFontWeightMedium], on(keys[i]), NSTextAlignmentCenter);
        drawText(names[i], NSMakeRect(r.origin.x, y + 58, cw, 14), [NSFont systemFontOfSize:10], NSColor.secondaryLabelColor, NSTextAlignmentCenter);
    }
    y += 84;

    // 3 · Tipografías
    drawText(BCTr(@"TIPOGRAFÍAS"), NSMakeRect(0, y, W, 14), [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold], NSColor.secondaryLabelColor, NSTextAlignmentLeft); y += 18;
    drawText(@"Aa", NSMakeRect(0, y, 70, 56), fontNamed(hf, 44, YES), NSColor.labelColor, NSTextAlignmentLeft);
    drawText([NSString stringWithFormat:BCTr(@"Títulos · %@"), hf], NSMakeRect(76, y + 4, W - 76, 20), fontNamed(hf, 16, YES), NSColor.labelColor, NSTextAlignmentLeft);
    drawText(@"ABCDEFGHIJKLMNÑOPQRSTUVWXYZ 0123456789", NSMakeRect(76, y + 28, W - 76, 18), fontNamed(hf, 12, NO), NSColor.secondaryLabelColor, NSTextAlignmentLeft);
    y += 62;
    drawText(@"Aa", NSMakeRect(0, y, 70, 50), fontNamed(bf, 40, NO), NSColor.labelColor, NSTextAlignmentLeft);
    drawText([NSString stringWithFormat:BCTr(@"Texto · %@"), bf], NSMakeRect(76, y + 2, W - 76, 20), fontNamed(bf, 15, NO), NSColor.labelColor, NSTextAlignmentLeft);
    drawText(BCTr(@"El texto de los rótulos, cargos, redes y noticias."), NSMakeRect(76, y + 26, W - 76, 18), fontNamed(bf, 12, NO), NSColor.secondaryLabelColor, NSTextAlignmentLeft);
}
@end

#pragma mark - Ventana

@implementation BCBrandKitWindow {
    NSArray<NSDictionary *> *_kits; NSMutableDictionary *_kit;
    NSTableView *_list; NSButton *_useButton, *_templatesButton; NSTextField *_status, *_activeBadge;
    NSTextField *_name, *_brand, *_slogan, *_web, *_social, *_hashtag;
    NSMutableDictionary<NSString *, BCColorWell *> *_wells; NSMutableDictionary<NSString *, NSTextField *> *_hex;
    NSPopUpButton *_headFont, *_bodyFont; NSSegmentedControl *_corners, *_motion; NSButton *_shadow;
    NSMutableDictionary<NSString *, BCLogoWell *> *_logos;
    BCBrandSheet *_sheet; NSView *_form; NSView *_empty;
    BOOL _loading, _dirty; NSButton *_saveButton, *_harmonyButton; NSTextField *_saveState, *_review; NSDictionary *_beforeHarmony; id _keyMonitor;
}

+ (instancetype)shared { static BCBrandKitWindow *s; if (!s) s = [BCBrandKitWindow new]; return s; }

- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 800)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                                                backing:NSBackingStoreBuffered defer:NO];
    w.title = BCTr(@"Kit de marca"); w.titlebarAppearsTransparent = YES; w.minSize = NSMakeSize(1100, 700);
    w.releasedWhenClosed = NO; w.frameAutosaveName = @"BCBrandKitWindow";
    if ((self = [super initWithWindow:w])) {
        w.delegate = self; [self build];
        __weak typeof(self) ws = self;
        _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            BCBrandKitWindow *s = ws;
            if (s && e.window == s.window && (e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand
                && [e.charactersIgnoringModifiers.lowercaseString isEqual:@"s"]) { [s save:nil]; return nil; }
            return e;
        }];
        // Al salir de la app no se pierde nada: lo pendiente se guarda.
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) { [ws flushSave]; }];
    }
    return self;
}

- (void)show {
    [self reloadKits:[BCBrandKit activeKitId]];
    if (!self.window.isVisible) [self.window center];
    [self showWindow:nil]; [self.window makeKeyAndOrderFront:nil];
}
- (void)selectKitId:(NSString *)kitId { [self reloadKits:kitId]; }

#pragma mark Construcción

- (NSView *)section:(NSString *)title subtitle:(NSString *)sub in:(NSView *)parent y:(CGFloat *)y width:(CGFloat)w {
    NSTextField *h = label(title, 13, YES); h.frame = NSMakeRect(0, *y, w, 18); [parent addSubview:h]; *y += 20;
    if (sub.length) { NSTextField *s = label(sub, 11, NO); s.textColor = NSColor.secondaryLabelColor; s.frame = NSMakeRect(0, *y, w, 15); [parent addSubview:s]; *y += 20; }
    return h;
}
- (NSTextField *)field:(NSString *)caption placeholder:(NSString *)ph in:(NSView *)parent x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w {
    NSTextField *c = label(caption, 11, NO); c.textColor = NSColor.secondaryLabelColor; c.frame = NSMakeRect(x, y, w, 14); [parent addSubview:c];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y + 16, w, 24)];
    f.placeholderString = ph; f.delegate = self; f.bezelStyle = NSTextFieldRoundedBezel; [parent addSubview:f];
    return f;
}

- (void)build {
    NSView *root = self.window.contentView;
    NSVisualEffectView *side = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, 230, root.bounds.size.height)];
    side.material = NSVisualEffectMaterialSidebar; side.blendingMode = NSVisualEffectBlendingModeBehindWindow; side.autoresizingMask = NSViewHeightSizable;
    [root addSubview:side];
    NSTextField *st = label(BCTr(@"Kits de marca"), 15, YES); st.frame = NSMakeRect(18, root.bounds.size.height - 62, 200, 20); st.autoresizingMask = NSViewMinYMargin; [side addSubview:st];
    NSTextField *ss = label(BCTr(@"La marca activa viste rótulos,\ncomposiciones y gráficos de la IA."), 11, NO);
    ss.textColor = NSColor.secondaryLabelColor; ss.frame = NSMakeRect(18, root.bounds.size.height - 98, 200, 32); ss.autoresizingMask = NSViewMinYMargin; [side addSubview:ss];

    NSScrollView *ls = [[NSScrollView alloc] initWithFrame:NSMakeRect(10, 86, 210, root.bounds.size.height - 196)];
    ls.autoresizingMask = NSViewHeightSizable; ls.drawsBackground = NO; ls.hasVerticalScroller = YES;
    _list = [[NSTableView alloc] initWithFrame:ls.bounds];
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"kit"]; col.width = 200; [_list addTableColumn:col];
    _list.headerView = nil; _list.rowHeight = 46; _list.dataSource = self; _list.delegate = self; _list.backgroundColor = NSColor.clearColor;
    _list.style = NSTableViewStyleSourceList;
    ls.documentView = _list; [side addSubview:ls];

    NSSegmentedControl *pm = [NSSegmentedControl segmentedControlWithImages:@[[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:BCTr(@"Nuevo kit")],
                                                                              [NSImage imageWithSystemSymbolName:@"minus" accessibilityDescription:BCTr(@"Borrar kit")],
                                                                              [NSImage imageWithSystemSymbolName:@"plus.square.on.square" accessibilityDescription:BCTr(@"Duplicar")]]
                                                             trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(listButtons:)];
    pm.frame = NSMakeRect(14, 50, 120, 26); [pm setToolTip:BCTr(@"Nuevo kit") forSegment:0]; [pm setToolTip:BCTr(@"Mover a la Papelera") forSegment:1]; [pm setToolTip:BCTr(@"Duplicar") forSegment:2];
    [side addSubview:pm];
    NSButton *imp = [NSButton buttonWithTitle:BCTr(@"Importar…") target:self action:@selector(importKit:)]; imp.frame = NSMakeRect(10, 14, 104, 30); [side addSubview:imp];
    NSButton *exp = [NSButton buttonWithTitle:BCTr(@"Exportar…") target:self action:@selector(exportKit:)]; exp.frame = NSMakeRect(116, 14, 104, 30); [side addSubview:exp];

    // Formulario (con desplazamiento)
    CGFloat fx = 250, fw = 470;
    NSScrollView *fs = [[NSScrollView alloc] initWithFrame:NSMakeRect(fx, 0, fw + 30, root.bounds.size.height - 34)];
    fs.autoresizingMask = NSViewHeightSizable; fs.drawsBackground = NO; fs.hasVerticalScroller = YES; fs.autohidesScrollers = YES;
    BCBKFlip *form = [[BCBKFlip alloc] initWithFrame:NSMakeRect(0, 0, fw + 14, 1200)]; _form = form;
    CGFloat y = 18, half = (fw - 14) / 2;

    NSButton *fromSource = [NSButton buttonWithTitle:BCTr(@"✨ Crear una marca desde un PDF, una web o una imagen…") target:self action:@selector(createFromSource:)];
    fromSource.frame = NSMakeRect(-4, y - 6, fw + 8, 32);
    fromSource.toolTip = BCTr(@"Brand Book en PDF, captura, logotipo o la dirección de tu web o landing: saca colores, tipografías, logotipo y textos y crea un kit nuevo");
    [form addSubview:fromSource]; y += 40;
    [self section:BCTr(@"Identidad") subtitle:BCTr(@"Lo que aparece en rótulos, cartelas y tickers.") in:form y:&y width:fw];
    _name = [self field:BCTr(@"Nombre del kit") placeholder:BCTr(@"Mi marca") in:form x:0 y:y w:half];
    _brand = [self field:BCTr(@"Marca o programa") placeholder:BCTr(@"Nombre que se ve en pantalla") in:form x:half + 14 y:y w:half]; y += 50;
    _slogan = [self field:BCTr(@"Eslogan") placeholder:BCTr(@"Una frase corta que os defina") in:form x:0 y:y w:fw]; y += 50;
    _web = [self field:@"Web" placeholder:BCTr(@"tuweb.com") in:form x:0 y:y w:(fw - 28) / 3];
    _social = [self field:BCTr(@"Redes") placeholder:BCTr(@"@tucanal") in:form x:(fw - 28) / 3 + 14 y:y w:(fw - 28) / 3];
    _hashtag = [self field:@"Hashtag" placeholder:BCTr(@"#TuDirecto") in:form x:2 * ((fw - 28) / 3 + 14) y:y w:(fw - 28) / 3]; y += 62;

    [self section:BCTr(@"Colores") subtitle:BCTr(@"El texto sobre cada color se elige solo para que siempre se lea bien.") in:form y:&y width:fw];
    _wells = [NSMutableDictionary dictionary]; _hex = [NSMutableDictionary dictionary];
    NSArray *ck = @[@"primary", @"secondary", @"accent", @"background", @"surface", @"text"];
    NSArray *cn = @[BCTr(@"Primario"), BCTr(@"Secundario"), BCTr(@"Acento"), BCTr(@"Fondo"), BCTr(@"Superficie (placas)"), BCTr(@"Texto")];
    NSArray *cd = @[BCTr(@"Placas y bloques principales"), BCTr(@"Degradados y apoyos"), BCTr(@"Filetes, directo y detalles"), BCTr(@"Pantallas completas y franjas"), BCTr(@"Placas claras secundarias"), BCTr(@"Texto sobre el fondo")];
    for (NSUInteger i = 0; i < ck.count; i++) {
        CGFloat cx = (i % 2) * (half + 14), cy = y + (i / 2) * 58;
        BCColorWell *well = [[BCColorWell alloc] initWithFrame:NSMakeRect(cx, cy, 46, 46)];
        if (@available(macOS 13.0, *)) well.colorWellStyle = NSColorWellStyleMinimal;
        well.target = self; well.action = @selector(colorChanged:); well.identifier = ck[i]; [form addSubview:well]; _wells[ck[i]] = well;
        NSTextField *n = label(cn[i], 12, YES); n.frame = NSMakeRect(cx + 56, cy + 1, half - 56, 16); [form addSubview:n];
        NSTextField *d = label(cd[i], 10, NO); d.textColor = NSColor.secondaryLabelColor; d.frame = NSMakeRect(cx + 56, cy + 17, half - 56, 13); [form addSubview:d];
        NSTextField *hx = [[NSTextField alloc] initWithFrame:NSMakeRect(cx + 56, cy + 31, 86, 20)];
        hx.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular]; hx.delegate = self; hx.identifier = [@"hex-" stringByAppendingString:ck[i]];
        hx.controlSize = NSControlSizeSmall; hx.bezelStyle = NSTextFieldRoundedBezel; [form addSubview:hx]; _hex[ck[i]] = hx;
    }
    y += 3 * 58 + 4;
    NSButton *fromLogo = [NSButton buttonWithTitle:BCTr(@"✨ Sacar los colores del logotipo") target:self action:@selector(colorsFromLogo:)];
    fromLogo.frame = NSMakeRect(-4, y, 250, 30); [form addSubview:fromLogo];
    NSButton *swap = [NSButton buttonWithTitle:BCTr(@"Fondo claro / oscuro") target:self action:@selector(flipTheme:)];
    swap.frame = NSMakeRect(250, y, 170, 30); swap.toolTip = BCTr(@"Intercambia fondo y texto para una versión clara u oscura de la marca"); [form addSubview:swap];
    y += 38;
    NSTextField *rt = label(BCTr(@"Revisión de la combinación"), 12, YES); rt.frame = NSMakeRect(0, y, 300, 16); [form addSubview:rt];
    _harmonyButton = [NSButton buttonWithTitle:BCTr(@"🪄 Mejorar combinación") target:self action:@selector(harmonize:)];
    _harmonyButton.frame = NSMakeRect(fw - 214, y - 7, 218, 30);
    _harmonyButton.toolTip = BCTr(@"Propone secundario, acento, fondo, superficie y texto que combinan con tu primario (rueda de color y contraste WCAG). Puedes volver atrás.");
    [form addSubview:_harmonyButton]; y += 26;
    _review = label(@"", 11, NO); _review.frame = NSMakeRect(0, y, fw, 84); _review.maximumNumberOfLines = 6; _review.lineBreakMode = NSLineBreakByWordWrapping;
    _review.textColor = NSColor.secondaryLabelColor; [form addSubview:_review];
    y += 96;

    [self section:BCTr(@"Tipografías") subtitle:BCTr(@"Fuentes instaladas en este Mac. La de títulos va en nombres y titulares.") in:form y:&y width:fw];
    NSArray *families = [NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    families = [families filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF BEGINSWITH '.')"]];
    NSTextField *hl = label(BCTr(@"Títulos"), 11, NO); hl.textColor = NSColor.secondaryLabelColor; hl.frame = NSMakeRect(0, y, half, 14); [form addSubview:hl];
    NSTextField *bl = label(BCTr(@"Texto"), 11, NO); bl.textColor = NSColor.secondaryLabelColor; bl.frame = NSMakeRect(half + 14, y, half, 14); [form addSubview:bl];
    _headFont = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(-3, y + 16, half + 6, 28) pullsDown:NO];
    _bodyFont = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(half + 11, y + 16, half + 6, 28) pullsDown:NO];
    for (NSPopUpButton *p in @[_headFont, _bodyFont]) { [p addItemsWithTitles:families]; p.target = self; p.action = @selector(changed:); [form addSubview:p]; }
    y += 62;

    [self section:BCTr(@"Logotipos") subtitle:BCTr(@"Arrastra los archivos. Si solo tienes uno, ponlo en «Principal».") in:form y:&y width:fw];
    _logos = [NSMutableDictionary dictionary];
    NSArray *slots = @[@"main", @"light", @"dark", @"icon"];
    NSArray *titles = @[BCTr(@"Principal"), BCTr(@"Para fondos oscuros"), BCTr(@"Para fondos claros"), BCTr(@"Símbolo / icono")];
    CGFloat lw = (fw - 3 * 12) / 4;
    for (NSUInteger i = 0; i < slots.count; i++) {
        BCLogoWell *lv = [[BCLogoWell alloc] initWithFrame:NSMakeRect(i * (lw + 12), y, lw, 104)];
        lv.slot = slots[i]; lv.title = titles[i]; lv.darkBackdrop = [slots[i] isEqual:@"light"] || [slots[i] isEqual:@"main"] || [slots[i] isEqual:@"icon"];
        __weak typeof(self) ws = self; NSString *slot = slots[i];
        lv.onFile = ^(NSString *path) { [ws setLogo:path slot:slot]; };
        [form addSubview:lv]; _logos[slots[i]] = lv;
    }
    y += 124;
    {
        BCLogoWell *bg = [[BCLogoWell alloc] initWithFrame:NSMakeRect(0, y, 240, 135 + 18)];
        bg.slot = @"background"; bg.title = BCTr(@"Imagen de fondo (16:9)"); bg.darkBackdrop = YES;
        __weak typeof(self) ws = self; bg.onFile = ^(NSString *path) { [ws setLogo:path slot:@"background"]; };
        [form addSubview:bg]; _logos[@"background"] = bg;
        NSTextField *bh = label(BCTr(@"Para pantallas de «Empezamos en breve», intros, cartelas y el estilo de composición «Marca». Mejor 1920 × 1080 (JPG o PNG). Se oscurece un poco para que el texto se lea."), 11, NO);
        bh.textColor = NSColor.secondaryLabelColor; bh.frame = NSMakeRect(256, y + 8, fw - 256, 100); bh.maximumNumberOfLines = 6; bh.lineBreakMode = NSLineBreakByWordWrapping;
        [form addSubview:bh];
        y += 172;
    }

    [self section:BCTr(@"Estilo") subtitle:BCTr(@"Cómo se ven y cómo se mueven los rótulos de marca.") in:form y:&y width:fw];
    NSTextField *cl = label(BCTr(@"Esquinas"), 11, NO); cl.textColor = NSColor.secondaryLabelColor; cl.frame = NSMakeRect(0, y, 200, 14); [form addSubview:cl];
    NSTextField *ml = label(BCTr(@"Movimiento"), 11, NO); ml.textColor = NSColor.secondaryLabelColor; ml.frame = NSMakeRect(half + 14, y, 200, 14); [form addSubview:ml];
    _corners = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Rectas"), BCTr(@"Suaves"), BCTr(@"Redondas")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changed:)];
    _corners.frame = NSMakeRect(0, y + 16, half, 26); [form addSubview:_corners];
    _motion = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Suave"), BCTr(@"Enérgico")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(changed:)];
    _motion.frame = NSMakeRect(half + 14, y + 16, half, 26); [form addSubview:_motion];
    y += 54;
    _shadow = [NSButton checkboxWithTitle:BCTr(@"Sombras suaves bajo las placas") target:self action:@selector(changed:)];
    _shadow.frame = NSMakeRect(0, y, fw, 20); [form addSubview:_shadow];
    y += 40;
    form.frame = NSMakeRect(0, 0, fw + 14, y);
    fs.documentView = form; [root addSubview:fs];

    // Vista previa y acciones
    CGFloat px = fx + fw + 50, pw = root.bounds.size.width - px - 24;
    NSTextField *pt = label(BCTr(@"Hoja de marca"), 13, YES); pt.frame = NSMakeRect(px, root.bounds.size.height - 62, 300, 18); pt.autoresizingMask = NSViewMinYMargin; [root addSubview:pt];
    _activeBadge = label(BCTr(@"● Marca activa"), 11, YES); _activeBadge.textColor = NSColor.systemGreenColor;
    _activeBadge.frame = NSMakeRect(px + pw - 140, root.bounds.size.height - 61, 140, 16); _activeBadge.alignment = NSTextAlignmentRight;
    _activeBadge.autoresizingMask = NSViewMinYMargin | NSViewMinXMargin; [root addSubview:_activeBadge];
    _sheet = [[BCBrandSheet alloc] initWithFrame:NSMakeRect(px, 190, pw, root.bounds.size.height - 262)];
    _sheet.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [root addSubview:_sheet];

    _saveButton = [NSButton buttonWithTitle:BCTr(@"Guardar cambios") target:self action:@selector(save:)];
    _saveButton.keyEquivalent = @"\r"; _saveButton.frame = NSMakeRect(px - 6, 140, 190, 36); _saveButton.toolTip = BCTr(@"Guarda el kit (⌘S)");
    [root addSubview:_saveButton];
    _saveState = label(@"", 12, YES); _saveState.frame = NSMakeRect(px + 194, 149, pw - 194, 18); _saveState.autoresizingMask = NSViewWidthSizable; [root addSubview:_saveState];
    _useButton = [NSButton buttonWithTitle:BCTr(@"Usar esta marca") target:self action:@selector(useKit:)];
    _useButton.frame = NSMakeRect(px - 6, 96, 190, 34); [root addSubview:_useButton];
    _templatesButton = [NSButton buttonWithTitle:BCTr(@"🎨 Crear diseños y stingers") target:self action:@selector(makeTemplates:)];
    _templatesButton.frame = NSMakeRect(px + 186, 96, 230, 34); [root addSubview:_templatesButton];
    NSButton *css = [NSButton buttonWithTitle:BCTr(@"Copiar CSS de la marca") target:self action:@selector(copyCSS:)];
    css.frame = NSMakeRect(px - 6, 60, 190, 32); css.toolTip = BCTr(@"Variables CSS con los colores, fuentes y logotipos, para gráficos HTML"); [root addSubview:css];
    NSButton *open = [NSButton buttonWithTitle:BCTr(@"Abrir Boig Titler") target:self action:@selector(openTitler:)];
    open.frame = NSMakeRect(px + 186, 60, 230, 32); [root addSubview:open];
    _status = label(@"", 11, NO); _status.textColor = NSColor.secondaryLabelColor; _status.frame = NSMakeRect(px, 20, pw, 32);
    _status.maximumNumberOfLines = 2; _status.lineBreakMode = NSLineBreakByWordWrapping; _status.autoresizingMask = NSViewWidthSizable; [root addSubview:_status];

    // Sin kits: invitación a crear el primero.
    _empty = [[NSView alloc] initWithFrame:NSMakeRect(fx, 0, root.bounds.size.width - fx, root.bounds.size.height)];
    _empty.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; _empty.wantsLayer = YES; _empty.layer.backgroundColor = BCThemeBg().CGColor;
    NSTextField *et = label(BCTr(@"Crea el kit de tu marca"), 24, YES); et.alignment = NSTextAlignmentCenter;
    et.frame = NSMakeRect(0, root.bounds.size.height / 2 + 30, _empty.bounds.size.width, 32); et.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin; [_empty addSubview:et];
    NSTextField *es = label(BCTr(@"Colores, tipografías y logotipos en un solo sitio. Boig Caster los usa para vestir\nlos rótulos, las composiciones y los gráficos que crea la IA."), 13, NO);
    es.alignment = NSTextAlignmentCenter; es.textColor = NSColor.secondaryLabelColor;
    es.frame = NSMakeRect(0, root.bounds.size.height / 2 - 20, _empty.bounds.size.width, 40); es.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin | NSViewMaxYMargin; [_empty addSubview:es];
    NSButton *eb = [NSButton buttonWithTitle:BCTr(@"Crear mi primer kit") target:self action:@selector(newKit:)];
    eb.frame = NSMakeRect(_empty.bounds.size.width / 2 - 170, root.bounds.size.height / 2 - 80, 160, 34); eb.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin; [_empty addSubview:eb];
    NSButton *ei = [NSButton buttonWithTitle:BCTr(@"Importar un kit…") target:self action:@selector(importKit:)];
    ei.frame = NSMakeRect(_empty.bounds.size.width / 2 + 10, root.bounds.size.height / 2 - 80, 160, 34); ei.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin; [_empty addSubview:ei];
    NSButton *es2 = [NSButton buttonWithTitle:BCTr(@"✨ Crearla desde un PDF, una web o una imagen…") target:self action:@selector(createFromSource:)];
    es2.frame = NSMakeRect(_empty.bounds.size.width / 2 - 170, root.bounds.size.height / 2 - 124, 340, 34); es2.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin; [_empty addSubview:es2];
    [root addSubview:_empty];
}

#pragma mark Crear desde un PDF, una web o una imagen

- (void)createFromSource:(id)sender {
    if (![self resolveUnsaved]) return;
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"Crear una marca a partir de…");
    a.informativeText = BCTr(@"Pega la dirección de tu web o landing, o elige un archivo: Brand Book en PDF, una captura de pantalla o tu logotipo. Saco colores, tipografías, logotipo y textos, y creo un kit nuevo que puedes retocar.");
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)]; f.placeholderString = BCTr(@"tuempresa.com");
    a.accessoryView = f; a.window.initialFirstResponder = f;
    [a addButtonWithTitle:BCTr(@"Usar esta web")]; [a addButtonWithTitle:BCTr(@"Elegir archivo…")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) {
            NSString *u = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!u.length) { [self say:BCTr(@"Escribe la dirección de la web.")]; return; }
            [self say:[NSString stringWithFormat:BCTr(@"Leyendo %@…"), u]];
            [BCBrandExtract gatherFromURL:u completion:^(NSDictionary *info, NSString *err) { [self gathered:info error:err]; }];
        } else if (r == NSAlertSecondButtonReturn) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self chooseSourceFile]; });
        }
    }];
}
- (void)chooseSourceFile {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.message = BCTr(@"Elige un Brand Book (PDF), una captura o tu logotipo");
    p.allowedContentTypes = @[UTTypePDF, UTTypeImage];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !p.URL) return;
        [self say:[NSString stringWithFormat:BCTr(@"Leyendo «%@»…"), p.URL.lastPathComponent]];
        [BCBrandExtract gatherFromFile:p.URL.path completion:^(NSDictionary *info, NSString *err) { [self gathered:info error:err]; }];
    }];
}
- (void)gathered:(NSDictionary *)info error:(NSString *)err {
    if (!info) { [self say:err ?: BCTr(@"No se pudo leer.")]; return; }
    [self say:[NSString stringWithFormat:BCTr(@"Leído: %@. La IA está montando el kit…"), info[@"source"] ?: BCTr(@"la fuente")]];
    [BCBrandExtract proposeKitFrom:info completion:^(NSDictionary *pr) {
        NSString *brand = [pr[@"info"][@"brand"] length] ? pr[@"info"][@"brand"] : (info[@"title"] ?: BCTr(@"Mi marca"));
        if (brand.length > 40) brand = [brand substringToIndex:40];
        NSMutableDictionary *k = [BCBrandKit newKitNamed:brand];
        for (NSString *key in @[@"colors", @"fonts", @"info", @"style"]) {
            NSMutableDictionary *d = [k[key] isKindOfClass:NSDictionary.class] ? [k[key] mutableCopy] : [NSMutableDictionary dictionary];
            for (NSString *sub in pr[key]) { id v = pr[key][sub]; if (![v isKindOfClass:NSString.class] || [v length]) d[sub] = v; }
            k[key] = d;
        }
        k[@"source"] = info[@"source"] ?: @"";
        if (pr[@"logo"]) [BCBrandKit setLogoFile:pr[@"logo"] slot:@"main" kit:k];
        [BCBrandKit saveKit:k];
        if (!self->_kits.count) [BCBrandKit setActiveKitId:k[@"id"]];
        [self reloadKits:k[@"id"]];
        [self say:[NSString stringWithFormat:BCTr(@"✓ Kit «%@» creado desde %@. %@ Retócalo si quieres y pulsa «Usar esta marca»."), brand, info[@"source"] ?: BCTr(@"la fuente"), pr[@"note"] ?: @""]];
    }];
}

#pragma mark Lista

- (void)reloadKits:(NSString *)select {
    [self flushSave];
    _kits = BCBrandKit.allKits;
    [_list reloadData];
    NSUInteger idx = NSNotFound;
    for (NSUInteger i = 0; i < _kits.count; i++) if ([_kits[i][@"id"] isEqual:select]) idx = i;
    if (idx == NSNotFound && _kits.count) idx = 0;
    _empty.hidden = _kits.count > 0;
    if (idx != NSNotFound) { [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:idx] byExtendingSelection:NO]; [self loadKit:_kits[idx]]; }
    else { _kit = nil; _sheet.kit = nil; _sheet.needsDisplay = YES; }
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_kits.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    NSDictionary *k = _kits[(NSUInteger)row];
    NSTableCellView *v = [NSTableCellView new];
    // Tres puntos con los colores de la marca, nombre y si es la activa.
    for (NSUInteger i = 0; i < 3; i++) {
        NSView *dot = [[NSView alloc] initWithFrame:NSMakeRect(6 + i * 11, 17, 12, 12)]; dot.wantsLayer = YES; dot.layer.cornerRadius = 6;
        dot.layer.backgroundColor = [BCBrandKit color:[BCBrandKit kitColor:k key:@[@"primary", @"accent", @"background"][i]] fallback:NSColor.grayColor].CGColor;
        dot.layer.borderWidth = 1; dot.layer.borderColor = [NSColor colorWithWhite:1 alpha:.6].CGColor;
        [v addSubview:dot];
    }
    NSTextField *n = label(k[@"name"], 13, YES); n.frame = NSMakeRect(46, 22, 150, 17); n.lineBreakMode = NSLineBreakByTruncatingTail; [v addSubview:n];
    BOOL active = [k[@"id"] isEqual:BCBrandKit.activeKitId];
    NSTextField *s = label(active ? BCTr(@"● Activa") : ([S(k[@"info"][@"brand"]) length] ? k[@"info"][@"brand"] : @" "), 11, NO);
    s.textColor = active ? NSColor.systemGreenColor : NSColor.secondaryLabelColor; s.frame = NSMakeRect(46, 6, 150, 15); [v addSubview:s];
    return v;
}
- (BOOL)selectionShouldChangeInTableView:(NSTableView *)t { return [self resolveUnsaved]; }
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger r = _list.selectedRow;
    if (r >= 0 && (NSUInteger)r < _kits.count && ![_kits[(NSUInteger)r][@"id"] isEqual:_kit[@"id"]]) { [self flushSave]; [self loadKit:BCBrandKit.allKits.count > (NSUInteger)r ? [BCBrandKit kitWithId:_kits[(NSUInteger)r][@"id"]] : _kits[(NSUInteger)r]]; }
}
- (void)listButtons:(NSSegmentedControl *)s {
    if (s.selectedSegment == 0) [self newKit:nil];
    else if (s.selectedSegment == 1) [self deleteKit:nil];
    else if (_kit) { [self flushSave]; NSDictionary *c = [BCBrandKit duplicateKit:_kit]; [self reloadKits:c[@"id"]]; [self say:BCTr(@"Kit duplicado.")]; }
}
- (void)newKit:(id)sender {
    if (![self resolveUnsaved]) return;
    NSMutableDictionary *k = [BCBrandKit newKitNamed:_kits.count ? [NSString stringWithFormat:BCTr(@"Marca %lu"), (unsigned long)_kits.count + 1] : BCTr(@"Mi marca")];
    [BCBrandKit saveKit:k];
    if (!_kits.count) [BCBrandKit setActiveKitId:k[@"id"]];
    [self reloadKits:k[@"id"]];
    [self.window makeFirstResponder:_name]; [_name selectText:nil];
    [self say:BCTr(@"Kit nuevo: ponle nombre, colores y logotipos y pulsa «Guardar cambios» (⌘S).")];
}
- (void)deleteKit:(id)sender {
    if (!_kit) return;
    NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"¿Mover el kit «%@» a la Papelera?"), _kit[@"name"]];
    a.informativeText = BCTr(@"Los rótulos de marca ya creados se quedan en tu galería. Puedes recuperar el kit desde la Papelera.");
    [a addButtonWithTitle:BCTr(@"Mover a la Papelera")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    a.buttons.firstObject.hasDestructiveAction = YES;
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn) return;
        self->_dirty = NO;
        [BCBrandKit deleteKit:self->_kit[@"id"]]; self->_kit = nil;
        [self reloadKits:BCBrandKit.activeKitId];
    }];
}

#pragma mark Cargar y guardar

- (void)loadKit:(NSDictionary *)k {
    _loading = YES;
    _kit = [k mutableCopy];
    for (NSString *key in @[@"colors", @"fonts", @"logos", @"style", @"info"]) _kit[key] = [k[key] mutableCopy] ?: [NSMutableDictionary dictionary];
    _name.stringValue = S(k[@"name"]);
    _brand.stringValue = S(k[@"info"][@"brand"]); _slogan.stringValue = S(k[@"info"][@"slogan"]);
    _web.stringValue = S(k[@"info"][@"web"]); _social.stringValue = S(k[@"info"][@"social"]); _hashtag.stringValue = S(k[@"info"][@"hashtag"]);
    for (NSString *key in _wells) {
        NSString *hex = [BCBrandKit kitColor:k key:key];
        _wells[key].color = [BCBrandKit color:hex fallback:NSColor.grayColor]; _hex[key].stringValue = hex;
    }
    for (NSPopUpButton *p in @[_headFont, _bodyFont]) {
        NSString *f = p == _headFont ? k[@"fonts"][@"heading"] : k[@"fonts"][@"body"];
        if (![p itemWithTitle:f]) [p addItemWithTitle:f];
        [p selectItemWithTitle:f];
    }
    for (NSString *slot in _logos) _logos[slot].path = [BCBrandKit logoPath:k slot:slot fallback:NO];
    _logos[@"main"].darkBackdrop = [BCBrandKit color:[BCBrandKit kitColor:k key:@"background"] fallback:NSColor.blackColor].brightnessComponent < .5;
    _corners.selectedSegment = [@[@"rectas", @"suaves", @"redondas"] indexOfObject:k[@"style"][@"corners"]];
    _motion.selectedSegment = [k[@"style"][@"motion"] isEqual:@"energica"] ? 1 : 0;
    _shadow.state = [k[@"style"][@"shadow"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    _loading = NO; _dirty = NO; _beforeHarmony = nil; _saveState.toolTip = nil;
    [self refreshPreview]; [self updateSaveState];
}
- (void)readForm {
    if (!_kit || _loading) return;
    _kit[@"name"] = _name.stringValue.length ? _name.stringValue : BCTr(@"Mi marca");
    _kit[@"info"][@"brand"] = _brand.stringValue; _kit[@"info"][@"slogan"] = _slogan.stringValue;
    _kit[@"info"][@"web"] = _web.stringValue; _kit[@"info"][@"social"] = _social.stringValue; _kit[@"info"][@"hashtag"] = _hashtag.stringValue;
    for (NSString *key in _wells) _kit[@"colors"][key] = [BCBrandKit hexFromColor:_wells[key].color];
    _kit[@"fonts"][@"heading"] = _headFont.titleOfSelectedItem ?: @"Avenir Next";
    _kit[@"fonts"][@"body"] = _bodyFont.titleOfSelectedItem ?: @"Avenir Next";
    _kit[@"style"][@"corners"] = @[@"rectas", @"suaves", @"redondas"][(NSUInteger)MAX(0, _corners.selectedSegment)];
    _kit[@"style"][@"motion"] = _motion.selectedSegment == 1 ? @"energica" : @"suave";
    _kit[@"style"][@"shadow"] = @(_shadow.state == NSControlStateValueOn);
}
- (void)changed:(id)sender { if (_loading || !_kit) return; [self readForm]; [self refreshPreview]; [self markDirty]; }
- (void)controlTextDidChange:(NSNotification *)n {
    NSTextField *f = n.object;
    if ([f.identifier hasPrefix:@"hex-"]) {
        NSString *key = [f.identifier substringFromIndex:4]; NSString *v = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (![v hasPrefix:@"#"]) v = [@"#" stringByAppendingString:v];
        NSColor *c = v.length == 7 || v.length == 4 ? [BCBrandKit color:v fallback:nil] : nil;
        if (c) _wells[key].color = c; else return;
    }
    [self changed:f];
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    NSTextField *f = n.object;
    if ([f.identifier hasPrefix:@"hex-"]) f.stringValue = [BCBrandKit hexFromColor:_wells[[f.identifier substringFromIndex:4]].color];
}
- (void)colorChanged:(BCColorWell *)w { _hex[w.identifier].stringValue = [BCBrandKit hexFromColor:w.color]; [self changed:w]; }
- (void)refreshPreview {
    _sheet.kit = _kit; _sheet.needsDisplay = YES;
    [self refreshReview];
    BOOL active = _kit && [_kit[@"id"] isEqual:BCBrandKit.activeKitId];
    _activeBadge.hidden = !active;
    _useButton.title = active ? BCTr(@"✓ Es la marca activa") : BCTr(@"Usar esta marca");
    _useButton.enabled = _kit != nil && !active;
}
- (void)markDirty { _dirty = YES; [self updateSaveState]; }
- (void)updateSaveState {
    _saveButton.enabled = _kit != nil && _dirty;
    _saveButton.title = _dirty || !_kit ? BCTr(@"Guardar cambios") : BCTr(@"✓ Guardado");
    _saveState.stringValue = !_kit ? @"" : _dirty ? BCTr(@"● Cambios sin guardar") : (_saveState.toolTip ?: @"");
    _saveState.textColor = _dirty ? NSColor.systemOrangeColor : NSColor.systemGreenColor;
    self.window.documentEdited = _dirty;
}
- (void)save:(id)sender {
    if (!_kit) return;
    [self.window makeFirstResponder:nil];   // termina la edición del campo activo
    [self readForm];
    if (![BCBrandKit saveKit:_kit]) { [self say:BCTr(@"No se pudo guardar el kit.")]; return; }
    _dirty = NO;
    NSDateFormatter *f = [NSDateFormatter new]; f.dateFormat = @"HH:mm";
    _saveState.toolTip = [NSString stringWithFormat:BCTr(@"✓ Guardado a las %@"), [f stringFromDate:NSDate.date]];
    // Refresca la fila (nombre y colores) sin perder la selección.
    _kits = BCBrandKit.allKits;
    NSUInteger idx = NSNotFound; for (NSUInteger i = 0; i < _kits.count; i++) if ([_kits[i][@"id"] isEqual:_kit[@"id"]]) idx = i;
    _loading = YES; [_list reloadData];
    if (idx != NSNotFound) [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:idx] byExtendingSelection:NO];
    _loading = NO;
    [self updateSaveState];
    if (sender) [self say:BCTr(@"Kit guardado. Ya lo usan «Aplicar mi marca», los rótulos de marca y la IA.")];
}
// Guarda en silencio antes de acciones que usan el kit (crear rótulos, exportar…).
- (void)flushSave { if (_dirty && _kit) [self save:nil]; }
// Cambios sin guardar: Guardar, Descartar o Cancelar. Devuelve NO si hay que quedarse.
- (BOOL)resolveUnsaved {
    if (!_dirty || !_kit || _loading) return YES;
    NSAlert *a = [NSAlert new];
    a.messageText = [NSString stringWithFormat:BCTr(@"¿Guardar los cambios del kit «%@»?"), S(_kit[@"name"])];
    a.informativeText = BCTr(@"Si no los guardas, se perderán.");
    [a addButtonWithTitle:BCTr(@"Guardar")]; [a addButtonWithTitle:BCTr(@"Descartar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    a.buttons[1].hasDestructiveAction = YES;
    NSModalResponse r = [a runModal];
    if (r == NSAlertFirstButtonReturn) { [self save:nil]; return YES; }
    if (r == NSAlertSecondButtonReturn) {
        _dirty = NO; NSString *kid = _kit[@"id"];
        NSDictionary *disk = [BCBrandKit kitWithId:kid]; if (disk) [self loadKit:disk];
        [self updateSaveState]; return YES;
    }
    return NO;
}
- (BOOL)windowShouldClose:(NSWindow *)w { return [self resolveUnsaved]; }
- (void)say:(NSString *)s { _status.stringValue = s ?: @""; }

#pragma mark Logotipos y colores

- (void)setLogo:(NSString *)path slot:(NSString *)slot {
    if (!_kit) return;
    [self readForm];
    NSString *done = [BCBrandKit setLogoFile:path slot:slot kit:_kit];
    if (path && !done) { [self say:BCTr(@"No se pudo leer esa imagen. Prueba con PNG, SVG, PDF o JPG.")]; return; }
    _logos[slot].path = [BCBrandKit logoPath:_kit slot:slot fallback:NO];
    [self refreshPreview]; [self markDirty];
    if (path && [slot isEqual:@"main"] && [[BCBrandKit kitColor:_kit key:@"primary"] isEqual:@"#2563EB"]) {
        [self say:BCTr(@"Logotipo puesto. Pulsa «Sacar los colores del logotipo» para crear la paleta a partir de él, y luego «Guardar cambios».")];
    } else if ([slot isEqual:@"background"]) [self say:path ? BCTr(@"Imagen de fondo puesta. Pulsa «Guardar cambios».") : BCTr(@"Imagen de fondo quitada.")];
    else [self say:path ? BCTr(@"Logotipo puesto. Pulsa «Guardar cambios».") : BCTr(@"Logotipo quitado.")];
}
- (void)colorsFromLogo:(id)sender {
    NSString *p = [BCBrandKit logoPath:_kit slot:@"main" fallback:YES];
    if (!p) { [self say:BCTr(@"Primero pon un logotipo en «Principal».")]; return; }
    NSArray *pal = [BCBrandKitWindow paletteFromImageAtPath:p];
    if (!pal.count) { [self say:BCTr(@"El logotipo no tiene colores con matiz (blanco, negro o grises): elige los colores a mano.")]; return; }
    NSArray *keys = @[@"primary", @"accent", @"secondary"];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *hex = pal[MIN(i, pal.count - 1)];
        if (i > 0 && i >= pal.count) {   // solo un color: el resto, variantes del primero
            NSColor *c = [BCBrandKit color:pal[0] fallback:NSColor.grayColor];
            c = i == 1 ? [NSColor colorWithHue:fmod(c.hueComponent + 0.08, 1) saturation:MIN(1, c.saturationComponent * 1.1) brightness:MIN(1, c.brightnessComponent * 1.15) alpha:1]
                       : [c blendedColorWithFraction:.45 ofColor:NSColor.blackColor];
            hex = [BCBrandKit hexFromColor:c];
        }
        _wells[keys[i]].color = [BCBrandKit color:hex fallback:NSColor.grayColor]; _hex[keys[i]].stringValue = hex;
    }
    // Fondo: un tono muy oscuro del primario, para que todo combine.
    NSColor *pc = [BCBrandKit color:pal[0] fallback:NSColor.grayColor];
    NSColor *bg = [NSColor colorWithHue:pc.hueComponent saturation:MIN(.55, pc.saturationComponent * .6) brightness:.11 alpha:1];
    _wells[@"background"].color = bg; _hex[@"background"].stringValue = [BCBrandKit hexFromColor:bg];
    [self changed:sender];
    [self say:BCTr(@"Paleta creada a partir del logotipo. Ajusta lo que quieras.")];
}
- (void)flipTheme:(id)sender {
    if (!_kit) return;
    NSColor *bg = _wells[@"background"].color, *tx = _wells[@"text"].color;
    _wells[@"background"].color = tx; _wells[@"text"].color = bg;
    _hex[@"background"].stringValue = [BCBrandKit hexFromColor:tx]; _hex[@"text"].stringValue = [BCBrandKit hexFromColor:bg];
    [self changed:sender];
}
- (void)refreshReview {
    if (!_kit) { _review.stringValue = @""; return; }
    NSMutableAttributedString *t = [NSMutableAttributedString new];
    for (NSDictionary *r in BCBrandPaletteReview(_kit)) {
        BOOL ok = [r[@"ok"] boolValue];
        [t appendAttributedString:[[NSAttributedString alloc] initWithString:ok ? @"✓ " : @"⚠︎ " attributes:@{NSForegroundColorAttributeName: ok ? NSColor.systemGreenColor : NSColor.systemOrangeColor, NSFontAttributeName:[NSFont systemFontOfSize:11 weight:NSFontWeightBold]}]];
        [t appendAttributedString:[[NSAttributedString alloc] initWithString:[r[@"text"] stringByAppendingString:@"\n"] attributes:@{NSForegroundColorAttributeName:NSColor.secondaryLabelColor, NSFontAttributeName:[NSFont systemFontOfSize:11]}]];
    }
    _review.attributedStringValue = t;
    _harmonyButton.title = _beforeHarmony ? BCTr(@"↩︎ Volver a mis colores") : BCTr(@"🪄 Mejorar combinación");
}
- (void)setColors:(NSDictionary *)colors {
    for (NSString *key in colors) {
        if (!_wells[key]) continue;
        _wells[key].color = [BCBrandKit color:colors[key] fallback:NSColor.grayColor]; _hex[key].stringValue = colors[key];
    }
}
- (void)harmonize:(id)sender {
    if (!_kit) return;
    [self readForm];
    if (_beforeHarmony) {
        [self setColors:_beforeHarmony]; _beforeHarmony = nil;
        [self changed:sender]; [self say:BCTr(@"Tus colores, como estaban.")]; return;
    }
    NSMutableDictionary *mine = [NSMutableDictionary dictionary];
    for (NSString *k in _wells) mine[k] = [BCBrandKit kitColor:_kit key:k];
    [self setColors:BCBrandHarmonize(_kit)];
    _beforeHarmony = mine;
    [self changed:sender];
    [self say:BCTr(@"Propuesta aplicada: el primario se mantiene; secundario análogo, acento que contrasta, fondo y superficie neutros con su tono. Guárdala o vuelve atrás.")];
}
+ (NSArray<NSString *> *)paletteFromImageAtPath:(NSString *)path {
    NSImage *img = [[NSImage alloc] initWithContentsOfFile:path]; if (!img) return @[];
    const int N = 48;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:N pixelsHigh:N bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [img drawInRect:NSMakeRect(0, 0, N, N)];
    [NSGraphicsContext restoreGraphicsState];
    // 18 familias de matiz: cada una suma su peso (saturación × opacidad) y su color medio.
    double weight[18] = {0}, R[18] = {0}, G[18] = {0}, B[18] = {0}; double *wp = weight;
    unsigned char *px = rep.bitmapData;
    for (int i = 0; i < N * N; i++) {
        double a = px[i * 4 + 3] / 255.0; if (a < .5) continue;
        double r = px[i * 4] / 255.0 / a, g = px[i * 4 + 1] / 255.0 / a, b = px[i * 4 + 2] / 255.0 / a;
        NSColor *c = [NSColor colorWithSRGBRed:MIN(1, r) green:MIN(1, g) blue:MIN(1, b) alpha:1];
        if (c.saturationComponent < .28 || c.brightnessComponent < .18) continue;
        int bucket = (int)(c.hueComponent * 18) % 18; double w = c.saturationComponent * a;
        weight[bucket] += w; R[bucket] += r * w; G[bucket] += g * w; B[bucket] += b * w;
    }
    NSMutableArray *order = [NSMutableArray array];
    for (int i = 0; i < 18; i++) if (weight[i] > 1.5) [order addObject:@(i)];
    [order sortUsingComparator:^NSComparisonResult(NSNumber *x, NSNumber *y) { return wp[x.intValue] > wp[y.intValue] ? NSOrderedAscending : NSOrderedDescending; }];
    NSMutableArray *out = [NSMutableArray array]; NSMutableArray *used = [NSMutableArray array];
    for (NSNumber *n in order) {
        int i = n.intValue; BOOL near = NO;
        for (NSNumber *u in used) { int d = abs(u.intValue - i); if (MIN(d, 18 - d) <= 1) near = YES; }
        if (near) continue;
        [used addObject:n];
        [out addObject:[BCBrandKit hexFromColor:[NSColor colorWithSRGBRed:MIN(1, R[i] / weight[i]) green:MIN(1, G[i] / weight[i]) blue:MIN(1, B[i] / weight[i]) alpha:1]]];
        if (out.count == 3) break;
    }
    return out;
}

#pragma mark Acciones

- (void)useKit:(id)sender {
    if (!_kit) return;
    [self flushSave]; [self readForm]; [BCBrandKit saveKit:_kit];
    [BCBrandKit setActiveKitId:_kit[@"id"]];
    [_list reloadData]; [self reloadKits:_kit[@"id"]];
    [self say:[NSString stringWithFormat:BCTr(@"«%@» es ahora la marca activa: la usan «Aplicar mi marca», el estilo de composición «Marca» y la IA."), _kit[@"name"]]];
}
- (void)makeTemplates:(id)sender {
    if (!_kit) return;
    [self flushSave]; [self readForm]; [BCBrandKit saveKit:_kit];
    NSArray *made = [BCBrandKit generateTemplatesForKit:_kit];
    if (!made.count) { [self say:BCTr(@"No se pudieron crear los rótulos.")]; return; }
    NSUInteger n = made.count;
    [self say:[NSString stringWithFormat:BCTr(@"✓ %lu diseños de marca creados (inferiores, titulares, pantallas, elementos y tickers). Creando los stingers…"), (unsigned long)n]];
    _templatesButton.enabled = NO;
    [BCBrandKit renderStingersForKit:_kit progress:^(NSUInteger done, NSUInteger total) {
        [self say:[NSString stringWithFormat:BCTr(@"✓ %lu diseños de marca creados. Stingers: %lu de %lu…"), (unsigned long)n, (unsigned long)done, (unsigned long)total]];
    } completion:^(NSArray *stingers) {
        self->_templatesButton.enabled = YES;
        [self say:[NSString stringWithFormat:BCTr(@"✓ %lu diseños en Boig Titler (sección «Marca») y %lu stingers con tu marca: elígelos en el editor de transiciones (Stinger → De tu marca)."),
                   (unsigned long)n, (unsigned long)stingers.count]];
    }];
    [BCTitleDesigner.shared showGallerySection:@"Marca"];
}
- (void)openTitler:(id)sender { [BCTitleDesigner.shared showGallerySection:@"Marca"]; }
- (void)copyCSS:(id)sender {
    if (!_kit) return;
    [self readForm];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[BCBrandKit cssForKit:_kit assetsDir:nil] forType:NSPasteboardTypeString];
    [self say:BCTr(@"CSS copiado: variables --marca-… con colores, fuentes, radio, sombra y logotipos.")];
}
- (void)importKit:(id)sender {
    NSOpenPanel *p = NSOpenPanel.openPanel;
    p.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"bcbrand"] ?: UTTypeJSON, UTTypeJSON];
    p.message = BCTr(@"Elige un kit de marca (.bcbrand)");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSString *err = nil; NSDictionary *k = [BCBrandKit importFromPath:p.URL.path error:&err];
        if (!k) { [self say:err]; return; }
        [self reloadKits:k[@"id"]];
        [self say:[NSString stringWithFormat:BCTr(@"Kit «%@» importado."), k[@"name"]]];
    }];
}
- (void)exportKit:(id)sender {
    if (!_kit) return;
    [self flushSave]; [self readForm];
    NSSavePanel *p = NSSavePanel.savePanel;
    p.nameFieldStringValue = [[_kit[@"name"] stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByAppendingPathExtension:@"bcbrand"];
    p.message = BCTr(@"Un solo archivo con colores, tipografías, logotipos y datos. Ábrelo en otro Mac con «Importar…».");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSString *err = nil;
        if ([BCBrandKit exportKit:self->_kit toPath:p.URL.path error:&err]) [self say:[NSString stringWithFormat:BCTr(@"Exportado: %@"), p.URL.lastPathComponent]];
        else [self say:err];
    }];
}
@end
