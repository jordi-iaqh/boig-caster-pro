#import "BCLanguage.h"
#import "Slides.h"
#import <PDFKit/PDFKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const size_t kW = 1920, kH = 1080;

NSArray<NSString *> *BCSlideFileTypes(void) {
    return @[@"pdf",@"pptx",@"ppt",@"pps",@"ppsx",@"key",@"odp",@"png",@"jpg",@"jpeg",@"heic",@"heif",@"tif",@"tiff",@"gif",@"bmp",@"webp"];
}
NSArray<NSString *> *BCSlidePaths(NSDictionary *s) {
    NSArray *list = s[@"mesaSlides"];
    if ([list isKindOfClass:NSArray.class] && list.count) return list;
    NSString *file = s[@"file"], *dir = [s[@"mesaSlideDir"] isKindOfClass:NSString.class] ? s[@"mesaSlideDir"] : nil;
    if (!dir.length && [file isKindOfClass:NSString.class] && [file.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.lastPathComponent isEqual:@"Diapositivas"])
        dir = file.stringByDeletingLastPathComponent;
    if (!dir.length) return @[];
    static NSMutableDictionary *cache; static dispatch_once_t once; dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    @synchronized (cache) {
        if (cache[dir]) return cache[dir];
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            if ([n.pathExtension.lowercaseString isEqual:@"png"]) [out addObject:[dir stringByAppendingPathComponent:n]];
        if (out.count) cache[dir] = out;
        return out;
    }
}
NSArray<NSString *> *BCSlideSources(NSDictionary *s) {
    if ([s[@"mesaSlideSources"] isKindOfClass:NSArray.class] && [s[@"mesaSlideSources"] count]) return s[@"mesaSlideSources"];
    NSString *t = s[@"mesaSlideSourcesText"];
    return [t isKindOfClass:NSString.class] && t.length ? [t componentsSeparatedByString:@"\n"] : @[];
}
BOOL BCIsSlidesInput(NSDictionary *s) { return BCSlidePaths(s).count > 0; }

static CGContextRef canvas(void) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, kW, kH, 8, 0, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, kW, kH));
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    return c;
}
static CGRect fit(CGFloat w, CGFloat h) {
    CGFloat s = MIN(kW / w, kH / h), dw = w * s, dh = h * s;
    return CGRectMake((kW - dw) / 2, (kH - dh) / 2, dw, dh);
}
static BOOL save(CGContextRef c, NSString *path) {
    CGImageRef img = CGBitmapContextCreateImage(c); if (!img) return NO;
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    BOOL ok = NO;
    if (d) { CGImageDestinationAddImage(d, img, NULL); ok = CGImageDestinationFinalize(d); CFRelease(d); }
    CGImageRelease(img); return ok;
}
static BOOL renderImage(NSString *src, NSString *dst) {
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:src], NULL); if (!s) return NO;
    // Miniatura con la orientación EXIF aplicada y a tamaño de pantalla (sirve también para HEIC y WebP).
    NSDictionary *o = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                        (id)kCGImageSourceThumbnailMaxPixelSize:@(kW * 2)};
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)o); CFRelease(s);
    if (!img) return NO;
    CGContextRef c = canvas();
    CGContextDrawImage(c, fit(CGImageGetWidth(img), CGImageGetHeight(img)), img);
    CGImageRelease(img);
    BOOL ok = save(c, dst); CGContextRelease(c); return ok;
}
static BOOL renderPage(PDFPage *page, NSString *dst) {
    NSRect b = [page boundsForBox:kPDFDisplayBoxCropBox];
    NSInteger rot = ((page.rotation % 360) + 360) % 360;
    CGFloat w = rot % 180 ? b.size.height : b.size.width, h = rot % 180 ? b.size.width : b.size.height;
    if (w < 1 || h < 1) return NO;
    CGContextRef c = canvas();
    CGRect r = fit(w, h);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillRect(c, r);   // papel blanco bajo la página
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, r.origin.x, r.origin.y);
    CGContextScaleCTM(c, r.size.width / w, r.size.height / h);
    [page drawWithBox:kPDFDisplayBoxCropBox toContext:c];   // aplica el giro y el origen de la página
    CGContextRestoreGState(c);
    BOOL ok = save(c, dst); CGContextRelease(c); return ok;
}
// PowerPoint, Keynote u OpenDocument → PDF con Keynote (pide permiso de Automatización la primera vez).
static NSString *exportWithKeynote(NSString *src, NSString *pdf, NSString **err) {
    if (![NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Keynote"]) {
        *err = BCTr(@"Para PowerPoint o Keynote hace falta Keynote (gratis en la App Store). También puedes exportar la presentación a PDF y cargar el PDF.");
        return nil;
    }
    NSString *(^q)(NSString *) = ^NSString *(NSString *s) { return [[s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]; };
    NSString *script = [NSString stringWithFormat:
        @"tell application id \"com.apple.Keynote\"\n"
         "  set d to open (POSIX file \"%@\")\n"
         "  delay 1\n"
         "  export d to (POSIX file \"%@\") as PDF\n"
         "  close d saving no\n"
         "end tell", q(src), q(pdf)];
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"]; t.arguments = @[@"-e", script];
    NSPipe *ep = [NSPipe pipe]; t.standardError = ep; t.standardOutput = [NSPipe pipe];
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) { *err = e.localizedDescription; return nil; }
    [t waitUntilExit];
    if (t.terminationStatus != 0 || ![NSFileManager.defaultManager fileExistsAtPath:pdf]) {
        NSString *m = [[NSString alloc] initWithData:[ep.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
        *err = [m containsString:@"-1743"] ? BCTr(@"macOS no deja a Boig Caster Pro usar Keynote: actívalo en Ajustes del Sistema → Privacidad y seguridad → Automatización.")
                                           : [NSString stringWithFormat:BCTr(@"Keynote no pudo convertir «%@». Expórtala a PDF y cárgala de nuevo."), src.lastPathComponent];
        return nil;
    }
    return pdf;
}

void BCSlidesImport(NSArray<NSString *> *paths, NSString *name, void (^progress)(NSString *), void (^done)(NSArray<NSString *> *, NSString *)) {
    void (^say)(NSString *) = ^(NSString *m) { dispatch_async(dispatch_get_main_queue(), ^{ progress(m); }); };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *safe = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:"]] componentsJoinedByString:@"-"];
        NSString *dir = [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Boig Caster Pro/Diapositivas"]
                         stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %@", safe.length ? safe : BCTr(@"Presentación"), [NSUUID.UUID.UUIDString substringToIndex:6]]];
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        // Carpetas: sus imágenes y PDF en orden natural (1, 2, 10…).
        NSMutableArray *items = [NSMutableArray array];
        for (NSString *p in paths) {
            BOOL isDir = NO; [fm fileExistsAtPath:p isDirectory:&isDir];
            if (!isDir) { [items addObject:p]; continue; }
            NSArray *names = [[fm contentsOfDirectoryAtPath:p error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
            for (NSString *n in names) if ([BCSlideFileTypes() containsObject:n.pathExtension.lowercaseString]) [items addObject:[p stringByAppendingPathComponent:n]];
        }
        NSMutableArray *out = [NSMutableArray array]; NSString *err = nil;
        NSString *(^next)(void) = ^NSString *{ return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%03lu.png", (unsigned long)out.count + 1]]; };
        for (NSString *p in items) {
            NSString *ext = p.pathExtension.lowercaseString, *pdf = nil;
            if ([ext isEqual:@"pdf"]) pdf = p;
            else if ([@[@"pptx",@"ppt",@"pps",@"ppsx",@"key",@"odp"] containsObject:ext]) {
                say([NSString stringWithFormat:BCTr(@"Convirtiendo «%@» con Keynote…"), p.lastPathComponent]);
                NSString *e = nil; pdf = exportWithKeynote(p, [dir stringByAppendingPathComponent:@"presentacion.pdf"], &e);
                if (!pdf) { err = e; break; }
            }
            if (pdf) {
                PDFDocument *doc = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:pdf]];
                if (!doc.pageCount) { err = [NSString stringWithFormat:BCTr(@"No se pudo leer «%@» (¿PDF protegido?)."), p.lastPathComponent]; break; }
                for (NSUInteger i = 0; i < doc.pageCount; i++) {
                    say([NSString stringWithFormat:BCTr(@"Preparando diapositiva %lu de %lu…"), (unsigned long)i + 1, (unsigned long)doc.pageCount]);
                    NSString *dst = next(); if (renderPage([doc pageAtIndex:i], dst)) [out addObject:dst];
                }
                if (pdf != p) [fm removeItemAtPath:pdf error:nil];
            } else {
                say([NSString stringWithFormat:BCTr(@"Preparando imagen %lu…"), (unsigned long)out.count + 1]);
                NSString *dst = next(); if (renderImage(p, dst)) [out addObject:dst];
                else { err = [NSString stringWithFormat:BCTr(@"No se pudo leer la imagen «%@»."), p.lastPathComponent]; break; }
            }
        }
        if (!err && !out.count) err = BCTr(@"No hay diapositivas en lo que has elegido.");
        if (err) [fm removeItemAtPath:dir error:nil];
        NSArray *result = err ? nil : [out copy];
        dispatch_async(dispatch_get_main_queue(), ^{ done(result, err); });
    });
}
