#import "BCLanguage.h"
#import "BrandKit.h"
#import "Engine.h"
#import "TitleDesigner.h"
#import "BrandDesigns.h"

NSString *const BCBrandKitChangedNotification = @"BCBrandKitChanged";
static NSString *const kActiveKey = @"BCBrandActiveKit";
static NSArray *logoSlots(void) { return @[@"main", @"light", @"dark", @"icon", @"background"]; }

#pragma mark - Colores

static NSDictionary *defaultColors(void) {
    return @{@"primary":@"#2563EB", @"secondary":@"#7C3AED", @"accent":@"#F59E0B", @"background":@"#0B1220", @"surface":@"#FFFFFF", @"text":@"#F8FAFC"};
}
static BOOL parseHex(NSString *hex, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
    if (![hex isKindOfClass:NSString.class]) return NO;
    NSString *h = [[hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (h.length == 3) h = [NSString stringWithFormat:@"%C%C%C%C%C%C", [h characterAtIndex:0], [h characterAtIndex:0], [h characterAtIndex:1], [h characterAtIndex:1], [h characterAtIndex:2], [h characterAtIndex:2]];
    unsigned long long v = 0;
    if ((h.length != 6 && h.length != 8) || ![[NSScanner scannerWithString:h] scanHexLongLong:&v]) return NO;
    if (h.length == 6) { *a = 1; *r = ((v >> 16) & 255) / 255.0; *g = ((v >> 8) & 255) / 255.0; *b = (v & 255) / 255.0; }
    else { *a = ((v >> 24) & 255) / 255.0; *r = ((v >> 16) & 255) / 255.0; *g = ((v >> 8) & 255) / 255.0; *b = (v & 255) / 255.0; }
    return YES;
}
static NSString *rgbHex(CGFloat r, CGFloat g, CGFloat b) {
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(MIN(1, MAX(0, r)) * 255), (int)lround(MIN(1, MAX(0, g)) * 255), (int)lround(MIN(1, MAX(0, b)) * 255)];
}
// #RRGGBB + alfa → #AARRGGBB (formato de .bctitle)
static NSString *argb(NSString *hex, double alpha) {
    CGFloat r = 1, g = 1, b = 1, a = 1; parseHex(hex, &r, &g, &b, &a);
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X", (int)lround(MIN(1, MAX(0, alpha)) * 255), (int)lround(r * 255), (int)lround(g * 255), (int)lround(b * 255)];
}
static double luminance(NSString *hex) {
    CGFloat r = 0, g = 0, b = 0, a = 1; parseHex(hex, &r, &g, &b, &a);
    CGFloat (^lin)(CGFloat) = ^CGFloat(CGFloat c) { return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); };
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
}
static double contrast(NSString *a, NSString *b) { double x = luminance(a), y = luminance(b); return (MAX(x, y) + 0.05) / (MIN(x, y) + 0.05); }
static NSString *mix(NSString *a, NSString *b, double t) {
    CGFloat r1 = 0, g1 = 0, b1 = 0, a1 = 1, r2 = 0, g2 = 0, b2 = 0, a2 = 1; parseHex(a, &r1, &g1, &b1, &a1); parseHex(b, &r2, &g2, &b2, &a2);
    return rgbHex(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t);
}

#pragma mark - Utilidades

static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSString *slug(NSString *s) {
    NSString *f = [[s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:nil] lowercaseString];
    NSMutableString *o = [NSMutableString string];
    for (NSUInteger i = 0; i < f.length; i++) { unichar c = [f characterAtIndex:i]; [o appendString:(isalnum(c) && c < 128) ? [NSString stringWithCharacters:&c length:1] : @"-"]; }
    while ([o containsString:@"--"]) [o replaceOccurrencesOfString:@"--" withString:@"-" options:0 range:NSMakeRange(0, o.length)];
    NSString *t = [o stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-"]];
    return t.length ? (t.length > 40 ? [t substringToIndex:40] : t) : @"marca";
}
static id deepMutable(id o) {
    if ([o isKindOfClass:NSDictionary.class]) { NSMutableDictionary *m = [NSMutableDictionary dictionary]; for (id k in o) m[k] = deepMutable(o[k]); return m; }
    if ([o isKindOfClass:NSArray.class]) { NSMutableArray *m = [NSMutableArray array]; for (id x in o) [m addObject:deepMutable(x)]; return m; }
    return o;
}
static NSString *fileSafe(NSString *s) {
    NSString *t = [[s componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\?*\"<>|"]] componentsJoinedByString:@"-"];
    return [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

@implementation BCBrandKit

+ (NSString *)kitsDir {
    NSString *d = [MREngine.shared.supportDir stringByAppendingPathComponent:@"Marca"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
+ (NSString *)dirForKit:(NSDictionary *)kit { return [self.kitsDir stringByAppendingPathComponent:str(kit[@"id"])]; }

// Completa las claves que falten (kits antiguos o importados a medias).
+ (NSMutableDictionary *)normalized:(NSDictionary *)raw {
    NSMutableDictionary *k = deepMutable(raw ?: @{});
    k[@"format"] = @"boig-brand"; k[@"version"] = @1;
    if (!str(k[@"name"]).length) k[@"name"] = BCTr(@"Mi marca");
    NSMutableDictionary *c = [k[@"colors"] isKindOfClass:NSDictionary.class] ? k[@"colors"] : [NSMutableDictionary dictionary];
    for (NSString *key in defaultColors()) { CGFloat r, g, b, a; if (!parseHex(c[key], &r, &g, &b, &a)) c[key] = defaultColors()[key]; else c[key] = rgbHex(r, g, b); }
    k[@"colors"] = c;
    NSMutableDictionary *f = [k[@"fonts"] isKindOfClass:NSDictionary.class] ? k[@"fonts"] : [NSMutableDictionary dictionary];
    if (!str(f[@"heading"]).length) f[@"heading"] = @"Avenir Next";
    if (!str(f[@"body"]).length) f[@"body"] = @"Avenir Next";
    k[@"fonts"] = f;
    if (![k[@"logos"] isKindOfClass:NSDictionary.class]) k[@"logos"] = [NSMutableDictionary dictionary];
    NSMutableDictionary *s = [k[@"style"] isKindOfClass:NSDictionary.class] ? k[@"style"] : [NSMutableDictionary dictionary];
    if (![@[@"rectas", @"suaves", @"redondas"] containsObject:str(s[@"corners"])]) s[@"corners"] = @"suaves";
    if (![@[@"suave", @"energica"] containsObject:str(s[@"motion"])]) s[@"motion"] = @"suave";
    if (!s[@"shadow"]) s[@"shadow"] = @YES;
    k[@"style"] = s;
    NSMutableDictionary *i = [k[@"info"] isKindOfClass:NSDictionary.class] ? k[@"info"] : [NSMutableDictionary dictionary];
    for (NSString *key in @[@"brand", @"slogan", @"web", @"social", @"hashtag"]) if (![i[key] isKindOfClass:NSString.class]) i[key] = @"";
    k[@"info"] = i;
    return k;
}

+ (NSArray<NSDictionary *> *)allKits {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *d in [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.kitsDir error:nil]) {
        NSData *data = [NSData dataWithContentsOfFile:[[self.kitsDir stringByAppendingPathComponent:d] stringByAppendingPathComponent:@"kit.json"]];
        NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![j isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *k = [self normalized:j]; k[@"id"] = d;
        [all addObject:k];
    }
    [all sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"name"] localizedStandardCompare:b[@"name"]]; }];
    return all;
}
+ (NSDictionary *)kitWithId:(NSString *)kitId {
    if (!kitId.length) return nil;
    for (NSDictionary *k in self.allKits) if ([k[@"id"] isEqual:kitId]) return k;
    return nil;
}
+ (NSString *)activeKitId {
    NSString *a = [NSUserDefaults.standardUserDefaults stringForKey:kActiveKey];
    if (a.length && [self kitWithId:a]) return a;
    return self.allKits.firstObject[@"id"];
}
+ (NSDictionary *)activeKit { return [self kitWithId:self.activeKitId ?: @""]; }
+ (void)setActiveKitId:(NSString *)kitId {
    if (kitId.length) [NSUserDefaults.standardUserDefaults setObject:kitId forKey:kActiveKey];
    else [NSUserDefaults.standardUserDefaults removeObjectForKey:kActiveKey];
    [NSNotificationCenter.defaultCenter postNotificationName:BCBrandKitChangedNotification object:nil];
}

+ (NSMutableDictionary *)newKitNamed:(NSString *)name {
    NSString *base = slug(name), *kid = base;
    for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:[self.kitsDir stringByAppendingPathComponent:kid]]; n++) kid = [NSString stringWithFormat:@"%@-%d", base, n];
    NSMutableDictionary *k = [self normalized:@{@"name":name.length ? name : BCTr(@"Mi marca")}];
    k[@"id"] = kid; k[@"info"][@"brand"] = name ?: @"";
    return k;
}
+ (NSMutableDictionary *)duplicateKit:(NSDictionary *)kit {
    NSMutableDictionary *copy = [self newKitNamed:[NSString stringWithFormat:BCTr(@"%@ (copia)"), kit[@"name"]]];
    NSString *kid = copy[@"id"];
    [copy addEntriesFromDictionary:deepMutable(kit)];
    copy[@"id"] = kid; copy[@"name"] = [NSString stringWithFormat:BCTr(@"%@ (copia)"), kit[@"name"]];
    NSString *dst = [self dirForKit:copy];
    [NSFileManager.defaultManager createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *slot in logoSlots()) {
        NSString *f = str(kit[@"logos"][slot]); if (!f.length) continue;
        [NSFileManager.defaultManager copyItemAtPath:[[self dirForKit:kit] stringByAppendingPathComponent:f] toPath:[dst stringByAppendingPathComponent:f] error:nil];
    }
    [self saveKit:copy];
    return copy;
}
+ (BOOL)saveKit:(NSDictionary *)kit {
    NSMutableDictionary *k = [self normalized:kit];
    if (!str(k[@"id"]).length) k[@"id"] = [self newKitNamed:k[@"name"]][@"id"];
    NSString *dir = [self dirForKit:k];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *data = [NSJSONSerialization dataWithJSONObject:k options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    BOOL ok = [data writeToFile:[dir stringByAppendingPathComponent:@"kit.json"] atomically:YES];
    // Logotipos que ya no usa el kit: fuera.
    NSSet *used = [NSSet setWithArray:[k[@"logos"] allValues]];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
        if ([f hasPrefix:@"logo-"] && ![used containsObject:f]) [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:f] error:nil];
    if (ok) [NSNotificationCenter.defaultCenter postNotificationName:BCBrandKitChangedNotification object:nil];
    return ok;
}
+ (void)deleteKit:(NSString *)kitId {
    if (!kitId.length || [kitId containsString:@"/"] || [kitId hasPrefix:@"."]) return;
    NSString *dir = [self.kitsDir stringByAppendingPathComponent:kitId];
    [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:dir] resultingItemURL:nil error:nil];
    if ([[NSUserDefaults.standardUserDefaults stringForKey:kActiveKey] isEqual:kitId]) [NSUserDefaults.standardUserDefaults removeObjectForKey:kActiveKey];
    [NSNotificationCenter.defaultCenter postNotificationName:BCBrandKitChangedNotification object:nil];
}

+ (NSString *)setLogoFile:(NSString *)source slot:(NSString *)slot kit:(NSMutableDictionary *)kit {
    if (![logoSlots() containsObject:slot]) return nil;
    NSMutableDictionary *logos = [kit[@"logos"] isKindOfClass:NSDictionary.class] ? [kit[@"logos"] mutableCopy] : [NSMutableDictionary dictionary];
    if (!source.length) { [logos removeObjectForKey:slot]; kit[@"logos"] = logos; return nil; }
    NSImage *img = [[NSImage alloc] initWithContentsOfFile:source];
    if (!img || img.size.width < 1) return nil;
    NSString *dir = [self dirForKit:kit];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *ext = source.pathExtension.lowercaseString;
    NSString *name = [NSString stringWithFormat:@"logo-%@-%@.%@", slot, [NSUUID.UUID.UUIDString substringToIndex:6].lowercaseString,
                      [@[@"png", @"jpg", @"jpeg", @"gif", @"tif", @"tiff", @"webp"] containsObject:ext] ? ext : @"png"];
    NSString *dst = [dir stringByAppendingPathComponent:name];
    BOOL ok;
    if ([@[@"png", @"jpg", @"jpeg", @"gif", @"tif", @"tiff", @"webp"] containsObject:ext]) ok = [NSFileManager.defaultManager copyItemAtPath:source toPath:dst error:nil];
    else {
        // SVG, PDF y demás: se convierten a PNG grande con transparencia.
        CGFloat scale = ([slot isEqual:@"background"] ? 1920 : 1600) / MAX(img.size.width, img.size.height);
        NSSize sz = NSMakeSize(round(img.size.width * scale), round(img.size.height * scale));
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)sz.width pixelsHigh:(NSInteger)sz.height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [img drawInRect:NSMakeRect(0, 0, sz.width, sz.height)];
        [NSGraphicsContext restoreGraphicsState];
        ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:dst atomically:YES];
    }
    if (!ok) return nil;
    logos[slot] = name; kit[@"logos"] = logos;
    return name;
}
+ (NSString *)logoPath:(NSDictionary *)kit slot:(NSString *)slot fallback:(BOOL)fallback {
    NSMutableArray *order = [NSMutableArray arrayWithObject:slot];
    if (fallback) for (NSString *s in @[@"main", @"light", @"dark", @"icon"]) if (![order containsObject:s]) [order addObject:s];
    for (NSString *s in order) {
        NSString *f = str(kit[@"logos"][s]); if (!f.length) continue;
        NSString *p = [[self dirForKit:kit] stringByAppendingPathComponent:f];
        if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    }
    return nil;
}
// Logotipo «claro» (blanco) para fondos oscuros; «oscuro» para fondos claros; si no, el principal.
+ (NSString *)logoForDarkBackground:(BOOL)dark kit:(NSDictionary *)kit {
    NSString *want = dark ? @"light" : @"dark";
    NSString *p = [self logoPath:kit slot:want fallback:NO];
    return p ?: [self logoPath:kit slot:@"main" fallback:YES];
}

#pragma mark - Importar y exportar

+ (BOOL)exportKit:(NSDictionary *)kit toPath:(NSString *)path error:(NSString **)error {
    NSMutableDictionary *k = [self normalized:kit];
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSString *slot in logoSlots()) {
        NSString *f = str(k[@"logos"][slot]); if (!f.length) continue;
        NSData *d = [NSData dataWithContentsOfFile:[[self dirForKit:kit] stringByAppendingPathComponent:f]];
        if (d) files[f] = [d base64EncodedStringWithOptions:0];
    }
    k[@"files"] = files;
    [k removeObjectForKey:@"id"];
    k[@"exported"] = [NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone formatOptions:NSISO8601DateFormatWithInternetDateTime];
    NSData *data = [NSJSONSerialization dataWithJSONObject:k options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    if (![data writeToFile:path atomically:YES]) { if (error) *error = BCTr(@"No se pudo escribir el archivo."); return NO; }
    return YES;
}
+ (NSDictionary *)importFromPath:(NSString *)path error:(NSString **)error {
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *j = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class] || !([j[@"format"] isEqual:@"boig-brand"] || j[@"colors"])) {
        if (error) *error = BCTr(@"Ese archivo no es un kit de marca de Boig Caster (.bcbrand).");
        return nil;
    }
    NSString *name = str(j[@"name"]).length ? j[@"name"] : path.lastPathComponent.stringByDeletingPathExtension;
    NSSet *names = [NSSet setWithArray:[self.allKits valueForKey:@"name"]];
    NSString *finalName = name; for (int n = 2; [names containsObject:finalName]; n++) finalName = [NSString stringWithFormat:@"%@ %d", name, n];
    NSMutableDictionary *k = [self newKitNamed:finalName];
    NSString *kid = k[@"id"];
    [k addEntriesFromDictionary:[self normalized:j]];
    k[@"id"] = kid; k[@"name"] = finalName;
    [k removeObjectForKey:@"files"]; [k removeObjectForKey:@"exported"];
    NSString *dir = [self dirForKit:k];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableDictionary *logos = [NSMutableDictionary dictionary];
    NSDictionary *files = [j[@"files"] isKindOfClass:NSDictionary.class] ? j[@"files"] : @{};
    for (NSString *slot in logoSlots()) {
        NSString *f = str(j[@"logos"][slot]); NSString *b64 = str(files[f]);
        if (!f.length || !b64.length || [f containsString:@"/"] || [f hasPrefix:@"."]) continue;
        NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (d.length && [[NSImage alloc] initWithData:d] && [d writeToFile:[dir stringByAppendingPathComponent:f] atomically:YES]) logos[slot] = f;
    }
    k[@"logos"] = logos;
    if (![self saveKit:k]) { if (error) *error = BCTr(@"No se pudo guardar el kit importado."); return nil; }
    return [self kitWithId:kid];
}

#pragma mark - Colores públicos

+ (NSColor *)color:(NSString *)hex fallback:(NSColor *)fallback {
    CGFloat r, g, b, a; return parseHex(hex, &r, &g, &b, &a) ? [NSColor colorWithSRGBRed:r green:g blue:b alpha:a] : fallback;
}
+ (NSString *)hexFromColor:(NSColor *)color {
    NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.blackColor;
    return rgbHex(c.redComponent, c.greenComponent, c.blueComponent);
}
+ (NSString *)kitColor:(NSDictionary *)kit key:(NSString *)key {
    CGFloat r, g, b, a; NSString *v = kit[@"colors"][key];
    return parseHex(v, &r, &g, &b, &a) ? rgbHex(r, g, b) : (defaultColors()[key] ?: @"#FFFFFF");
}
+ (NSString *)readableTextOn:(NSString *)bg kit:(NSDictionary *)kit {
    NSString *txt = [self kitColor:kit key:@"text"], *dark = [self kitColor:kit key:@"background"];
    NSArray *candidates = @[txt, dark, @"#FFFFFF", @"#0A0A0A"];
    for (NSString *c in candidates) if (contrast(c, bg) >= 4.5) return c;
    return contrast(@"#FFFFFF", bg) >= contrast(@"#0A0A0A", bg) ? @"#FFFFFF" : @"#0A0A0A";
}
+ (uint32_t)abgr:(NSString *)hex {
    CGFloat r = 0, g = 0, b = 0, a = 1; parseHex(hex, &r, &g, &b, &a);
    return 0xFF000000u | ((uint32_t)lround(b * 255) << 16) | ((uint32_t)lround(g * 255) << 8) | (uint32_t)lround(r * 255);
}

#pragma mark - Vestir un rótulo con la marca

// Recorre capas e hijos.
static void walkLayers(NSMutableArray *layers, void (^fn)(NSMutableDictionary *)) {
    for (NSMutableDictionary *l in layers) {
        if (![l isKindOfClass:NSMutableDictionary.class]) continue;
        fn(l);
        if ([l[@"children"] isKindOfClass:NSMutableArray.class]) walkLayers(l[@"children"], fn);
    }
}
+ (NSMutableDictionary *)applyKit:(NSDictionary *)rawKit toTitleModel:(NSDictionary *)model {
    NSDictionary *kit = [self normalized:rawKit];
    NSMutableDictionary *m = deepMutable(model);
    NSString *primary = [self kitColor:kit key:@"primary"], *secondary = [self kitColor:kit key:@"secondary"], *accent = [self kitColor:kit key:@"accent"];
    NSString *bg = [self kitColor:kit key:@"background"], *surface = [self kitColor:kit key:@"surface"], *text = [self kitColor:kit key:@"text"];
    NSArray *chromaTargets = @[primary, accent, secondary];
    NSMutableArray *seen = [NSMutableArray array];   // colores con matiz, por orden de aparición → primario, acento, secundario
    // Color de marca que sustituye a uno de la plantilla, conservando su transparencia.
    NSString *(^mapColor)(NSString *, BOOL) = ^NSString *(NSString *c, BOOL isText) {
        CGFloat r, g, b, a; if (!parseHex(c, &r, &g, &b, &a)) return c;
        NSColor *col = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1];
        CGFloat h, s, v, al; [col getHue:&h saturation:&s brightness:&v alpha:&al];
        NSString *rgb = rgbHex(r, g, b);
        if (s > 0.30 && v > 0.22) {
            // Familias de matiz: tonos casi iguales comparten destino (un degradado azul sigue siendo uno solo).
            NSUInteger idx = NSNotFound;
            for (NSUInteger i = 0; i < seen.count; i++) {
                CGFloat hh = [seen[i] doubleValue]; CGFloat d = fabs(hh - h); d = MIN(d, 1 - d);
                if (d < 0.06) { idx = i; break; }
            }
            if (idx == NSNotFound) { [seen addObject:@(h)]; idx = seen.count - 1; }
            NSString *target = chromaTargets[idx % chromaTargets.count];
            // Un color muy oscuro o muy claro de la familia mantiene su luminosidad relativa.
            if (v < 0.45) target = mix(target, @"#000000", 0.45);
            return argb(target, a);
        }
        if (v < 0.30) return argb(isText ? (luminance(bg) < 0.2 ? bg : @"#0A0A0A") : bg, a);
        if (v > 0.82 && s < 0.12) {
            if (isText) return argb(text, a);
            return argb(a > 0.85 ? surface : rgb, a);   // placas blancas → superficie de la marca; velos se quedan
        }
        return c;
    };
    NSMutableDictionary *(^mapBrush)(id, BOOL) = ^NSMutableDictionary *(id brush, BOOL isText) {
        if (![brush isKindOfClass:NSMutableDictionary.class]) return brush;
        NSMutableDictionary *b = brush;
        if (b[@"color"]) b[@"color"] = mapColor(b[@"color"], isText);
        if ([b[@"stops"] isKindOfClass:NSArray.class]) {
            NSMutableArray *st = [NSMutableArray array];
            for (NSArray *s in b[@"stops"]) if ([s isKindOfClass:NSArray.class] && s.count >= 2) [st addObject:@[s[0], mapColor(s[1], isText)]];
            b[@"stops"] = st;
        }
        return b;
    };
    // El tamaño de letra más grande decide qué es titular.
    __block double maxSize = 0;
    walkLayers(m[@"layers"], ^(NSMutableDictionary *l) { if ([l[@"type"] isEqual:@"text"]) maxSize = MAX(maxSize, [l[@"size"] doubleValue]); });
    NSString *headFont = kit[@"fonts"][@"heading"], *bodyFont = kit[@"fonts"][@"body"];
    double radius = [kit[@"style"][@"corners"] isEqual:@"rectas"] ? 0 : [kit[@"style"][@"corners"] isEqual:@"redondas"] ? 28 : 12;
    NSString *logo = [self logoPath:kit slot:@"main" fallback:YES];
    walkLayers(m[@"layers"], ^(NSMutableDictionary *l) {
        NSString *type = str(l[@"type"]); BOOL isText = [type isEqual:@"text"] || [type isEqual:@"ticker"] || [type isEqual:@"icon"];
        if (l[@"fill"]) l[@"fill"] = mapBrush(l[@"fill"], isText);
        if (l[@"stroke"]) l[@"stroke"] = mapBrush(l[@"stroke"], NO);
        if (l[@"separatorColor"]) l[@"separatorColor"] = mapColor(l[@"separatorColor"], YES);
        // Brillos y sombras de color (neón): toman el color de la marca; las sombras negras se quedan.
        if ([l[@"effects"] isKindOfClass:NSArray.class]) {
            NSMutableArray *fx = [NSMutableArray array];
            for (NSDictionary *e in l[@"effects"]) {
                NSMutableDictionary *m2 = [e isKindOfClass:NSDictionary.class] ? [e mutableCopy] : nil; if (!m2) continue;
                CGFloat r, g, b, al;
                if ([m2[@"type"] isEqual:@"shadow"] && parseHex(m2[@"color"], &r, &g, &b, &al)) {
                    NSColor *col = [NSColor colorWithSRGBRed:r green:g blue:b alpha:1];
                    if (col.saturationComponent > 0.30 && col.brightnessComponent > 0.22) m2[@"color"] = mapColor(m2[@"color"], NO);
                }
                [fx addObject:m2];
            }
            l[@"effects"] = fx;
        }
        if ([type isEqual:@"text"]) {
            double size = [l[@"size"] doubleValue];
            BOOL heading = size >= maxSize * 0.72 || ([l[@"bold"] boolValue] && size >= 40);
            if (![l[@"data"] isEqual:@"countdown"] && ![l[@"data"] isEqual:@"clock"]) l[@"font"] = heading ? headFont : bodyFont;
            else l[@"font"] = headFont;
        }
        if ([type isEqual:@"ticker"]) l[@"font"] = bodyFont;
        // Esquinas: solo en placas que ya eran redondeadas (no se convierte una barra recta en pastilla).
        if ([type isEqual:@"rect"] && [l[@"radius"] doubleValue] > 0 && [l[@"radius"] doubleValue] < [l[@"h"] doubleValue] / 2 - 1) l[@"radius"] = @(radius);
        if ([type isEqual:@"image"] && logo && [str(l[@"name"]).lowercaseString containsString:@"logo"]) l[@"image"] = logo;
    });
    // Criterio de legibilidad: cada texto se compara con la placa sólida que tiene debajo; si no se lee, cambia de color.
    NSMutableArray *plates = [NSMutableArray array];   // @[rect, hex] en orden de pintado
    __block void (^visit)(NSArray *, CGPoint);
    void (^visitImpl)(NSArray *, CGPoint) = ^(NSArray *layers, CGPoint o) {
        for (NSMutableDictionary *l in layers) {
            if (![l isKindOfClass:NSMutableDictionary.class]) continue;
            NSRect rc = NSMakeRect(o.x + [l[@"x"] doubleValue], o.y + [l[@"y"] doubleValue], [l[@"w"] doubleValue], [l[@"h"] doubleValue]);
            NSString *type = str(l[@"type"]);
            if (([type isEqual:@"rect"] || [type isEqual:@"ellipse"]) && rc.size.width > 30 && rc.size.height > 24) {
                CGFloat r, g, b, a; NSString *c = [l[@"fill"] isKindOfClass:NSDictionary.class] ? l[@"fill"][@"color"] : nil;
                if (!c && [l[@"fill"][@"stops"] isKindOfClass:NSArray.class] && [l[@"fill"][@"stops"] count]) {
                    NSArray *st = l[@"fill"][@"stops"]; c = [st[st.count / 2] lastObject];
                }
                if (parseHex(c, &r, &g, &b, &a) && a > 0.8 && [l[@"opacity"] ?: @1 doubleValue] > 0.8) [plates addObject:@[[NSValue valueWithRect:rc], rgbHex(r, g, b)]];
            } else if ([type isEqual:@"text"] || [type isEqual:@"icon"]) {
                CGFloat r, g, b, a; NSString *c = [l[@"fill"] isKindOfClass:NSDictionary.class] ? l[@"fill"][@"color"] : nil;
                if (!parseHex(c, &r, &g, &b, &a)) continue;
                NSPoint center = NSMakePoint(NSMidX(rc), NSMidY(rc));
                NSString *under = nil;
                for (NSArray *pl in plates.reverseObjectEnumerator) if (NSPointInRect(center, [pl[0] rectValue])) { under = pl[1]; break; }
                if (!under || contrast(rgbHex(r, g, b), under) >= 3) continue;
                NSString *ink = contrast(@"#FFFFFF", under) >= 3 ? @"#FFFFFF" : (contrast(text, under) >= 4.5 ? text : mix(under, @"#000000", 0.85));
                NSMutableDictionary *f = [l[@"fill"] mutableCopy]; f[@"color"] = argb(ink, a); l[@"fill"] = f;
            } else if ([type isEqual:@"group"] && [l[@"children"] isKindOfClass:NSArray.class]) visit(l[@"children"], rc.origin);
        }
    };
    visit = visitImpl;
    visit(m[@"layers"], CGPointZero);
    visit = nil;
    m[@"brandKit"] = kit[@"id"] ?: @"";
    return m;
}

#pragma mark - Plantillas de marca

+ (NSString *)templatePrefixForKit:(NSDictionary *)kit { return [NSString stringWithFormat:@"Marca · %@ · ", fileSafe(kit[@"name"] ?: BCTr(@"Mi marca"))]; }

+ (NSArray<NSString *> *)generateTemplatesForKit:(NSDictionary *)rawKit {
    NSDictionary *kit = [self normalized:rawKit];
    NSMutableArray *templates = [NSMutableArray array];
    for (NSMutableDictionary *t in BCBrandDesignTemplates(kit)) {
        t[@"brandKit"] = kit[@"id"] ?: @"";
        t[@"name"] = [[self templatePrefixForKit:kit] stringByAppendingString:t[@"name"]];
        [templates addObject:t];
    }
    // Se escriben en la carpeta de rótulos del usuario; las de una generación anterior de este kit se sustituyen.
    NSString *dir = BCTitleDesigner.userTemplatesDir, *prefix = [self templatePrefixForKit:kit];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if (![f hasPrefix:prefix] || ![f.pathExtension isEqual:@"bctitle"]) continue;
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]] ?: NSData.data options:0 error:nil];
        if ([j isKindOfClass:NSDictionary.class] && [j[@"brandKit"] isEqual:kit[@"id"]]) [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:f] error:nil];
    }
    NSMutableArray *paths = [NSMutableArray array];
    for (NSDictionary *t in templates) {
        NSString *p = [dir stringByAppendingPathComponent:[fileSafe(t[@"name"]) stringByAppendingPathExtension:@"bctitle"]];
        NSData *d = [NSJSONSerialization dataWithJSONObject:t options:NSJSONWritingPrettyPrinted error:nil];
        if ([d writeToFile:p atomically:YES]) [paths addObject:p];
    }
    return paths;
}

#pragma mark - Stingers

+ (NSString *)stingerDirForKit:(NSDictionary *)kit { return [[self dirForKit:kit] stringByAppendingPathComponent:@"Stingers"]; }
+ (void)renderStingersForKit:(NSDictionary *)rawKit progress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray<NSDictionary *> *))completion {
    NSDictionary *kit = [self normalized:rawKit];
    NSArray *models = BCBrandStingerModels(kit);
    NSString *dir = [self stingerDirForKit:kit];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil])
            if ([f.pathExtension isEqual:@"mov"]) [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:f] error:nil];
        NSMutableDictionary *cuts = [NSMutableDictionary dictionary];
        NSUInteger i = 0;
        for (NSDictionary *m in models) {
            @autoreleasepool {
                NSString *path = [dir stringByAppendingPathComponent:[fileSafe(m[@"name"]) stringByAppendingPathExtension:@"mov"]];
                NSInteger cut = BCRenderStinger(m, path);
                if (cut > 0) cuts[m[@"name"]] = @(cut);
            }
            i++;
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(i, models.count); });
        }
        [[NSJSONSerialization dataWithJSONObject:cuts options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[dir stringByAppendingPathComponent:@"stingers.json"] atomically:YES];
        NSArray *made = [self stingersForKit:kit];
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(made); });
    });
}
+ (NSArray<NSDictionary *> *)stingersForKit:(NSDictionary *)kit {
    NSString *dir = [self stingerDirForKit:kit];
    NSData *d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"stingers.json"]];
    NSDictionary *cuts = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![cuts isKindOfClass:NSDictionary.class]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *name in [cuts.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        NSString *path = [dir stringByAppendingPathComponent:[fileSafe(name) stringByAppendingPathExtension:@"mov"]];
        if ([NSFileManager.defaultManager fileExistsAtPath:path]) [out addObject:@{@"name":name, @"path":path, @"cut":cuts[name], @"kit":str(kit[@"name"])}];
    }
    return out;
}
+ (NSArray<NSDictionary *> *)allBrandStingers {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *k in self.allKits) [out addObjectsFromArray:[self stingersForKit:k]];
    return out;
}

#pragma mark - Composiciones

+ (NSDictionary *)compositionLookForKit:(NSDictionary *)rawKit {
    NSDictionary *kit = [self normalized:rawKit];
    NSString *bg = [self kitColor:kit key:@"background"], *primary = [self kitColor:kit key:@"primary"], *accent = [self kitColor:kit key:@"accent"];
    NSString *corners = kit[@"style"][@"corners"];
    return @{@"style":@"Degradado", @"bgColor":@([self abgr:bg]), @"bgColor2":@([self abgr:mix(bg, primary, 0.55)]),
             @"borderColor":@([self abgr:accent]), @"borderWidth":@4, @"cards":@YES,
             @"rounded":@(![corners isEqual:@"rectas"]), @"radius":@([corners isEqual:@"redondas"] ? 32 : 16), @"brandKit":kit[@"id"] ?: @""};
}

#pragma mark - Gráficos HTML y la IA

+ (NSString *)cssForKit:(NSDictionary *)rawKit assetsDir:(NSString *)dir {
    NSDictionary *kit = [self normalized:rawKit];
    NSMutableString *logos = [NSMutableString string];
    for (NSString *slot in logoSlots()) {
        BOOL isBg = [slot isEqual:@"background"];
        NSString *p = [self logoPath:kit slot:slot fallback:!isBg]; if (!p) continue;
        NSString *url = [NSURL fileURLWithPath:p].absoluteString;
        if (dir) {
            NSString *name = [NSString stringWithFormat:@"logo-%@.%@", slot, p.pathExtension.lowercaseString];
            NSString *dst = [dir stringByAppendingPathComponent:name];
            [NSFileManager.defaultManager removeItemAtPath:dst error:nil];
            if ([NSFileManager.defaultManager copyItemAtPath:p toPath:dst error:nil]) url = name;
        }
        if (isBg) [logos appendFormat:@"  --marca-fondo-imagen: url(\"%@\");\n", url];
        else [logos appendFormat:@"  --marca-logo-%@: url(\"%@\");\n", slot, url];
    }
    NSString *corners = kit[@"style"][@"corners"];
    NSString *radius = [corners isEqual:@"rectas"] ? @"0px" : [corners isEqual:@"redondas"] ? @"28px" : @"12px";
    NSString *(^c)(NSString *) = ^NSString *(NSString *k) { return [self kitColor:kit key:k]; };
    NSString *(^q)(NSString *) = ^NSString *(NSString *s) { return [[s stringByReplacingOccurrencesOfString:@"\\" withString:@""] stringByReplacingOccurrencesOfString:@"\"" withString:@""]; };
    return [NSString stringWithFormat:
        @":root {\n"
         "  --marca-primario: %@;\n  --marca-secundario: %@;\n  --marca-acento: %@;\n  --marca-fondo: %@;\n  --marca-superficie: %@;\n  --marca-texto: %@;\n"
         "  --marca-texto-sobre-primario: %@;\n  --marca-texto-sobre-acento: %@;\n  --marca-texto-sobre-superficie: %@;\n"
         "  --marca-fuente-titulos: \"%@\", \"Avenir Next\", \"Helvetica Neue\", sans-serif;\n  --marca-fuente-texto: \"%@\", \"Avenir Next\", \"Helvetica Neue\", sans-serif;\n"
         "  --marca-radio: %@;\n  --marca-sombra: %@;\n%@}\n"
         "html, body { margin: 0; width: 1920px; height: 1080px; overflow: hidden; background: transparent; color: var(--marca-texto); font-family: var(--marca-fuente-texto); }\n"
         "h1, h2, h3, .titulo { font-family: var(--marca-fuente-titulos); margin: 0; }\n",
        c(@"primary"), c(@"secondary"), c(@"accent"), c(@"background"), c(@"surface"), c(@"text"),
        [self readableTextOn:c(@"primary") kit:kit], [self readableTextOn:c(@"accent") kit:kit], [self readableTextOn:c(@"surface") kit:kit],
        q(kit[@"fonts"][@"heading"]), q(kit[@"fonts"][@"body"]), radius,
        [kit[@"style"][@"shadow"] boolValue] ? @"0 12px 32px rgba(0,0,0,.35)" : @"none", logos];
}

+ (NSDictionary *)descriptionForAI:(NSDictionary *)rawKit {
    NSDictionary *kit = [self normalized:rawKit];
    NSMutableDictionary *logos = [NSMutableDictionary dictionary];
    for (NSString *slot in logoSlots()) if ([self logoPath:kit slot:slot fallback:NO])
        logos[slot] = [slot isEqual:@"background"] ? @"var(--marca-fondo-imagen) (imagen de fondo 16:9)" : [NSString stringWithFormat:@"var(--marca-logo-%@)", slot];
    NSDictionary *names = @{@"primary":@"primario", @"secondary":@"secundario", @"accent":@"acento", @"background":@"fondo", @"surface":@"superficie", @"text":@"texto"};
    NSMutableDictionary *colors = [NSMutableDictionary dictionary];
    for (NSString *k in names) colors[names[k]] = [self kitColor:kit key:k];
    return @{@"nombre":kit[@"name"], @"marca":kit[@"info"][@"brand"], @"eslogan":kit[@"info"][@"slogan"], @"web":kit[@"info"][@"web"],
             @"redes":kit[@"info"][@"social"], @"hashtag":kit[@"info"][@"hashtag"], @"colores":colors,
             @"tipografias":@{@"titulos":kit[@"fonts"][@"heading"], @"texto":kit[@"fonts"][@"body"]},
             @"estilo":@{@"esquinas":kit[@"style"][@"corners"], @"movimiento":kit[@"style"][@"motion"], @"sombras":kit[@"style"][@"shadow"]},
             @"logotipos_css":logos,
             @"variables_css":@[@"--marca-primario", @"--marca-secundario", @"--marca-acento", @"--marca-fondo", @"--marca-superficie", @"--marca-texto",
                                @"--marca-texto-sobre-primario", @"--marca-texto-sobre-acento", @"--marca-texto-sobre-superficie",
                                @"--marca-fuente-titulos", @"--marca-fuente-texto", @"--marca-radio", @"--marca-sombra"]};
}

@end

double BCColorLuminance(NSString *hex) { return luminance(hex); }
double BCColorContrast(NSString *a, NSString *b) { return contrast(a, b); }
NSString *BCColorMix(NSString *a, NSString *b, double t) { return mix(a, b, t); }
NSString *BCColorARGB(NSString *hex, double alpha) { return argb(hex, alpha); }
