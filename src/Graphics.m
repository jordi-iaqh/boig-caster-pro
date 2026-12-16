#import "Graphics.h"
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#include <util/platform.h>
#include <pthread.h>
#include <time.h>

// Lienzo de 1920x1080. Los paneles se dibujan en CPU (CoreGraphics/CoreText,
// BGRA premultiplicado) y se animan en GPU: barrido, fundido, deslizamiento.

static const char *kGraphicEffect =
"uniform float4x4 ViewProj;\n"
"uniform texture2d image;\n"
"uniform float alpha;\n"
"sampler_state def_sampler { Filter = Linear; AddressU = Clamp; AddressV = Clamp; };\n"
"struct VertInOut { float4 pos : POSITION; float2 uv : TEXCOORD0; };\n"
"VertInOut VSDefault(VertInOut v) { VertInOut o; o.pos = mul(float4(v.pos.xyz, 1.0), ViewProj); o.uv = v.uv; return o; }\n"
"float4 PSDraw(VertInOut v) : TARGET { float4 c = image.Sample(def_sampler, v.uv); c.a *= alpha; return c; }\n"
"technique Draw { pass { vertex_shader = VSDefault(v); pixel_shader = PSDraw(v); } }\n";

typedef NS_ENUM(NSInteger, BCGMode) { BCGLower, BCGCountdown, BCGClock, BCGTicker };

typedef struct { NSData *pixels; int w, h; float x, y; int pw, ph; float s; } BCPanel; // w,h,x,y lógicos (1080p); pw,ph: píxeles reales (×s en 4K)
float BCCanvasScale(void);
static float gRaster(void) { float k = BCCanvasScale(); return k > 1 ? k : 1; }
static BCPanel mkPanel(NSData *px, int w, int h, float x, float y) { float k = gRaster(); return (BCPanel){px, w, h, x, y, (int)lround(w * k), (int)lround(h * k), k}; }

@interface BCGraphic : NSObject {
@public
    obs_source_t *source;
    pthread_mutex_t lock;
    BCGMode mode;
    NSString *line1, *line2, *label, *text, *csvPath;
    int seconds, speed, row; BOOL header;
    uint32_t accent;
    NSArray<NSArray<NSString *> *> *rows;
    // Pendiente de subir a la GPU
    BCPanel panel, strip; BOOL panelDirty, stripDirty;
    gs_texture_t *panelTex, *stripTex;
    BCPanel panelGeo, stripGeo;  // geometría de lo ya subido
    float clipL, clipR;          // recorte horizontal del texto deslizante
    // Cuenta atrás
    BOOL running; uint64_t endNs, remainingNs;
    NSString *shown;
    uint64_t animStart, scrollStart;
}
@end
@implementation BCGraphic
- (void)dealloc { pthread_mutex_destroy(&lock); }
@end

static gs_effect_t *gEffect;

#pragma mark - Dibujo en CPU

static CTFontRef font(CGFloat size, CGFloat weight, BOOL monoDigits) {
    CTFontRef base = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL);
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{
        (id)kCTFontTraitsAttribute: @{(id)kCTFontWeightTrait: @(weight)}});
    CTFontRef f = CTFontCreateCopyWithAttributes(base, size, NULL, d);
    CFRelease(d); CFRelease(base);
    if (monoDigits) {
        CTFontDescriptorRef m = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{
            (id)kCTFontFeatureSettingsAttribute: @[@{(id)kCTFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
                                                     (id)kCTFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)}]});
        CTFontRef mf = CTFontCreateCopyWithAttributes(f, size, NULL, m);
        CFRelease(m); CFRelease(f); f = mf;
    }
    return f;
}
static CGColorRef rgba(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return CGColorCreateSRGB(r, g, b, a);
}
static void accentRGB(uint32_t c, CGFloat *r, CGFloat *g, CGFloat *b) {
    *r = (c & 0xff) / 255.0; *g = ((c >> 8) & 0xff) / 255.0; *b = ((c >> 16) & 0xff) / 255.0;
}
static CTLineRef makeLine(NSString *s, CTFontRef f, CGColorRef col, CGFloat tracking) {
    NSDictionary *a = @{(id)kCTFontAttributeName: (__bridge id)f, (id)kCTForegroundColorAttributeName: (__bridge id)col,
                        (id)kCTKernAttributeName: @(tracking)};
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:s ?: @"" attributes:a];
    return CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
}
static CGFloat lineWidth(CTLineRef l) { return ceil(CTLineGetTypographicBounds(l, NULL, NULL, NULL)); }
static void drawLine(CGContextRef c, CTLineRef l, CGFloat x, CGFloat baseline) {
    CGContextSetTextPosition(c, x, baseline); CTLineDraw(l, c);
}
// Lienzo de CPU a la resolución real del programa: en 4K se pinta al doble y se dibuja en coordenadas 1080p.
static CGContextRef canvas(int lw, int lh, NSMutableData **out) {
    float k = gRaster(); int w = (int)lround(lw * k), h = (int)lround(lh * k);
    *out = [NSMutableData dataWithLength:(NSUInteger)w * h * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate((*out).mutableBytes, w, h, 8, w * 4, cs,
                                           kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    CGContextSetShouldAntialias(c, true); CGContextSetShouldSmoothFonts(c, false);
    CGContextSetAllowsFontSubpixelPositioning(c, true);
    CGContextScaleCTM(c, k, k);
    return c;
}
static void vgradient(CGContextRef c, CGRect r, CGColorRef top, CGColorRef bottom) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)@[(__bridge id)bottom, (__bridge id)top], NULL);
    CGContextSaveGState(c); CGContextClipToRect(c, r);
    CGContextDrawLinearGradient(c, g, CGPointMake(0, CGRectGetMinY(r)), CGPointMake(0, CGRectGetMaxY(r)), 0);
    CGContextRestoreGState(c);
    CGGradientRelease(g); CGColorSpaceRelease(cs);
}
// Placa de cristal oscuro con sombra, brillo superior, filete y franja de acento.
static void glassPlate(CGContextRef c, CGRect r, CGFloat radius, uint32_t accent, CGFloat stripe) {
    CGPathRef p = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    CGColorRef shadow = rgba(0, 0, 0, .55), base = rgba(.06, .08, .12, .9);
    CGContextSaveGState(c);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -8), 26, shadow);
    CGContextAddPath(c, p); CGContextSetFillColorWithColor(c, base); CGContextFillPath(c);
    CGContextRestoreGState(c);
    CGContextSaveGState(c);
    CGContextAddPath(c, p); CGContextClip(c);
    CGColorRef t = rgba(.17, .21, .29, .94), b = rgba(.04, .06, .09, .94);
    vgradient(c, r, t, b); CGColorRelease(t); CGColorRelease(b);
    // brillo del cristal en la mitad superior
    CGRect gloss = CGRectMake(r.origin.x, CGRectGetMaxY(r) - r.size.height * .48, r.size.width, r.size.height * .48);
    CGColorRef g1 = rgba(1, 1, 1, .13), g0 = rgba(1, 1, 1, .015);
    vgradient(c, gloss, g1, g0); CGColorRelease(g1); CGColorRelease(g0);
    if (stripe > 0) {
        CGFloat ar, ag, ab; accentRGB(accent, &ar, &ag, &ab);
        CGRect s = CGRectMake(r.origin.x, r.origin.y, stripe, r.size.height);
        CGColorRef a1 = rgba(MIN(1, ar * 1.15 + .08), MIN(1, ag * 1.15 + .08), MIN(1, ab * 1.15 + .08), 1), a0 = rgba(ar * .7, ag * .7, ab * .7, 1);
        vgradient(c, s, a1, a0); CGColorRelease(a1); CGColorRelease(a0);
    }
    CGContextRestoreGState(c);
    CGColorRef edge = rgba(1, 1, 1, .2);
    CGPathRef inner = CGPathCreateWithRoundedRect(CGRectInset(r, .75, .75), radius - .75, radius - .75, NULL);
    CGContextAddPath(c, inner); CGContextSetStrokeColorWithColor(c, edge); CGContextSetLineWidth(c, 1.5); CGContextStrokePath(c);
    CGPathRelease(inner); CGColorRelease(edge);
    CGColorRelease(shadow); CGColorRelease(base); CGPathRelease(p);
}
static BOOL brightAccent(uint32_t accent) {
    CGFloat r, g, b; accentRGB(accent, &r, &g, &b);
    return .2126 * r + .7152 * g + .0722 * b > .55;
}
// Placa de acento (segunda línea, etiqueta del deslizante).
static void accentPlate(CGContextRef c, CGRect r, CGFloat radius, uint32_t accent) {
    CGFloat ar, ag, ab; accentRGB(accent, &ar, &ag, &ab);
    CGPathRef p = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    CGContextSaveGState(c);
    CGColorRef shadow = rgba(0, 0, 0, .45);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -5), 16, shadow);
    CGColorRef base = rgba(ar, ag, ab, 1);
    CGContextAddPath(c, p); CGContextSetFillColorWithColor(c, base); CGContextFillPath(c);
    CGContextRestoreGState(c);
    CGContextSaveGState(c); CGContextAddPath(c, p); CGContextClip(c);
    CGColorRef t = rgba(MIN(1, ar + .18), MIN(1, ag + .18), MIN(1, ab + .18), 1), b = rgba(ar * .78, ag * .78, ab * .78, 1);
    vgradient(c, r, t, b);
    CGRect gloss = CGRectMake(r.origin.x, CGRectGetMidY(r), r.size.width, r.size.height / 2);
    CGColorRef g1 = rgba(1, 1, 1, .28), g0 = rgba(1, 1, 1, .04);
    vgradient(c, gloss, g1, g0);
    CGContextRestoreGState(c);
    CGColorRelease(shadow); CGColorRelease(base); CGColorRelease(t); CGColorRelease(b); CGColorRelease(g1); CGColorRelease(g0); CGPathRelease(p);
}

static NSString *cell(BCGraphic *g, NSUInteger column) {
    NSUInteger start = g->header ? 1 : 0;
    if (g->rows.count <= start) return nil;
    NSUInteger n = g->rows.count - start, r = (NSUInteger)MAX(0, g->row - 1);
    NSArray *line = g->rows[start + MIN(r, n - 1)];
    return column < line.count ? line[column] : @"";
}

static BCPanel renderLower(BCGraphic *g) {
    NSString *l1 = cell(g, 0) ?: g->line1, *l2 = cell(g, 1) ?: g->line2;
    const CGFloat m = 30, stripe = 12, pad = 34, mainH = 104, subH = 58;
    CTFontRef f1 = font(56, .4, NO), f2 = font(32, .23, NO);
    CGColorRef white = rgba(1, 1, 1, 1), ink = brightAccent(g->accent) ? rgba(.04, .05, .07, 1) : rgba(1, 1, 1, 1);
    CTLineRef a = makeLine(l1, f1, white, .3), b = makeLine(l2.uppercaseString, f2, ink, 1.6);
    BOOL two = l2.length > 0;
    CGFloat w = MIN(1640, MAX(560, MAX(lineWidth(a) + stripe + pad * 2, two ? lineWidth(b) + pad * 2 + 46 : 0)));
    int W = (int)(w + 2 * m), H = (int)(mainH + (two ? subH : 0) + 2 * m);
    NSMutableData *px; CGContextRef c = canvas(W, H, &px);
    CGRect main = CGRectMake(m, m + (two ? subH : 0), w, mainH);
    if (two) {
        CGFloat sw = MIN(w - 30, lineWidth(b) + pad * 2);
        accentPlate(c, CGRectMake(m + 30, m + 2, sw, subH + 12), 12, g->accent);
        drawLine(c, b, m + 30 + pad, m + 2 + 21);
    }
    glassPlate(c, main, 16, g->accent, stripe);
    CGContextSaveGState(c); CGContextClipToRect(c, CGRectInset(main, pad / 2, 0));
    drawLine(c, a, m + stripe + pad, main.origin.y + 34);
    CGContextRestoreGState(c);
    CFRelease(a); CFRelease(b); CFRelease(f1); CFRelease(f2); CGColorRelease(white); CGColorRelease(ink);
    CGContextRelease(c);
    return mkPanel(px, W, H, 110 - m, 1080 - 86 - (H - m));
}

static NSString *timeString(BCGraphic *g, BOOL *alert) {
    *alert = NO;
    if (g->mode == BCGClock) {
        time_t now = time(NULL); struct tm t; localtime_r(&now, &t);
        return [NSString stringWithFormat:@"%02d:%02d:%02d", t.tm_hour, t.tm_min, t.tm_sec];
    }
    uint64_t left = g->running ? (g->endNs > os_gettime_ns() ? g->endNs - os_gettime_ns() : 0) : g->remainingNs;
    long s = (long)((left + 999999999ULL) / 1000000000ULL);
    *alert = s <= 10;
    if (s >= 3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", s / 3600, (s / 60) % 60, s % 60];
    return [NSString stringWithFormat:@"%02ld:%02ld", s / 60, s % 60];
}

static BCPanel renderTime(BCGraphic *g, NSString *digits, BOOL alert) {
    const CGFloat m = 30, stripe = 10, pad = 30, h = 150;
    NSString *caption = g->label.length ? g->label : (g->mode == BCGClock ? @"Hora local" : @"Cuenta atrás");
    CGFloat ar, ag, ab; accentRGB(g->accent, &ar, &ag, &ab);
    CTFontRef fd = font(84, .3, YES), fc = font(22, .3, NO);
    CGColorRef dc = alert ? rgba(1, .29, .32, 1) : rgba(1, 1, 1, 1), cc = rgba(MIN(1, ar + .1), MIN(1, ag + .1), MIN(1, ab + .1), 1);
    CTLineRef d = makeLine(digits, fd, dc, 1), cl = makeLine(caption.uppercaseString, fc, cc, 2.4);
    // Ancho estable: se mide con ceros para que no salte al cambiar los dígitos.
    NSString *zeros = [[digits componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet] componentsJoinedByString:@"0"];
    CTLineRef z = makeLine(zeros, fd, dc, 1);
    CGFloat w = MAX(340, MAX(lineWidth(z), lineWidth(cl)) + stripe + pad * 2);
    int W = (int)(w + 2 * m), H = (int)(h + 2 * m);
    NSMutableData *px; CGContextRef c = canvas(W, H, &px);
    CGRect r = CGRectMake(m, m, w, h);
    glassPlate(c, r, 18, g->accent, stripe);
    drawLine(c, cl, m + stripe + pad, m + h - 40);
    drawLine(c, d, m + stripe + pad, m + 24);
    CFRelease(d); CFRelease(cl); CFRelease(z); CFRelease(fd); CFRelease(fc); CGColorRelease(dc); CGColorRelease(cc);
    CGContextRelease(c);
    return mkPanel(px, W, H, 1920 - 110 - (W - m), 1080 - 86 - (H - m));
}

static NSString *tickerText(BCGraphic *g) {
    NSUInteger start = g->header ? 1 : 0;
    if (g->rows.count > start) {
        NSMutableArray *items = [NSMutableArray array];
        for (NSUInteger i = start; i < g->rows.count; i++) {
            NSArray *r = g->rows[i];
            NSString *s = [[r filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" — "];
            if (s.length) [items addObject:s];
        }
        if (items.count) return [items componentsJoinedByString:@"     •     "];
    }
    NSMutableCharacterSet *breaks = [NSMutableCharacterSet newlineCharacterSet]; [breaks addCharactersInString:@"|"];
    NSArray *lines = [g->text componentsSeparatedByCharactersInSet:breaks];
    NSMutableArray *trimmed = [NSMutableArray array];
    for (NSString *l in lines) [trimmed addObject:[l stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
    lines = trimmed;
    lines = [lines filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    return lines.count ? [lines componentsJoinedByString:@"     •     "] : @"Escribe el texto del rótulo deslizante";
}

static void renderTicker(BCGraphic *g, BCPanel *bar, BCPanel *strip, float *clipL, float *clipR) {
    const CGFloat m = 30, x0 = 60, barW = 1800, h = 72;
    NSString *caption = (g->label.length ? g->label : @"En directo").uppercaseString;
    CTFontRef fc = font(28, .4, NO), ft = font(36, .23, NO);
    CGColorRef ink = brightAccent(g->accent) ? rgba(.04, .05, .07, 1) : rgba(1, 1, 1, 1), white = rgba(1, 1, 1, 1);
    CTLineRef cl = makeLine(caption, fc, ink, 2);
    CGFloat labelW = lineWidth(cl) + 56;
    int W = (int)(barW + 2 * m), H = (int)(h + 2 * m);
    NSMutableData *px; CGContextRef c = canvas(W, H, &px);
    glassPlate(c, CGRectMake(m, m, barW, h), 14, g->accent, 0);
    accentPlate(c, CGRectMake(m + 6, m + 6, labelW, h - 12), 10, g->accent);
    drawLine(c, cl, m + 6 + 28, m + h / 2 - 10);
    CGContextRelease(c);
    *bar = mkPanel(px, W, H, x0 - m, 1080 - 60 - h - m);
    *clipL = x0 + 6 + labelW + 20; *clipR = x0 + barW - 22;
    // Tira de texto: un ciclo (repetido hasta cubrir la ventana) dibujado dos veces seguidas,
    // así cada fotograma es un único recorte continuo de la tira.
    NSString *one = [tickerText(g) stringByAppendingString:@"     •     "], *cycle = one;
    CTLineRef tl = makeLine(cycle, ft, white, .4);
    while (lineWidth(tl) < *clipR - *clipL && cycle.length < 4000) {
        CFRelease(tl); cycle = [cycle stringByAppendingString:one]; tl = makeLine(cycle, ft, white, .4);
    }
    int SW = (int)MIN(8190 / gRaster(), lineWidth(tl)), SH = (int)h;
    NSMutableData *sp; CGContextRef s = canvas(SW * 2, SH, &sp);
    drawLine(s, tl, 0, SH / 2 - 12); drawLine(s, tl, SW, SH / 2 - 12);
    CGContextRelease(s);
    *strip = mkPanel(sp, SW * 2, SH, 0, 1080 - 60 - h);
    CFRelease(cl); CFRelease(tl); CFRelease(fc); CFRelease(ft); CGColorRelease(ink); CGColorRelease(white);
}

// CoreGraphics entrega alfa premultiplicado; el motor compone en sRGB lineal y necesita
// el color sin premultiplicar para decodificarlo bien.
static void unpremultiply(NSData *data) {
    uint8_t *p = (uint8_t *)data.bytes; NSUInteger n = data.length / 4;
    for (NSUInteger i = 0; i < n; i++, p += 4) {
        uint8_t a = p[3]; if (a == 0 || a == 255) continue;
        for (int k = 0; k < 3; k++) p[k] = (uint8_t)MIN(255, (p[k] * 255 + a / 2) / a);
    }
}
// Se llama con el cerrojo tomado.
static void rebuild(BCGraphic *g) {
    switch (g->mode) {
        case BCGLower: g->panel = renderLower(g); g->panelDirty = YES; break;
        case BCGCountdown: case BCGClock: {
            BOOL alert; NSString *s = timeString(g, &alert);
            g->shown = s; g->panel = renderTime(g, s, alert); g->panelDirty = YES; break;
        }
        case BCGTicker: renderTicker(g, &g->panel, &g->strip, &g->clipL, &g->clipR); g->panelDirty = g->stripDirty = YES; break;
    }
    if (g->panelDirty) unpremultiply(g->panel.pixels);
    if (g->stripDirty && g->mode == BCGTicker) unpremultiply(g->strip.pixels);
}

#pragma mark - CSV

NSArray<NSArray<NSString *> *> *BCReadCSV(NSString *path) {
    if (!path.length) return @[];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
                   ?: [NSString stringWithContentsOfFile:path encoding:NSWindowsCP1252StringEncoding error:nil];
    if (!text.length) return @[];
    NSString *firstLine = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject ?: @"";
    unichar sep = [firstLine componentsSeparatedByString:@";"].count > [firstLine componentsSeparatedByString:@","].count ? ';' : ',';
    if ([firstLine containsString:@"\t"]) sep = '\t';
    NSMutableArray *rows = [NSMutableArray array], *row = [NSMutableArray array];
    NSMutableString *field = [NSMutableString string];
    BOOL quoted = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (quoted) {
            if (ch == '"') {
                if (i + 1 < text.length && [text characterAtIndex:i + 1] == '"') { [field appendString:@"\""]; i++; }
                else quoted = NO;
            } else [field appendFormat:@"%C", ch];
        } else if (ch == '"') quoted = YES;
        else if (ch == sep) { [row addObject:[field stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]]; field = [NSMutableString string]; }
        else if (ch == '\n' || ch == '\r') {
            if (ch == '\r' && i + 1 < text.length && [text characterAtIndex:i + 1] == '\n') i++;
            [row addObject:[field stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]]; field = [NSMutableString string];
            if ([[row componentsJoinedByString:@""] length]) [rows addObject:row];
            row = [NSMutableArray array];
        } else if (ch != 0xFEFF) [field appendFormat:@"%C", ch];
    }
    [row addObject:[field stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
    if ([[row componentsJoinedByString:@""] length]) [rows addObject:row];
    return rows;
}

#pragma mark - Fuente de OBS

static NSString *str(obs_data_t *s, const char *k) { const char *v = obs_data_get_string(s, k); return v ? @(v) : @""; }

static void graphicUpdate(void *ctx, obs_data_t *s) {
    BCGraphic *g = (__bridge BCGraphic *)ctx;
    NSString *m = str(s, "bcGraphic");
    BCGMode mode = [m isEqual:BCGraphicCountdown] ? BCGCountdown : [m isEqual:BCGraphicClock] ? BCGClock : [m isEqual:BCGraphicTicker] ? BCGTicker : BCGLower;
    NSString *csv = str(s, "csv");
    NSArray *rows = BCReadCSV(csv);
    pthread_mutex_lock(&g->lock);
    int oldSeconds = g->seconds; BCGMode oldMode = g->mode;
    g->mode = mode; g->line1 = str(s, "line1"); g->line2 = str(s, "line2"); g->label = str(s, "label");
    g->text = str(s, "text"); g->csvPath = csv; g->rows = rows; g->header = obs_data_get_bool(s, "csvHeader");
    g->seconds = (int)MAX(1, MIN(359999, obs_data_get_int(s, "seconds")));
    g->speed = (int)MAX(20, MIN(800, obs_data_get_int(s, "speed")));
    g->row = (int)MAX(1, obs_data_get_int(s, "row"));
    g->accent = (uint32_t)obs_data_get_int(s, "accent");
    if (oldSeconds != g->seconds || oldMode != mode) { g->running = NO; g->remainingNs = (uint64_t)g->seconds * 1000000000ULL; }
    rebuild(g);
    pthread_mutex_unlock(&g->lock);
}
static const char *graphicName(void *unused) { return "Boig · rótulo animado"; }
static void *graphicCreate(obs_data_t *s, obs_source_t *source) {
    BCGraphic *g = [BCGraphic new];
    g->source = source; pthread_mutex_init(&g->lock, NULL);
    g->scrollStart = os_gettime_ns();
    graphicUpdate((__bridge void *)g, s);
    obs_enter_graphics();
    if (!gEffect) {
        char *error = NULL;
        gEffect = gs_effect_create(kGraphicEffect, "bc-graphic.effect", &error);
        if (error) { blog(LOG_WARNING, "bc_graphic: %s", error); bfree(error); }
    }
    obs_leave_graphics();
    return (__bridge_retained void *)g;
}
static void graphicDestroy(void *ctx) {
    BCGraphic *g = (__bridge_transfer BCGraphic *)ctx;
    obs_enter_graphics();
    gs_texture_destroy(g->panelTex); gs_texture_destroy(g->stripTex);
    obs_leave_graphics();
    g->panelTex = g->stripTex = NULL;
}
static void graphicDefaults(obs_data_t *s) {
    obs_data_set_default_string(s, "bcGraphic", "lower");
    obs_data_set_default_int(s, "seconds", 300);
    obs_data_set_default_int(s, "speed", 150);
    obs_data_set_default_int(s, "row", 1);
    obs_data_set_default_bool(s, "csvHeader", true);
    obs_data_set_default_int(s, "accent", 0xFF1CA8FF); // ámbar de la mesa (ABGR)
}
static obs_properties_t *graphicProperties(void *ctx) {
    obs_properties_t *p = obs_properties_create();
    obs_property_t *m = obs_properties_add_list(p, "bcGraphic", "Plantilla", OBS_COMBO_TYPE_LIST, OBS_COMBO_FORMAT_STRING);
    obs_property_list_add_string(m, "Rótulo inferior", "lower");
    obs_property_list_add_string(m, "Cuenta atrás", "countdown");
    obs_property_list_add_string(m, "Reloj", "clock");
    obs_property_list_add_string(m, "Rótulo deslizante", "ticker");
    obs_properties_add_text(p, "line1", "Línea 1 (nombre)", OBS_TEXT_DEFAULT);
    obs_properties_add_text(p, "line2", "Línea 2 (cargo)", OBS_TEXT_DEFAULT);
    obs_properties_add_text(p, "label", "Etiqueta", OBS_TEXT_DEFAULT);
    obs_properties_add_text(p, "text", "Texto deslizante (una noticia por línea)", OBS_TEXT_MULTILINE);
    obs_properties_add_int(p, "seconds", "Cuenta atrás (segundos)", 1, 359999, 1);
    obs_properties_add_int(p, "speed", "Velocidad del deslizante (px/s)", 20, 800, 10);
    obs_properties_add_path(p, "csv", "Datos CSV", OBS_PATH_FILE, "CSV (*.csv *.txt *.tsv)", NULL);
    obs_properties_add_bool(p, "csvHeader", "La primera fila del CSV son títulos");
    obs_properties_add_int(p, "row", "Fila del CSV", 1, 100000, 1);
    obs_properties_add_color(p, "accent", "Color de acento");
    return p;
}
static uint32_t graphicWidth(void *ctx) { return 1920; }
static uint32_t graphicHeight(void *ctx) { return 1080; }
static void graphicActivate(void *ctx) {
    BCGraphic *g = (__bridge BCGraphic *)ctx;
    pthread_mutex_lock(&g->lock); g->animStart = os_gettime_ns(); g->scrollStart = g->animStart; pthread_mutex_unlock(&g->lock);
}
static void graphicDeactivate(void *ctx) {
    BCGraphic *g = (__bridge BCGraphic *)ctx;
    pthread_mutex_lock(&g->lock); g->animStart = 0; pthread_mutex_unlock(&g->lock);
}
static void graphicTick(void *ctx, float seconds) {
    BCGraphic *g = (__bridge BCGraphic *)ctx;
    pthread_mutex_lock(&g->lock);
    if (g->mode == BCGCountdown || g->mode == BCGClock) {
        if (g->mode == BCGCountdown && g->running && os_gettime_ns() >= g->endNs) { g->running = NO; g->remainingNs = 0; }
        BOOL alert; NSString *s = timeString(g, &alert);
        if (![s isEqual:g->shown]) { @autoreleasepool { rebuild(g); } }
    }
    pthread_mutex_unlock(&g->lock);
}
static void upload(gs_texture_t **tex, BCPanel *pending, BCPanel *geo) {
    if (*tex && (geo->pw != pending->pw || geo->ph != pending->ph)) { gs_texture_destroy(*tex); *tex = NULL; }
    const uint8_t *bytes = pending->pixels.bytes;
    if (!*tex) *tex = gs_texture_create(pending->pw, pending->ph, GS_BGRA, 1, &bytes, GS_DYNAMIC);
    else gs_texture_set_image(*tex, bytes, pending->pw * 4, false);
    *geo = *pending; geo->pixels = nil; pending->pixels = nil;
}
// Coordenadas lógicas (1080p); la textura puede tener k veces más píxeles.
static void drawPiece(gs_texture_t *tex, float k, float x, float y, uint32_t sx, uint32_t sy, uint32_t cx, uint32_t cy, float alpha) {
    if (!cx || !cy) return;
    if (k < 1) k = 1;
    gs_effect_set_float(gs_effect_get_param_by_name(gEffect, "alpha"), alpha);
    gs_effect_set_texture_srgb(gs_effect_get_param_by_name(gEffect, "image"), tex);
    gs_matrix_push(); gs_matrix_translate3f(x, y, 0); gs_matrix_scale3f(1 / k, 1 / k, 1);
    gs_draw_sprite_subregion(tex, 0, (uint32_t)lround(sx * k), (uint32_t)lround(sy * k), (uint32_t)lround(cx * k), (uint32_t)lround(cy * k));
    gs_matrix_pop();
}
static void graphicRender(void *ctx, gs_effect_t *unused) {
    BCGraphic *g = (__bridge BCGraphic *)ctx;
    if (!gEffect) return;
    pthread_mutex_lock(&g->lock);
    if (g->panelDirty && g->panel.pixels) { upload(&g->panelTex, &g->panel, &g->panelGeo); g->panelDirty = NO; }
    if (g->stripDirty && g->strip.pixels) { upload(&g->stripTex, &g->strip, &g->stripGeo); g->stripDirty = NO; }
    BCGMode mode = g->mode; uint64_t start = g->animStart, scroll = g->scrollStart; int speed = g->speed;
    BCPanel pg = g->panelGeo, sg = g->stripGeo; float clipL = g->clipL, clipR = g->clipR;
    gs_texture_t *pt = g->panelTex, *st = g->stripTex;
    pthread_mutex_unlock(&g->lock);
    if (!pt) return;
    uint64_t now = os_gettime_ns();
    float p = start ? (float)MIN(1.0, (now - start) / 6.5e8) : 1.f;
    float e = 1.f - powf(1.f - p, 3.f), alpha = MIN(1.f, p * 2.2f);

    const bool srgb = gs_framebuffer_srgb_enabled();
    gs_enable_framebuffer_srgb(true);
    gs_blend_state_push();
    gs_blend_function_separate(GS_BLEND_SRCALPHA, GS_BLEND_INVSRCALPHA, GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
    while (gs_effect_loop(gEffect, "Draw")) {
        switch (mode) {
            case BCGLower: // barrido de izquierda a derecha
                drawPiece(pt, pg.s, pg.x, pg.y, 0, 0, (uint32_t)(pg.w * e), pg.h, alpha); break;
            case BCGCountdown: case BCGClock: // sube y aparece
                drawPiece(pt, pg.s, pg.x, pg.y + (1 - e) * 46, 0, 0, pg.w, pg.h, alpha); break;
            case BCGTicker: {
                float lift = (1 - e) * 40;
                drawPiece(pt, pg.s, pg.x, pg.y + lift, 0, 0, pg.w, pg.h, alpha);
                uint32_t cycle = (uint32_t)sg.w / 2, win = (uint32_t)(clipR - clipL);
                if (st && cycle > 0) {
                    uint32_t off = (uint32_t)fmod((now - scroll) / 1e9 * speed, cycle);
                    drawPiece(st, sg.s, clipL, sg.y + lift, off, 0, MIN(win, (uint32_t)sg.w - off), sg.h, alpha);
                }
                break;
            }
        }
    }
    gs_blend_state_pop();
    gs_enable_framebuffer_srgb(srgb);
}

void BCRegisterGraphics(void) {
    struct obs_source_info info = {
        .id = "bc_graphic", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW,
        .get_name = graphicName, .create = graphicCreate, .destroy = graphicDestroy, .update = graphicUpdate,
        .get_defaults = graphicDefaults, .get_properties = graphicProperties, .get_width = graphicWidth, .get_height = graphicHeight,
        .activate = graphicActivate, .deactivate = graphicDeactivate, .video_tick = graphicTick, .video_render = graphicRender,
        .icon_type = OBS_ICON_TYPE_TEXT,
    };
    obs_register_source(&info);
}

#pragma mark - Control

static BCGraphic *graphicOf(obs_source_t *source) {
    if (!source || strcmp(obs_source_get_unversioned_id(source) ?: "", "bc_graphic")) return nil;
    return (__bridge BCGraphic *)obs_obj_get_data(source);
}
BOOL BCIsGraphic(obs_source_t *source) { return graphicOf(source) != nil; }

void BCGraphicCommand(obs_source_t *source, NSString *cmd) {
    BCGraphic *g = graphicOf(source); if (!g) return;
    int newRow = 0;
    pthread_mutex_lock(&g->lock);
    uint64_t now = os_gettime_ns();
    if ([cmd isEqual:@"toggle"]) cmd = g->running ? @"pause" : @"start";
    if ([cmd isEqual:@"start"] && !g->running && g->mode == BCGCountdown) {
        if (!g->remainingNs) g->remainingNs = (uint64_t)g->seconds * 1000000000ULL;
        g->endNs = now + g->remainingNs; g->running = YES;
    } else if ([cmd isEqual:@"pause"] && g->running) {
        g->remainingNs = g->endNs > now ? g->endNs - now : 0; g->running = NO;
    } else if ([cmd isEqual:@"reset"]) {
        g->remainingNs = (uint64_t)g->seconds * 1000000000ULL;
        if (g->running) g->endNs = now + g->remainingNs;
        g->scrollStart = now;
        rebuild(g);
    } else if ([cmd isEqual:@"next"] || [cmd isEqual:@"prev"]) {
        NSInteger n = (NSInteger)g->rows.count - (g->header ? 1 : 0);
        if (n > 0) {
            g->row = (int)(([cmd isEqual:@"next"] ? g->row : g->row - 2 + n) % n) + 1;
            newRow = g->row; g->animStart = g->animStart ? now : 0; rebuild(g);
        }
    } else if ([cmd isEqual:@"replay"]) {
        g->animStart = now;
    } else if ([cmd isEqual:@"reload"]) {
        g->rows = BCReadCSV(g->csvPath); rebuild(g);
    }
    pthread_mutex_unlock(&g->lock);
    if (newRow) { // se guarda con la sesión
        obs_data_t *s = obs_source_get_settings(source);
        obs_data_set_int(s, "row", newRow);
        obs_data_release(s);
    }
}

NSDictionary *BCGraphicState(obs_source_t *source) {
    BCGraphic *g = graphicOf(source); if (!g) return nil;
    pthread_mutex_lock(&g->lock);
    uint64_t now = os_gettime_ns();
    uint64_t left = g->running ? (g->endNs > now ? g->endNs - now : 0) : g->remainingNs;
    NSArray *modes = @[BCGraphicLower, BCGraphicCountdown, BCGraphicClock, BCGraphicTicker];
    NSDictionary *d = @{@"mode": modes[g->mode], @"running": @(g->running), @"remaining": @(left / 1e9),
                        @"row": @(g->row), @"rows": @(MAX(0, (NSInteger)g->rows.count - (g->header ? 1 : 0)))};
    pthread_mutex_unlock(&g->lock);
    return d;
}

#pragma mark - Texto simple nítido en 4K

// Envuelve text_ft2: guarda los ajustes tal cual (tamaño de letra de 1080p) y por dentro rasteriza a ×k,
// dibujando a 1/k. Con la escala ×k del lienzo 4K, el texto queda píxel a píxel en vez de ampliado.
typedef struct { obs_source_t *child; float k; } BCTextHD;
static const char *kFT2 = "text_ft2_source_v2";
static obs_data_t *textScaled(obs_data_t *s, float k) {
    obs_data_t *o = obs_data_create(); obs_data_apply(o, s);
    obs_data_t *f = obs_data_get_obj(s, "font"), *nf = obs_data_create();
    if (f) obs_data_apply(nf, f);
    long long size = f ? obs_data_get_int(f, "size") : 0; if (size <= 0) size = 32;
    obs_data_set_int(nf, "size", (long long)llround(size * k));
    if (!obs_data_has_user_value(nf, "face")) obs_data_set_string(nf, "face", "Helvetica Neue");
    obs_data_set_obj(o, "font", nf); obs_data_release(nf); if (f) obs_data_release(f);
    long long cw = obs_data_get_int(s, "custom_width"); if (cw > 0) obs_data_set_int(o, "custom_width", (long long)llround(cw * k));
    return o;
}
static const char *textHDName(void *u) { return "Texto (nítido en 4K)"; }
static void *textHDCreate(obs_data_t *s, obs_source_t *src) {
    BCTextHD *t = bzalloc(sizeof *t); t->k = gRaster();
    obs_data_t *cs = textScaled(s, t->k); t->child = obs_source_create_private(kFT2, "texto 4K", cs); obs_data_release(cs);
    return t;
}
static void textHDDestroy(void *d) { BCTextHD *t = d; obs_source_release(t->child); bfree(t); }
static void textHDUpdate(void *d, obs_data_t *s) { BCTextHD *t = d; obs_data_t *cs = textScaled(s, t->k); obs_source_update(t->child, cs); obs_data_release(cs); }
static uint32_t textHDWidth(void *d) { BCTextHD *t = d; return (uint32_t)ceilf(obs_source_get_width(t->child) / t->k); }
static uint32_t textHDHeight(void *d) { BCTextHD *t = d; return (uint32_t)ceilf(obs_source_get_height(t->child) / t->k); }
static void textHDRender(void *d, gs_effect_t *e) {
    BCTextHD *t = d; if (!t->child) return;
    gs_matrix_push(); gs_matrix_scale3f(1 / t->k, 1 / t->k, 1); obs_source_video_render(t->child); gs_matrix_pop();
}
static void textHDTick(void *d, float sec) { (void)d; (void)sec; }
static void textHDDefaults(obs_data_t *s) {
    obs_data_t *def = obs_get_source_defaults(kFT2); if (!def) return;
    for (obs_data_item_t *it = obs_data_first(def); it; obs_data_item_next(&it)) {
        const char *n = obs_data_item_get_name(it);
        switch (obs_data_item_gettype(it)) {
            case OBS_DATA_STRING: obs_data_set_default_string(s, n, obs_data_item_get_default_string(it)); break;
            case OBS_DATA_BOOLEAN: obs_data_set_default_bool(s, n, obs_data_item_get_default_bool(it)); break;
            case OBS_DATA_NUMBER: if (obs_data_item_numtype(it) == OBS_DATA_NUM_DOUBLE) obs_data_set_default_double(s, n, obs_data_item_get_default_double(it));
                                  else obs_data_set_default_int(s, n, obs_data_item_get_default_int(it)); break;
            case OBS_DATA_OBJECT: { obs_data_t *o = obs_data_item_get_default_obj(it); if (o) { obs_data_set_default_obj(s, n, o); obs_data_release(o); } break; }
            default: break;
        }
    }
    obs_data_release(def);
}
static obs_properties_t *textHDProps(void *d) { return obs_get_source_properties(kFT2); }
static void textHDEnum(void *d, obs_source_enum_proc_t cb, void *param) { BCTextHD *t = d; if (t->child) cb(NULL, t->child, param); }
void BCRegisterTextHD(void) {
    struct obs_source_info info = {
        .id = "bc_text_hd", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW,
        .get_name = textHDName, .create = textHDCreate, .destroy = textHDDestroy, .update = textHDUpdate,
        .get_width = textHDWidth, .get_height = textHDHeight, .video_render = textHDRender, .video_tick = textHDTick,
        .get_defaults = textHDDefaults, .get_properties = textHDProps, .enum_active_sources = textHDEnum, .icon_type = OBS_ICON_TYPE_TEXT,
    };
    obs_register_source(&info);
}
