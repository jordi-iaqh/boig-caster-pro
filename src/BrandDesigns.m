#import "BrandDesigns.h"
#import "BrandKit.h"
#import "Motion.h"
#import <AVFoundation/AVFoundation.h>

#pragma mark - Color: HSL y criterio

typedef struct { double h, s, l; } BCHSL;   // h en [0,1)

static BOOL rgbOf(NSString *hex, double *r, double *g, double *b) {
    if (![hex isKindOfClass:NSString.class]) return NO;
    NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    unsigned long long v = 0;
    if ((h.length != 6 && h.length != 8) || ![[NSScanner scannerWithString:h] scanHexLongLong:&v]) return NO;
    *r = ((v >> 16) & 255) / 255.0; *g = ((v >> 8) & 255) / 255.0; *b = (v & 255) / 255.0;
    return YES;
}
static NSString *hexOf(double r, double g, double b) {
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(MAX(0, MIN(1, r)) * 255), (int)lround(MAX(0, MIN(1, g)) * 255), (int)lround(MAX(0, MIN(1, b)) * 255)];
}
static BCHSL hsl(NSString *hex) {
    double r = 0, g = 0, b = 0; rgbOf(hex, &r, &g, &b);
    double mx = MAX(r, MAX(g, b)), mn = MIN(r, MIN(g, b)), l = (mx + mn) / 2, d = mx - mn, h = 0, s = 0;
    if (d > 1e-6) {
        s = l > .5 ? d / (2 - mx - mn) : d / (mx + mn);
        if (mx == r) h = (g - b) / d + (g < b ? 6 : 0); else if (mx == g) h = (b - r) / d + 2; else h = (r - g) / d + 4;
        h /= 6;
    }
    return (BCHSL){h, s, l};
}
static double hue2rgb(double p, double q, double t) {
    if (t < 0) t += 1; if (t > 1) t -= 1;
    if (t < 1.0 / 6) return p + (q - p) * 6 * t;
    if (t < .5) return q;
    if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
    return p;
}
static NSString *fromHSL(double h, double s, double l) {
    h = fmod(fmod(h, 1) + 1, 1); s = MAX(0, MIN(1, s)); l = MAX(0, MIN(1, l));
    if (s < 1e-6) return hexOf(l, l, l);
    double q = l < .5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
    return hexOf(hue2rgb(p, q, h + 1.0 / 3), hue2rgb(p, q, h), hue2rgb(p, q, h - 1.0 / 3));
}
static double hueDist(NSString *a, NSString *b) { double d = fabs(hsl(a).h - hsl(b).h); return MIN(d, 1 - d) * 360; }
static NSString *withL(NSString *hex, double l) { BCHSL c = hsl(hex); return fromHSL(c.h, c.s, l); }
// Aclara u oscurece el color (mismo tono) hasta llegar al contraste pedido con el fondo.
static NSString *legible(NSString *color, NSString *bg, double ratio) {
    if (BCColorContrast(color, bg) >= ratio) return color;
    BCHSL c = hsl(color); BOOL up = BCColorLuminance(bg) < .3;
    for (int i = 1; i <= 20; i++) {
        NSString *t = fromHSL(c.h, c.s, up ? MIN(1, c.l + i * .04) : MAX(0, c.l - i * .04));
        if (BCColorContrast(t, bg) >= ratio) return t;
    }
    return up ? @"#FFFFFF" : @"#000000";
}
// Texto sobre un color: blanco si se lee (≥ 3 para letra grande y gruesa, que es lo que llevan las placas) y, si no,
// una tinta muy oscura del mismo tono (queda mejor que el negro puro).
static NSString *inkOn(NSString *bg) {
    if (BCColorContrast(@"#FFFFFF", bg) >= 3.0) return @"#FFFFFF";
    BCHSL c = hsl(bg); NSString *ink = fromHSL(c.h, MIN(.65, c.s), .10);
    return BCColorContrast(ink, bg) >= 4.5 ? ink : @"#0A0A0A";
}
static BOOL similar(NSString *a, NSString *b) { return BCColorContrast(a, b) < 1.5 && hueDist(a, b) < 28; }

NSDictionary<NSString *, NSString *> *BCBrandScheme(NSDictionary *kit) {
    NSString *P = [BCBrandKit kitColor:kit key:@"primary"], *S = [BCBrandKit kitColor:kit key:@"secondary"], *Ak = [BCBrandKit kitColor:kit key:@"accent"];
    NSString *bgK = [BCBrandKit kitColor:kit key:@"background"], *sfK = [BCBrandKit kitColor:kit key:@"surface"], *txK = [BCBrandKit kitColor:kit key:@"text"];
    BCHSL p = hsl(P);
    // Bases: la oscura y la clara del kit si de verdad lo son; si no, derivadas del primario (neutros con su tono).
    NSString *D = BCColorLuminance(bgK) < .05 ? bgK : fromHSL(p.h, MIN(.45, p.s * .55), .085);
    NSString *D2 = withL(D, MIN(.22, hsl(D).l + .06));
    NSString *Lt = BCColorLuminance(sfK) > .78 ? sfK : fromHSL(p.h, MIN(.35, p.s * .4), .965);
    // Acento: tiene que distinguirse del primario; si se parece, el secundario; si también, blanco o tinta.
    NSString *A = Ak;
    if (similar(A, P)) A = !similar(S, P) ? S : (BCColorLuminance(P) < .4 ? @"#FFFFFF" : D);
    NSString *onD = BCColorContrast(txK, D) >= 7 ? txK : @"#FFFFFF";
    NSString *onLt = BCColorContrast(fromHSL(p.h, MIN(.5, p.s * .6), .12), Lt) >= 7 ? fromHSL(p.h, MIN(.5, p.s * .6), .12) : @"#111111";
    NSString *P2 = fromHSL(p.h + .03, MIN(1, p.s * 1.05), MAX(.10, p.l - .16));
    return @{@"P":P, @"P2":P2, @"PD":legible(P, D, 3), @"PL":legible(P, Lt, 3), @"PT":fromHSL(p.h, MIN(.9, p.s), .93),
             @"S":S, @"A":A, @"AD":legible(A, D, 3), @"AL":legible(A, Lt, 3),
             @"D":D, @"D2":D2, @"Lt":Lt, @"onP":inkOn(P), @"onA":inkOn(A), @"onS":inkOn(S), @"onD":onD, @"onLt":onLt,
             @"mD":BCColorMix(onD, D, .34), @"mLt":BCColorMix(onLt, Lt, .38),
             @"onPm":BCColorContrast(BCColorMix(inkOn(P), P, .18), P) >= 3 ? BCColorMix(inkOn(P), P, .18) : inkOn(P)};
}

static NSString *dec(double v) { return [[NSString stringWithFormat:@"%.1f", v] stringByReplacingOccurrencesOfString:@"." withString:@","]; }
NSArray<NSDictionary *> *BCBrandPaletteReview(NSDictionary *kit) {
    NSString *P = [BCBrandKit kitColor:kit key:@"primary"], *S = [BCBrandKit kitColor:kit key:@"secondary"], *A = [BCBrandKit kitColor:kit key:@"accent"];
    NSString *bg = [BCBrandKit kitColor:kit key:@"background"], *sf = [BCBrandKit kitColor:kit key:@"surface"], *tx = [BCBrandKit kitColor:kit key:@"text"];
    NSMutableArray *out = [NSMutableArray array];
    void (^add)(BOOL, NSString *) = ^(BOOL ok, NSString *t) { [out addObject:@{@"ok":@(ok), @"text":t}]; };
    add(!similar(A, P), similar(A, P) ? @"El acento se parece demasiado al primario: no destacará. Prueba con un tono opuesto o «Mejorar combinación»." : @"Acento y primario se distinguen bien.");
    double tc = BCColorContrast(tx, bg);
    add(tc >= 7, tc >= 7 ? @"El texto se lee muy bien sobre el fondo." : [NSString stringWithFormat:@"Texto sobre fondo: contraste %@ (lo ideal es 7 o más).", dec(tc)]);
    double pc = MAX(BCColorContrast(@"#FFFFFF", P), BCColorContrast(@"#0A0A0A", P));
    add(pc >= 4.5, BCColorContrast(@"#FFFFFF", P) >= 3 ? @"El primario admite texto blanco en las placas." :
        pc >= 4.5 ? [NSString stringWithFormat:@"El primario es claro: en sus placas el texto irá oscuro para que se lea (contraste %@).", dec(pc)]
                  : @"El primario es de tono medio: ni el blanco ni el negro se leen del todo bien encima. Prueba algo más claro u oscuro.");
    add(BCColorLuminance(bg) < .05 || BCColorLuminance(bg) > .8, (BCColorLuminance(bg) < .05 || BCColorLuminance(bg) > .8) ? @"El fondo es bien oscuro o bien claro: da buen contraste." :
        @"El fondo es de tono medio: las pantallas completas usarán una versión más oscura.");
    add(!similar(S, P) || [S isEqual:P], !similar(S, P) ? @"El secundario aporta variedad." : @"El secundario es casi igual que el primario (vale, pero los degradados serán planos).");
    (void)sf;
    return out;
}

NSDictionary<NSString *, NSString *> *BCBrandHarmonize(NSDictionary *kit) {
    NSString *P = [BCBrandKit kitColor:kit key:@"primary"], *A = [BCBrandKit kitColor:kit key:@"accent"];
    BCHSL p = hsl(P);
    // Acento: si ya se distingue se respeta; si no, complementario dividido (150°) con viveza alta.
    NSString *acc = similar(A, P) ? fromHSL(p.h + 150.0 / 360, MAX(.65, p.s), MIN(.58, MAX(.48, p.l))) : A;
    // Secundario análogo y más profundo (para degradados con armonía), fondo neutro tintado, superficie casi blanca.
    NSString *sec = fromHSL(p.h - 25.0 / 360, MIN(.85, p.s * .95), MAX(.18, p.l - .2));
    NSString *bg = fromHSL(p.h, MIN(.42, p.s * .5), .07);
    NSString *sf = fromHSL(p.h, MIN(.30, p.s * .35), .97);
    NSString *tx = fromHSL(p.h, MIN(.25, p.s * .3), .97);
    return @{@"primary":P, @"secondary":sec, @"accent":acc, @"background":bg, @"surface":sf, @"text":tx};
}

// ¿El logotipo es claro (blanco o casi)? Media de luminancia de sus píxeles opacos.
static BOOL logoIsLight(NSString *path) {
    if (!path) return NO;
    static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary dictionary];
    if (cache[path]) return [cache[path] boolValue];
    NSImage *img = [[NSImage alloc] initWithContentsOfFile:path]; if (!img) return NO;
    const int N = 40;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:N pixelsHigh:N bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState]; NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [img drawInRect:NSMakeRect(0, 0, N, N)]; [NSGraphicsContext restoreGraphicsState];
    unsigned char *px = rep.bitmapData; double sum = 0, w = 0;
    for (int i = 0; i < N * N; i++) { double a = px[i * 4 + 3] / 255.0; if (a < .5) continue;
        sum += (.2126 * px[i * 4] + .7152 * px[i * 4 + 1] + .0722 * px[i * 4 + 2]) / 255.0 / a; w += 1; }
    BOOL light = w > 0 && sum / w > .62;
    cache[path] = @(light);
    return light;
}

#pragma mark - Piezas

static NSString *Str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSString *H(NSString *c, double a) { return BCColorARGB(c, a); }
static NSDictionary *fillC(NSString *c, double a) { return @{@"color":H(c, a)}; }
static NSMutableDictionary *Rr(NSString *name, double x, double y, double w, double h, NSDictionary *fill, double radius) {
    NSMutableDictionary *d = [@{@"type":@"rect", @"name":name, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h), @"fill":fill} mutableCopy];
    if (radius > 0) d[@"radius"] = @(radius);
    return d;
}
static NSMutableDictionary *El(NSString *name, double x, double y, double w, double h, NSDictionary *fill) {
    return [@{@"type":@"ellipse", @"name":name, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h), @"fill":fill} mutableCopy];
}
static NSMutableDictionary *Tx(NSString *name, double x, double y, double w, double h, NSString *text, NSString *font, double size, NSString *color, NSString *align, BOOL bold) {
    return [@{@"type":@"text", @"name":name, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h), @"text":text ?: @"", @"font":font, @"size":@(size),
              @"fill":@{@"color":color}, @"align":align, @"valign":@"center", @"bold":@(bold)} mutableCopy];
}
static NSMutableDictionary *Gr(NSString *name, double x, double y, double w, double h, NSArray *children) {
    return [@{@"type":@"group", @"name":name, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h), @"children":children} mutableCopy];
}
static NSMutableDictionary *Im(NSString *name, double x, double y, double w, double h, NSString *path, NSString *fit) {
    return [@{@"type":@"image", @"name":name, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h), @"image":path ?: @"", @"fit":fit ?: @"uniform"} mutableCopy];
}
static NSMutableDictionary *Ic(NSString *name, double x, double y, double s, NSString *icon, NSString *color) {
    return [@{@"type":@"icon", @"name":name, @"x":@(x), @"y":@(y), @"w":@(s), @"h":@(s), @"icon":icon, @"fill":@{@"color":color}, @"weight":@2.2} mutableCopy];
}
static NSDictionary *An(NSString *type, NSString *target, double dur, NSString *ease, double delay, NSString *dir) {
    NSMutableDictionary *a = [@{@"type":type, @"target":target, @"duration":@(dur), @"ease":ease} mutableCopy];
    if (delay > 0) a[@"delay"] = @(delay);
    if (dir) a[@"direction"] = dir;
    return a;
}
static NSMutableDictionary *with(NSMutableDictionary *d, NSDictionary *extra) { [d addEntriesFromDictionary:extra]; return d; }
static NSDictionary *lin(NSArray *stops, double x1, double y1) { return @{@"gradient":@"linear", @"start":@[@0, @0], @"end":@[@(x1), @(y1)], @"stops":stops}; }
static NSArray *shadowFx(double dist, double blur, double alpha) { return @[@{@"type":@"shadow", @"angle":@90, @"distance":@(dist), @"blur":@(blur), @"color":H(@"#000000", alpha)}]; }
static NSArray *skewFx(double deg) { return @[@{@"type":@"skew", @"x":@(deg), @"y":@0}]; }

#pragma mark - Biblioteca

NSArray<NSMutableDictionary *> *BCBrandDesignTemplates(NSDictionary *kit) {
    NSDictionary *k = BCBrandScheme(kit);
    NSString *P = k[@"P"], *P2 = k[@"P2"], *PD = k[@"PD"], *PL = k[@"PL"], *A = k[@"A"], *AD = k[@"AD"], *S = k[@"S"];
    NSString *D = k[@"D"], *D2 = k[@"D2"], *Lt = k[@"Lt"], *onP = k[@"onP"], *onA = k[@"onA"], *onD = k[@"onD"], *onLt = k[@"onLt"], *mD = k[@"mD"], *mLt = k[@"mLt"];
    NSString *hf = Str(kit[@"fonts"][@"heading"]).length ? kit[@"fonts"][@"heading"] : @"Avenir Next";
    NSString *bf = Str(kit[@"fonts"][@"body"]).length ? kit[@"fonts"][@"body"] : @"Avenir Next";
    NSString *corners = Str(kit[@"style"][@"corners"]);
    double r = [corners isEqual:@"rectas"] ? 0 : [corners isEqual:@"redondas"] ? 24 : 10;
    BOOL energetic = [kit[@"style"][@"motion"] isEqual:@"energica"], shadow = kit[@"style"][@"shadow"] ? [kit[@"style"][@"shadow"] boolValue] : YES;
    NSString *ein = energetic ? @"back" : @"in", *eout = energetic ? @"backOut" : @"out";
    double sp = energetic ? .8 : 1;
    NSString *brand = Str(kit[@"info"][@"brand"]).length ? kit[@"info"][@"brand"] : Str(kit[@"name"]);
    NSString *slogan = Str(kit[@"info"][@"slogan"]), *web = Str(kit[@"info"][@"web"]), *social = Str(kit[@"info"][@"social"]), *hashtag = Str(kit[@"info"][@"hashtag"]);
    NSString *logoOnDark = [BCBrandKit logoForDarkBackground:YES kit:kit], *logoOnLight = [BCBrandKit logoForDarkBackground:NO kit:kit];
    NSString *icon = [BCBrandKit logoPath:kit slot:@"icon" fallback:NO];
    BOOL lightLogoOnly = logoOnLight && logoIsLight(logoOnLight);   // solo hay logotipo blanco: nada de ponerlo sobre claro
    NSString *bgImage = [BCBrandKit logoPath:kit slot:@"background" fallback:NO];
    NSString *initials = ({ NSMutableString *s = [NSMutableString string];
        for (NSString *w in [brand componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) if (w.length && s.length < 2) [s appendString:[w substringToIndex:1]];
        s.length ? s.uppercaseString : @"B"; });

    NSMutableArray *all = [NSMutableArray array];
    void (^add)(NSString *, NSString *, NSString *, NSArray *, NSArray *, NSArray *, NSArray *) =
    ^(NSString *cat, NSString *name, NSString *about, NSArray *layers, NSArray *in, NSArray *out, NSArray *loop) {
        NSMutableDictionary *t = [@{@"format":@"boig-title", @"version":@1, @"width":@1920, @"height":@1080, @"name":name, @"category":cat,
                                    @"description":about, @"layers":layers, @"in":in, @"out":out} mutableCopy];
        if (loop.count) t[@"loop"] = loop;
        [all addObject:t];
    };
    // Modos de color de una placa: Marca (primario), Oscuro y Claro. Cada uno trae su texto legible y su acento.
    NSDictionary *modes = @{
        @"Marca":  @{@"plate":P, @"on":onP, @"onM":k[@"onPm"], @"sub":Lt, @"onSub":onLt, @"line":similar(A, P) ? D : A, @"tag":D, @"onTag":onD, @"kick":onP},
        @"Oscuro": @{@"plate":D, @"on":onD, @"onM":mD, @"sub":P, @"onSub":onP, @"line":AD, @"tag":P, @"onTag":onP, @"kick":AD},
        @"Claro":  @{@"plate":Lt, @"on":onLt, @"onM":mLt, @"sub":D, @"onSub":onD, @"line":PL, @"tag":P, @"onTag":onP, @"kick":PL}};
    NSArray *three = @[@"Marca", @"Oscuro", @"Claro"];
    // Logotipo o, si no hay, el nombre de la marca.
    NSMutableDictionary *(^logo)(NSString *, double, double, double, double, BOOL, NSString *) = ^NSMutableDictionary *(NSString *n, double x, double y, double w, double h, BOOL darkBg, NSString *ink) {
        NSString *path = darkBg ? logoOnDark : logoOnLight;
        if (path) return Im(n, x, y, w, h, path, @"uniform");
        return with(Tx(n, x, y, w, h, brand, hf, MIN(h * .5, 64), H(ink, 1), @"center", YES), @{@"upper":@YES, @"tracking":@60});
    };
    // Símbolo cuadrado: icono, logotipo o iniciales.
    NSMutableDictionary *(^mark)(NSString *, double, double, double, BOOL, NSString *) = ^NSMutableDictionary *(NSString *n, double x, double y, double s, BOOL darkBg, NSString *ink) {
        if (icon) return Im(n, x + s * .14, y + s * .14, s * .72, s * .72, icon, @"uniform");
        NSString *path = darkBg ? logoOnDark : logoOnLight;
        if (path) return Im(n, x + s * .1, y + s * .1, s * .8, s * .8, path, @"uniform");
        return Tx(n, x, y, s, s, initials, hf, s * .42, H(ink, 1), @"center", YES);
    };
    NSArray *(^out1)(NSString *) = ^NSArray *(NSString *t) { return @[An(@"fade", t, .3, eout, 0, nil)]; };
    NSMutableDictionary *(^nameT)(double, double, double, double, NSString *, double, NSString *) = ^NSMutableDictionary *(double x, double y, double w, double h, NSString *c, double size, NSString *align) {
        return Tx(@"Nombre", x, y, w, h, @"Nombre Apellido", hf, size, H(c, 1), align, YES);
    };
    NSMutableDictionary *(^roleT)(double, double, double, double, NSString *, double, NSString *) = ^NSMutableDictionary *(double x, double y, double w, double h, NSString *c, double size, NSString *align) {
        return Tx(@"Cargo", x, y, w, h, @"Cargo o tema", bf, size, H(c, 1), align, NO);
    };

    // ===== INFERIORES =====
    for (NSString *m in three) {   // 1 · Apilado
        NSDictionary *c = modes[m];
        NSMutableDictionary *plate = Rr(@"Placa", 14, 0, 960, 100, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .95 : 1), r); if (shadow) plate[@"effects"] = shadowFx(8, 24, .35);
        add(@"Inferiores", [@"Inferior · Apilado · " stringByAppendingString:m], @"Nombre en placa y cargo en una placa más corta, con filete de acento.",
            @[Gr(@"Rótulo", 110, 800, 980, 160, @[Rr(@"Acento", 0, 0, 14, 156, fillC(c[@"line"], 1), 0), plate, nameT(54, 0, 900, 100, c[@"on"], 52, @"left"),
                Rr(@"Placa inferior", 14, 100, 700, 56, fillC(c[@"sub"], .97), r), roleT(54, 100, 640, 56, c[@"onSub"], 28, @"left")])],
            @[An(@"expand", @"Placa", .5 * sp, ein, 0, @"left"), An(@"expand", @"Acento", .3, @"in", 0, @"top"), An(@"reveal", @"Nombre", .45 * sp, @"in", .2, @"left"),
              An(@"reveal", @"Placa inferior", .4 * sp, @"in", .32, @"top"), An(@"fade", @"Cargo", .35, @"in", .45, nil)], out1(@"Rótulo"), nil);
    }
    for (NSString *m in three) {   // 2 · Pestaña superior
        NSDictionary *c = modes[m];
        NSMutableDictionary *plate = Rr(@"Placa", 0, 44, 1000, 116, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .95 : 1), 0); if (shadow) plate[@"effects"] = shadowFx(8, 24, .3);
        add(@"Inferiores", [@"Inferior · Pestaña · " stringByAppendingString:m], @"Pestaña con un antetítulo sobre la placa; nombre y cargo dentro, filete abajo.",
            @[Gr(@"Rótulo", 110, 790, 1000, 170, @[Gr(@"Pestaña", 0, 0, 280, 44, @[Rr(@"Fondo pestaña", 0, 0, 280, 44, fillC(c[@"tag"], 1), 0),
                    with(Tx(@"Antetítulo", 0, 0, 280, 44, brand, hf, 22, H(c[@"onTag"], 1), @"center", YES), @{@"upper":@YES, @"tracking":@120})]),
                plate, nameT(36, 52, 940, 62, c[@"on"], 48, @"left"), roleT(36, 112, 940, 40, c[@"onM"], 27, @"left"),
                Rr(@"Filete", 0, 160, 1000, 6, fillC(c[@"line"], 1), 0)])],
            @[An(@"zoom", @"Pestaña", .35, @"back", 0, nil), An(@"expand", @"Placa", .45 * sp, ein, .08, @"left"), An(@"reveal", @"Nombre", .45, @"in", .25, @"left"),
              An(@"fade", @"Cargo", .4, @"in", .4, nil), An(@"expand", @"Filete", .5, @"in", .3, @"left")], out1(@"Rótulo"), nil);
    }
    for (NSString *m in three) {   // 3 · Bloque con logotipo
        NSDictionary *c = modes[m];
        NSString *blockC = [m isEqual:@"Marca"] ? D : P; NSString *blockInk = [m isEqual:@"Marca"] ? onD : onP;
        NSMutableDictionary *plate = Rr(@"Placa", 150, 0, 880, 150, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .95 : 1), 0); if (shadow) plate[@"effects"] = shadowFx(8, 24, .3);
        add(@"Inferiores", [@"Inferior · Bloque con logo · " stringByAppendingString:m], @"Bloque cuadrado con el símbolo de la marca junto a la placa.",
            @[Gr(@"Rótulo", 110, 800, 1030, 156, @[plate, Rr(@"Bloque", 0, 0, 150, 150, fillC(blockC, 1), 0), mark(@"Logo", 0, 0, 150, BCColorLuminance(blockC) < .3, blockInk),
                nameT(184, 18, 820, 66, c[@"on"], 50, @"left"), roleT(184, 84, 820, 44, c[@"onM"], 28, @"left"),
                Rr(@"Filete", 150, 146, 880, 4, fillC(c[@"line"], 1), 0)])],
            @[An(@"zoom", @"Bloque", .4, @"back", 0, nil), An(@"zoom", @"Logo", .4, @"back", .1, nil), An(@"expand", @"Placa", .45 * sp, ein, .15, @"left"),
              An(@"reveal", @"Nombre", .45, @"in", .3, @"left"), An(@"fade", @"Cargo", .4, @"in", .45, nil), An(@"expand", @"Filete", .4, @"in", .4, @"left")], out1(@"Rótulo"), nil);
    }
    for (NSString *m in three) {   // 4 · Diagonal
        NSDictionary *c = modes[m];
        NSMutableDictionary *p1 = Rr(@"Placa", 30, 0, 920, 98, fillC(c[@"plate"], 1), 0); p1[@"effects"] = skewFx(-14);
        NSMutableDictionary *p2 = Rr(@"Placa inferior", 70, 98, 640, 54, fillC(c[@"sub"], 1), 0); p2[@"effects"] = skewFx(-14);
        NSMutableDictionary *sl = Rr(@"Acento", 0, 0, 22, 98, fillC(c[@"line"], 1), 0); sl[@"effects"] = skewFx(-14);
        add(@"Inferiores", [@"Inferior · Diagonal · " stringByAppendingString:m], @"Placas inclinadas con cuña de acento: dinámico y deportivo.",
            @[Gr(@"Rótulo", 110, 800, 980, 156, @[sl, p1, nameT(74, 0, 840, 98, c[@"on"], 52, @"left"), p2, roleT(110, 98, 580, 54, c[@"onSub"], 28, @"left")])],
            @[An(@"fly", @"Acento", .35, ein, 0, @"left"), An(@"reveal", @"Placa", .45 * sp, @"in", .08, @"left"), An(@"slide", @"Nombre", .4, @"in", .25, @"right"),
              An(@"reveal", @"Placa inferior", .4 * sp, @"in", .3, @"left"), An(@"fade", @"Cargo", .35, @"in", .45, nil)],
            @[An(@"reveal", @"Rótulo", .35, eout, 0, @"left")], nil);
    }
    for (NSString *m in three) {   // 5 · Pastilla centrada
        NSDictionary *c = modes[m];
        NSMutableDictionary *pill = Rr(@"Placa", 0, 30, 900, 112, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .94 : 1), 56); if (shadow) pill[@"effects"] = shadowFx(8, 26, .3);
        add(@"Inferiores", [@"Inferior · Pastilla centrada · " stringByAppendingString:m], @"Pastilla centrada con pestaña superior; ideal para entrevistas y pódcast.",
            @[Gr(@"Rótulo", 510, 806, 900, 150, @[pill, Gr(@"Pestaña", 300, 0, 300, 44, @[Rr(@"Fondo pestaña", 0, 0, 300, 44, fillC(c[@"tag"], 1), 22),
                    with(Tx(@"Antetítulo", 0, 0, 300, 44, @"Invitado", hf, 20, H(c[@"onTag"], 1), @"center", YES), @{@"upper":@YES, @"tracking":@140})]),
                nameT(40, 40, 820, 60, c[@"on"], 46, @"center"), roleT(40, 98, 820, 36, c[@"onM"], 26, @"center")])],
            @[An(@"expand", @"Placa", .5 * sp, ein, 0, nil), An(@"zoom", @"Pestaña", .35, @"back", .25, nil), An(@"fade", @"Nombre", .4, @"in", .3, nil), An(@"fade", @"Cargo", .4, @"in", .45, nil)],
            @[An(@"zoomFade", @"Rótulo", .35, eout, 0, nil)], nil);
    }
    for (NSString *m in @[@"Oscuro", @"Marca"]) {   // 6 · Línea fina sobre degradado
        NSDictionary *c = modes[m]; NSString *veil = [m isEqual:@"Marca"] ? P2 : D;
        NSMutableDictionary *nm = nameT(0, 20, 1100, 70, onD, 56, @"left"); nm[@"effects"] = shadowFx(2, 10, .45);
        add(@"Inferiores", [@"Inferior · Línea fina · " stringByAppendingString:m], @"Minimalista: texto sobre un velo degradado y una línea de acento.",
            @[Rr(@"Velo", 0, 700, 1920, 380, lin(@[@[@0, H(veil, 0)], @[@1, H(veil, .85)]], 0, 1), 0),
              Gr(@"Rótulo", 120, 820, 1100, 140, @[nm, Rr(@"Línea", 0, 96, 140, 6, fillC([m isEqual:@"Marca"] ? AD : c[@"line"], 1), 3), roleT(0, 104, 1100, 40, mD, 28, @"left")])],
            @[An(@"fade", @"Velo", .5, @"in", 0, nil), An(@"slide", @"Nombre", .5, @"in", .1, @"bottom"), An(@"expand", @"Línea", .45, @"in", .25, @"left"), An(@"fade", @"Cargo", .4, @"in", .35, nil)],
            @[An(@"fade", @"Rótulo", .3, eout, 0, nil), An(@"fade", @"Velo", .4, @"out", .1, nil)], nil);
    }
    for (NSString *m in three) {   // 7 · Partido
        NSDictionary *c = modes[m];
        NSString *right = [m isEqual:@"Claro"] ? P : ([m isEqual:@"Marca"] ? D : D2); NSString *rInk = [m isEqual:@"Claro"] ? onP : onD;
        add(@"Inferiores", [@"Inferior · Partido · " stringByAppendingString:m], @"Nombre y cargo uno al lado del otro, en dos colores.",
            @[Gr(@"Rótulo", 110, 860, 1220, 96, @[Rr(@"Placa", 0, 0, 600, 96, fillC(c[@"plate"], 1), 0), nameT(36, 0, 540, 96, c[@"on"], 44, @"left"),
                Rr(@"Placa inferior", 600, 0, 600, 96, fillC(right, .96), 0), Rr(@"Corte", 594, 16, 6, 64, fillC(c[@"line"], 1), 3),
                roleT(636, 0, 540, 96, rInk, 30, @"left")])],
            @[An(@"expand", @"Placa", .4 * sp, ein, 0, @"right"), An(@"expand", @"Placa inferior", .4 * sp, ein, .15, @"left"), An(@"expand", @"Corte", .3, @"in", .1, @"top"),
              An(@"fade", @"Nombre", .35, @"in", .3, nil), An(@"fade", @"Cargo", .35, @"in", .4, nil)], out1(@"Rótulo"), nil);
    }
    for (NSString *m in three) {   // 8 · Barra gruesa con antetítulo

        NSString *bar = [m isEqual:@"Marca"] ? P : ([m isEqual:@"Oscuro"] ? AD : P);
        NSString *panel = [m isEqual:@"Claro"] ? Lt : D; NSString *ink = [m isEqual:@"Claro"] ? onLt : onD; NSString *muted = [m isEqual:@"Claro"] ? mLt : mD;
        NSString *kick = [m isEqual:@"Claro"] ? PL : ([m isEqual:@"Marca"] ? PD : AD);
        NSMutableDictionary *pn = Rr(@"Placa", 18, 0, 900, 150, fillC(panel, [m isEqual:@"Claro"] ? .96 : .82), r); if (shadow) pn[@"effects"] = shadowFx(6, 22, .3);
        add(@"Inferiores", [@"Inferior · Barra gruesa · " stringByAppendingString:m], @"Barra vertical de color, antetítulo, nombre y cargo en un panel translúcido.",
            @[Gr(@"Rótulo", 110, 800, 920, 150, @[pn, Rr(@"Barra", 0, 0, 18, 150, fillC(bar, 1), 0),
                with(Tx(@"Antetítulo", 50, 16, 840, 28, brand, hf, 20, H(kick, 1), @"left", YES), @{@"upper":@YES, @"tracking":@160}),
                nameT(50, 44, 840, 60, ink, 48, @"left"), roleT(50, 102, 840, 36, muted, 26, @"left")])],
            @[An(@"expand", @"Barra", .35, ein, 0, @"top"), An(@"reveal", @"Placa", .5 * sp, @"in", .1, @"left"), An(@"fade", @"Antetítulo", .35, @"in", .3, nil),
              An(@"slide", @"Nombre", .4, @"in", .3, @"left"), An(@"fade", @"Cargo", .35, @"in", .45, nil)], out1(@"Rótulo"), nil);
    }
    for (NSString *m in @[@"Claro", @"Oscuro"]) {   // 9 · Tarjeta flotante
        BOOL light = [m isEqual:@"Claro"]; NSString *card = light ? Lt : D2, *ink = light ? onLt : onD, *muted = light ? mLt : mD, *kick = light ? PL : PD;
        NSMutableDictionary *cd = Rr(@"Tarjeta", 0, 0, 860, 156, fillC(card, .98), MAX(r, 16)); cd[@"effects"] = shadowFx(12, 32, .38);
        add(@"Inferiores", [@"Inferior · Tarjeta · " stringByAppendingString:m], @"Tarjeta flotante con esquinas redondeadas, punto de color y antetítulo.",
            @[Gr(@"Rótulo", 110, 800, 860, 156, @[cd, El(@"Punto", 36, 30, 16, 16, fillC(P, 1)),
                with(Tx(@"Antetítulo", 62, 20, 760, 36, brand, hf, 20, H(kick, 1), @"left", YES), @{@"upper":@YES, @"tracking":@140}),
                nameT(36, 58, 790, 58, ink, 46, @"left"), roleT(36, 112, 790, 34, muted, 25, @"left")])],
            @[An(@"slide", @"Rótulo", .5 * sp, ein, 0, @"bottom"), An(@"zoom", @"Punto", .35, @"back", .25, nil)], @[An(@"slide", @"Rótulo", .35, eout, 0, @"bottom")],
            @[@{@"type":@"pulse", @"target":@"Punto", @"duration":@1, @"ease":@"in", @"speed":@0.6, @"min":@0.35}]);
    }
    for (NSString *m in three) {   // 10 · Deportivo
        NSDictionary *c = modes[m];
        NSMutableDictionary *pl = Rr(@"Placa", 130, 0, 820, 78, fillC(c[@"plate"], 1), 0); pl[@"effects"] = skewFx(-10);
        NSMutableDictionary *sb = Rr(@"Placa inferior", 140, 78, 600, 46, fillC(c[@"sub"], 1), 0); sb[@"effects"] = skewFx(-10);
        NSMutableDictionary *nb = Rr(@"Dorsal", 0, 0, 124, 124, fillC(A, 1), 0); nb[@"effects"] = skewFx(-10);
        add(@"Inferiores", [@"Inferior · Deportivo · " stringByAppendingString:m], @"Dorsal o número grande y placas inclinadas en mayúsculas.",
            @[Gr(@"Rótulo", 110, 820, 960, 130, @[nb, Tx(@"Número", 0, 0, 124, 124, @"10", hf, 72, H(onA, 1), @"center", YES), pl,
                with(nameT(170, 0, 760, 78, c[@"on"], 44, @"left"), @{@"upper":@YES}), sb, with(roleT(176, 78, 560, 46, c[@"onSub"], 24, @"left"), @{@"upper":@YES, @"tracking":@80})])],
            @[An(@"zoom", @"Dorsal", .35, @"back", 0, nil), An(@"fade", @"Número", .3, @"in", .15, nil), An(@"reveal", @"Placa", .35 * sp, @"in", .12, @"left"),
              An(@"slide", @"Nombre", .35, @"in", .25, @"left"), An(@"reveal", @"Placa inferior", .3, @"in", .3, @"left"), An(@"fade", @"Cargo", .3, @"in", .4, nil)],
            @[An(@"fly", @"Rótulo", .35, eout, 0, @"left")], nil);
    }
    for (NSString *m in @[@"Oscuro", @"Marca"]) {   // 11 · Editorial
        BOOL brandM = [m isEqual:@"Marca"];
        NSMutableDictionary *nm = nameT(0, 34, 1300, 96, onD, 76, @"left"); nm[@"effects"] = shadowFx(2, 14, .5);
        add(@"Inferiores", [@"Inferior · Editorial · " stringByAppendingString:m], @"Nombre grande sin placa, antetítulo espaciado y regla fina. Elegante.",
            @[Rr(@"Velo", 0, 640, 1920, 440, lin(@[@[@0, H(brandM ? P2 : D, 0)], @[@1, H(brandM ? P2 : D, .9)]], 0, 1), 0),
              Gr(@"Rótulo", 120, 790, 1300, 180, @[with(Tx(@"Antetítulo", 0, 0, 900, 34, brand, hf, 22, H(brandM ? onD : AD, 1), @"left", YES), @{@"upper":@YES, @"tracking":@260}),
                nm, Rr(@"Regla", 0, 136, 90, 4, fillC(brandM ? AD : PD, 1), 0), roleT(110, 122, 1100, 32, mD, 26, @"left")])],
            @[An(@"fade", @"Velo", .6, @"in", 0, nil), An(@"fade", @"Antetítulo", .5, @"in", .1, nil), An(@"reveal", @"Nombre", .7 * sp, @"in", .2, @"bottom"),
              An(@"expand", @"Regla", .5, @"in", .45, @"left"), An(@"fade", @"Cargo", .5, @"in", .55, nil)],
            @[An(@"fade", @"Rótulo", .35, eout, 0, nil), An(@"fade", @"Velo", .45, @"out", .1, nil)], nil);
    }
    for (NSString *m in three) {   // 12 · Dos invitados
        NSDictionary *c = modes[m];
        NSArray *(^card)(NSString *, double) = ^NSArray *(NSString *suffix, double x) {
            NSMutableDictionary *p = Rr([@"Placa " stringByAppendingString:suffix], 0, 0, 760, 120, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .94 : 1), r);
            if (shadow) p[@"effects"] = shadowFx(6, 20, .3);
            return @[Gr([@"Invitado " stringByAppendingString:suffix], x, 0, 760, 126, @[p, Rr([@"Filete " stringByAppendingString:suffix], 0, 120, 760, 6, fillC(c[@"line"], 1), 0),
                Tx([@"Nombre " stringByAppendingString:suffix], 32, 10, 700, 60, @"Nombre Apellido", hf, 42, H(c[@"on"], 1), @"left", YES),
                Tx([@"Cargo " stringByAppendingString:suffix], 32, 68, 700, 40, @"Cargo o tema", bf, 25, H(c[@"onM"], 1), @"left", NO)])];
        };
        add(@"Inferiores", [@"Inferior · Dos invitados · " stringByAppendingString:m], @"Dos tarjetas iguales para presentar a dos personas a la vez.",
            @[Gr(@"Rótulo", 110, 830, 1700, 126, [card(@"1", 0) arrayByAddingObjectsFromArray:card(@"2", 940)])],
            @[An(@"slide", @"Invitado 1", .45 * sp, ein, 0, @"left"), An(@"slide", @"Invitado 2", .45 * sp, ein, .12, @"right")], out1(@"Rótulo"), nil);
    }
    for (NSString *m in @[@"Marca", @"Oscuro"]) {   // 13 · Ubicación
        NSDictionary *c = modes[m];
        NSMutableDictionary *pl = Rr(@"Placa", 60, 10, 760, 100, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .92 : 1), 50); if (shadow) pl[@"effects"] = shadowFx(6, 22, .3);
        add(@"Inferiores", [@"Inferior · Ubicación · " stringByAppendingString:m], @"Lugar y fecha con icono de ubicación.",
            @[Gr(@"Rótulo", 110, 840, 830, 120, @[pl, El(@"Círculo", 0, 0, 120, 120, fillC([m isEqual:@"Marca"] ? D : P, 1)),
                Ic(@"Icono", 30, 30, 60, @"pin", H([m isEqual:@"Marca"] ? AD : onP, 1)),
                Tx(@"Lugar", 150, 18, 640, 52, @"Ciudad, País", hf, 40, H(c[@"on"], 1), @"left", YES),
                with(Tx(@"Fecha", 150, 66, 640, 36, @"", bf, 25, H(c[@"onM"], 1), @"left", NO), @{@"data":@"date", @"format":@"EEEE d 'de' MMMM · HH:mm"})])],
            @[An(@"zoom", @"Círculo", .4, @"back", 0, nil), An(@"zoom", @"Icono", .35, @"back", .15, nil), An(@"expand", @"Placa", .45 * sp, ein, .15, @"left"),
              An(@"fade", @"Lugar", .35, @"in", .35, nil), An(@"fade", @"Fecha", .35, @"in", .45, nil)], out1(@"Rótulo"), nil);
    }
    for (NSString *m in three) {   // 14 · Redes
        NSDictionary *c = modes[m];
        NSMutableDictionary *pl = Rr(@"Placa", 0, 0, 720, 110, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .92 : 1), r); if (shadow) pl[@"effects"] = shadowFx(6, 20, .3);
        add(@"Inferiores", [@"Inferior · Redes · " stringByAppendingString:m], @"Invita a seguir la cuenta: icono, usuario y llamada a la acción.",
            @[Gr(@"Rótulo", 110, 840, 720, 110, @[pl, Rr(@"Caja icono", 0, 0, 110, 110, fillC([m isEqual:@"Marca"] ? D : P, 1), r),
                Ic(@"Icono", 30, 30, 50, @"at", H([m isEqual:@"Marca"] ? AD : onP, 1)),
                with(Tx(@"Llamada", 140, 14, 560, 32, @"Síguenos en redes", bf, 22, H(c[@"onM"], 1), @"left", YES), @{@"upper":@YES, @"tracking":@100}),
                Tx(@"Usuario", 140, 44, 560, 56, social.length ? social : @"@tucuenta", hf, 44, H(c[@"on"], 1), @"left", YES)])],
            @[An(@"zoom", @"Caja icono", .35, @"back", 0, nil), An(@"expand", @"Placa", .45 * sp, ein, .1, @"left"), An(@"fade", @"Llamada", .3, @"in", .3, nil), An(@"reveal", @"Usuario", .4, @"in", .35, @"left")],
            out1(@"Rótulo"), @[@{@"type":@"pulse", @"target":@"Icono", @"duration":@1, @"ease":@"in", @"speed":@0.5, @"min":@0.55}]);
    }
    for (NSString *m in @[@"Oscuro", @"Marca"]) {   // 15 · Cita
        BOOL brandM = [m isEqual:@"Marca"]; NSString *pl = brandM ? P : D, *ink = brandM ? onP : onD, *muted = brandM ? k[@"onPm"] : mD;
        NSMutableDictionary *p = Rr(@"Placa", 0, 0, 1400, 190, fillC(pl, brandM ? 1 : .9), r); if (shadow) p[@"effects"] = shadowFx(8, 24, .3);
        add(@"Inferiores", [@"Inferior · Cita · " stringByAppendingString:m], @"Frase destacada entre comillas con su autor.",
            @[Gr(@"Rótulo", 260, 770, 1400, 190, @[p, Tx(@"Comillas", 24, -10, 120, 160, @"“", hf, 170, H(brandM ? onP : AD, brandM ? .55 : 1), @"center", YES),
                with(Tx(@"Cita", 150, 18, 1210, 110, @"Una frase que merece quedarse en pantalla unos segundos.", hf, 38, H(ink, 1), @"left", YES), @{@"wrap":@YES, @"valign":@"top"}),
                with(Tx(@"Autor", 150, 132, 1210, 40, @"— Nombre Apellido", bf, 26, H(muted, 1), @"left", NO), @{})])],
            @[An(@"expand", @"Placa", .5 * sp, ein, 0, @"left"), An(@"zoom", @"Comillas", .4, @"back", .2, nil), An(@"fade", @"Cita", .5, @"in", .3, nil), An(@"fade", @"Autor", .4, @"in", .5, nil)],
            out1(@"Rótulo"), nil);
    }
    for (NSString *m in @[@"Oscuro", @"Marca"]) {   // 16 · Corchetes
        NSString *col = [m isEqual:@"Marca"] ? PD : AD;
        NSArray *(^bracket)(NSString *, double, double, BOOL, BOOL) = ^NSArray *(NSString *n, double x, double y, BOOL right, BOOL bottom) {
            return @[Gr(n, x, y, 44, 44, @[Rr([n stringByAppendingString:@" h"], right ? 0 : 0, bottom ? 38 : 0, 44, 6, fillC(col, 1), 0),
                                         Rr([n stringByAppendingString:@" v"], right ? 38 : 0, 0, 6, 44, fillC(col, 1), 0)])];
        };
        NSMutableArray *ch = [NSMutableArray arrayWithObject:Rr(@"Fondo", 0, 0, 900, 150, fillC(D, .72), 0)];
        [ch addObjectsFromArray:bracket(@"Esquina 1", -14, -14, NO, NO)]; [ch addObjectsFromArray:bracket(@"Esquina 2", 870, 120, YES, YES)];
        [ch addObject:nameT(40, 18, 820, 66, onD, 50, @"left")]; [ch addObject:roleT(40, 84, 820, 44, mD, 27, @"left")];
        add(@"Inferiores", [@"Inferior · Corchetes · " stringByAppendingString:m], @"Marco de esquinas que encuadra el nombre; aire tecnológico.",
            @[Gr(@"Rótulo", 110, 800, 900, 150, ch)],
            @[An(@"fade", @"Fondo", .4, @"in", 0, nil), An(@"slide", @"Esquina 1", .4, ein, .05, @"topLeft"), An(@"slide", @"Esquina 2", .4, ein, .05, @"bottomRight"),
              An(@"reveal", @"Nombre", .45, @"in", .2, @"left"), An(@"fade", @"Cargo", .35, @"in", .35, nil)], out1(@"Rótulo"), nil);
    }
    for (NSString *m in @[@"Marca", @"Oscuro"]) {   // 17 · Degradado con brillo
        BOOL brandM = [m isEqual:@"Marca"];
        NSDictionary *g = brandM ? lin(@[@[@0, H(P, 1)], @[@1, H(P2, 1)]], 1, 0) : lin(@[@[@0, H(D2, .96)], @[@1, H(D, .96)]], 1, 0);
        NSMutableDictionary *pl = Rr(@"Placa", 0, 0, 980, 130, g, r); if (shadow) pl[@"effects"] = shadowFx(10, 28, .35);
        NSString *ink = brandM ? onP : onD;
        add(@"Inferiores", [@"Inferior · Degradado · " stringByAppendingString:m], @"Placa con degradado del color de marca y destello de acento.",
            @[Gr(@"Rótulo", 110, 810, 980, 140, @[pl, Rr(@"Destello", 0, 0, 980, 130, lin(@[@[@0, H(@"#FFFFFF", .14)], @[@.5, H(@"#FFFFFF", 0)]], 0, 1), r),
                Rr(@"Línea", 40, 116, 220, 4, fillC(brandM ? (similar(A, P) ? onP : A) : AD, 1), 2),
                nameT(40, 8, 900, 66, ink, 50, @"left"), roleT(40, 70, 900, 40, brandM ? k[@"onPm"] : mD, 27, @"left")])],
            @[An(@"expand", @"Placa", .5 * sp, ein, 0, @"left"), An(@"fade", @"Destello", .6, @"in", .2, nil), An(@"expand", @"Línea", .45, @"in", .35, @"left"),
              An(@"reveal", @"Nombre", .45, @"in", .2, @"left"), An(@"fade", @"Cargo", .4, @"in", .4, nil)], out1(@"Rótulo"), nil);
    }

    // ===== TITULARES Y CARTELAS =====
    for (NSString *m in three) {   // Noticia
        NSDictionary *c = modes[m];
        NSMutableDictionary *pn = Rr(@"Fondo", 120, 48, 1680, 112, fillC(c[@"plate"], [m isEqual:@"Oscuro"] ? .95 : 1), 0); if (shadow) pn[@"effects"] = shadowFx(8, 24, .3);
        add(@"Titulares", [@"Titular · Noticia · " stringByAppendingString:m], @"Titular informativo con etiqueta y subtítulo.",
            @[Gr(@"Rótulo", 0, 770, 1920, 220, @[Gr(@"Etiqueta", 120, 0, 260, 48, @[Rr(@"Fondo etiqueta", 0, 0, 260, 48, fillC(c[@"tag"], 1), 0),
                    with(Tx(@"Tema", 0, 0, 260, 48, @"Ahora", hf, 24, H(c[@"onTag"], 1), @"center", YES), @{@"upper":@YES, @"tracking":@80})]),
                pn, Rr(@"Barra", 120, 48, 10, 112, fillC(c[@"line"], 1), 0), Tx(@"Titular", 160, 48, 1610, 112, @"Titular principal de la noticia", hf, 50, H(c[@"on"], 1), @"left", YES),
                Gr(@"Pie", 120, 160, 1680, 44, @[Rr(@"Fondo pie", 0, 0, 1680, 44, fillC(c[@"sub"], 1), 0),
                    Tx(@"Subtítulo", 40, 0, 1600, 44, slogan.length ? slogan : @"Ampliación de la noticia en una línea", bf, 24, H(c[@"onSub"], 1), @"left", NO)])])],
            @[An(@"expand", @"Fondo", .45 * sp, @"in", 0, @"left"), An(@"reveal", @"Titular", .5 * sp, @"in", .25, @"left"),
              An(@"zoom", @"Etiqueta", .35, @"back", .15, nil), An(@"reveal", @"Pie", .35, @"in", .4, @"top")], out1(@"Rótulo"), nil);
    }
    for (NSString *m in @[@"Marca", @"Oscuro"]) {   // Última hora
        BOOL brandM = [m isEqual:@"Marca"]; NSString *band = brandM ? D : D2, *box = brandM ? A : P, *onBox = brandM ? onA : onP;
        add(@"Titulares", [@"Titular · Última hora · " stringByAppendingString:m], @"Franja de lado a lado con bloque de «Última hora» que late.",
            @[Gr(@"Rótulo", 0, 820, 1920, 120, @[Rr(@"Franja", 0, 0, 1920, 120, fillC(band, .96), 0), Rr(@"Bloque", 0, 0, 420, 120, fillC(box, 1), 0),
                with(Tx(@"Tema", 40, 0, 360, 120, @"Última hora", hf, 40, H(onBox, 1), @"left", YES), @{@"upper":@YES}),
                Tx(@"Titular", 460, 0, 1400, 120, @"Titular urgente en una sola línea", hf, 46, H(onD, 1), @"left", YES),
                Rr(@"Filete", 0, 116, 1920, 4, fillC(brandM ? PD : AD, 1), 0)])],
            @[An(@"expand", @"Franja", .4, @"in", 0, @"left"), An(@"fly", @"Bloque", .35, ein, .05, @"left"), An(@"fade", @"Tema", .25, @"in", .25, nil),
              An(@"reveal", @"Titular", .5, @"in", .3, @"left"), An(@"expand", @"Filete", .5, @"in", .2, @"left")],
            out1(@"Rótulo"), @[@{@"type":@"pulse", @"target":@"Tema", @"duration":@1, @"ease":@"in", @"speed":@0.7, @"min":@0.5}]);
    }
    for (NSString *m in @[@"Marca", @"Claro"]) {   // Tema del día (arriba a la izquierda)
        NSDictionary *c = modes[m];
        NSMutableDictionary *p = Rr(@"Placa", 0, 44, 620, 80, fillC(c[@"plate"], 1), 0); if (shadow) p[@"effects"] = shadowFx(6, 20, .3);
        add(@"Titulares", [@"Titular · Tema del día · " stringByAppendingString:m], @"Recordatorio del tema arriba a la izquierda, discreto y fijo.",
            @[Gr(@"Rótulo", 80, 60, 620, 130, @[Rr(@"Fondo pestaña", 0, 0, 220, 44, fillC(c[@"tag"], 1), 0),
                with(Tx(@"Antetítulo", 0, 0, 220, 44, @"Hoy hablamos de", bf, 18, H(c[@"onTag"], 1), @"center", YES), @{@"upper":@YES}),
                p, Tx(@"Tema", 28, 44, 570, 80, @"El tema del programa", hf, 36, H(c[@"on"], 1), @"left", YES)])],
            @[An(@"fly", @"Rótulo", .45 * sp, ein, 0, @"left")], @[An(@"fly", @"Rótulo", .35, eout, 0, @"left")], nil);
    }
    for (NSString *m in @[@"Oscuro", @"Claro"]) {   // Pregunta del público
        BOOL light = [m isEqual:@"Claro"]; NSString *card = light ? Lt : D2, *ink = light ? onLt : onD, *muted = light ? mLt : mD;
        NSMutableDictionary *cd = Rr(@"Tarjeta", 0, 0, 1100, 210, fillC(card, .97), MAX(r, 14)); cd[@"effects"] = shadowFx(10, 30, .35);
        add(@"Titulares", [@"Titular · Pregunta del público · " stringByAppendingString:m], @"Pregunta de la audiencia con su autor e icono de chat.",
            @[Gr(@"Rótulo", 410, 720, 1100, 210, @[cd, Rr(@"Cabecera", 0, 0, 1100, 54, fillC(P, 1), MAX(r, 14)), Rr(@"Cabecera base", 0, 30, 1100, 24, fillC(P, 1), 0),
                Ic(@"Icono", 26, 12, 30, @"chat", H(onP, 1)), with(Tx(@"Antetítulo", 72, 0, 900, 54, @"Pregunta del público", hf, 22, H(onP, 1), @"left", YES), @{@"upper":@YES, @"tracking":@120}),
                with(Tx(@"Pregunta", 36, 66, 1030, 90, @"¿Escribe aquí la pregunta que ha llegado por el chat?", hf, 34, H(ink, 1), @"left", YES), @{@"wrap":@YES}),
                Tx(@"Autor", 36, 158, 1030, 36, @"@usuario", bf, 24, H(muted, 1), @"left", NO)])],
            @[An(@"slide", @"Rótulo", .5 * sp, ein, 0, @"bottom"), An(@"zoom", @"Icono", .35, @"back", .3, nil)], @[An(@"slide", @"Rótulo", .35, eout, 0, @"bottom")], nil);
    }
    NSDictionary *bgGrad = lin(@[@[@0, H(D, 1)], @[@.55, H(BCColorMix(D, P, .30), 1)], @[@1, H(BCColorMix(D, S, .32), 1)]], 1, 1);
    NSArray *(^backdrop)(BOOL) = ^NSArray *(BOOL useImage) {
        NSMutableArray *a = [NSMutableArray arrayWithObject:Rr(@"Fondo", 0, 0, 1920, 1080, bgGrad, 0)];
        if (useImage && bgImage) { [a addObject:Im(@"Imagen de fondo", 0, 0, 1920, 1080, bgImage, @"fill")]; [a addObject:Rr(@"Velo", 0, 0, 1920, 1080, lin(@[@[@0, H(D, .38)], @[@1, H(D, .78)]], 0, 1), 0)]; }
        else [a addObject:Gr(@"Ambiente", 0, 0, 1920, 1080, @[El(@"Luz A", -300, -380, 1250, 1250, @{@"gradient":@"radial", @"stops":@[@[@0, H(P, .42)], @[@1, H(P, 0)]]}),
                                                               El(@"Luz B", 980, 420, 1250, 1250, @{@"gradient":@"radial", @"stops":@[@[@0, H(A, .26)], @[@1, H(A, 0)]]})])];
        return a;
    };
    NSArray *fadeBg = @[An(@"fade", @"Fondo", .5, @"in", 0, nil), An(@"fade", @"Ambiente", .7, @"in", 0, nil), An(@"fade", @"Imagen de fondo", .6, @"in", 0, nil), An(@"fade", @"Velo", .6, @"in", 0, nil)];
    NSArray *outBg = @[An(@"fade", @"Contenido", .4, @"out", 0, nil), An(@"fade", @"Fondo", .5, @"out", .2, nil), An(@"fade", @"Ambiente", .5, @"out", .2, nil),
                       An(@"fade", @"Imagen de fondo", .5, @"out", .2, nil), An(@"fade", @"Velo", .5, @"out", .2, nil)];
    {   // Cartelas de sección
        add(@"Titulares", @"Cartela · Bandas", @"Cartela a pantalla completa para presentar un bloque o tema.",
            [backdrop(NO) arrayByAddingObjectsFromArray:@[Gr(@"Bandas", 0, 0, 1920, 1080, @[Rr(@"Banda A", -200, 700, 2400, 14, fillC(P, 1), 0), Rr(@"Banda B", -200, 724, 2400, 6, fillC(A, 1), 0)]),
              Gr(@"Contenido", 160, 380, 1600, 330, @[with(Tx(@"Número", 0, 0, 600, 60, @"Bloque 1", hf, 34, H(AD, 1), @"left", YES), @{@"upper":@YES, @"tracking":@160}),
                Tx(@"Sección", 0, 60, 1600, 180, @"Título de la sección", hf, 128, H(onD, 1), @"left", YES),
                Tx(@"Detalle", 0, 240, 1600, 60, slogan.length ? slogan : @"Una línea que explica de qué va", bf, 36, H(mD, 1), @"left", NO)]),
              logo(@"Logo", 1560, 60, 300, 110, YES, onD)]],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"expand", @"Banda A", .6 * sp, @"in", .1, @"left"), An(@"expand", @"Banda B", .6 * sp, @"in", .2, @"right"),
              An(@"fade", @"Número", .4, @"in", .3, nil), An(@"reveal", @"Sección", .6 * sp, @"in", .35, @"left"), An(@"fade", @"Detalle", .5, @"in", .55, nil), An(@"fade", @"Logo", .6, @"in", .4, nil)]],
            [outBg arrayByAddingObjectsFromArray:@[An(@"fade", @"Bandas", .3, @"out", .05, nil), An(@"fade", @"Logo", .3, @"out", 0, nil)]], nil);
        add(@"Titulares", @"Cartela · Centrada", @"Cartela centrada con número de bloque en círculo.",
            [backdrop(YES) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[El(@"Círculo", 900, 300, 120, 120, fillC(P, 1)),
                Tx(@"Número", 900, 300, 120, 120, @"1", hf, 64, H(onP, 1), @"center", YES),
                Tx(@"Sección", 160, 450, 1600, 160, @"Título de la sección", hf, 112, H(onD, 1), @"center", YES),
                Rr(@"Línea", 880, 630, 160, 6, fillC(AD, 1), 3),
                Tx(@"Detalle", 160, 660, 1600, 60, slogan.length ? slogan : @"Lo que vamos a ver ahora", bf, 34, H(mD, 1), @"center", NO)])],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"zoom", @"Círculo", .5, @"back", .15, nil), An(@"zoomFade", @"Número", .4, @"in", .3, nil), An(@"reveal", @"Sección", .6 * sp, @"in", .35, @"center"),
              An(@"expand", @"Línea", .4, @"in", .5, nil), An(@"fade", @"Detalle", .5, @"in", .6, nil)]], outBg, nil);
        add(@"Titulares", @"Cartela · Partida", @"Pantalla dividida: el número en el color de marca y el título en oscuro.",
            @[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Rr(@"Mitad", 0, 0, 720, 1080, lin(@[@[@0, H(P, 1)], @[@1, H(P2, 1)]], 1, 1), 0),
              Gr(@"Contenido", 0, 0, 1920, 1080, @[Tx(@"Número", 0, 340, 720, 400, @"01", hf, 300, H(onP, 1), @"center", YES),
                with(Tx(@"Antetítulo", 820, 380, 1000, 50, @"Bloque", hf, 30, H(AD, 1), @"left", YES), @{@"upper":@YES, @"tracking":@200}),
                with(Tx(@"Sección", 820, 430, 1000, 240, @"Título de la sección", hf, 96, H(onD, 1), @"left", YES), @{@"wrap":@YES}),
                Tx(@"Detalle", 820, 680, 1000, 50, slogan.length ? slogan : @"Una línea que explica de qué va", bf, 32, H(mD, 1), @"left", NO)]),
              logo(@"Logo", 1600, 60, 260, 96, YES, onD)],
            @[An(@"fade", @"Fondo", .4, @"in", 0, nil), An(@"reveal", @"Mitad", .5 * sp, @"in", .05, @"left"), An(@"zoomFade", @"Número", .5, @"in", .3, nil),
              An(@"fade", @"Antetítulo", .4, @"in", .35, nil), An(@"reveal", @"Sección", .55, @"in", .4, @"left"), An(@"fade", @"Detalle", .4, @"in", .6, nil), An(@"fade", @"Logo", .5, @"in", .5, nil)],
            @[An(@"fade", @"Contenido", .3, @"out", 0, nil), An(@"reveal", @"Mitad", .4, @"out", .1, @"left"), An(@"fade", @"Fondo", .4, @"out", .25, nil), An(@"fade", @"Logo", .3, @"out", 0, nil)], nil);
    }

    // ===== PANTALLAS (intros, esperas, cierres) =====
    NSArray *(^pills)(double, NSString *, NSString *) = ^NSArray *(double y, NSString *fill, NSString *ink) {
        NSMutableArray *items = [NSMutableArray array];
        if (social.length) [items addObject:@[@"Redes", @"at", social]];
        if (web.length) [items addObject:@[@"Web", @"globe", web]];
        if (hashtag.length) [items addObject:@[@"Hashtag", @"chat", hashtag]];
        if (!items.count) return @[];
        double w = 340, gap = 30, total = items.count * w + (items.count - 1) * gap, x = (1920 - total) / 2;
        NSMutableArray *g = [NSMutableArray array];
        for (NSArray *it in items) {
            NSMutableDictionary *pl = Rr([it[0] stringByAppendingString:@" fondo"], 0, 0, w, 60, @{@"color":fill}, 30);
            pl[@"stroke"] = @{@"color":H(ink, .22)}; pl[@"strokeWidth"] = @1.5;
            [g addObject:Gr(it[0], x, 0, w, 60, @[pl, Ic([it[0] stringByAppendingString:@" icono"], 20, 15, 30, it[1], H(AD, 1)),
                                                Tx([it[0] stringByAppendingString:@" texto"], 62, 0, w - 78, 60, it[2], bf, 25, H(ink, 1), @"left", YES)])];
            x += w + gap;
        }
        return @[Gr(@"Redes", 0, y, 1920, 60, g)];
    };
    NSDictionary *(^cd)(double, double, double, NSString *) = ^NSDictionary *(double y, double h, double size, NSString *col) {
        return with(Tx(@"Cuenta", 0, y, 1920, h, @"", hf, size, H(col, 1), @"center", YES), @{@"data":@"countdown", @"duration":@"05:00"});
    };
    struct { NSString *title, *kicker, *foot; BOOL count; } screens[3] = {
        {@"Empezamos en breve", @"En breve", slogan.length ? slogan : @"Nombre del programa · Tema de hoy", YES},
        {@"Volvemos enseguida", @"Pausa", slogan.length ? slogan : @"No te vayas: seguimos en unos minutos", NO},
        {@"¡Gracias por acompañarnos!", @"Hasta la próxima", slogan.length ? slogan : @"Nos vemos en el próximo directo", NO}};
    NSArray *screenNames = @[@"Empezamos en breve", @"Volvemos enseguida", @"Cierre"];
    for (int si = 0; si < 3; si++) {
        NSString *base = [@"Pantalla · " stringByAppendingString:screenNames[si]];
        // Degradado centrado
        NSMutableArray *c1 = [NSMutableArray arrayWithArray:@[logo(@"Logo", 660, 150, 600, 150, YES, onD),
            with(Tx(@"Etiqueta", 0, 350, 1920, 32, screens[si].kicker, hf, 26, H(AD, 1), @"center", YES), @{@"tracking":@220, @"upper":@YES}),
            Tx(@"Título", 0, 390, 1920, 160, screens[si].title, hf, si == 2 ? 100 : 116, H(onD, 1), @"center", YES)]];
        if (screens[si].count) [c1 addObject:cd(560, 130, 104, onD)];
        [c1 addObject:Tx(@"Pie", 0, screens[si].count ? 710 : 580, 1920, 48, screens[si].foot, bf, 32, H(mD, 1), @"center", NO)];
        [c1 addObjectsFromArray:pills(880, H(onD, .08), onD)];
        NSArray *inC = @[An(@"zoomFade", @"Logo", .7 * sp, ein, .2, nil), An(@"fade", @"Etiqueta", .5, @"in", .3, nil), An(@"reveal", @"Título", .6 * sp, @"in", .35, @"bottom"),
                         An(@"fade", @"Cuenta", .5, @"in", .55, nil), An(@"fade", @"Pie", .5, @"in", .7, nil), An(@"slide", @"Redes", .5, @"in", .8, @"bottom")];
        add(@"Pantallas", [base stringByAppendingString:@" · Degradado"], @"Pantalla completa con el degradado y las luces de la marca.",
            [backdrop(NO) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, c1)], [fadeBg arrayByAddingObjectsFromArray:inC], outBg, nil);
        // Con la imagen de fondo de la marca (o el degradado si aún no hay)
        add(@"Pantallas", [base stringByAppendingString:@" · Imagen de fondo"], @"Pantalla completa sobre la imagen de fondo del kit de marca, con velo oscuro.",
            [backdrop(YES) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, c1)], [fadeBg arrayByAddingObjectsFromArray:inC], outBg, nil);
        // Partida: panel de color a la izquierda con el logotipo
        NSMutableArray *c2 = [NSMutableArray arrayWithArray:@[
            with(Tx(@"Etiqueta", 840, 330, 1000, 40, screens[si].kicker, hf, 28, H(AD, 1), @"left", YES), @{@"tracking":@220, @"upper":@YES}),
            with(Tx(@"Título", 840, 370, 1000, 240, screens[si].title, hf, 100, H(onD, 1), @"left", YES), @{@"wrap":@YES, @"lineHeight":@1.0})]];
        if (screens[si].count) [c2 addObject:with(Tx(@"Cuenta", 840, 620, 1000, 120, @"", hf, 96, H(PD, 1), @"left", YES), @{@"data":@"countdown", @"duration":@"05:00"})];
        [c2 addObject:Tx(@"Pie", 840, screens[si].count ? 750 : 640, 1000, 48, screens[si].foot, bf, 30, H(mD, 1), @"left", NO)];
        NSString *socialLine = [[@[social, web] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@"   ·   "];
        if (socialLine.length) [c2 addObject:Tx(@"Redes", 840, 900, 1000, 44, socialLine, bf, 28, H(onD, 1), @"left", YES)];
        add(@"Pantallas", [base stringByAppendingString:@" · Partida"], @"Panel de marca a la izquierda con el logotipo y el texto a la derecha.",
            @[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Rr(@"Panel", 0, 0, 720, 1080, lin(@[@[@0, H(P, 1)], @[@1, H(P2, 1)]], 1, 1), 0),
              Rr(@"Filo", 720, 0, 10, 1080, fillC(similar(A, P) ? onP : A, 1), 0), logo(@"Logo", 110, 440, 500, 200, BCColorLuminance(P) < .35, onP), Gr(@"Contenido", 0, 0, 1920, 1080, c2)],
            @[An(@"fade", @"Fondo", .4, @"in", 0, nil), An(@"reveal", @"Panel", .55 * sp, @"in", .05, @"left"), An(@"expand", @"Filo", .5, @"in", .3, @"top"),
              An(@"zoomFade", @"Logo", .6, ein, .35, nil), An(@"fade", @"Etiqueta", .4, @"in", .4, nil), An(@"reveal", @"Título", .6, @"in", .45, @"left"),
              An(@"fade", @"Cuenta", .5, @"in", .6, nil), An(@"fade", @"Pie", .5, @"in", .7, nil), An(@"fade", @"Redes", .5, @"in", .8, nil)],
            @[An(@"fade", @"Contenido", .3, @"out", 0, nil), An(@"fade", @"Logo", .3, @"out", 0, nil), An(@"reveal", @"Panel", .4, @"out", .1, @"left"),
              An(@"fade", @"Filo", .3, @"out", 0, nil), An(@"fade", @"Fondo", .4, @"out", .25, nil)], nil);
    }
    {   // Empezamos · Minimal
        add(@"Pantallas", @"Pantalla · Empezamos en breve · Minimal", @"Fondo liso oscuro, logotipo pequeño y cuenta atrás grande.",
            @[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Gr(@"Contenido", 0, 0, 1920, 1080, @[logo(@"Logo", 810, 120, 300, 90, YES, onD),
                cd(380, 260, 240, onD), Rr(@"Línea", 860, 660, 200, 4, fillC(AD, 1), 2),
                with(Tx(@"Título", 0, 690, 1920, 60, @"Empezamos en breve", hf, 40, H(mD, 1), @"center", YES), @{@"upper":@YES, @"tracking":@260})])],
            @[An(@"fade", @"Fondo", .5, @"in", 0, nil), An(@"fade", @"Logo", .6, @"in", .2, nil), An(@"zoomFade", @"Cuenta", .6, @"in", .3, nil),
              An(@"expand", @"Línea", .5, @"in", .5, nil), An(@"fade", @"Título", .5, @"in", .6, nil)], outBg, nil);
    }
    {   // Cuenta atrás grande
        add(@"Pantallas", @"Pantalla · Cuenta atrás · Gigante", @"Números enormes en el color de marca sobre el degradado.",
            [backdrop(YES) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[
                with(Tx(@"Etiqueta", 0, 250, 1920, 50, @"El directo empieza en", hf, 36, H(onD, 1), @"center", YES), @{@"upper":@YES, @"tracking":@200}),
                cd(310, 360, 330, PD), logo(@"Logo", 785, 760, 350, 110, YES, onD)])],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"fade", @"Etiqueta", .5, @"in", .2, nil), An(@"zoomFade", @"Cuenta", .7, ein, .3, nil), An(@"fade", @"Logo", .6, @"in", .5, nil)]], outBg, nil);
        add(@"Pantallas", @"Pantalla · Cuenta atrás · Con barra", @"Cuenta atrás con la barra de la marca y los datos del programa.",
            @[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Gr(@"Contenido", 0, 0, 1920, 1080, @[
                Rr(@"Barra", 0, 760, 1920, 140, fillC(P, 1), 0), Tx(@"Programa", 120, 760, 1100, 140, brand, hf, 64, H(onP, 1), @"left", YES),
                with(Tx(@"Cuenta", 1200, 760, 600, 140, @"", hf, 96, H(onP, 1), @"right", YES), @{@"data":@"countdown", @"duration":@"05:00"}),
                Tx(@"Título", 120, 300, 1680, 200, @"Empezamos en breve", hf, 140, H(onD, 1), @"left", YES),
                Tx(@"Pie", 120, 500, 1680, 60, slogan.length ? slogan : @"Prepárate: ya casi estamos", bf, 38, H(mD, 1), @"left", NO),
                logo(@"Logo", 1560, 80, 280, 100, YES, onD)])],
            @[An(@"fade", @"Fondo", .4, @"in", 0, nil), An(@"expand", @"Barra", .5 * sp, @"in", .1, @"left"), An(@"fade", @"Programa", .4, @"in", .4, nil), An(@"fade", @"Cuenta", .4, @"in", .5, nil),
              An(@"reveal", @"Título", .6, @"in", .2, @"bottom"), An(@"fade", @"Pie", .4, @"in", .5, nil), An(@"fade", @"Logo", .5, @"in", .4, nil)], outBg, nil);
    }
    {   // Intros de logotipo
        add(@"Pantallas", @"Intro · Logo revelado", @"Entrada del programa: el logotipo aparece con una línea de acento y el eslogan.",
            [backdrop(NO) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[logo(@"Logo", 510, 330, 900, 300, YES, onD), Rr(@"Línea", 760, 680, 400, 6, fillC(AD, 1), 3),
                with(Tx(@"Eslogan", 0, 710, 1920, 60, slogan.length ? slogan : brand, bf, 36, H(mD, 1), @"center", NO), @{@"tracking":@120})])],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"zoomFade", @"Logo", 1.0 * sp, @"in", .2, nil), An(@"expand", @"Línea", .7, @"inout", .7, nil), An(@"fade", @"Eslogan", .6, @"in", 1.0, nil)]],
            outBg, nil);
        NSMutableArray *bands = [NSMutableArray array]; NSMutableArray *bandIn = [NSMutableArray array];
        NSArray *bc = @[P, A, P2, S];
        for (int i = 0; i < 4; i++) {
            NSString *n = [NSString stringWithFormat:@"Banda %d", i + 1];
            NSMutableDictionary *b = Rr(n, -300, 160 + i * 190, 2520, 170, fillC(bc[i], 1), 0); b[@"effects"] = skewFx(-20);
            [bands addObject:b]; [bandIn addObject:An(@"fly", n, .55, @"in", i * .08, i % 2 ? @"right" : @"left")];
        }
        add(@"Pantallas", @"Intro · Bandas de marca", @"Bandas inclinadas con los colores de la marca que dejan paso al logotipo.",
            [@[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Gr(@"Bandas", 0, 0, 1920, 1080, bands)] arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[
                Rr(@"Caja", 460, 340, 1000, 400, fillC(D, .92), r), logo(@"Logo", 560, 390, 800, 220, YES, onD),
                Tx(@"Eslogan", 460, 620, 1000, 80, slogan.length ? slogan : brand, bf, 32, H(mD, 1), @"center", NO)])],
            [@[An(@"fade", @"Fondo", .3, @"in", 0, nil)] arrayByAddingObjectsFromArray:[bandIn arrayByAddingObjectsFromArray:@[An(@"zoom", @"Caja", .5, @"back", .5, nil),
              An(@"zoomFade", @"Logo", .6, @"in", .7, nil), An(@"fade", @"Eslogan", .5, @"in", .9, nil)]]],
            @[An(@"fade", @"Contenido", .3, @"out", 0, nil), An(@"fade", @"Bandas", .4, @"out", .1, nil), An(@"fade", @"Fondo", .4, @"out", .25, nil)], nil);
        add(@"Pantallas", @"Intro · Sobre imagen", @"El logotipo sobre la imagen de fondo de la marca, con barra inferior.",
            [backdrop(YES) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[logo(@"Logo", 560, 360, 800, 260, YES, onD),
                Rr(@"Barra", 0, 1000, 1920, 80, fillC(P, 1), 0), Tx(@"Eslogan", 0, 1000, 1920, 80, slogan.length ? slogan : brand, bf, 30, H(onP, 1), @"center", YES)])],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"zoomFade", @"Logo", .9, @"in", .2, nil), An(@"expand", @"Barra", .5, @"in", .5, @"left"), An(@"fade", @"Eslogan", .4, @"in", .8, nil)]],
            outBg, nil);
        add(@"Pantallas", @"Pantalla · A continuación", @"Anuncia lo próximo: título, hora y logotipo.",
            [backdrop(NO) arrayByAddingObject:Gr(@"Contenido", 0, 0, 1920, 1080, @[
                with(Tx(@"Etiqueta", 160, 360, 1200, 50, @"A continuación", hf, 34, H(AD, 1), @"left", YES), @{@"upper":@YES, @"tracking":@220}),
                Tx(@"Título", 160, 410, 1600, 170, @"Nombre del siguiente bloque", hf, 104, H(onD, 1), @"left", YES),
                Rr(@"Hora fondo", 160, 600, 260, 70, fillC(P, 1), 35), Tx(@"Hora", 160, 600, 260, 70, @"20:30", hf, 40, H(onP, 1), @"center", YES),
                Tx(@"Pie", 450, 600, 1300, 70, slogan.length ? slogan : brand, bf, 32, H(mD, 1), @"left", NO), logo(@"Logo", 1560, 70, 280, 100, YES, onD)])],
            [fadeBg arrayByAddingObjectsFromArray:@[An(@"fade", @"Etiqueta", .4, @"in", .2, nil), An(@"reveal", @"Título", .6, @"in", .3, @"left"), An(@"expand", @"Hora fondo", .4, @"in", .5, @"left"),
              An(@"fade", @"Hora", .3, @"in", .65, nil), An(@"fade", @"Pie", .4, @"in", .7, nil), An(@"fade", @"Logo", .5, @"in", .4, nil)]], outBg, nil);
    }

    // ===== ELEMENTOS (moscas, directo, llamadas a la acción) =====
    struct { NSString *n; double x, y; } corners4[3] = {{@"Arriba derecha", 1580, 46}, {@"Arriba izquierda", 50, 46}, {@"Abajo derecha", 1580, 920}};
    for (int i = 0; i < 3; i++) {
        NSMutableDictionary *l = logo(@"Logo", corners4[i].x, corners4[i].y, 290, 110, YES, onD); l[@"opacity"] = @0.92;
        add(@"Elementos", [@"Logo en esquina · " stringByAppendingString:corners4[i].n], @"Mosca: el logotipo fijo en una esquina.",
            @[Gr(@"Mosca", 0, 0, 1920, 1080, @[l])], @[An(@"fade", @"Mosca", .6, @"in", 0, nil)], @[An(@"fade", @"Mosca", .4, @"out", 0, nil)], nil);
    }
    {
        NSMutableDictionary *pl = Rr(@"Placa", 1560, 40, 320, 120, fillC(D, .55), MAX(r, 14));
        add(@"Elementos", @"Logo en esquina · Con placa", @"El logotipo sobre una placa translúcida: se ve sobre cualquier imagen.",
            @[Gr(@"Mosca", 0, 0, 1920, 1080, @[pl, logo(@"Logo", 1580, 55, 280, 90, YES, onD)])], @[An(@"fade", @"Mosca", .6, @"in", 0, nil)], @[An(@"fade", @"Mosca", .4, @"out", 0, nil)], nil);
    }
    {
        NSArray *live = @[An(@"zoom", @"Mosca", .45, @"back", 0, nil)];
        NSArray *pulse = @[@{@"type":@"pulse", @"target":@"Punto", @"duration":@0.45, @"ease":@"in", @"speed":@1, @"min":@0.15}];
        NSString *liveC = similar(A, P) ? P : A, *onLive = inkOn(liveC);
        add(@"Elementos", @"En directo · Pastilla", @"Indicador de directo con punto que late.",
            @[Gr(@"Mosca", 60, 50, 280, 60, @[Rr(@"Pastilla", 0, 0, 270, 60, fillC(liveC, 1), 30), El(@"Punto", 24, 21, 18, 18, fillC(onLive, 1)),
                Tx(@"Tema", 56, 0, 200, 60, @"EN DIRECTO", hf, 26, H(onLive, 1), @"left", YES)])], live, @[An(@"zoom", @"Mosca", .25, @"backOut", 0, nil)], pulse);
        add(@"Elementos", @"En directo · Con logotipo", @"Bloque con el símbolo de la marca y «En directo».",
            @[Gr(@"Mosca", 60, 50, 380, 80, @[Rr(@"Fondo", 0, 0, 380, 80, fillC(D, .9), r), Rr(@"Bloque", 0, 0, 80, 80, fillC(P, 1), r), mark(@"Logo", 0, 0, 80, BCColorLuminance(P) < .3, onP),
                El(@"Punto", 104, 31, 18, 18, fillC(liveC, 1)), Tx(@"Tema", 134, 0, 230, 80, @"EN DIRECTO", hf, 28, H(onD, 1), @"left", YES)])], live, @[An(@"zoom", @"Mosca", .25, @"backOut", 0, nil)], pulse);
        add(@"Elementos", @"En directo · Minimal", @"Solo un punto rojo de directo y el texto, sin placa.",
            @[Gr(@"Mosca", 60, 50, 300, 50, @[El(@"Punto", 0, 15, 20, 20, fillC(@"#E5302A", 1)),
                with(Tx(@"Tema", 34, 0, 260, 50, @"EN DIRECTO", hf, 26, H(@"#FFFFFF", 1), @"left", YES), @{@"effects":shadowFx(1, 8, .6), @"tracking":@120})])],
            @[An(@"fade", @"Mosca", .4, @"in", 0, nil)], @[An(@"fade", @"Mosca", .3, @"out", 0, nil)], pulse);
    }
    struct { NSString *n, *icon, *text, *sub; } ctas[3] = {{@"Suscríbete", @"bell", @"Suscríbete", @"y activa la campana"}, {@"Me gusta", @"heart", @"Dale a me gusta", @"si te está gustando"},
                                                         {@"Comenta", @"chat", @"Déjanos tu comentario", @"te leemos en directo"}};
    for (int i = 0; i < 3; i++) {
        NSMutableDictionary *pl = Rr(@"Botón", 0, 0, 640, 110, fillC(P, 1), 55); if (shadow) pl[@"effects"] = shadowFx(8, 24, .35);
        add(@"Elementos", [@"Llamada · " stringByAppendingString:ctas[i].n], @"Botón grande que invita a la audiencia a participar.",
            @[Gr(@"Llamada", 1200, 820, 640, 110, @[pl, El(@"Círculo", 10, 10, 90, 90, fillC(onP, BCColorLuminance(onP) > .5 ? .18 : .12)),
                Ic(@"Icono", 30, 30, 50, ctas[i].icon, H(onP, 1)), Tx(@"Texto", 118, 12, 500, 54, ctas[i].text, hf, 38, H(onP, 1), @"left", YES),
                Tx(@"Detalle", 118, 62, 500, 34, ctas[i].sub, bf, 24, H(k[@"onPm"], 1), @"left", NO)])],
            @[An(@"zoom", @"Llamada", .5, @"back", 0, nil), An(@"rotate", @"Icono", .5, @"back", .25, @"left")], @[An(@"zoom", @"Llamada", .3, @"backOut", 0, nil)],
            @[@{@"type":@"pulse", @"target":@"Círculo", @"duration":@1, @"ease":@"in", @"speed":@0.8, @"min":@0.3}]);
    }
    {
        add(@"Elementos", @"Reloj con logotipo", @"Hora actual junto al logotipo, arriba a la derecha.",
            @[Gr(@"Mosca", 1460, 46, 420, 80, @[Rr(@"Fondo", 0, 0, 420, 80, fillC(D, .88), r), logo(@"Logo", 16, 12, 180, 56, YES, onD), Rr(@"Separador", 212, 16, 2, 48, fillC(onD, .3), 0),
                with(Tx(@"Hora", 220, 0, 190, 80, @"", hf, 40, H(onD, 1), @"center", YES), @{@"data":@"clock"})])],
            @[An(@"slide", @"Mosca", .5, @"in", 0, @"top")], @[An(@"fade", @"Mosca", .3, @"out", 0, nil)], nil);
        add(@"Elementos", @"Hashtag", @"El hashtag del programa en una pastilla, abajo a la derecha.",
            @[Gr(@"Mosca", 1440, 940, 420, 70, @[Rr(@"Fondo", 0, 0, 420, 70, fillC(P, 1), 35), Tx(@"Hashtag", 20, 0, 380, 70, hashtag.length ? hashtag : @"#TuDirecto", hf, 32, H(onP, 1), @"center", YES)])],
            @[An(@"expand", @"Fondo", .4, ein, 0, @"right"), An(@"fade", @"Hashtag", .3, @"in", .2, nil)], @[An(@"fade", @"Mosca", .3, @"out", 0, nil)], nil);
        NSMutableArray *list = [NSMutableArray array]; NSMutableArray *li = [NSMutableArray array];
        NSArray *rows = @[@[@"at", social.length ? social : @"@tucuenta"], @[@"globe", web.length ? web : @"tuweb.com"], @[@"chat", hashtag.length ? hashtag : @"#TuDirecto"]];
        for (NSUInteger i = 0; i < rows.count; i++) {
            NSString *n = [NSString stringWithFormat:@"Fila %lu", (unsigned long)i + 1];
            [list addObject:Gr(n, 0, i * 76, 460, 64, @[Rr([n stringByAppendingString:@" fondo"], 0, 0, 460, 64, fillC(D, .88), 32), El([n stringByAppendingString:@" círculo"], 6, 6, 52, 52, fillC(P, 1)),
                Ic([n stringByAppendingString:@" icono"], 18, 18, 28, rows[i][0], H(onP, 1)), Tx([n stringByAppendingString:@" texto"], 72, 0, 370, 64, rows[i][1], bf, 26, H(onD, 1), @"left", YES)])];
            [li addObject:An(@"slide", n, .4, ein, i * .1, @"right")];
        }
        add(@"Elementos", @"Redes en columna", @"Redes, web y hashtag apilados a la derecha.",
            @[Gr(@"Bloque", 1400, 700, 460, 220, list)], li, @[An(@"fade", @"Bloque", .3, @"out", 0, nil)], nil);
        add(@"Elementos", @"Patrocinador", @"«Con la colaboración de» y el logotipo del patrocinador (cámbialo en Imágenes).",
            @[Gr(@"Bloque", 1420, 820, 440, 170, @[Rr(@"Fondo", 0, 0, 440, 170, fillC(lightLogoOnly ? D2 : Lt, .96), r),
                with(Tx(@"Antetítulo", 0, 10, 440, 36, @"Con la colaboración de", bf, 20, H(lightLogoOnly ? mD : mLt, 1), @"center", YES), @{@"upper":@YES, @"tracking":@80}),
                logo(@"Logo patrocinador", 60, 52, 320, 100, lightLogoOnly, lightLogoOnly ? onD : onLt)])],
            @[An(@"slide", @"Bloque", .5, ein, 0, @"right")], @[An(@"fade", @"Bloque", .3, @"out", 0, nil)], nil);
    }

    // ===== TICKERS =====
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *s in @[slogan, web, social, hashtag]) if (s.length) [items addObject:s];
    if (items.count < 2) [items addObjectsFromArray:@[[NSString stringWithFormat:@"Bienvenidos a %@", brand], @"Escribe aquí las noticias"]];
    NSMutableDictionary *(^ticker)(double, double, double, NSString *, NSString *) = ^NSMutableDictionary *(double x, double y, double w, NSString *ink, NSString *sep) {
        return [@{@"type":@"ticker", @"name":@"Noticias", @"x":@(x), @"y":@(y), @"w":@(w), @"h":@53, @"items":items, @"font":bf, @"size":@26, @"bold":@NO,
                  @"fill":@{@"color":H(ink, 1)}, @"speed":@140, @"gap":@44, @"direction":@"left", @"separator":@"•", @"separatorColor":H(sep, 1)} mutableCopy];
    };
    for (NSString *m in @[@"Oscuro", @"Marca"]) {
        BOOL brandM = [m isEqual:@"Marca"]; NSString *band = brandM ? P : D, *ink = brandM ? onP : onD, *boxC = brandM ? D : P, *boxInk = brandM ? onD : onP;
        NSMutableDictionary *bar = Gr(@"Barra", 0, 1024, 1920, 56, @[Rr(@"Fondo", 0, 0, 1920, 56, fillC(band, .95), 0), Rr(@"Filete", 0, 0, 1920, 3, fillC(brandM ? D : AD, 1), 0),
            Rr(@"Caja marca", 0, 3, 300, 53, fillC(boxC, 1), 0), with(Tx(@"Marca", 0, 3, 300, 53, brand, hf, 24, H(boxInk, 1), @"center", YES), @{@"upper":@YES, @"tracking":@80}),
            ticker(330, 3, 1560, ink, brandM ? onP : AD)]);
        bar[@"dock"] = @"bottom"; bar[@"fullWidth"] = @YES;
        add(@"Tickers", [@"Ticker · Clásico · " stringByAppendingString:m], @"Franja inferior con la marca y noticias que pasan.",
            @[bar], @[An(@"fly", @"Barra", .35, @"in", 0, @"bottom")], @[An(@"fly", @"Barra", .3, @"out", 0, @"bottom")], nil);
        NSMutableDictionary *bar2 = Gr(@"Barra", 0, 1024, 1920, 56, @[Rr(@"Fondo", 0, 0, 1920, 56, fillC(band, .95), 0),
            ticker(40, 3, 1580, ink, brandM ? onP : AD), Rr(@"Caja hora", 1640, 0, 280, 56, fillC(boxC, 1), 0),
            with(Tx(@"Hora", 1640, 0, 280, 56, @"", hf, 28, H(boxInk, 1), @"center", YES), @{@"data":@"clock"})]);
        bar2[@"dock"] = @"bottom"; bar2[@"fullWidth"] = @YES;
        add(@"Tickers", [@"Ticker · Con hora · " stringByAppendingString:m], @"Noticias que pasan y la hora en directo a la derecha.",
            @[bar2], @[An(@"fly", @"Barra", .35, @"in", 0, @"bottom")], @[An(@"fly", @"Barra", .3, @"out", 0, @"bottom")], nil);
        NSMutableDictionary *pill = Gr(@"Barra", 80, 990, 1760, 56, @[Rr(@"Fondo", 0, 0, 1760, 56, fillC(brandM ? P : D, .94), 28),
            Rr(@"Caja marca", 0, 0, 260, 56, fillC(boxC, 1), 28), with(Tx(@"Marca", 0, 0, 260, 56, @"Noticias", hf, 22, H(boxInk, 1), @"center", YES), @{@"upper":@YES, @"tracking":@100}),
            ticker(290, 2, 1440, ink, brandM ? onP : AD)]);
        add(@"Tickers", [@"Ticker · Flotante · " stringByAppendingString:m], @"Ticker en pastilla flotante, separado del borde.",
            @[pill], @[An(@"slide", @"Barra", .45, ein, 0, @"bottom")], @[An(@"slide", @"Barra", .3, eout, 0, @"bottom")], nil);
    }
    return all;
}

#pragma mark - Stingers

NSArray<NSDictionary *> *BCBrandStingerModels(NSDictionary *kit) {
    NSDictionary *k = BCBrandScheme(kit);
    NSString *P = k[@"P"], *P2 = k[@"P2"], *A = similar(k[@"A"], k[@"P"]) ? k[@"onP"] : k[@"A"], *D = k[@"D"], *S = k[@"S"], *onD = k[@"onD"];
    NSString *logo = [BCBrandKit logoForDarkBackground:YES kit:kit];
    NSString *brand = Str(kit[@"info"][@"brand"]).length ? kit[@"info"][@"brand"] : Str(kit[@"name"]);
    NSString *hf = Str(kit[@"fonts"][@"heading"]).length ? kit[@"fonts"][@"heading"] : @"Avenir Next";
    // El logotipo va sobre una placa oscura de la marca: así se ve aunque comparta color con las bandas.
    NSDictionary *(^center)(double, double) = ^NSDictionary *(double w, double h) {
        if (logo) return Gr(@"Logo", 0, 0, 1920, 1080, @[Rr(@"Placa logo", (1920 - w) / 2 - 60, (1080 - h) / 2 - 40, w + 120, h + 80, fillC(D, 1), 28),
                                                      Im(@"Imagen logo", (1920 - w) / 2, (1080 - h) / 2, w, h, logo, @"uniform")]);
        return with(Tx(@"Logo", 0, (1080 - h) / 2, 1920, h, brand, hf, h * .5, H(onD, 1), @"center", YES), @{@"upper":@YES, @"tracking":@80});
    };
    NSMutableArray *out = [NSMutableArray array];
    void (^add)(NSString *, NSArray *, NSArray *, NSArray *) = ^(NSString *name, NSArray *layers, NSArray *in, NSArray *outA) {
        [out addObject:@{@"format":@"boig-title", @"version":@1, @"width":@1920, @"height":@1080, @"name":name, @"layers":layers, @"in":in, @"out":outA}];
    };
    // 1 · Barrido: tres paneles cruzan de izquierda a derecha; el logotipo, en el momento del corte.
    add(@"Barrido", @[Rr(@"Panel A", 0, 0, 1920, 1080, fillC(A, 1), 0), Rr(@"Panel P", 0, 0, 1920, 1080, fillC(P, 1), 0), Rr(@"Panel D", 0, 0, 1920, 1080, fillC(D, 1), 0), center(700, 260)],
        @[An(@"fly", @"Panel A", .45, @"inout", 0, @"left"), An(@"fly", @"Panel P", .45, @"inout", .08, @"left"), An(@"fly", @"Panel D", .45, @"inout", .16, @"left"), An(@"zoomFade", @"Logo", .3, @"in", .38, nil)],
        @[An(@"fade", @"Logo", .2, @"out", 0, nil), An(@"fly", @"Panel D", .45, @"inout", .1, @"right"), An(@"fly", @"Panel P", .45, @"inout", .18, @"right"), An(@"fly", @"Panel A", .45, @"inout", .26, @"right")]);
    // 2 · Diagonal
    NSMutableArray *diag = [NSMutableArray array], *dIn = [NSMutableArray array], *dOut = [NSMutableArray array];
    NSArray *dc = @[A, P, P2, D];
    for (int i = 0; i < 4; i++) {
        NSString *n = [NSString stringWithFormat:@"Banda %d", i];
        NSMutableDictionary *b = Rr(n, -700 + i * 0, -100, 3300, 1300, fillC(dc[i], 1), 0); b[@"effects"] = skewFx(-25);
        [diag addObject:b]; [dIn addObject:An(@"fly", n, .5, @"inout", i * .07, @"bottomLeft")]; [dOut addObject:An(@"fly", n, .5, @"inout", .1 + (3 - i) * .07, @"topRight")];
    }
    [diag addObject:center(640, 240)]; [dIn addObject:An(@"zoomFade", @"Logo", .3, @"in", .45, nil)]; [dOut insertObject:An(@"fade", @"Logo", .2, @"out", 0, nil) atIndex:0];
    add(@"Diagonal", diag, dIn, dOut);
    // 3 · Persianas verticales
    NSMutableArray *bl = [NSMutableArray array], *bIn = [NSMutableArray array], *bOut = [NSMutableArray array];
    for (int i = 0; i < 8; i++) {
        NSString *n = [NSString stringWithFormat:@"Lama %d", i];
        [bl addObject:Rr(n, i * 240, 0, 241, 1080, fillC(i % 2 ? P : P2, 1), 0)];
        [bIn addObject:An(@"expand", n, .35, @"inout", i * .04, @"top")]; [bOut addObject:An(@"expand", n, .35, @"inout", .12 + i * .04, @"bottom")];
    }
    [bl addObject:center(640, 240)]; [bIn addObject:An(@"zoomFade", @"Logo", .3, @"in", .4, nil)]; [bOut insertObject:An(@"fade", @"Logo", .2, @"out", 0, nil) atIndex:0];
    add(@"Persianas", bl, bIn, bOut);
    // 4 · Iris
    add(@"Iris", @[El(@"Anillo", -260, -680, 2440, 2440, fillC(A, 1)), El(@"Círculo", -200, -620, 2320, 2320, fillC(P, 1)), center(700, 260)],
        @[An(@"zoom", @"Anillo", .45, @"inout", 0, nil), An(@"zoom", @"Círculo", .45, @"inout", .06, nil), An(@"zoomFade", @"Logo", .3, @"in", .4, nil)],
        @[An(@"fade", @"Logo", .2, @"out", 0, nil), An(@"zoom", @"Círculo", .45, @"inout", .12, nil), An(@"zoom", @"Anillo", .45, @"inout", .18, nil)]);
    // 5 · Cortina doble
    add(@"Cortina", @[Rr(@"Izquierda", 0, 0, 962, 1080, fillC(P, 1), 0), Rr(@"Derecha", 958, 0, 962, 1080, fillC(D, 1), 0), Rr(@"Junta", 950, 0, 20, 1080, fillC(A, 1), 0), center(700, 260)],
        @[An(@"fly", @"Izquierda", .45, @"inout", 0, @"left"), An(@"fly", @"Derecha", .45, @"inout", 0, @"right"), An(@"expand", @"Junta", .25, @"in", .4, @"top"), An(@"zoomFade", @"Logo", .3, @"in", .4, nil)],
        @[An(@"fade", @"Logo", .2, @"out", 0, nil), An(@"fade", @"Junta", .15, @"out", 0, nil), An(@"fly", @"Izquierda", .45, @"inout", .12, @"left"), An(@"fly", @"Derecha", .45, @"inout", .12, @"right")]);
    // 6 · Subida
    add(@"Subida", @[Rr(@"Capa 1", 0, 0, 1920, 1080, fillC(A, 1), 0), Rr(@"Capa 2", 0, 0, 1920, 1080, fillC(S, 1), 0), Rr(@"Capa 3", 0, 0, 1920, 1080, fillC(P, 1), 0), center(700, 260)],
        @[An(@"fly", @"Capa 1", .45, @"inout", 0, @"bottom"), An(@"fly", @"Capa 2", .45, @"inout", .07, @"bottom"), An(@"fly", @"Capa 3", .45, @"inout", .14, @"bottom"), An(@"zoomFade", @"Logo", .3, @"in", .4, nil)],
        @[An(@"fade", @"Logo", .2, @"out", 0, nil), An(@"fly", @"Capa 3", .45, @"inout", .1, @"top"), An(@"fly", @"Capa 2", .45, @"inout", .17, @"top"), An(@"fly", @"Capa 1", .45, @"inout", .24, @"top")]);
    // 7 · Logo en fundido
    add(@"Logo", @[Rr(@"Fondo", 0, 0, 1920, 1080, fillC(D, 1), 0), Rr(@"Línea", 660, 700, 600, 8, fillC(A, 1), 4), center(900, 320)],
        @[An(@"fade", @"Fondo", .35, @"inout", 0, nil), An(@"zoomFade", @"Logo", .4, @"in", .15, nil), An(@"expand", @"Línea", .35, @"in", .25, nil)],
        @[An(@"zoomFade", @"Logo", .3, @"out", 0, nil), An(@"fade", @"Línea", .2, @"out", 0, nil), An(@"fade", @"Fondo", .35, @"inout", .2, nil)]);
    // 8 · Bloques
    NSMutableArray *gl = [NSMutableArray array], *gIn = [NSMutableArray array], *gOut = [NSMutableArray array];
    for (int row = 0; row < 3; row++) for (int col = 0; col < 4; col++) {
        NSString *n = [NSString stringWithFormat:@"Bloque %d-%d", row, col];
        [gl addObject:Rr(n, col * 480, row * 360, 481, 361, fillC((row + col) % 2 ? P : P2, 1), 0)];
        [gIn addObject:An(@"zoom", n, .3, @"inout", (row + col) * .05, nil)]; [gOut addObject:An(@"zoom", n, .3, @"inout", .12 + (row + col) * .05, nil)];
    }
    [gl addObject:center(640, 240)]; [gIn addObject:An(@"zoomFade", @"Logo", .3, @"in", .4, nil)]; [gOut insertObject:An(@"fade", @"Logo", .2, @"out", 0, nil) atIndex:0];
    add(@"Bloques", gl, gIn, gOut);
    return out;
}

static double phaseLength(NSArray *anims) {
    double t = 0; for (NSDictionary *a in anims) t = MAX(t, [a[@"delay"] doubleValue] + [a[@"duration"] doubleValue]);
    return t;
}
NSInteger BCRenderStinger(NSDictionary *model, NSString *path) {
    const int W = 1280, Hh = 720, fps = 30;
    BCMotionTitle *t = [[BCMotionTitle alloc] initWithModel:model baseDir:NSTemporaryDirectory()];
    if (!t) return -1;
    double tin = phaseLength(model[@"in"]) + 0.05, tout = phaseLength(model[@"out"]) + 0.05;
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    NSError *err = nil;
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:path] fileType:AVFileTypeQuickTimeMovie error:&err];
    if (!w) return -1;
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{AVVideoCodecKey:AVVideoCodecTypeAppleProRes4444, AVVideoWidthKey:@(W), AVVideoHeightKey:@(Hh)}];
    in.expectsMediaDataInRealTime = NO;
    AVAssetWriterInputPixelBufferAdaptor *ad = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in
        sourcePixelBufferAttributes:@{(id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey:@(W), (id)kCVPixelBufferHeightKey:@(Hh)}];
    if (![w canAddInput:in]) return -1;
    [w addInput:in];
    if (![w startWriting]) return -1;
    [w startSessionAtSourceTime:kCMTimeZero];
    int nin = (int)ceil(tin * fps), nout = (int)ceil(tout * fps);
    for (int f = 0; f < nin + nout; f++) {
        while (!in.readyForMoreMediaData) [NSThread sleepForTimeInterval:.002];
        BOOL first = f < nin; double tt = first ? f / (double)fps : (f - nin) / (double)fps;
        CGImageRef img = [t copyFrameAt:tt phase:first ? BCMotionIn : BCMotionOut clock:f / (double)fps];
        CVPixelBufferRef pb = NULL; CVPixelBufferPoolCreatePixelBuffer(NULL, ad.pixelBufferPool, &pb);
        if (!pb) { if (img) CGImageRelease(img); break; }
        CVPixelBufferLockBaseAddress(pb, 0);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), W, Hh, 8, CVPixelBufferGetBytesPerRow(pb), cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGContextClearRect(c, CGRectMake(0, 0, W, Hh));
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        if (img) CGContextDrawImage(c, CGRectMake(0, 0, W, Hh), img);
        CGContextRelease(c); CGColorSpaceRelease(cs);
        CVPixelBufferUnlockBaseAddress(pb, 0);
        [ad appendPixelBuffer:pb withPresentationTime:CMTimeMake(f, fps)];
        CVPixelBufferRelease(pb); if (img) CGImageRelease(img);
    }
    [in markAsFinished];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
    return w.status == AVAssetWriterStatusCompleted ? (NSInteger)llround(nin * 1000.0 / fps) : -1;
}
