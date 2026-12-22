#import "BCLanguage.h"
#import "BrandExtract.h"
#import "BrandKit.h"
#import "BrandDesigns.h"
#import "Assistant.h"
#import <PDFKit/PDFKit.h>

static NSString *const kUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";

#pragma mark Colores de una imagen

// Histograma de color de una imagen (reducida a 64×64): colores por peso, los que tienen matiz aparte, y si es de fondo claro.
static void bcxAddImageColors(CGImageRef img, NSMutableDictionary<NSString *, NSNumber *> *counts, double *lightSum, double *lightN) {
    if (!img) return;
    const int N = 64; unsigned char *px = calloc(N * N * 4, 1);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px, N, N, 8, N * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(ctx, CGRectMake(0, 0, N, N), img);
    for (int i = 0; i < N * N; i++) {
        double a = px[i * 4 + 3] / 255.0; if (a < .5) continue;
        int r = MIN(255, (int)(px[i * 4] / a)), g = MIN(255, (int)(px[i * 4 + 1] / a)), b = MIN(255, (int)(px[i * 4 + 2] / a));
        // 16 niveles por canal (0, 17 … 255): tonos casi iguales cuentan juntos y el blanco o el amarillo puros siguen siéndolo.
        NSString *k = [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(r / 17.0) * 17, (int)lround(g / 17.0) * 17, (int)lround(b / 17.0) * 17];
        counts[k] = @(counts[k].doubleValue + 1);
        *lightSum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0; *lightN += 1;
    }
    CGContextRelease(ctx); CGColorSpaceRelease(cs); free(px);
}
static BOOL bcxHasChroma(NSString *hex) {
    NSColor *c = [BCBrandKit color:hex fallback:nil]; if (!c) return NO;
    c = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return c.saturationComponent > .28 && c.brightnessComponent > .35;
}
// Junta colores parecidos (distancia RGB pequeña) y los ordena por peso.
static NSArray<NSString *> *bcxRank(NSDictionary<NSString *, NSNumber *> *counts, NSUInteger max) {
    NSArray *keys = [counts keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return [b compare:a]; }];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *k in keys) {
        unsigned v = 0; [[NSScanner scannerWithString:[k substringFromIndex:1]] scanHexInt:&v];
        int r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255; BOOL near = NO;
        for (NSString *o in out) {
            unsigned w = 0; [[NSScanner scannerWithString:[o substringFromIndex:1]] scanHexInt:&w];
            int dr = r - (int)((w >> 16) & 255), dg = g - (int)((w >> 8) & 255), db = b - (int)(w & 255);
            if (dr * dr + dg * dg + db * db < 48 * 48) { near = YES; break; }
        }
        if (!near) [out addObject:k];
        if (out.count >= max) break;
    }
    return out;
}
static NSDictionary *bcxColorInfo(NSDictionary<NSString *, NSNumber *> *counts, double lightSum, double lightN) {
    NSArray *all = bcxRank(counts, 10);
    NSMutableDictionary *chromaCounts = [NSMutableDictionary dictionary];
    for (NSString *k in counts) if (bcxHasChroma(k)) chromaCounts[k] = counts[k];
    return @{@"colors": all, @"chroma": bcxRank(chromaCounts, 5), @"light": @(lightN > 0 && lightSum / lightN > .55)};
}
static CGImageRef bcxCGImage(NSImage *img) { return [img CGImageForProposedRect:NULL context:nil hints:nil]; }

// ¿Parece un logotipo? Imagen con transparencia en las esquinas.
static BOOL bcxLooksLikeLogo(NSImage *img) {
    CGImageRef cg = bcxCGImage(img); if (!cg) return NO;
    CGImageAlphaInfo ai = CGImageGetAlphaInfo(cg);
    if (ai == kCGImageAlphaNone || ai == kCGImageAlphaNoneSkipLast || ai == kCGImageAlphaNoneSkipFirst) return NO;
    const int N = 32; unsigned char *px = calloc(N * N * 4, 1);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(px, N, N, 8, N * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextDrawImage(ctx, CGRectMake(0, 0, N, N), cg);
    int clear = 0; int idx[4] = {0, N - 1, (N - 1) * N, N * N - 1};
    for (int i = 0; i < 4; i++) if (px[idx[i] * 4 + 3] < 40) clear++;
    CGContextRelease(ctx); CGColorSpaceRelease(cs); free(px);
    return clear >= 3;
}

#pragma mark Web

static NSString *bcxFirstMatch(NSString *s, NSString *pattern, NSUInteger group) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!m || [m rangeAtIndex:group].location == NSNotFound) return nil;
    return [[s substringWithRange:[m rangeAtIndex:group]] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static NSString *bcxMeta(NSString *html, NSString *name) {
    NSString *v = bcxFirstMatch(html, [NSString stringWithFormat:@"<meta[^>]+(?:name|property)=[\"']%@[\"'][^>]*content=[\"']([^\"']*)[\"']", name], 1);
    return v ?: bcxFirstMatch(html, [NSString stringWithFormat:@"<meta[^>]+content=[\"']([^\"']*)[\"'][^>]*(?:name|property)=[\"']%@[\"']", name], 1);
}
static NSString *bcxDecode(NSString *s) {
    if (!s.length) return s;
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    NSAttributedString *a = [[NSAttributedString alloc] initWithHTML:d options:@{NSCharacterEncodingDocumentOption: @(NSUTF8StringEncoding)} documentAttributes:nil];
    return a.string.length ? [a.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : s;
}
static NSData *bcxFetch(NSURL *url, NSString **mime) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    [r setValue:kUA forHTTPHeaderField:@"User-Agent"];
    __block NSData *out = nil; __block NSString *type = nil; dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 200;
        if (!e && code < 400 && d.length < 12 * 1024 * 1024) { out = d; type = resp.MIMEType; }
        dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    if (mime) *mime = type;
    return out;
}
static NSString *bcxString(NSData *d) {
    if (!d) return @"";
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    return s ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding] ?: @"";
}
static void bcxCSSColors(NSString *css, NSMutableDictionary<NSString *, NSNumber *> *counts, double weight) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"#([0-9a-fA-F]{6}|[0-9a-fA-F]{3})(?![0-9a-fA-F])" options:0 error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:css options:0 range:NSMakeRange(0, css.length)]) {
        NSString *h = [css substringWithRange:[m rangeAtIndex:1]].uppercaseString;
        if (h.length == 3) h = [NSString stringWithFormat:@"%C%C%C%C%C%C", [h characterAtIndex:0], [h characterAtIndex:0], [h characterAtIndex:1], [h characterAtIndex:1], [h characterAtIndex:2], [h characterAtIndex:2]];
        NSString *k = [@"#" stringByAppendingString:h]; counts[k] = @(counts[k].doubleValue + weight);
    }
    NSRegularExpression *rgb = [NSRegularExpression regularExpressionWithPattern:@"rgba?\\(\\s*(\\d{1,3})[ ,]+(\\d{1,3})[ ,]+(\\d{1,3})" options:0 error:nil];
    for (NSTextCheckingResult *m in [rgb matchesInString:css options:0 range:NSMakeRange(0, css.length)]) {
        int r = [css substringWithRange:[m rangeAtIndex:1]].intValue, g = [css substringWithRange:[m rangeAtIndex:2]].intValue, b = [css substringWithRange:[m rangeAtIndex:3]].intValue;
        NSString *k = [NSString stringWithFormat:@"#%02X%02X%02X", MIN(r, 255), MIN(g, 255), MIN(b, 255)]; counts[k] = @(counts[k].doubleValue + weight);
    }
}
static void bcxCSSFonts(NSString *css, NSMutableArray<NSString *> *fonts) {
    NSSet *generic = [NSSet setWithArray:@[@"inherit", @"initial", @"sans-serif", @"serif", @"monospace", @"system-ui", @"-apple-system", @"blinkmacsystemfont", @"cursive", @"fantasy", @"segoe ui", @"arial", @"helvetica", @"roboto", @"ui-sans-serif", @"ui-serif", @"emoji", @"apple color emoji", @"unset", @"revert"]];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"font-family\\s*:\\s*([^;}{]+)" options:NSRegularExpressionCaseInsensitive error:nil];
    NSCountedSet *seen = [NSCountedSet set];
    for (NSTextCheckingResult *m in [re matchesInString:css options:0 range:NSMakeRange(0, css.length)]) {
        for (NSString *raw in [[css substringWithRange:[m rangeAtIndex:1]] componentsSeparatedByString:@","]) {
            NSString *f = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"' !"]];
            if ([f.lowercaseString hasPrefix:@"var("] || [f containsString:@"important"] || !f.length || f.length > 40 || [generic containsObject:f.lowercaseString]) continue;
            [seen addObject:f]; break;   // solo la primera de cada lista
        }
    }
    NSArray *sorted = [seen.allObjects sortedArrayUsingComparator:^NSComparisonResult(id a, id b) { return [@([seen countForObject:b]) compare:@([seen countForObject:a])]; }];
    for (NSString *f in sorted) if (![fonts containsObject:f]) [fonts addObject:f];
}
static NSString *bcxPlainText(NSString *html) {
    NSString *s = html;
    for (NSString *p in @[@"<script[^>]*>.*?</script>", @"<style[^>]*>.*?</style>", @"<noscript[^>]*>.*?</noscript>", @"<svg[^>]*>.*?</svg>", @"<!--.*?-->"]) {
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:p options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
        s = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
    }
    NSRegularExpression *tags = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    s = [tags stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@"\n"];
    s = bcxDecode([s stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "]) ?: s;
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *l in [s componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *t = [l stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length > 2 && ![lines containsObject:t]) [lines addObject:t];
    }
    NSString *out = [lines componentsJoinedByString:@"\n"];
    return out.length > 4000 ? [out substringToIndex:4000] : out;
}
static NSString *bcxTempDir(void) {
    NSString *d = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"BoigMarca/%@", NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

@implementation BCBrandExtract

+ (void)gatherFromFile:(NSString *)path completion:(void (^)(NSDictionary *, NSString *))done {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary]; double ls = 0, ln = 0;
        NSMutableDictionary *info = [NSMutableDictionary dictionary]; NSString *err = nil;
        NSString *ext = path.pathExtension.lowercaseString;
        info[@"title"] = path.lastPathComponent.stringByDeletingPathExtension;
        if ([ext isEqual:@"pdf"]) {
            PDFDocument *doc = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:path]];
            if (!doc) err = BCTr(@"No se pudo abrir ese PDF.");
            else {
                info[@"source"] = [NSString stringWithFormat:BCTr(@"PDF «%@» (%ld páginas)"), path.lastPathComponent, (long)doc.pageCount];
                NSMutableString *text = [NSMutableString string]; NSMutableArray *fonts = [NSMutableArray array];
                for (NSInteger i = 0; i < MIN(doc.pageCount, 12); i++) {
                    PDFPage *pg = [doc pageAtIndex:i];
                    if (text.length < 4000 && pg.string) [text appendFormat:@"%@\n", pg.string];
                    NSImage *thumb = [pg thumbnailOfSize:NSMakeSize(400, 400) forBox:kPDFDisplayBoxMediaBox];
                    bcxAddImageColors(bcxCGImage(thumb), counts, &ls, &ln);
                    // Tipografías: los nombres de fuente que aparecen en el texto con atributos.
                    NSAttributedString *as = pg.attributedString;
                    [as enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, MIN(as.length, 3000)) options:0 usingBlock:^(NSFont *f, NSRange r, BOOL *stop) {
                        NSString *fam = f.familyName; if (fam.length && ![fam hasPrefix:@"."] && ![fonts containsObject:fam]) [fonts addObject:fam];
                    }];
                }
                // Un Brand Book suele escribir sus colores en hexadecimal: cuentan mucho.
                bcxCSSColors(text, counts, 400);
                info[@"text"] = text.length > 4000 ? [text substringToIndex:4000] : text;
                info[@"fonts"] = fonts;
            }
        } else {
            NSImage *img = [[NSImage alloc] initWithContentsOfFile:path];
            if (!img) err = BCTr(@"No se pudo leer ese archivo. Usa un PDF, una imagen (PNG, JPG, SVG) o una web.");
            else {
                BOOL logo = bcxLooksLikeLogo(img) || [ext isEqual:@"svg"] || [path.lastPathComponent.lowercaseString containsString:@"logo"];
                info[@"source"] = logo ? [NSString stringWithFormat:BCTr(@"logotipo «%@»"), path.lastPathComponent] : [NSString stringWithFormat:BCTr(@"imagen «%@»"), path.lastPathComponent];
                if (logo) info[@"logo"] = path;
                bcxAddImageColors(bcxCGImage(img), counts, &ls, &ln);
                info[@"text"] = @"";
            }
        }
        if (!err) [info addEntriesFromDictionary:bcxColorInfo(counts, ls, ln)];
        dispatch_async(dispatch_get_main_queue(), ^{ done(err ? nil : info, err); });
    });
}

+ (void)gatherFromURL:(NSString *)raw completion:(void (^)(NSDictionary *, NSString *))done {
    NSString *s = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![s.lowercaseString hasPrefix:@"http"]) s = [@"https://" stringByAppendingString:s];
    NSURL *url = [NSURL URLWithString:s];
    if (!url.host.length) { done(nil, BCTr(@"Esa dirección no parece una web. Ejemplo: tuempresa.com")); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *mime = nil; NSData *d = bcxFetch(url, &mime);
        if (!d) { dispatch_async(dispatch_get_main_queue(), ^{ done(nil, BCTr(@"No se pudo abrir esa web. Revisa la dirección o la conexión.")); }); return; }
        if ([mime hasPrefix:@"application/pdf"] || [mime hasPrefix:@"image/"]) {   // enlace directo a un PDF o una imagen
            NSString *dir = bcxTempDir(); NSString *name = url.lastPathComponent.length ? url.lastPathComponent : ([mime hasPrefix:@"image/"] ? @"imagen.png" : @"marca.pdf");
            NSString *p = [dir stringByAppendingPathComponent:name]; [d writeToFile:p atomically:YES];
            dispatch_async(dispatch_get_main_queue(), ^{ [self gatherFromFile:p completion:done]; }); return;
        }
        NSString *html = bcxString(d);
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary]; double ls = 0, ln = 0;
        NSString *host = url.host; if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
        info[@"web"] = host; info[@"source"] = [NSString stringWithFormat:BCTr(@"web %@"), host];
        info[@"title"] = bcxDecode(bcxMeta(html, @"og:site_name") ?: bcxFirstMatch(html, @"<title[^>]*>(.*?)</title>", 1) ?: host);
        info[@"description"] = bcxDecode(bcxMeta(html, @"description") ?: bcxMeta(html, @"og:description") ?: @"");
        NSString *theme = bcxMeta(html, @"theme-color"); if (theme.length) bcxCSSColors(theme, counts, 60);
        // Estilos: los de la página y hasta 4 hojas enlazadas.
        NSMutableString *css = [NSMutableString string];
        NSRegularExpression *styles = [NSRegularExpression regularExpressionWithPattern:@"<style[^>]*>(.*?)</style>" options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
        for (NSTextCheckingResult *m in [styles matchesInString:html options:0 range:NSMakeRange(0, html.length)]) [css appendString:[html substringWithRange:[m rangeAtIndex:1]]];
        NSRegularExpression *inl = [NSRegularExpression regularExpressionWithPattern:@"style=[\"']([^\"']*)[\"']" options:NSRegularExpressionCaseInsensitive error:nil];
        for (NSTextCheckingResult *m in [inl matchesInString:html options:0 range:NSMakeRange(0, html.length)]) { [css appendString:[html substringWithRange:[m rangeAtIndex:1]]]; [css appendString:@";"]; }
        NSRegularExpression *links = [NSRegularExpression regularExpressionWithPattern:@"<link[^>]+rel=[\"']?stylesheet[\"']?[^>]*>" options:NSRegularExpressionCaseInsensitive error:nil];
        int n = 0; NSMutableArray *fonts = [NSMutableArray array];
        for (NSTextCheckingResult *m in [links matchesInString:html options:0 range:NSMakeRange(0, html.length)]) {
            NSString *tag = [html substringWithRange:m.range]; NSString *href = bcxFirstMatch(tag, @"href=[\"']?([^\"' >]+)", 1);
            if (!href) continue;
            NSString *gf = bcxFirstMatch(href, @"fonts\\.googleapis\\.com/css2?\\?family=([^:&;]+)", 1);
            if (gf) { NSString *f = [[gf stringByReplacingOccurrencesOfString:@"+" withString:@" "] stringByRemovingPercentEncoding]; if (f && ![fonts containsObject:f]) [fonts addObject:f]; continue; }
            if (n >= 4) continue;
            NSURL *u = [NSURL URLWithString:[href stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"] relativeToURL:url];
            NSString *c = bcxString(bcxFetch(u, nil)); if (c.length) { [css appendString:c]; n++; }
        }
        bcxCSSColors(css, counts, 1);
        bcxCSSFonts(css, fonts);
        info[@"fonts"] = fonts;
        // Logotipo: <img> con «logo», si no el icono de la web (apple-touch-icon). og:image solo da colores.
        NSString *logo = nil;
        NSRegularExpression *imgs = [NSRegularExpression regularExpressionWithPattern:@"<img[^>]+>" options:NSRegularExpressionCaseInsensitive error:nil];
        for (NSTextCheckingResult *m in [imgs matchesInString:html options:0 range:NSMakeRange(0, html.length)]) {
            NSString *tag = [html substringWithRange:m.range];
            if (![tag.lowercaseString containsString:@"logo"]) continue;
            logo = bcxFirstMatch(tag, @"\\ssrc=[\"']([^\"']+)", 1) ?: bcxFirstMatch(tag, @"data-src=[\"']([^\"']+)", 1);
            if (logo && ![logo hasPrefix:@"data:"]) break; logo = nil;
        }
        NSString *icon = bcxFirstMatch(html, @"<link[^>]+rel=[\"']apple-touch-icon[^\"']*[\"'][^>]*href=[\"']([^\"']+)", 1)
                      ?: bcxFirstMatch(html, @"<link[^>]+href=[\"']([^\"']+)[\"'][^>]*rel=[\"']apple-touch-icon", 1);
        NSString *og = bcxMeta(html, @"og:image");
        NSString *dir = bcxTempDir();
        NSString *(^download)(NSString *, NSString *) = ^NSString *(NSString *src, NSString *name) {
            if (!src.length) return nil;
            NSURL *u = [NSURL URLWithString:[src stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"] relativeToURL:url]; if (!u) return nil;
            NSData *b = bcxFetch(u, nil); if (!b.length) return nil;
            NSString *e = u.pathExtension.lowercaseString; if (![@[@"png", @"jpg", @"jpeg", @"svg", @"webp", @"gif"] containsObject:e]) e = @"png";
            NSString *p = [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:e]];
            if (![b writeToFile:p atomically:YES] || ![[NSImage alloc] initWithContentsOfFile:p]) return nil;
            return p;
        };
        NSString *logoPath = download(logo, @"logo") ?: download(icon, @"icono");
        if (logoPath) {
            info[@"logo"] = logoPath;
            NSImage *li = [[NSImage alloc] initWithContentsOfFile:logoPath];
            NSMutableDictionary *lc = [NSMutableDictionary dictionary]; double a = 0, b = 0;
            bcxAddImageColors(bcxCGImage(li), lc, &a, &b);
            for (NSString *k in lc) counts[k] = @([counts[k] doubleValue] + [lc[k] doubleValue] * 0.08);   // el logo pesa, pero no manda
        }
        NSString *ogPath = download(og, @"portada");
        if (ogPath) bcxAddImageColors(bcxCGImage([[NSImage alloc] initWithContentsOfFile:ogPath]), [NSMutableDictionary dictionary], &ls, &ln);
        // Claro u oscuro: el color de fondo del body o el más usado.
        NSString *bodyBg = bcxFirstMatch(css, @"body\\s*\\{[^}]*background(?:-color)?\\s*:\\s*(#[0-9a-fA-F]{3,6})", 1);
        [info addEntriesFromDictionary:bcxColorInfo(counts, ls, ln)];
        if (bodyBg) info[@"light"] = @(BCColorLuminance(bodyBg.length == 4 ? [NSString stringWithFormat:@"#%C%C%C%C%C%C", [bodyBg characterAtIndex:1], [bodyBg characterAtIndex:1], [bodyBg characterAtIndex:2], [bodyBg characterAtIndex:2], [bodyBg characterAtIndex:3], [bodyBg characterAtIndex:3]] : bodyBg) > .5);
        else if (!ln) info[@"light"] = @YES;
        info[@"text"] = bcxPlainText(html);
        dispatch_async(dispatch_get_main_queue(), ^{ done(info, nil); });
    });
}

#pragma mark Propuesta

+ (NSArray<NSString *> *)fontChoices:(NSArray<NSString *> *)found {
    NSArray *installed = NSFontManager.sharedFontManager.availableFontFamilies;
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *f in found) for (NSString *i in installed) if ([i caseInsensitiveCompare:f] == NSOrderedSame && ![out containsObject:i]) [out addObject:i];
    for (NSString *f in @[@"Avenir Next", @"Helvetica Neue", @"Futura", @"Gill Sans", @"Montserrat", @"Poppins", @"Inter", @"Lato", @"Open Sans", @"Raleway",
                          @"DIN Alternate", @"DIN Condensed", @"Didot", @"Baskerville", @"Georgia", @"Playfair Display", @"Optima", @"Avenir", @"SF Pro Display", @"Impact"])
        if ([installed containsObject:f] && ![out containsObject:f]) [out addObject:f];
    return out;
}
// Sin IA: reglas.
+ (NSDictionary *)ruleProposal:(NSDictionary *)info {
    NSArray *all = info[@"colors"];
    // Colores con matiz de tonos distintos (dos amarillos parecidos no hacen primario y secundario).
    NSMutableArray *chroma = [NSMutableArray array];
    for (NSString *c in [info[@"chroma"] arrayByAddingObjectsFromArray:all]) {
        if (!bcxHasChroma(c)) continue;
        CGFloat h = [[BCBrandKit color:c fallback:NSColor.grayColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace].hueComponent; BOOL near = NO;
        for (NSString *o in chroma) { CGFloat ho = [[BCBrandKit color:o fallback:NSColor.grayColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace].hueComponent; CGFloat d = fabs(h - ho); if (MIN(d, 1 - d) < .06) near = YES; }
        if (!near) [chroma addObject:c];
    }
    NSMutableDictionary *colors = [NSMutableDictionary dictionary];
    NSString *primary = chroma.count ? chroma[0] : nil;
    if (!primary) for (NSString *c in all) if (BCColorLuminance(c) > .05 && BCColorLuminance(c) < .9) { primary = c; break; }
    colors[@"primary"] = primary ?: @"#2563EB";
    NSMutableDictionary *tmp = [@{@"colors": [colors mutableCopy]} mutableCopy];
    NSDictionary *harm = BCBrandHarmonize(tmp);
    colors[@"secondary"] = chroma.count > 1 ? chroma[1] : harm[@"secondary"] ?: colors[@"primary"];
    colors[@"accent"] = chroma.count > 2 ? chroma[2] : harm[@"accent"] ?: colors[@"secondary"];
    NSString *darkest = nil; for (NSString *c in all) if (!bcxHasChroma(c) && BCColorLuminance(c) < .08) { darkest = c; break; }
    colors[@"background"] = darkest ?: harm[@"background"] ?: @"#0E1116";
    colors[@"surface"] = harm[@"surface"] ?: BCColorMix(colors[@"background"], @"#FFFFFF", .08);
    colors[@"text"] = @"#FFFFFF";
    NSArray *fonts = [self fontChoices:info[@"fonts"] ?: @[]];
    NSString *title = info[@"title"] ?: @"";
    for (NSString *sep in @[@" | ", @" – ", @" - ", @" · ", @": "]) { NSRange r = [title rangeOfString:sep]; if (r.location != NSNotFound && r.location > 1) { title = [title substringToIndex:r.location]; break; } }
    NSString *slogan = info[@"description"] ?: @""; if (slogan.length > 90) slogan = [[slogan substringToIndex:87] stringByAppendingString:@"…"];
    return @{@"colors": colors, @"fonts": @{@"heading": fonts.firstObject ?: @"Avenir Next", @"body": fonts.count > 1 ? fonts[1] : fonts.firstObject ?: @"Avenir Next"},
             @"info": @{@"brand": title, @"slogan": slogan, @"web": info[@"web"] ?: @"", @"social": @"", @"hashtag": @""},
             @"style": @{@"corners": @"suaves", @"motion": @"suave"}};
}
+ (void)proposeKitFrom:(NSDictionary *)info completion:(void (^)(NSDictionary *))done {
    NSMutableDictionary *base = [[self ruleProposal:info] mutableCopy];
    if (info[@"logo"]) base[@"logo"] = info[@"logo"];
    NSString *why = [BCAssistant.shared unavailableReason];
    if (why || BCAssistant.shared.busy) { base[@"note"] = BCTr(@"Hecho con reglas (la IA local no está disponible ahora)."); done(base); return; }
    NSArray *fonts = [self fontChoices:info[@"fonts"] ?: @[]];
    NSDictionary *hex = @{@"type": @"string", @"pattern": @"^#[0-9A-Fa-f]{6}$"};
    NSDictionary *str = @{@"type": @"string"};
    NSDictionary *schema = @{@"type": @"object", @"additionalProperties": @NO,
        @"required": @[@"marca", @"eslogan", @"primario", @"secundario", @"acento", @"fondo", @"superficie", @"texto", @"tipo_titulos", @"tipo_textos", @"esquinas", @"movimiento", @"redes", @"hashtag"],
        @"properties": @{@"marca": str, @"eslogan": str, @"redes": str, @"hashtag": str,
                         @"primario": hex, @"secundario": hex, @"acento": hex, @"fondo": hex, @"superficie": hex, @"texto": hex,
                         @"tipo_titulos": @{@"type": @"string", @"enum": fonts}, @"tipo_textos": @{@"type": @"string", @"enum": fonts},
                         @"esquinas": @{@"type": @"string", @"enum": @[@"rectas", @"suaves", @"redondas"]},
                         @"movimiento": @{@"type": @"string", @"enum": @[@"suave", @"energica"]}}};
    NSString *system = @"Eres diseñador de marca. A partir de lo que se ha sacado de un Brand Book, una web, una imagen o un logotipo, "
        @"propones el kit de marca para rótulos de vídeo. Responde solo con el JSON pedido, en español.\n"
        @"- primario: el color más característico de la marca (no un gris). secundario y acento: otros colores de la marca; si no hay, combina con el primario.\n"
        @"- fondo: color oscuro para placas de rótulos (o el oscuro de la marca); superficie: algo más claro que el fondo; texto: legible sobre el fondo.\n"
        @"- Usa SOLO colores de la lista si encajan. Si el texto nombra colores en hexadecimal (Brand Book), respétalos.\n"
        @"- marca: el nombre corto de la marca. eslogan: frase corta (máx. 70 caracteres) sacada del texto, sin inventar datos.\n"
        @"- redes: @usuario si aparece; si no, vacío. hashtag: #Marca o vacío.\n"
        @"- tipo_titulos y tipo_textos: de la lista; si la marca usa una de ellas, esa.\n"
        @"- esquinas y movimiento según el carácter de la marca (seria → rectas/suave; joven → redondas/energica).";
    NSMutableString *user = [NSMutableString stringWithFormat:BCTr(@"Fuente: %@\nTítulo: %@\nDescripción: %@\n"), info[@"source"] ?: @"", info[@"title"] ?: @"", info[@"description"] ?: @""];
    [user appendFormat:@"Colores encontrados (de más a menos presentes): %@\nColores con matiz: %@\nFondo de la fuente: %@\n",
        [info[@"colors"] componentsJoinedByString:@", "] ?: @"", [info[@"chroma"] componentsJoinedByString:@", "] ?: @"", [info[@"light"] boolValue] ? @"claro" : @"oscuro"];
    [user appendFormat:@"Tipografías encontradas: %@\n", [info[@"fonts"] componentsJoinedByString:@", "] ?: @"ninguna"];
    NSString *text = info[@"text"] ?: @""; if (text.length > 2500) text = [text substringToIndex:2500];
    [user appendFormat:@"Texto:\n%@", text];
    [BCAssistant.shared askSystem:system user:user schema:schema keyOrder:@[@"marca", @"eslogan"] maxTokens:400 completion:^(NSDictionary *j, NSString *error) {
        if (!j || error) { base[@"note"] = [NSString stringWithFormat:BCTr(@"Hecho con reglas (%@)."), error ?: BCTr(@"la IA no respondió")]; done(base); return; }
        NSString *(^h)(NSString *, NSString *) = ^NSString *(NSString *k, NSString *fb) { NSString *v = j[k]; return [v isKindOfClass:NSString.class] && v.length == 7 ? v.uppercaseString : fb; };
        NSDictionary *bc = base[@"colors"];
        base[@"colors"] = @{@"primary": h(@"primario", bc[@"primary"]), @"secondary": h(@"secundario", bc[@"secondary"]), @"accent": h(@"acento", bc[@"accent"]),
                            @"background": h(@"fondo", bc[@"background"]), @"surface": h(@"superficie", bc[@"surface"]), @"text": h(@"texto", bc[@"text"])};
        if ([j[@"tipo_titulos"] length]) base[@"fonts"] = @{@"heading": j[@"tipo_titulos"], @"body": [j[@"tipo_textos"] length] ? j[@"tipo_textos"] : j[@"tipo_titulos"]};
        NSMutableDictionary *inf = [base[@"info"] mutableCopy];
        if ([j[@"marca"] length]) inf[@"brand"] = j[@"marca"];
        if ([j[@"eslogan"] length]) inf[@"slogan"] = j[@"eslogan"];
        if ([j[@"redes"] length]) inf[@"social"] = j[@"redes"];
        if ([j[@"hashtag"] length]) inf[@"hashtag"] = j[@"hashtag"];
        base[@"info"] = inf;
        base[@"style"] = @{@"corners": j[@"esquinas"] ?: @"suaves", @"motion": j[@"movimiento"] ?: @"suave"};
        base[@"note"] = BCTr(@"Propuesta de la IA local.");
        done(base);
    }];
}
@end
