#import "BCLanguage.h"
#import "Motion.h"
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#include <util/platform.h>
#include <pthread.h>

// Modelo (.bctitle, JSON):
//   {"format":"boig-title","version":1,"width":1920,"height":1080,"layers":[capa…],"in":[anim…],"out":[anim…],"loop":[anim…]}
// Capa: type (group, rect, ellipse, triangle, rtriangle, text, image, ticker), name, x, y, w, h (px, origen arriba a la
//   izquierda, relativos al grupo), opacity, fill/stroke (pincel), strokeWidth, radius, effects, children (grupo),
//   text, font, size, bold, italic, align (left/center/right), valign (top/center/bottom), shrink, wrap,
//   image + fit (uniform/stretch/fill), ticker: speed (px/s), direction (left/top), template (capa), gap.
// Pincel: {"color":"#AARRGGBB"} · {"gradient":"linear"|"radial","start":[x,y],"end":[x,y],"stops":[[pos,"#…"]…]} · {"image":ruta}
// Efecto: {"type":"skew","x":grados,"y":grados} · {"type":"shadow","angle":grados,"distance":px,"blur":px,"color":"#…"} · {"type":"flipX"}
// Animación: type (fly, fade, reveal, expand, zoom, zoomFade, rotate, none, hidden, spin), target, delay, duration,
//   ease (in = frena al llegar, out = acelera al irse, inout, linear), direction, speed (spin: vueltas/s).

#pragma mark - Utilidades

static double num(id v, double d) { return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : d; }
static CGColorRef colorFrom(NSString *hex) {
    if (![hex isKindOfClass:NSString.class] || ![hex hasPrefix:@"#"]) return NULL;
    unsigned long long v = 0; [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexLongLong:&v];
    double a = 1, r, g, b;
    if (hex.length == 9) { a = ((v >> 24) & 255) / 255.0; }
    r = ((v >> 16) & 255) / 255.0; g = ((v >> 8) & 255) / 255.0; b = (v & 255) / 255.0;
    return CGColorCreateSRGB(r, g, b, a);
}
static CGImageRef loadImage(NSString *path) {
    if (!path.length) return NULL;
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return NULL;
    CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL); CFRelease(src); return img;
}
float BCCanvasScale(void);
static CGContextRef bitmap(size_t w, size_t h) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, MAX(w, 1), MAX(h, 1), 8, 0, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    CGContextSetShouldAntialias(c, true); CGContextSetAllowsFontSubpixelPositioning(c, true); CGContextSetShouldSmoothFonts(c, false);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    return c;
}
// Caché de una capa: k píxeles por unidad, con el CTM ya escalado para dibujar en unidades del rótulo.
static CGContextRef scaledBitmap(CGFloat w, CGFloat h, CGFloat k) {
    if (k < 1) k = 1;
    CGContextRef c = bitmap((size_t)ceil(w * k), (size_t)ceil(h * k));
    CGContextScaleCTM(c, k, k);
    return c;
}
// Tipografías de Windows que no trae macOS: la más parecida disponible.
static NSString *macFont(NSString *family) {
    static NSDictionary *map;
    if (!map) map = @{@"Segoe UI": @"Helvetica Neue", @"Segoe UI Emoji": @"Helvetica Neue", @"Century Gothic": @"Futura",
                      @"Gill Sans MT": @"Gill Sans", @"Bebas Neue": @"DIN Condensed", @"Bebas": @"DIN Condensed",
                      @"Arial Rounded MT": @"Arial Rounded MT Bold", @"Segoe Print": @"Chalkboard", @"Bodoni MT": @"Bodoni 72",
                      @"Calibri": @"Helvetica Neue", @"Tahoma": @"Tahoma"};
    return map[family] ?: family ?: @"Helvetica Neue";
}
static CTFontRef makeFont(NSString *family, CGFloat size, BOOL bold, BOOL italic) {
    NSString *name = macFont(family);
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{(id)kCTFontFamilyNameAttribute: name});
    CTFontRef f = CTFontCreateWithFontDescriptor(d, size, NULL); CFRelease(d);
    CTFontSymbolicTraits t = (bold ? kCTFontBoldTrait : 0) | (italic ? kCTFontItalicTrait : 0);
    if (t) { CTFontRef s = CTFontCreateCopyWithSymbolicTraits(f, size, NULL, t, t); if (s) { CFRelease(f); f = s; } }
    return f;
}
static double ease(NSString *e, double t) {
    t = MAX(0, MIN(1, t));
    if ([e isEqual:@"in"]) return 1 - pow(1 - t, 3);      // frena al llegar
    if ([e isEqual:@"out"]) return t * t * t;             // acelera al irse
    if ([e isEqual:@"inout"]) return t < .5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2;
    if ([e isEqual:@"back"]) { double c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2); }   // se pasa un poco y vuelve
    if ([e isEqual:@"backOut"]) { double c1 = 1.70158, c3 = c1 + 1; return c3 * t * t * t - c1 * t * t; }                  // coge impulso hacia atrás antes de irse
    return t;
}

#pragma mark - Nodo

@interface BCMNode : NSObject {
@public
    NSString *type, *name; CGRect frame; double opacity;
    NSMutableDictionary *props; NSMutableArray<BCMNode *> *children; BCMNode *parent, *templ;
    CGImageRef raster; CGPoint rasterOrigin;     // imagen ya dibujada y su desplazamiento (márgenes de sombra o inclinación)
    NSArray *tickerItems; NSMutableArray *tickerImages; CGSize tickerContent;
}
@end
@implementation BCMNode
- (void)dealloc { if (raster) CGImageRelease(raster); for (id i in tickerImages) CGImageRelease((__bridge CGImageRef)i); }
- (void)invalidate { if (raster) { CGImageRelease(raster); raster = NULL; } for (id i in tickerImages) CGImageRelease((__bridge CGImageRef)i); tickerImages = nil; }
- (CGRect)absoluteFrame { CGRect r = frame; for (BCMNode *p = parent; p; p = p->parent) r = CGRectOffset(r, p->frame.origin.x, p->frame.origin.y); return r; }
@end

typedef struct { double dx, dy, sx, sy, ax, ay, rot, alpha; CGRect clip; BOOL hidden; } BCMState; // clip: fracción visible (0–1)

@implementation BCMotionTitle {
    NSDictionary *_model; NSString *_dir;
    NSMutableArray<BCMNode *> *_roots; NSMutableDictionary<NSString *, BCMNode *> *_byName;
    NSMutableDictionary<NSString *, NSMutableArray *> *_anims;   // in, out, loop → [anim]
    NSMutableArray *_unsupported;
}
- (CGFloat)k { return _rasterScale >= 1 ? _rasterScale : 1; }
- (void)setRasterScale:(CGFloat)rasterScale {
    if (rasterScale == _rasterScale) return;
    _rasterScale = rasterScale;
    NSMutableArray *stack = [_roots mutableCopy] ?: [NSMutableArray array];   // la caché se rehace a la nueva resolución
    while (stack.count) { BCMNode *n = stack.lastObject; [stack removeLastObject]; [n invalidate]; if (n->templ) [stack addObject:n->templ]; [stack addObjectsFromArray:n->children ?: @[]]; }
}

+ (instancetype)titleWithFile:(NSString *)path error:(NSString **)error {
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqual:@"gtzip"]) {
        NSString *cache = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"BoigTitles/%lx", (unsigned long)path.hash]];
        NSDictionary *m = [self importGT:path assetsDir:cache error:error];
        return m ? [[self alloc] initWithModel:m baseDir:cache] : nil;
    }
    NSData *d = [NSData dataWithContentsOfFile:path];
    NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![m isKindOfClass:NSDictionary.class] || ![m[@"format"] isEqual:@"boig-title"]) { if (error) *error = @"No es un rótulo de Boig Caster."; return nil; }
    return [[self alloc] initWithModel:m baseDir:path.stringByDeletingLastPathComponent];
}

- (instancetype)initWithModel:(NSDictionary *)model baseDir:(NSString *)dir {
    if (!(self = [super init])) return nil;
    _model = model; _dir = dir; _roots = [NSMutableArray array]; _byName = [NSMutableDictionary dictionary];
    _anims = [NSMutableDictionary dictionary]; _unsupported = [NSMutableArray array];
    _size = CGSizeMake(num(model[@"width"], 1920), num(model[@"height"], 1080));
    for (NSDictionary *l in model[@"layers"]) { BCMNode *n = [self build:l parent:nil]; if (n) [_roots addObject:n]; }
    for (NSString *phase in @[@"in", @"out", @"loop"]) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSDictionary *a in model[phase]) {
            if (![@[@"fly", @"fade", @"reveal", @"expand", @"zoom", @"zoomFade", @"rotate", @"none", @"hidden", @"spin", @"slide", @"pulse"] containsObject:a[@"type"]]) {
                NSString *u = [NSString stringWithFormat:BCTr(@"animación %@"), a[@"type"]]; if (![_unsupported containsObject:u]) [_unsupported addObject:u]; continue;
            }
            if (_byName[a[@"target"]]) [list addObject:a];
        }
        _anims[phase] = list;
    }
    for (NSString *u in model[@"unsupported"]) if (![_unsupported containsObject:u]) [_unsupported addObject:u];
    _inDuration = [self durationOf:_anims[@"in"]]; _outDuration = [self durationOf:_anims[@"out"]];
    return self;
}
- (NSDictionary *)model { return _model; }
- (NSArray<NSString *> *)unsupported { return _unsupported; }
- (double)durationOf:(NSArray *)list { double d = 0; for (NSDictionary *a in list) d = MAX(d, num(a[@"delay"], 0) + num(a[@"duration"], .5)); return d; }
- (BOOL)hasContinuous {
    if ([_anims[@"loop"] count]) return YES;
    for (BCMNode *n in _byName.allValues) if ([n->type isEqual:@"ticker"] || n->props[@"data"]) return YES;
    return NO;
}

- (BCMNode *)build:(NSDictionary *)d parent:(BCMNode *)parent {
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    BCMNode *n = [BCMNode new]; n->type = d[@"type"] ?: @"rect"; n->name = d[@"name"]; n->parent = parent;
    n->frame = CGRectMake(num(d[@"x"], 0), num(d[@"y"], 0), num(d[@"w"], 100), num(d[@"h"], 100));
    // "dock": pega la capa al borde del lienzo (o de su grupo) sin aire: bottom, top, left, right; "fullWidth" la estira al ancho.
    CGSize box = parent ? parent->frame.size : _size;
    if ([d[@"fullWidth"] boolValue]) { n->frame.origin.x = 0; n->frame.size.width = box.width; }
    NSString *dock = d[@"dock"];
    if ([dock isEqual:@"bottom"]) n->frame.origin.y = box.height - n->frame.size.height;
    else if ([dock isEqual:@"top"]) n->frame.origin.y = 0;
    else if ([dock isEqual:@"left"]) n->frame.origin.x = 0;
    else if ([dock isEqual:@"right"]) n->frame.origin.x = box.width - n->frame.size.width;
    n->opacity = num(d[@"opacity"], 1); n->props = [d mutableCopy];
    if (n->name.length && !_byName[n->name]) _byName[n->name] = n;
    if ([n->type isEqual:@"group"]) {
        n->children = [NSMutableArray array];
        for (NSDictionary *c in d[@"children"]) { BCMNode *k = [self build:c parent:n]; if (k) [n->children addObject:k]; }
    }
    if ([n->type isEqual:@"ticker"] && d[@"template"]) {
        // La plantilla de cada elemento no forma parte del árbol: se dibuja aparte para cada elemento.
        NSMutableDictionary *saved = _byName; _byName = [NSMutableDictionary dictionary];
        n->templ = [self build:d[@"template"] parent:nil]; _byName = saved;
    }
    for (NSDictionary *e in d[@"effects"]) if (![@[@"skew", @"shadow", @"flipX"] containsObject:e[@"type"]]) {
        NSString *u = [NSString stringWithFormat:@"efecto %@", e[@"type"]]; if (![_unsupported containsObject:u]) [_unsupported addObject:u];
    }
    return n;
}

- (NSArray<NSString *> *)fieldNames {
    NSMutableArray *a = [NSMutableArray array], *stack = [NSMutableArray array];
    for (BCMNode *r in _roots.reverseObjectEnumerator) [stack addObject:r];
    while (stack.count) {
        BCMNode *n = stack.lastObject; [stack removeLastObject];
        if (n->name.length && [@[@"text", @"image", @"ticker"] containsObject:n->type] && ![a containsObject:n->name]) [a addObject:n->name];
        for (BCMNode *c in n->children.reverseObjectEnumerator) [stack addObject:c];
    }
    return a;
}
- (NSString *)valueForField:(NSString *)name {
    BCMNode *n = _byName[name];
    if ([n->props[@"data"] isEqual:@"countdown"]) return n->props[@"duration"] ?: @"05:00";
    if ([n->type isEqual:@"image"]) return n->props[@"image"];
    if ([n->type isEqual:@"ticker"]) return [n->props[@"items"] componentsJoinedByString:@"\n"];
    return n->props[@"text"];
}
- (void)setValue:(NSString *)value forField:(NSString *)name {
    BCMNode *n = _byName[name]; if (!n) return;
    if ([n->props[@"data"] isEqual:@"countdown"]) { n->props[@"duration"] = value ?: @"05:00"; [n invalidate]; return; }
    if (n->props[@"data"]) return;   // hora, fecha y cronómetro no se escriben a mano
    if ([n->type isEqual:@"image"]) n->props[@"image"] = value ?: @"";
    else if ([n->type isEqual:@"ticker"]) {
        NSString *v = [value ?: @"" stringByReplacingOccurrencesOfString:@" | " withString:@"\n"];
        NSMutableArray *items = [NSMutableArray array];
        for (NSString *s in [v componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
            if ([s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) [items addObject:s];
        n->props[@"items"] = items;
    } else n->props[@"text"] = value ?: @"";
    [n invalidate];
}
// Duración «mm:ss», «hh:mm:ss» o segundos.
static double parseDuration(NSString *s) {
    double total = 0; for (NSString *p in [[s description] componentsSeparatedByString:@":"]) total = total * 60 + p.doubleValue;
    return total;
}
static NSString *formatSeconds(double secs) {
    long v = (long)MAX(0, secs);
    return v >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", v / 3600, (v / 60) % 60, v % 60] : [NSString stringWithFormat:@"%02ld:%02ld", v / 60, v % 60];
}
- (NSString *)dataText:(BCMNode *)n clock:(double)clock {
    NSString *k = n->props[@"data"], *fmt = n->props[@"format"];
    if ([k isEqual:@"clock"] || [k isEqual:@"date"]) {
        static NSMutableDictionary *cache; static NSLock *lock; static dispatch_once_t once;
        dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; lock = [NSLock new]; });
        NSString *f = fmt.length ? fmt : [k isEqual:@"clock"] ? @"HH:mm" : @"EEEE d 'de' MMMM";
        [lock lock];
        NSDateFormatter *df = cache[f];
        if (!df) { df = [NSDateFormatter new]; df.locale = [NSLocale localeWithLocaleIdentifier:@"es_ES"]; df.dateFormat = f; cache[f] = df; }
        NSString *out = [df stringFromDate:NSDate.date];
        [lock unlock];
        return out;
    }
    if ([k isEqual:@"countdown"]) {
        NSString *until = n->props[@"until"];
        if ([until isKindOfClass:NSString.class] && until.length) {   // hasta una hora del día (hh:mm)
            NSDateComponents *c = [NSCalendar.currentCalendar components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:NSDate.date];
            double now = c.hour * 3600 + c.minute * 60 + c.second, target = parseDuration(until) * 60;
            double rem = target - now; if (rem < 0) rem += 86400;
            return formatSeconds(rem);
        }
        return formatSeconds(ceil(parseDuration(n->props[@"duration"] ?: @"05:00") - clock));
    }
    if ([k isEqual:@"stopwatch"]) return formatSeconds(floor(clock));
    return n->props[@"text"] ?: @"";
}
- (NSString *)resolve:(NSString *)path {
    if (!path.length) return nil;
    return path.isAbsolutePath ? path : [_dir stringByAppendingPathComponent:path];
}

#pragma mark Dibujo de cada capa (en CPU, una vez)

- (void)fillPath:(CGPathRef)path brush:(NSDictionary *)b box:(CGRect)box in:(CGContextRef)c {
    if (![b isKindOfClass:NSDictionary.class]) return;
    if (b[@"color"] && !b[@"gradient"] && !b[@"image"]) {
        CGColorRef col = colorFrom(b[@"color"]); if (!col) return;
        CGContextAddPath(c, path); CGContextSetFillColorWithColor(c, col); CGContextFillPath(c); CGColorRelease(col); return;
    }
    CGContextSaveGState(c); CGContextAddPath(c, path); CGContextClip(c);
    if (b[@"image"]) {
        CGImageRef img = loadImage([self resolve:b[@"image"]]);
        if (img) { CGContextTranslateCTM(c, 0, CGRectGetMaxY(box) + box.origin.y); CGContextScaleCTM(c, 1, -1); CGContextDrawImage(c, box, img); CGImageRelease(img); }
    } else if (b[@"gradient"]) {
        NSArray *stops = b[@"stops"]; NSMutableArray *cols = [NSMutableArray array]; CGFloat locs[32]; NSUInteger k = 0;
        for (NSArray *s in stops) { if (k >= 32) break; CGColorRef col = colorFrom(s[1]); if (!col) continue; [cols addObject:(__bridge_transfer id)col]; locs[k++] = num(s[0], 0); }
        if (cols.count == 1) [cols addObject:cols[0]], locs[k++] = 1;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)cols, locs); CGColorSpaceRelease(cs);
        NSArray *s0 = b[@"start"] ?: @[@0, @.5], *s1 = b[@"end"] ?: @[@1, @.5];
        CGPoint p0 = CGPointMake(box.origin.x + num(s0[0], 0) * box.size.width, box.origin.y + num(s0[1], 0) * box.size.height);
        CGPoint p1 = CGPointMake(box.origin.x + num(s1[0], 1) * box.size.width, box.origin.y + num(s1[1], 0) * box.size.height);
        if ([b[@"gradient"] isEqual:@"radial"]) {
            CGPoint c0 = CGPointMake(CGRectGetMidX(box), CGRectGetMidY(box));
            CGContextDrawRadialGradient(c, g, c0, 0, c0, MAX(box.size.width, box.size.height) / 2, kCGGradientDrawsAfterEndLocation);
        } else CGContextDrawLinearGradient(c, g, p0, p1, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g);
    }
    CGContextRestoreGState(c);
}
- (CGPathRef)copyShape:(BCMNode *)n inset:(CGFloat)inset {
    CGRect r = CGRectInset(CGRectMake(0, 0, n->frame.size.width, n->frame.size.height), inset, inset);
    if (r.size.width <= 0 || r.size.height <= 0) return NULL;
    if ([n->type isEqual:@"ellipse"]) return CGPathCreateWithEllipseInRect(r, NULL);
    if ([n->type isEqual:@"triangle"] || [n->type isEqual:@"rtriangle"]) {
        CGMutablePathRef p = CGPathCreateMutable();
        if ([n->type isEqual:@"triangle"]) CGPathMoveToPoint(p, NULL, CGRectGetMidX(r), CGRectGetMinY(r));
        else CGPathMoveToPoint(p, NULL, CGRectGetMinX(r), CGRectGetMinY(r));
        CGPathAddLineToPoint(p, NULL, CGRectGetMaxX(r), CGRectGetMaxY(r)); CGPathAddLineToPoint(p, NULL, CGRectGetMinX(r), CGRectGetMaxY(r));
        CGPathCloseSubpath(p); return p;
    }
    double rad = MIN(num(n->props[@"radius"], 0), MIN(r.size.width, r.size.height) / 2);
    return rad > 0 ? CGPathCreateWithRoundedRect(r, rad, rad, NULL) : CGPathCreateWithRect(r, NULL);
}
// Texto en su caja (coordenadas con origen arriba): alineación, ajuste de líneas y reducción para que quepa.
- (void)drawText:(BCMNode *)n in:(CGContextRef)c box:(CGRect)box {
    NSString *text = n->props[@"text"] ?: @""; if (!text.length) return;
    if ([n->props[@"font"] hasPrefix:@"Bebas"] || [n->props[@"upper"] boolValue]) text = text.uppercaseString;   // Bebas solo tiene mayúsculas; su sustituta no
    CGFloat size = num(n->props[@"size"], 48); BOOL wrap = n->props[@"wrap"] ? [n->props[@"wrap"] boolValue] : NO;
    NSString *al = n->props[@"align"] ?: @"left", *va = n->props[@"valign"] ?: @"top";
    CTTextAlignment align = [al isEqual:@"center"] ? kCTTextAlignmentCenter : [al isEqual:@"right"] ? kCTTextAlignmentRight : kCTTextAlignmentLeft;
    CGColorRef col = colorFrom(n->props[@"fill"][@"color"] ?: @"#FFFFFFFF") ?: CGColorCreateSRGB(1, 1, 1, 1);
    double strokeW = num(n->props[@"strokeWidth"], 0); CGColorRef scol = strokeW > 0 ? colorFrom(n->props[@"stroke"][@"color"]) : NULL;
    CFAttributedStringRef as = NULL; CTFramesetterRef fs = NULL; CGSize fit = CGSizeZero;
    for (int pass = 0; pass < 24; pass++) {
        CTFontRef f = makeFont(n->props[@"font"], size, [n->props[@"bold"] boolValue], [n->props[@"italic"] boolValue]);
        CGFloat lineMul = num(n->props[@"lineHeight"], 0);
        CTParagraphStyleSetting set[] = {{kCTParagraphStyleSpecifierAlignment, sizeof(align), &align}, {kCTParagraphStyleSpecifierLineHeightMultiple, sizeof(lineMul), &lineMul}};
        CTParagraphStyleRef ps = CTParagraphStyleCreate(set, lineMul > 0 ? 2 : 1);
        NSMutableDictionary *at = [@{(id)kCTFontAttributeName: (__bridge id)f, (id)kCTForegroundColorAttributeName: (__bridge id)col, (id)kCTParagraphStyleAttributeName: (__bridge id)ps} mutableCopy];
        double tracking = num(n->props[@"tracking"], 0);   // espaciado entre letras en milésimas de em (como en diseño)
        if (tracking) at[(id)kCTKernAttributeName] = @(tracking / 1000.0 * size);
        if (scol) { at[(id)kCTStrokeColorAttributeName] = (__bridge id)scol; at[(id)kCTStrokeWidthAttributeName] = @(-strokeW / size * 100); }
        if (as) CFRelease(as); if (fs) CFRelease(fs);
        as = CFAttributedStringCreate(NULL, (__bridge CFStringRef)text, (__bridge CFDictionaryRef)at);
        fs = CTFramesetterCreateWithAttributedString(as);
        CFRelease(f); CFRelease(ps);
        fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, 0), NULL, CGSizeMake(wrap ? box.size.width : CGFLOAT_MAX, CGFLOAT_MAX), NULL);
        BOOL shrink = n->props[@"shrink"] ? [n->props[@"shrink"] boolValue] : YES;
        if (!shrink || (fit.width <= box.size.width + .5 && fit.height <= box.size.height * 1.25 + .5) || size < 6) break;
        size *= .92;
    }
    CGFloat y = [va isEqual:@"center"] ? (box.size.height - fit.height) / 2 : [va isEqual:@"bottom"] ? box.size.height - fit.height : 0;
    CGRect frameRect = CGRectMake(box.origin.x, box.origin.y + y, box.size.width, ceil(fit.height) + 2);
    if (!wrap) {   // sin ajuste de línea: el marco se ensancha para que CoreText no parta la línea, respetando la alineación
        CGFloat fw = ceil(fit.width) + 4, x = [al isEqual:@"center"] ? (box.size.width - fw) / 2 : [al isEqual:@"right"] ? box.size.width - fw : 0;
        frameRect = CGRectMake(box.origin.x + x, frameRect.origin.y, fw, frameRect.size.height);
    }
    // CoreText dibuja con el origen abajo: se invierte solo para el texto.
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 0, CGRectGetMaxY(frameRect) + frameRect.origin.y); CGContextScaleCTM(c, 1, -1);
    CGPathRef p = CGPathCreateWithRect(frameRect, NULL);
    CTFrameRef fr = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), p, NULL);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CTFrameDraw(fr, c);
    CFRelease(fr); CGPathRelease(p); CGContextRestoreGState(c);
    CFRelease(as); CFRelease(fs); CGColorRelease(col); if (scol) CGColorRelease(scol);
}
// Iconos vectoriales propios de Boig (cuadrícula de 24): trazo redondeado o relleno, con el color de "fill".
- (void)drawIcon:(BCMNode *)n in:(CGContextRef)c box:(CGRect)box {
    NSString *name = n->props[@"icon"] ?: @"star";
    CGColorRef col = colorFrom(n->props[@"fill"][@"color"] ?: @"#FFFFFFFF") ?: CGColorCreateSRGB(1, 1, 1, 1);
    CGFloat k = MIN(box.size.width, box.size.height) / 24.0;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, box.origin.x + (box.size.width - 24 * k) / 2, box.origin.y + (box.size.height - 24 * k) / 2); CGContextScaleCTM(c, k, k);
    CGContextSetStrokeColorWithColor(c, col); CGContextSetFillColorWithColor(c, col);
    CGContextSetLineWidth(c, num(n->props[@"weight"], 2)); CGContextSetLineCap(c, kCGLineCapRound); CGContextSetLineJoin(c, kCGLineJoinRound);
    CGMutablePathRef p = CGPathCreateMutable(); BOOL fill = NO;
    if ([name isEqual:@"clock"]) { CGPathAddEllipseInRect(p, NULL, CGRectMake(3, 3, 18, 18)); CGPathMoveToPoint(p, NULL, 12, 7); CGPathAddLineToPoint(p, NULL, 12, 12); CGPathAddLineToPoint(p, NULL, 15.5, 14); }
    else if ([name isEqual:@"pin"]) {
        CGPathMoveToPoint(p, NULL, 12, 22); CGPathAddCurveToPoint(p, NULL, 12, 22, 4, 14.5, 4, 9.5); CGPathAddArc(p, NULL, 12, 9.5, 8, M_PI, 0, NO);
        CGPathAddCurveToPoint(p, NULL, 20, 14.5, 12, 22, 12, 22); CGPathCloseSubpath(p); CGPathAddEllipseInRect(p, NULL, CGRectMake(9, 6.5, 6, 6));
    } else if ([name isEqual:@"mic"]) {
        CGPathAddRoundedRect(p, NULL, CGRectMake(8.5, 2.5, 7, 12), 3.5, 3.5); CGPathMoveToPoint(p, NULL, 5, 11);
        CGPathAddCurveToPoint(p, NULL, 5, 15.5, 8, 18, 12, 18); CGPathAddCurveToPoint(p, NULL, 16, 18, 19, 15.5, 19, 11);
        CGPathMoveToPoint(p, NULL, 12, 18); CGPathAddLineToPoint(p, NULL, 12, 21.5); CGPathMoveToPoint(p, NULL, 8.5, 21.5); CGPathAddLineToPoint(p, NULL, 15.5, 21.5);
    } else if ([name isEqual:@"user"]) {
        CGPathAddEllipseInRect(p, NULL, CGRectMake(8, 3, 8, 8)); CGPathMoveToPoint(p, NULL, 4, 21);
        CGPathAddCurveToPoint(p, NULL, 4, 16.5, 7.5, 14, 12, 14); CGPathAddCurveToPoint(p, NULL, 16.5, 14, 20, 16.5, 20, 21);
    } else if ([name isEqual:@"chat"]) {
        CGPathAddRoundedRect(p, NULL, CGRectMake(3, 4, 18, 13), 4, 4); CGPathMoveToPoint(p, NULL, 8, 17); CGPathAddLineToPoint(p, NULL, 7, 21); CGPathAddLineToPoint(p, NULL, 12, 17);
    } else if ([name isEqual:@"heart"]) {
        fill = YES; CGPathMoveToPoint(p, NULL, 12, 20.5); CGPathAddCurveToPoint(p, NULL, 5, 15.5, 2.5, 12, 2.5, 8.5);
        CGPathAddCurveToPoint(p, NULL, 2.5, 5.5, 4.8, 3.5, 7.5, 3.5); CGPathAddCurveToPoint(p, NULL, 9.4, 3.5, 11, 4.6, 12, 6.2);
        CGPathAddCurveToPoint(p, NULL, 13, 4.6, 14.6, 3.5, 16.5, 3.5); CGPathAddCurveToPoint(p, NULL, 19.2, 3.5, 21.5, 5.5, 21.5, 8.5);
        CGPathAddCurveToPoint(p, NULL, 21.5, 12, 19, 15.5, 12, 20.5); CGPathCloseSubpath(p);
    } else if ([name isEqual:@"star"]) {
        fill = YES; for (int i = 0; i < 10; i++) { double r = i % 2 ? 4.3 : 10, a = -M_PI / 2 + i * M_PI / 5; CGPoint q = CGPointMake(12 + r * cos(a), 12.6 + r * sin(a));
            if (i) CGPathAddLineToPoint(p, NULL, q.x, q.y); else CGPathMoveToPoint(p, NULL, q.x, q.y); } CGPathCloseSubpath(p);
    } else if ([name isEqual:@"calendar"]) {
        CGPathAddRoundedRect(p, NULL, CGRectMake(3.5, 5, 17, 16), 3, 3); CGPathMoveToPoint(p, NULL, 3.5, 10); CGPathAddLineToPoint(p, NULL, 20.5, 10);
        CGPathMoveToPoint(p, NULL, 8, 3); CGPathAddLineToPoint(p, NULL, 8, 7); CGPathMoveToPoint(p, NULL, 16, 3); CGPathAddLineToPoint(p, NULL, 16, 7);
    } else if ([name isEqual:@"play"]) { fill = YES; CGPathMoveToPoint(p, NULL, 7, 4.5); CGPathAddLineToPoint(p, NULL, 19.5, 12); CGPathAddLineToPoint(p, NULL, 7, 19.5); CGPathCloseSubpath(p); }
    else if ([name isEqual:@"bolt"]) { fill = YES; CGPoint q[] = {{13.5, 2}, {4.5, 13.5}, {11, 13.5}, {10, 22}, {19.5, 10}, {13, 10}}; CGPathAddLines(p, NULL, q, 6); CGPathCloseSubpath(p); }
    else if ([name isEqual:@"check"]) { CGPathMoveToPoint(p, NULL, 4.5, 12.5); CGPathAddLineToPoint(p, NULL, 9.5, 17.5); CGPathAddLineToPoint(p, NULL, 19.5, 6.5); }
    else if ([name isEqual:@"arrow"]) { CGPathMoveToPoint(p, NULL, 4, 12); CGPathAddLineToPoint(p, NULL, 20, 12); CGPathMoveToPoint(p, NULL, 13.5, 5.5); CGPathAddLineToPoint(p, NULL, 20, 12); CGPathAddLineToPoint(p, NULL, 13.5, 18.5); }
    else if ([name isEqual:@"globe"]) {
        CGPathAddEllipseInRect(p, NULL, CGRectMake(3, 3, 18, 18)); CGPathAddEllipseInRect(p, NULL, CGRectMake(8, 3, 8, 18));
        CGPathMoveToPoint(p, NULL, 3, 12); CGPathAddLineToPoint(p, NULL, 21, 12);
    } else if ([name isEqual:@"bell"]) {
        CGPathMoveToPoint(p, NULL, 5, 17); CGPathAddLineToPoint(p, NULL, 19, 17); CGPathAddCurveToPoint(p, NULL, 17.5, 15.5, 17.5, 13.5, 17.5, 10);
        CGPathAddCurveToPoint(p, NULL, 17.5, 6.5, 15, 4, 12, 4); CGPathAddCurveToPoint(p, NULL, 9, 4, 6.5, 6.5, 6.5, 10);
        CGPathAddCurveToPoint(p, NULL, 6.5, 13.5, 6.5, 15.5, 5, 17); CGPathMoveToPoint(p, NULL, 10, 20.5); CGPathAddLineToPoint(p, NULL, 14, 20.5);
    } else if ([name isEqual:@"live"]) { fill = YES; CGPathAddEllipseInRect(p, NULL, CGRectMake(6, 6, 12, 12)); }
    else if ([name isEqual:@"at"]) {
        CGPathAddEllipseInRect(p, NULL, CGRectMake(8.5, 8.5, 7, 7)); CGPathMoveToPoint(p, NULL, 15.5, 8.5); CGPathAddLineToPoint(p, NULL, 15.5, 13.5);
        CGPathAddCurveToPoint(p, NULL, 15.5, 16.5, 20.5, 16.5, 20.5, 12); CGPathAddArc(p, NULL, 12, 12, 8.5, 0, -M_PI * 1.75, YES);
    } else if ([name isEqual:@"trophy"]) {
        CGPathMoveToPoint(p, NULL, 7, 4); CGPathAddLineToPoint(p, NULL, 17, 4); CGPathAddLineToPoint(p, NULL, 17, 9); CGPathAddCurveToPoint(p, NULL, 17, 12, 14.8, 14, 12, 14);
        CGPathAddCurveToPoint(p, NULL, 9.2, 14, 7, 12, 7, 9); CGPathCloseSubpath(p);
        CGPathMoveToPoint(p, NULL, 7, 6); CGPathAddCurveToPoint(p, NULL, 3, 6, 3, 11, 7.5, 11); CGPathMoveToPoint(p, NULL, 17, 6); CGPathAddCurveToPoint(p, NULL, 21, 6, 21, 11, 16.5, 11);
        CGPathMoveToPoint(p, NULL, 12, 14); CGPathAddLineToPoint(p, NULL, 12, 18); CGPathMoveToPoint(p, NULL, 8, 20.5); CGPathAddLineToPoint(p, NULL, 16, 20.5);
    } else { fill = YES; CGPathAddEllipseInRect(p, NULL, CGRectMake(4, 4, 16, 16)); }
    CGContextAddPath(c, p); if (fill) CGContextFillPath(c); else CGContextStrokePath(c);
    CGPathRelease(p); CGContextRestoreGState(c); CGColorRelease(col);
}
// Dibuja la capa (no grupo) en una imagen propia con márgenes para sombra e inclinación.
- (void)rasterize:(BCMNode *)n {
    if (n->raster || [n->type isEqual:@"group"] || [n->type isEqual:@"ticker"]) return;
    CGSize s = n->frame.size; if (s.width < 1 || s.height < 1) return;
    CGFloat m = 2; double skewX = 0, skewY = 0; NSDictionary *shadow = nil; BOOL flip = NO;
    for (NSDictionary *e in n->props[@"effects"]) {
        if ([e[@"type"] isEqual:@"skew"]) { skewX = num(e[@"x"], 0); skewY = num(e[@"y"], 0); }
        if ([e[@"type"] isEqual:@"shadow"]) shadow = e;
        if ([e[@"type"] isEqual:@"flipX"]) flip = YES;
    }
    CGFloat skx = tan(skewX * M_PI / 180) * s.height, sky = tan(skewY * M_PI / 180) * s.width;
    m += ceil(fabs(skx) / 2 + fabs(sky) / 2);
    if (shadow) m += ceil(num(shadow[@"blur"], 8) * 1.5 + num(shadow[@"distance"], 6));
    CGContextRef c = scaledBitmap(s.width + 2 * m, s.height + 2 * m, self.k);
    CGContextTranslateCTM(c, 0, s.height + 2 * m); CGContextScaleCTM(c, 1, -1);       // origen arriba
    CGContextTranslateCTM(c, m, m);
    if (skx || sky || flip) {
        CGAffineTransform t = CGAffineTransformMakeTranslation(s.width / 2, s.height / 2);
        t = CGAffineTransformConcat(CGAffineTransformMake(flip ? -1 : 1, tan(skewY * M_PI / 180), -tan(skewX * M_PI / 180), 1, 0, 0), t);
        t = CGAffineTransformTranslate(t, -s.width / 2, -s.height / 2);
        CGContextConcatCTM(c, t);
    }
    if (shadow) {
        double ang = num(shadow[@"angle"], 45) * M_PI / 180, dist = num(shadow[@"distance"], 6);
        CGColorRef sc = colorFrom(shadow[@"color"] ?: @"#99000000") ?: CGColorCreateSRGB(0, 0, 0, .6);
        CGContextSetShadowWithColor(c, CGSizeMake(cos(ang) * dist, sin(ang) * dist), num(shadow[@"blur"], 8), sc); CGColorRelease(sc);
        CGContextBeginTransparencyLayer(c, NULL);
    }
    CGRect box = CGRectMake(0, 0, s.width, s.height);
    if ([n->type isEqual:@"text"]) [self drawText:n in:c box:box];
    else if ([n->type isEqual:@"icon"]) [self drawIcon:n in:c box:box];
    else if ([n->type isEqual:@"image"]) {
        CGImageRef img = loadImage([self resolve:n->props[@"image"]]);
        if (img) {
            CGFloat iw = CGImageGetWidth(img), ih = CGImageGetHeight(img), k = MIN(s.width / iw, s.height / ih);
            NSString *fit = n->props[@"fit"] ?: @"uniform";
            if ([fit isEqual:@"fill"]) k = MAX(s.width / iw, s.height / ih);
            CGRect r = [fit isEqual:@"stretch"] ? box : CGRectMake((s.width - iw * k) / 2, (s.height - ih * k) / 2, iw * k, ih * k);
            CGContextSaveGState(c); CGContextClipToRect(c, box);
            CGContextTranslateCTM(c, 0, CGRectGetMaxY(r) + r.origin.y); CGContextScaleCTM(c, 1, -1);
            CGContextDrawImage(c, r, img); CGContextRestoreGState(c); CGImageRelease(img);
        }
    } else {
        CGPathRef p = [self copyShape:n inset:0];
        if (p) { [self fillPath:p brush:n->props[@"fill"] box:box in:c]; CGPathRelease(p); }
        double sw = num(n->props[@"strokeWidth"], 0);
        CGColorRef sc = sw > 0 ? colorFrom(n->props[@"stroke"][@"color"]) : NULL;
        CGPathRef sp = sc ? [self copyShape:n inset:sw / 2] : NULL;
        if (sp) { CGContextAddPath(c, sp); CGContextSetStrokeColorWithColor(c, sc); CGContextSetLineWidth(c, sw); CGContextStrokePath(c); CGPathRelease(sp); }
        if (sc) CGColorRelease(sc);
    }
    if (shadow) CGContextEndTransparencyLayer(c);
    n->raster = CGBitmapContextCreateImage(c); n->rasterOrigin = CGPointMake(-m, -m);
    CGContextRelease(c);
}

#pragma mark Ticker

// Cada elemento se dibuja una vez: con la plantilla (campos por nombre) o como una línea de texto.
- (void)prepareTicker:(BCMNode *)n {
    if (n->tickerImages) return;
    n->tickerImages = [NSMutableArray array];
    NSArray *items = n->props[@"items"] ?: @[];
    BOOL vertical = [n->props[@"direction"] isEqual:@"top"];
    CGFloat gap = num(n->props[@"gap"], vertical ? 0 : num(n->props[@"size"], 48) * 1.2), total = 0;
    // "separator": símbolo entre noticias (p. ej. «•» o «◆»), con su propio color ("separatorColor").
    CGImageRef sep = NULL; NSString *sepText = n->props[@"separator"];
    if (!vertical && !n->templ && [sepText isKindOfClass:NSString.class] && sepText.length) {
        BCMNode *line = [BCMNode new]; line->type = @"text"; line->props = [n->props mutableCopy];
        line->props[@"text"] = sepText; line->props[@"shrink"] = @NO; line->props[@"align"] = @"left"; line->props[@"valign"] = @"center";
        if (n->props[@"separatorColor"]) line->props[@"fill"] = @{@"color": n->props[@"separatorColor"]};
        [line->props removeObjectForKey:@"effects"];
        CTFontRef f = makeFont(n->props[@"font"], num(n->props[@"size"], 48), [n->props[@"bold"] boolValue], NO);
        NSAttributedString *as = [[NSAttributedString alloc] initWithString:sepText attributes:@{(id)kCTFontAttributeName: (__bridge id)f}];
        CTLineRef l = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
        line->frame = CGRectMake(0, 0, ceil(CTLineGetTypographicBounds(l, NULL, NULL, NULL)) + 4, n->frame.size.height); CFRelease(l); CFRelease(f);
        [self rasterize:line]; sep = line->raster ? CGImageRetain(line->raster) : NULL;
    }
    for (id item in items) {
        CGImageRef img = NULL;
        if (n->templ) {
            BCMNode *t = n->templ; NSDictionary *values = [item isKindOfClass:NSDictionary.class] ? item : nil;
            NSMutableArray *stack = [NSMutableArray arrayWithObject:t]; BOOL first = YES;
            while (stack.count) { BCMNode *x = stack.lastObject; [stack removeLastObject]; [stack addObjectsFromArray:x->children ?: @[]];
                if ([x->type isEqual:@"text"]) { NSString *v = values ? values[x->name] : (first ? item : nil); if (first && !values) first = NO; if (v) { x->props[@"text"] = v; [x invalidate]; } else if (!values) { x->props[@"text"] = @""; [x invalidate]; } } }
            CGContextRef c = scaledBitmap(t->frame.size.width, t->frame.size.height, self.k);
            CGContextTranslateCTM(c, 0, t->frame.size.height); CGContextScaleCTM(c, 1, -1);
            BCMState rest = {0, 0, 1, 1, 0, 0, 0, 1, CGRectMake(0, 0, 1, 1), NO};
            CGContextTranslateCTM(c, -t->frame.origin.x, -t->frame.origin.y);
            [self drawNode:t in:c t:0 phase:BCMotionShown clock:0 inherited:rest];
            img = CGBitmapContextCreateImage(c); CGContextRelease(c);
        } else {
            BCMNode *line = [BCMNode new]; line->type = @"text"; line->props = [n->props mutableCopy];
            line->props[@"text"] = [item description]; line->props[@"wrap"] = @(vertical); line->props[@"shrink"] = @NO;
            line->props[@"align"] = vertical ? (n->props[@"align"] ?: @"center") : @"left"; line->props[@"valign"] = @"center";
            CTFontRef f = makeFont(n->props[@"font"], num(n->props[@"size"], 48), [n->props[@"bold"] boolValue], NO);
            NSAttributedString *as = [[NSAttributedString alloc] initWithString:[item description] attributes:@{(id)kCTFontAttributeName: (__bridge id)f}];
            CTLineRef l = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            CGFloat w = ceil(CTLineGetTypographicBounds(l, NULL, NULL, NULL)) + 4; CFRelease(l); CFRelease(f);
            line->frame = vertical ? CGRectMake(0, 0, n->frame.size.width, n->frame.size.height) : CGRectMake(0, 0, w, n->frame.size.height);
            [self rasterize:line]; img = line->raster ? CGImageRetain(line->raster) : NULL;
        }
        if (img) { [n->tickerImages addObject:(__bridge id)img]; total += (vertical ? CGImageGetHeight(img) : CGImageGetWidth(img)) / self.k + gap; }
        if (img && sep) { [n->tickerImages addObject:(__bridge id)CGImageRetain(sep)]; total += CGImageGetWidth(sep) / self.k + gap; }
    }
    if (sep) CGImageRelease(sep);
    n->tickerContent = vertical ? CGSizeMake(n->frame.size.width, total) : CGSizeMake(total, n->frame.size.height);
}
- (void)drawTicker:(BCMNode *)n in:(CGContextRef)c clock:(double)clock {
    [self prepareTicker:n];
    if (!n->tickerImages.count) return;
    BOOL vertical = [n->props[@"direction"] isEqual:@"top"];
    CGFloat gap = num(n->props[@"gap"], vertical ? 0 : num(n->props[@"size"], 48) * 1.2);
    CGFloat len = vertical ? n->tickerContent.height : n->tickerContent.width, view = vertical ? n->frame.size.height : n->frame.size.width;
    if (len <= 0) return;
    // Entra por el borde (derecho o inferior) y sale por el opuesto; después se repite sin hueco.
    double pos = fmod(clock * num(n->props[@"speed"], 120), len);
    CGContextSaveGState(c); CGContextClipToRect(c, CGRectMake(0, 0, n->frame.size.width, n->frame.size.height));
    CGFloat start = view - pos;
    for (CGFloat base = start; base < view; base += len) {
        if (base + len < 0) continue;
        CGFloat o = base;
        for (id i in n->tickerImages) {
            CGImageRef img = (__bridge CGImageRef)i; CGFloat iw = CGImageGetWidth(img) / self.k, ih = CGImageGetHeight(img) / self.k;
            CGFloat ext = vertical ? ih : iw;
            if (o + ext > 0 && o < view) {
                CGRect r = vertical ? CGRectMake((n->frame.size.width - iw) / 2, o, iw, ih) : CGRectMake(o, (n->frame.size.height - ih) / 2, iw, ih);
                CGContextSaveGState(c); CGContextTranslateCTM(c, 0, CGRectGetMaxY(r) + r.origin.y); CGContextScaleCTM(c, 1, -1);
                CGContextDrawImage(c, r, img); CGContextRestoreGState(c);
            }
            o += ext + gap;
        }
    }
    CGContextRestoreGState(c);
}

#pragma mark Animación y composición

- (void)apply:(NSDictionary *)a to:(BCMNode *)n h:(double)h state:(BCMState *)st {
    NSString *type = a[@"type"], *dir = a[@"direction"] ?: @"";
    CGSize sz = n->frame.size;
    double vx = [dir containsString:@"eft"] ? -1 : [dir containsString:@"ight"] ? 1 : 0;   // left/topLeft… · right/bottomRight…
    double vy = [dir hasPrefix:@"top"] ? -1 : [dir hasPrefix:@"bottom"] ? 1 : 0;
    if ([type isEqual:@"fly"]) {
        if (!vx && !vy) vx = -1;
        // Sale del lienzo entero por ese lado.
        CGRect R = [n absoluteFrame];
        double dx = vx < 0 ? -CGRectGetMaxX(R) : vx > 0 ? _size.width - R.origin.x : 0;
        double dy = vy < 0 ? -CGRectGetMaxY(R) : vy > 0 ? _size.height - R.origin.y : 0;
        st->dx += dx * h; st->dy += dy * h;
    } else if ([type isEqual:@"fade"]) st->alpha *= 1 - h;
    else if ([type isEqual:@"slide"]) {   // desplazamiento corto con fundido
        if (!vx && !vy) vy = 1;
        double d = num(a[@"distance"], 60); st->dx += vx * d * h; st->dy += vy * d * h; st->alpha *= MAX(0, MIN(1, 1 - h));
    }
    else if ([type isEqual:@"reveal"]) {
        double v = 1 - h; CGRect cl = st->clip;
        if ([dir isEqual:@"center"] || !dir.length) { double w = cl.size.width * v; cl.origin.x += (cl.size.width - w) / 2; cl.size.width = w; }
        else {
            if (vy < 0) cl.size.height *= v;
            else if (vy > 0) { double hgt = cl.size.height * v; cl.origin.y += cl.size.height - hgt; cl.size.height = hgt; }
            if (vx > 0) { double w = cl.size.width * v; cl.origin.x += cl.size.width - w; cl.size.width = w; }
            else if (vx < 0) cl.size.width *= v;
        }
        st->clip = cl;
    } else if ([type isEqual:@"expand"] || [type isEqual:@"zoom"] || [type isEqual:@"zoomFade"]) {
        double k = 1 - h;
        if ([type isEqual:@"zoomFade"]) { k = 1 + .35 * h; st->alpha *= 1 - h; }
        BOOL onlyX = [type isEqual:@"expand"] && vx && !vy, onlyY = [type isEqual:@"expand"] && vy && !vx;
        if (!onlyY) st->sx *= k; if (!onlyX) st->sy *= k;
        st->ax = [type isEqual:@"expand"] ? (vx < 0 ? 0 : vx > 0 ? sz.width : sz.width / 2) : sz.width / 2;
        st->ay = [type isEqual:@"expand"] ? (vy < 0 ? 0 : vy > 0 ? sz.height : sz.height / 2) : sz.height / 2;
    } else if ([type isEqual:@"rotate"]) { st->rot += (vx > 0 ? 90 : -90) * h; st->ax = sz.width / 2; st->ay = sz.height / 2; st->alpha *= MIN(1, (1 - h) * 3); }
    else if ([type isEqual:@"none"] || [type isEqual:@"hidden"]) { if (h >= 1) st->hidden = YES; }
}
- (BCMState)stateOf:(BCMNode *)n t:(double)t phase:(BCMotionPhase)phase clock:(double)clock {
    BCMState st = {0, 0, 1, 1, n->frame.size.width / 2, n->frame.size.height / 2, 0, n->opacity, CGRectMake(0, 0, 1, 1), NO};
    if (!n->name.length) return st;
    if (phase == BCMotionIn || phase == BCMotionOut) {
        for (NSDictionary *a in _anims[phase == BCMotionIn ? @"in" : @"out"]) {
            if (![a[@"target"] isEqual:n->name]) continue;
            double delay = num(a[@"delay"], 0), dur = num(a[@"duration"], .5);
            double local = dur > 0 ? (t - delay) / dur : (t >= delay ? 1 : 0);
            double e = ease(a[@"ease"], local);
            BOOL step = [a[@"type"] isEqual:@"none"] || [a[@"type"] isEqual:@"hidden"];
            // Entrada: oculto/fuera (h = 1) hasta llegar a su sitio (h = 0). Salida: al revés.
            double h = phase == BCMotionIn ? (step ? (t >= delay ? 0 : 1) : 1 - e) : (step ? (t >= delay + dur ? 1 : 0) : e);
            [self apply:a to:n h:h state:&st];
        }
    }
    for (NSDictionary *a in _anims[@"loop"]) {
        if (![a[@"target"] isEqual:n->name]) continue;
        if ([a[@"type"] isEqual:@"spin"]) st.rot += 360 * num(a[@"speed"], .25) * clock;
        else if ([a[@"type"] isEqual:@"pulse"]) { double lo = num(a[@"min"], .35); st.alpha *= lo + (1 - lo) * (.5 + .5 * cos(2 * M_PI * num(a[@"speed"], .8) * clock)); }
    }
    return st;
}
- (void)drawNode:(BCMNode *)n in:(CGContextRef)c t:(double)t phase:(BCMotionPhase)phase clock:(double)clock inherited:(BCMState)parentState {
    if ([n->props[@"visible"] isEqual:@NO]) return;
    BCMState st = [self stateOf:n t:t phase:phase clock:clock];
    if (st.hidden || st.alpha <= 0.001 || st.sx == 0 || st.sy == 0 || st.clip.size.width <= 0 || st.clip.size.height <= 0) return;
    CGSize sz = n->frame.size;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, n->frame.origin.x + st.dx, n->frame.origin.y + st.dy);
    if (st.rot || st.sx != 1 || st.sy != 1) {
        CGContextTranslateCTM(c, st.ax, st.ay); CGContextRotateCTM(c, st.rot * M_PI / 180); CGContextScaleCTM(c, st.sx, st.sy); CGContextTranslateCTM(c, -st.ax, -st.ay);
    }
    if (!CGRectEqualToRect(st.clip, CGRectMake(0, 0, 1, 1)))
        CGContextClipToRect(c, CGRectMake(st.clip.origin.x * sz.width, st.clip.origin.y * sz.height, st.clip.size.width * sz.width, st.clip.size.height * sz.height));
    BOOL group = [n->type isEqual:@"group"];
    if (group && st.alpha < .999) { CGContextSetAlpha(c, st.alpha); CGContextBeginTransparencyLayer(c, NULL); CGContextSetAlpha(c, 1); }
    else CGContextSetAlpha(c, st.alpha);
    if (group) {
        if ([n->props[@"clip"] boolValue]) CGContextClipToRect(c, CGRectMake(0, 0, sz.width, sz.height));
        for (BCMNode *k in n->children) [self drawNode:k in:c t:t phase:phase clock:clock inherited:st];
        if (st.alpha < .999) CGContextEndTransparencyLayer(c);
    } else if ([n->type isEqual:@"ticker"]) {
        [self drawTicker:n in:c clock:clock];
    } else {
        if (n->props[@"data"]) {   // hora, fecha, cuenta atrás o cronómetro: se vuelve a dibujar solo cuando cambia el texto
            NSString *v = [self dataText:n clock:clock];
            if (![v isEqual:n->props[@"text"]]) { n->props[@"text"] = v; [n invalidate]; }
        }
        [self rasterize:n];
        if (n->raster) {
            CGRect r = CGRectMake(n->rasterOrigin.x, n->rasterOrigin.y, CGImageGetWidth(n->raster) / self.k, CGImageGetHeight(n->raster) / self.k);
            CGContextTranslateCTM(c, 0, CGRectGetMaxY(r) + r.origin.y); CGContextScaleCTM(c, 1, -1);
            CGContextDrawImage(c, r, n->raster);
        }
    }
    CGContextRestoreGState(c);
}
- (void)drawFrameInContext:(CGContextRef)c at:(double)t phase:(BCMotionPhase)phase clock:(double)clock {
    if (phase == BCMotionHidden) return;
    BCMState rest = {0, 0, 1, 1, 0, 0, 0, 1, CGRectMake(0, 0, 1, 1), NO};
    // Desplazamiento global del rótulo (editor: Posición). Las capas con "dock" siguen pegadas a su borde.
    double ox = num(_model[@"offsetX"], 0), oy = num(_model[@"offsetY"], 0);
    for (BCMNode *n in _roots) {
        BOOL docked = [n->props[@"dock"] length] > 0;
        CGContextSaveGState(c);
        if (!docked && (ox || oy)) CGContextTranslateCTM(c, ox, oy);
        [self drawNode:n in:c t:t phase:phase clock:clock inherited:rest];
        CGContextRestoreGState(c);
    }
}
- (CGImageRef)copyFrameAt:(double)t phase:(BCMotionPhase)phase clock:(double)clock {
    CGContextRef c = bitmap((size_t)_size.width, (size_t)_size.height);
    CGContextTranslateCTM(c, 0, _size.height); CGContextScaleCTM(c, 1, -1);
    [self drawFrameInContext:c at:t phase:phase clock:clock];
    CGImageRef img = CGBitmapContextCreateImage(c); CGContextRelease(c); return img;
}

#pragma mark - Importador .gtzip

static NSArray *pair(NSString *s) {
    NSArray *p = [s componentsSeparatedByString:@","];
    return @[@(p.count > 0 ? [p[0] doubleValue] : 0), @(p.count > 1 ? [p[1] doubleValue] : 0)];
}
static NSString *lowerFirst(NSString *s) { return s.length ? [[s substringToIndex:1].lowercaseString stringByAppendingString:[s substringFromIndex:1]] : s; }
static NSXMLElement *child(NSXMLElement *e, NSString *name) { return [e elementsForName:name].firstObject; }
static NSString *attr(NSXMLElement *e, NSString *n) { return [e attributeForName:n].stringValue; }

typedef NSString *(^BCMap)(NSString *);
static NSDictionary *gtBrush(NSXMLElement *holder, BCMap map) {
    NSXMLElement *b = child(holder, @"Brush"); if (!b) return nil;
    NSString *type = attr(b, @"Type");
    if ([type isEqual:@"Transparent"]) return nil;
    if ([type hasSuffix:@"Gradient"]) {
        NSMutableArray *stops = [NSMutableArray array];
        for (NSXMLElement *s in [child(b, @"Brush.Stops") elementsForName:@"GradientStop"]) [stops addObject:@[@(attr(s, @"Position").doubleValue), attr(s, @"Color") ?: @"#FF000000"]];
        return @{@"gradient": [type hasPrefix:@"Radial"] ? @"radial" : @"linear", @"start": pair(attr(b, @"StartPoint") ?: @"0,0.5"), @"end": pair(attr(b, @"EndPoint") ?: @"1,0.5"), @"stops": stops};
    }
    if ([type isEqual:@"Bitmap"]) {
        NSXMLElement *bm = child(child(b, @"Brush.Bitmap"), @"Bitmap"); NSString *src = attr(bm, @"Source");
        return src ? @{@"image": map(src)} : nil;
    }
    return @{@"color": attr(b, @"Color") ?: @"#FFFFFFFF"};
}
static NSDictionary *gtNode(NSXMLElement *e, BCMap map, NSMutableSet *unsupported) {
    NSString *tag = e.name;
    NSDictionary *types = @{@"Layer": @"group", @"Rectangle": @"rect", @"Ellipse": @"ellipse", @"Triangle": @"triangle", @"RightTriangle": @"rtriangle",
                            @"TextBlock": @"text", @"Image": @"image", @"Ticker": @"ticker"};
    NSString *type = types[tag];
    if (!type) { if (![tag containsString:@"."]) [unsupported addObject:[NSString stringWithFormat:@"capa %@", tag]]; return nil; }
    NSMutableDictionary *d = [NSMutableDictionary dictionary]; d[@"type"] = type;
    if (attr(e, @"Name")) d[@"name"] = attr(e, @"Name");
    NSArray *loc = pair(attr(e, @"Location") ?: @"0,0"), *dim = pair(attr(e, @"Dimensions") ?: @"100,100");
    d[@"x"] = loc[0]; d[@"y"] = loc[1]; d[@"w"] = dim[0]; d[@"h"] = dim[1];
    if (attr(e, @"Opacity")) d[@"opacity"] = @(attr(e, @"Opacity").doubleValue);
    if ([attr(e, @"Visible") isEqual:@"False"]) d[@"visible"] = @NO;
    if (attr(e, @"Radius")) d[@"radius"] = @(attr(e, @"Radius").doubleValue);
    if (attr(e, @"StrokeThickness")) d[@"strokeWidth"] = @(attr(e, @"StrokeThickness").doubleValue);
    NSDictionary *fill = gtBrush(child(e, [tag stringByAppendingString:@".Fill"]), map), *stroke = gtBrush(child(e, [tag stringByAppendingString:@".Stroke"]), map);
    if (fill) d[@"fill"] = fill; if (stroke) d[@"stroke"] = stroke;
    NSMutableArray *fx = [NSMutableArray array];
    for (NSXMLElement *x in [child(e, [tag stringByAppendingString:@".Effects"]) elementsForName:@"Effect"]) {
        NSString *t = attr(x, @"Type");
        if ([t isEqual:@"Skew"]) { NSArray *a = pair(attr(x, @"Angle") ?: @"0,0"); [fx addObject:@{@"type": @"skew", @"x": a[0], @"y": a[1]}]; }
        else if ([t isEqual:@"Shadow"]) [fx addObject:@{@"type": @"shadow", @"angle": @(attr(x, @"Angle") ? attr(x, @"Angle").doubleValue : 45),
            @"distance": @(attr(x, @"Offset") ? attr(x, @"Offset").doubleValue : 6), @"blur": @(attr(x, @"BlurAmount") ? attr(x, @"BlurAmount").doubleValue : 8), @"color": attr(x, @"Color") ?: @"#99000000"}];
        else if ([t isEqual:@"FlipX"]) [fx addObject:@{@"type": @"flipX"}];
        else [unsupported addObject:[NSString stringWithFormat:@"efecto %@", t]];
    }
    if (fx.count) d[@"effects"] = fx;
    if ([e elementsForName:[tag stringByAppendingString:@".Mask"]].count) [unsupported addObject:@"máscaras"];
    if ([type isEqual:@"text"] || [type isEqual:@"ticker"]) {
        d[@"text"] = attr(e, @"Text") ?: @""; d[@"font"] = attr(e, @"FontFamily") ?: @"Segoe UI";
        d[@"size"] = @(attr(e, @"FontSize") ? attr(e, @"FontSize").doubleValue : 48);
        d[@"bold"] = @([attr(e, @"FontWeight") isEqual:@"Bold"]); d[@"italic"] = @([attr(e, @"FontStyle") isEqual:@"Italic"]);
        d[@"align"] = attr(e, @"TextAlign") ? attr(e, @"TextAlign").lowercaseString : @"left";
        d[@"valign"] = attr(e, @"VerticalAlign") ? attr(e, @"VerticalAlign").lowercaseString : @"top";
        d[@"shrink"] = @([attr(e, @"AutoSize") isEqual:@"Shrink"]);
        d[@"wrap"] = @(![attr(e, @"TextWordWrapping") isEqual:@"NoWrap"]);
    }
    if ([type isEqual:@"image"]) {
        NSString *src = attr(child(child(e, @"Image.Bitmap"), @"Bitmap"), @"Source"); if (src) d[@"image"] = map(src);
        d[@"fit"] = [attr(e, @"SizeMode") isEqual:@"Stretch"] ? @"stretch" : @"uniform";
    }
    if ([type isEqual:@"ticker"]) {
        // Velocidad en píxeles por fotograma a 30 fps.
        d[@"speed"] = @((attr(e, @"Speed") ? attr(e, @"Speed").doubleValue : 4) * 30);
        d[@"direction"] = [attr(e, @"Direction") isEqual:@"Top"] ? @"top" : @"left";
        d[@"items"] = @[@"Boig Caster Pro", @"Rótulo de ejemplo", @"Edita el texto en directo"];
        NSXMLElement *tl = child(child(e, @"Ticker.Template"), @"Layer"), *tt = child(child(e, @"Ticker.Template"), @"TextBlock");
        if (tl) d[@"template"] = gtNode(tl, map, unsupported);
        else if (tt) {
            // Plantilla de solo texto: su texto son los elementos y su letra, la del ticker.
            NSDictionary *td = gtNode(tt, map, unsupported);
            NSDictionary *own = @{@"font": @"FontFamily", @"size": @"FontSize", @"bold": @"FontWeight", @"italic": @"FontStyle", @"strokeWidth": @"StrokeThickness"};
            for (NSString *k in own) if (td[k] && !attr(e, own[k]) && attr(tt, own[k])) d[k] = td[k];
            if (!d[@"fill"] && td[@"fill"]) d[@"fill"] = td[@"fill"];
            if ([td[@"text"] length]) d[@"items"] = @[td[@"text"]];
        }
    }
    if ([type isEqual:@"group"]) {
        NSXMLElement *comp = child(child(e, @"Layer.Composition"), @"Composition");
        NSMutableArray *kids = [NSMutableArray array];
        for (NSXMLNode *k in comp.children) if ([k isKindOfClass:NSXMLElement.class]) { NSDictionary *c = gtNode((NSXMLElement *)k, map, unsupported); if (c) [kids addObject:c]; }
        d[@"children"] = kids;
    }
    return d;
}

+ (NSDictionary *)importGT:(NSString *)path assetsDir:(NSString *)assets error:(NSString **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:assets error:nil]; [fm createDirectoryAtPath:assets withIntermediateDirectories:YES attributes:nil error:nil];
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
    t.arguments = @[@"-x", @"-k", path, assets]; t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) { if (error) *error = @"No se pudo abrir el paquete."; return nil; }
    [t waitUntilExit];
    NSData *raw = [NSData dataWithContentsOfFile:[assets stringByAppendingPathComponent:@"document.xml"]];
    if (!raw) { if (error) *error = @"El paquete no tiene document.xml."; return nil; }
    // El XML declara utf-16 pero a veces viene en utf-8: se decodifica según los bytes y se quita la declaración.
    const uint8_t *b = raw.bytes; BOOL u16 = raw.length > 2 && ((b[0] == 0xFF && b[1] == 0xFE) || b[1] == 0);
    NSString *s = [[NSString alloc] initWithData:raw encoding:u16 ? NSUTF16StringEncoding : NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:raw encoding:NSUTF16LittleEndianStringEncoding];
    NSRange decl = [s rangeOfString:@"?>"]; if ([s hasPrefix:@"<?xml"] && decl.location != NSNotFound) s = [s substringFromIndex:NSMaxRange(decl)];
    NSXMLDocument *doc = [[NSXMLDocument alloc] initWithXMLString:s options:0 error:nil];
    NSXMLElement *root = doc.rootElement;
    if (![root.name isEqual:@"Composition"]) { if (error) *error = @"Formato de rótulo no reconocido."; return nil; }
    // Recursos: "carpeta\archivo" → ruta real dentro de la copia.
    NSString *(^map)(NSString *) = ^NSString *(NSString *src) {
        NSString *rel = [src stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if ([fm fileExistsAtPath:[assets stringByAppendingPathComponent:rel]]) return rel;
        return rel.lastPathComponent;
    };
    // Los recursos del paquete van por GUID: resources.xml dice qué archivo es cada uno.
    NSXMLDocument *res = [[NSXMLDocument alloc] initWithData:[NSData dataWithContentsOfFile:[assets stringByAppendingPathComponent:@"resources.xml"]] ?: [NSData data] options:0 error:nil];
    for (NSXMLElement *r in [res.rootElement elementsForName:@"resource"]) {
        NSString *file = [[attr(r, @"filename") ?: @"" stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] copy];
        NSString *guid = attr(child(r, @"source"), @"guid");
        if (file.length && guid.length && ![fm fileExistsAtPath:[assets stringByAppendingPathComponent:file]]) {
            [fm createDirectoryAtPath:[assets stringByAppendingPathComponent:file.stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
            [fm copyItemAtPath:[assets stringByAppendingPathComponent:guid] toPath:[assets stringByAppendingPathComponent:file] error:nil];
        }
    }
    NSMutableSet *unsupported = [NSMutableSet set];
    NSMutableArray *layers = [NSMutableArray array];
    NSMutableDictionary *anims = [@{@"in": [NSMutableArray array], @"out": [NSMutableArray array], @"loop": [NSMutableArray array]} mutableCopy];
    NSDictionary *animTypes = @{@"Fly": @"fly", @"Fade": @"fade", @"Reveal": @"reveal", @"Expand": @"expand", @"Zoom": @"zoom", @"ZoomFade": @"zoomFade",
                                @"Rotate": @"rotate", @"None": @"none", @"Hidden": @"hidden", @"RotateContinuous": @"spin"};
    NSDictionary *eases = @{@"CubicEasingIn": @"in", @"CubicEasingOut": @"out", @"CubicEasingInOut": @"inout"};
    for (NSXMLNode *k in root.children) {
        if (![k isKindOfClass:NSXMLElement.class]) continue;
        NSXMLElement *e = (NSXMLElement *)k;
        if (![e.name isEqual:@"Storyboard"]) { NSDictionary *n = gtNode(e, map, unsupported); if (n) [layers addObject:n]; continue; }
        NSString *st = attr(e, @"Type") ?: @"TransitionIn";
        NSString *phase = [st isEqual:@"TransitionIn"] ? @"in" : [st isEqual:@"TransitionOut"] ? @"out" : [st isEqual:@"Continuous"] ? @"loop" : nil;
        if (!phase) { [unsupported addObject:[NSString stringWithFormat:@"animaciones %@", st]]; continue; }
        for (NSXMLNode *an in child(e, @"Storyboard.Animations").children) {
            if (![an isKindOfClass:NSXMLElement.class]) continue;
            NSXMLElement *a = (NSXMLElement *)an; NSString *type = animTypes[a.name];
            if (!type) { [unsupported addObject:[NSString stringWithFormat:BCTr(@"animación %@"), a.name]]; continue; }
            NSMutableDictionary *d = [@{@"type": type, @"target": attr(a, @"Object") ?: @""} mutableCopy];
            if (attr(a, @"Delay")) d[@"delay"] = @(attr(a, @"Delay").doubleValue);
            d[@"duration"] = @(attr(a, @"Duration") ? attr(a, @"Duration").doubleValue : .5);
            d[@"ease"] = eases[attr(a, @"Interpolation") ?: @""] ?: @"linear";
            if (attr(a, @"Direction")) d[@"direction"] = lowerFirst(attr(a, @"Direction"));
            if (attr(a, @"Speed")) d[@"speed"] = @(attr(a, @"Speed").doubleValue);
            [anims[phase] addObject:d];
        }
    }
    if (error) *error = nil;
    NSMutableDictionary *m = [@{@"format": @"boig-title", @"version": @1, @"width": @(attr(root, @"Width").doubleValue ?: 1920),
                                @"height": @(attr(root, @"Height").doubleValue ?: 1080), @"layers": layers} mutableCopy];
    [m addEntriesFromDictionary:anims];
    if (unsupported.count) m[@"unsupported"] = [unsupported.allObjects sortedArrayUsingSelector:@selector(compare:)];
    return m;
}
@end

#pragma mark - Fuente libobs "bc_motion"

static const char *kMotionEffect =
"uniform float4x4 ViewProj;\n"
"uniform texture2d image;\n"
"sampler_state def_sampler { Filter = Linear; AddressU = Clamp; AddressV = Clamp; };\n"
"struct VertInOut { float4 pos : POSITION; float2 uv : TEXCOORD0; };\n"
"VertInOut VSDefault(VertInOut v) { VertInOut o; o.pos = mul(float4(v.pos.xyz, 1.0), ViewProj); o.uv = v.uv; return o; }\n"
"float4 PSDraw(VertInOut v) : TARGET { return image.Sample(def_sampler, v.uv); }\n"
"technique Draw { pass { vertex_shader = VSDefault(v); pixel_shader = PSDraw(v); } }\n";
static gs_effect_t *gMotionEffect;

@interface BCMotionSource : NSObject {
@public
    obs_source_t *source; pthread_mutex_t lock;
    BCMotionTitle *title; NSString *path, *fieldsJSON;
    BCMotionPhase phase; uint64_t phaseStart, clockStart;
    NSMutableData *pixels, *back; BOOL dirty, drawn, busy; int w, h; int k; int pxW, pxH;   // k: píxeles por unidad (2 en 4K); pxW/pxH: medidas de pixels
    dispatch_queue_t queue; pthread_mutex_t drawLock;   // se pinta fuera del hilo de vídeo; drawLock protege el rótulo mientras se dibuja
    gs_texture_t *tex; int texW, texH;
}
@end
@implementation BCMotionSource
- (void)dealloc { pthread_mutex_destroy(&lock); }
@end

static const char *motionName(void *unused) { return "Rótulo animado Boig"; }
static void motionLoad(BCMotionSource *m, obs_data_t *s) {
    NSString *path = @(obs_data_get_string(s, "bcMotion") ?: ""), *fields = @(obs_data_get_string(s, "bcMotionFields") ?: "");
    // bcMotionStamp cambia cuando el diseñador reescribe el mismo archivo: hay que releerlo.
    NSString *key = [path stringByAppendingFormat:@"#%lld", (long long)obs_data_get_int(s, "bcMotionStamp")];
    pthread_mutex_lock(&m->drawLock);
    pthread_mutex_lock(&m->lock);
    if (![key isEqual:m->path]) {
        NSString *err = nil; m->title = path.length ? [BCMotionTitle titleWithFile:path error:&err] : nil; m->path = key; m->fieldsJSON = nil;
        if (err) blog(LOG_WARNING, "[rotulo] %s: %s", path.UTF8String, err.UTF8String);
        for (NSString *u in m->title.unsupported) blog(LOG_INFO, "[rotulo] %s: aún sin soporte, %s", path.lastPathComponent.UTF8String, u.UTF8String);
    }
    if (![fields isEqual:m->fieldsJSON]) {
        NSDictionary *f = fields.length ? [NSJSONSerialization JSONObjectWithData:[fields dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
        if ([f isKindOfClass:NSDictionary.class]) for (NSString *k in f) [m->title setValue:[f[k] description] forField:k];
        m->fieldsJSON = fields;
    }
    m->w = m->title ? (int)m->title.size.width : 1920; m->h = m->title ? (int)m->title.size.height : 1080;
    m->k = BCCanvasScale() > 1 ? (int)lround(BCCanvasScale()) : 1; m->title.rasterScale = m->k;   // en 4K, nítido a resolución real
    // Prepara las capas ya aquí (fuera del hilo de vídeo): el primer fotograma de una escena completa cuesta ~40 ms.
    if (m->title) { CGImageRef warm = [m->title copyFrameAt:0 phase:BCMotionShown clock:0]; if (warm) CGImageRelease(warm); }
    m->dirty = YES;
    pthread_mutex_unlock(&m->lock);
    pthread_mutex_unlock(&m->drawLock);
}
static void *motionCreate(obs_data_t *s, obs_source_t *source) {
    BCMotionSource *m = [BCMotionSource new]; m->source = source; pthread_mutex_init(&m->lock, NULL); pthread_mutex_init(&m->drawLock, NULL);
    m->queue = dispatch_queue_create("boig.rotulo", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    m->phase = BCMotionShown; m->clockStart = os_gettime_ns();
    motionLoad(m, s);
    return (__bridge_retained void *)m;
}
static void motionDestroy(void *ctx) {
    BCMotionSource *m = (__bridge_transfer BCMotionSource *)ctx;
    if (m->tex) { obs_enter_graphics(); gs_texture_destroy(m->tex); obs_leave_graphics(); }
}
static void motionUpdate(void *ctx, obs_data_t *s) { motionLoad((__bridge BCMotionSource *)ctx, s); }
static uint32_t motionWidth(void *ctx) { return (uint32_t)((__bridge BCMotionSource *)ctx)->w; }
static uint32_t motionHeight(void *ctx) { return (uint32_t)((__bridge BCMotionSource *)ctx)->h; }
static void setPhase(BCMotionSource *m, BCMotionPhase p) {
    pthread_mutex_lock(&m->lock); m->phase = p; m->phaseStart = os_gettime_ns(); if (p == BCMotionIn) m->clockStart = m->phaseStart; m->dirty = YES; pthread_mutex_unlock(&m->lock);
}
static void motionActivate(void *ctx) { setPhase((__bridge BCMotionSource *)ctx, BCMotionIn); }
static void motionDeactivate(void *ctx) { setPhase((__bridge BCMotionSource *)ctx, BCMotionShown); }   // en Previo se ve en reposo
static void motionTick(void *ctx, float seconds) {
    BCMotionSource *m = (__bridge BCMotionSource *)ctx;
    pthread_mutex_lock(&m->lock);
    BCMotionTitle *t = m->title; uint64_t now = os_gettime_ns();
    double pt = (now - m->phaseStart) / 1e9, clock = (now - m->clockStart) / 1e9;
    if (m->phase == BCMotionIn && pt >= t.inDuration) { m->phase = BCMotionShown; m->dirty = YES; }
    if (m->phase == BCMotionOut && pt >= t.outDuration) { m->phase = BCMotionHidden; m->dirty = YES; }
    BOOL animating = m->phase == BCMotionIn || m->phase == BCMotionOut || (t.hasContinuous && m->phase != BCMotionHidden);
    if (t && (animating || m->dirty) && !m->busy) {
        // Se pinta en una cola aparte (en 4K cuesta ~30 ms): el hilo de vídeo solo sube la última imagen terminada.
        m->busy = YES; m->dirty = NO;
        BCMotionPhase phase = m->phase; int w = m->w, h = m->h, k = m->k;
        dispatch_async(m->queue, ^{
            uint64_t t0 = os_gettime_ns();
            int pw = w * k, ph = h * k;
            NSMutableData *buf = m->back;
            @autoreleasepool {
                if (!buf || buf.length != (NSUInteger)pw * ph * 4) buf = [NSMutableData dataWithLength:(NSUInteger)pw * ph * 4];
                else memset(buf.mutableBytes, 0, buf.length);
                CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                CGContextRef c = CGBitmapContextCreate(buf.mutableBytes, pw, ph, 8, pw * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
                CGColorSpaceRelease(cs);
                CGContextSetShouldAntialias(c, true); CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
                CGContextScaleCTM(c, k, k);
                CGContextTranslateCTM(c, 0, h); CGContextScaleCTM(c, 1, -1);
                pthread_mutex_lock(&m->drawLock);
                [t drawFrameInContext:c at:pt phase:phase clock:clock];
                pthread_mutex_unlock(&m->drawLock);
                CGContextRelease(c);
            }
            pthread_mutex_lock(&m->lock);
            m->back = m->pixels; m->pixels = buf; m->pxW = pw; m->pxH = ph; m->drawn = YES; m->busy = NO;
            pthread_mutex_unlock(&m->lock);
            static uint64_t sum, n, worst; uint64_t dt = os_gettime_ns() - t0; sum += dt; n++; if (dt > worst) worst = dt;
            if (getenv("BC_MOTION_TIMING") && n % 120 == 0) blog(LOG_INFO, "[rotulo] %dx: media %.1f ms, peor %.1f ms", k, sum / 1e6 / n, worst / 1e6);
        });
    }
    pthread_mutex_unlock(&m->lock);
}
static void motionRender(void *ctx, gs_effect_t *unused) {
    BCMotionSource *m = (__bridge BCMotionSource *)ctx;
    if (!gMotionEffect) return;
    pthread_mutex_lock(&m->lock);
    if (m->drawn && m->pixels) {
        const uint8_t *bytes = m->pixels.bytes;
        int pw = m->pxW, ph = m->pxH;
        if (m->tex && (m->texW != pw || m->texH != ph)) { gs_texture_destroy(m->tex); m->tex = NULL; }
        if (!m->tex) { m->tex = gs_texture_create(pw, ph, GS_BGRA, 1, &bytes, GS_DYNAMIC); m->texW = pw; m->texH = ph; }
        else gs_texture_set_image(m->tex, bytes, pw * 4, false);
        m->drawn = NO;
    }
    gs_texture_t *tex = m->tex; BOOL hidden = m->phase == BCMotionHidden; float k = m->k > 1 ? m->k : 1;
    pthread_mutex_unlock(&m->lock);
    if (!tex || hidden) return;
    const bool srgb = gs_framebuffer_srgb_enabled(); gs_enable_framebuffer_srgb(true);
    gs_blend_state_push(); gs_blend_function_separate(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA, GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);  // ya premultiplicado
    gs_effect_set_texture_srgb(gs_effect_get_param_by_name(gMotionEffect, "image"), tex);
    gs_matrix_push(); gs_matrix_scale3f(1 / k, 1 / k, 1);   // textura a resolución real, medidas del rótulo en unidades
    while (gs_effect_loop(gMotionEffect, "Draw")) gs_draw_sprite(tex, 0, 0, 0);
    gs_matrix_pop();
    gs_blend_state_pop(); gs_enable_framebuffer_srgb(srgb);
}
static obs_properties_t *motionProperties(void *ctx) {
    obs_properties_t *p = obs_properties_create();
    obs_properties_add_path(p, "bcMotion", "Rótulo", OBS_PATH_FILE, "Rótulos (*.bctitle *.gtzip)", NULL);
    obs_properties_add_text(p, "bcMotionFields", "Campos (JSON)", OBS_TEXT_MULTILINE);
    return p;
}
void BCRegisterMotion(void) {
    struct obs_source_info info = {
        .id = "bc_motion", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW,
        .get_name = motionName, .create = motionCreate, .destroy = motionDestroy, .update = motionUpdate,
        .get_properties = motionProperties, .get_width = motionWidth, .get_height = motionHeight,
        .activate = motionActivate, .deactivate = motionDeactivate, .video_tick = motionTick, .video_render = motionRender,
    };
    obs_register_source(&info);
    obs_enter_graphics(); char *err = NULL; gMotionEffect = gs_effect_create(kMotionEffect, "bc_motion", &err); if (err) { blog(LOG_ERROR, "[rotulo] %s", err); bfree(err); } obs_leave_graphics();
}
BOOL BCIsMotion(obs_source_t *source) { return source && !strcmp(obs_source_get_unversioned_id(source) ?: "", "bc_motion"); }
static BCMotionSource *motionOf(obs_source_t *source) { return BCIsMotion(source) ? (__bridge BCMotionSource *)obs_obj_get_data(source) : nil; }
void BCMotionCommand(obs_source_t *source, NSString *command) {
    BCMotionSource *m = motionOf(source); if (!m) return;
    if ([command isEqual:@"in"]) setPhase(m, BCMotionIn);
    else if ([command isEqual:@"out"]) setPhase(m, BCMotionOut);
    else if ([command isEqual:@"show"]) setPhase(m, BCMotionShown);
    else if ([command isEqual:@"hide"]) setPhase(m, BCMotionHidden);
}
double BCMotionOutDuration(obs_source_t *source) { BCMotionSource *m = motionOf(source); return m ? m->title.outDuration : 0; }
NSArray<NSString *> *BCMotionFields(obs_source_t *source) { BCMotionSource *m = motionOf(source); return (m ? m->title.fieldNames : nil) ?: @[]; }
