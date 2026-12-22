#import "BCLanguage.h"
#import "Teleprompter.h"
#import "Engine.h"
#import "Assistant.h"
#import "SpeechEar.h"
#import <Speech/Speech.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <PDFKit/PDFKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// El texto se compone siempre a un ancho de referencia y se escala al dibujar: la vista previa y la pantalla
// del prompter cortan las líneas igual y van sincronizadas aunque tengan tamaños distintos.
static const CGFloat kRef = 1000;

static NSString *prompterDir(void) {
    NSString *d = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Boig Caster Pro/Teleprompter"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString *hexOf(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.whiteColor;
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(s.redComponent * 255), (int)lround(s.greenComponent * 255), (int)lround(s.blueComponent * 255)];
}
static NSColor *colorOf(NSString *hex, NSColor *fallback) {
    if (![hex isKindOfClass:NSString.class] || hex.length != 7) return fallback;
    unsigned v = 0; [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}
static NSString *norm(NSString *w) {
    NSString *f = [w stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSCaseInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"es"]].lowercaseString;
    NSMutableString *o = [NSMutableString string];
    [f enumerateSubstringsInRange:NSMakeRange(0, f.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *ch, NSRange r, NSRange e, BOOL *stop) {
        if ([ch rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location != NSNotFound) [o appendString:ch];
    }];
    return o;
}
static BOOL similar(NSString *a, NSString *b) {
    if (!a.length || !b.length) return NO;
    if ([a isEqual:b]) return YES;
    if (a.length >= 5 && b.length >= 5) {   // plurales, tiempos verbales: «empresa» ≈ «empresas»
        NSUInteger n = MIN(a.length, b.length), k = 0; while (k < n && [a characterAtIndex:k] == [b characterAtIndex:k]) k++;
        return k >= MAX(4, n - 2);
    }
    return NO;
}
static NSArray<NSString *> *wordsOf(NSString *t) {
    NSMutableArray *out = [NSMutableArray array];
    [t enumerateSubstringsInRange:NSMakeRange(0, t.length) options:NSStringEnumerationByWords usingBlock:^(NSString *w, NSRange r, NSRange e, BOOL *stop) {
        NSString *n = norm(w); if (n.length) [out addObject:n];
    }];
    return out;
}

#pragma mark - Vista del prompter

@class BCTeleprompter;
@interface BCPrompterView : NSView
@property (nonatomic, weak) BCTeleprompter *model;
@property (nonatomic) BOOL preview;
@end

@interface BCTeleprompter () <NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate>
@property (nonatomic, readonly) NSLayoutManager *layout;
@property (nonatomic, readonly) NSTextContainer *container;
@property (nonatomic, readonly) NSMutableDictionary *style;
@property (nonatomic, readonly) CGFloat offset;
- (CGFloat)lineHeight;
- (NSString *)clockText;
@end

@implementation BCPrompterView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return !self.preview; }
- (BOOL)isOpaque { return [self.model.style[@"bgMode"] integerValue] != 1; }
- (void)keyDown:(NSEvent *)e {
    BCTeleprompter *m = self.model;
    switch (e.keyCode) {
        case 49: [m togglePlay]; return;                  // espacio
        case 126: [m nudge:-1]; return;                   // ↑
        case 125: [m nudge:1]; return;                    // ↓
        case 116: [m nudge:-5]; return;                   // Re Pág
        case 121: [m nudge:5]; return;                    // Av Pág
        case 115: [m restart]; return;                    // Inicio
        case 53: if (self.window.styleMask & NSWindowStyleMaskFullScreen) [self.window toggleFullScreen:nil]; return;
    }
    [super keyDown:e];
}
- (void)scrollWheel:(NSEvent *)e { [self.model nudge:-e.scrollingDeltaY / (e.hasPreciseScrollingDeltas ? 40.0 : 3.0)]; }
- (void)mouseDown:(NSEvent *)e { if (!self.preview) [self.window makeFirstResponder:self]; if (e.clickCount == 2) [self.model togglePlay]; }
- (void)drawRect:(NSRect)dirty {
    BCTeleprompter *m = self.model; NSDictionary *st = m.style;
    NSColor *bg = colorOf(st[@"bg"], NSColor.blackColor), *fg = colorOf(st[@"fg"], NSColor.whiteColor), *mark = colorOf(st[@"mark"], NSColor.systemYellowColor);
    BOOL see = [st[@"bgMode"] integerValue] == 1;   // Programa translúcido detrás del texto
    if (see) { [[NSColor clearColor] setFill]; NSRectFill(self.bounds); [[bg colorWithAlphaComponent:MAX(0, MIN(1, [st[@"bgAlpha"] doubleValue]))] setFill]; NSRectFillUsingOperation(self.bounds, NSCompositingOperationSourceOver); }
    else { [bg setFill]; NSRectFill(self.bounds); }
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    NSSize V = self.bounds.size; NSInteger rot = [st[@"rotation"] integerValue]; BOOL turned = rot != 0;
    CGFloat LW = turned ? V.height : V.width, LH = turned ? V.width : V.height;
    if (LW < 10 || LH < 10) return;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, V.width / 2, V.height / 2);
    if (rot == 90) CGContextRotateCTM(c, M_PI_2); else if (rot == -90) CGContextRotateCTM(c, -M_PI_2);
    CGContextScaleCTM(c, [st[@"mirrorH"] boolValue] ? -1 : 1, [st[@"mirrorV"] boolValue] ? -1 : 1);
    CGContextTranslateCTM(c, -LW / 2, -LH / 2);
    CGFloat s = LW / kRef, H = LH / s;
    CGContextSaveGState(c);
    CGContextScaleCTM(c, s, s);
    CGFloat guide = H * MAX(.08, MIN(.8, [st[@"guide"] doubleValue] ?: .33)), lh = m.lineHeight;
    CGFloat x0 = kRef * MAX(0, MIN(.3, [st[@"margin"] doubleValue])), y0 = guide - m.offset;
    // Banda de lectura y flechas de guía.
    [[mark colorWithAlphaComponent:.13] setFill]; NSRectFillUsingOperation(NSMakeRect(0, guide - lh * .62, kRef, lh * 1.24), NSCompositingOperationSourceOver);
    [mark setFill];
    for (int side = 0; side < 2; side++) {
        CGFloat x = side ? kRef - 6 : 6, d = side ? -1 : 1;
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(x, guide - lh * .32)]; [p lineToPoint:NSMakePoint(x + d * lh * .38, guide)]; [p lineToPoint:NSMakePoint(x, guide + lh * .32)]; [p closePath]; [p fill];
    }
    NSRange gr = [m.layout glyphRangeForBoundingRect:NSMakeRect(0, m.offset - guide - lh, kRef, H + 2 * lh) inTextContainer:m.container];
    [m.layout drawBackgroundForGlyphRange:gr atPoint:NSMakePoint(x0, y0)];
    [m.layout drawGlyphsForGlyphRange:gr atPoint:NSMakePoint(x0, y0)];
    if ([st[@"dimRead"] boolValue]) {   // lo ya leído, atenuado
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[bg colorWithAlphaComponent:.78] endingColor:[bg colorWithAlphaComponent:.25]];
        [g drawInRect:NSMakeRect(0, 0, kRef, MAX(1, guide - lh * .62)) angle:90];
    }
    CGContextRestoreGState(c);
    if ([st[@"clock"] boolValue] || self.preview) {
        NSString *t = m.clockText;
        NSDictionary *a = @{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:MAX(11, LW * .022) weight:NSFontWeightSemibold],
                            NSForegroundColorAttributeName:[fg colorWithAlphaComponent:.75]};
        NSSize ts = [t sizeWithAttributes:a];
        [t drawAtPoint:NSMakePoint(LW - ts.width - LW * .02, LH * .02) withAttributes:a];
    }
    CGContextRestoreGState(c);
}
@end

#pragma mark - Teleprompter

@implementation BCTeleprompter {
    NSMutableArray<NSMutableDictionary *> *_scripts; NSInteger _current;
    NSTextStorage *_storage; NSArray<NSString *> *_norms; NSArray<NSValue *> *_ranges; NSInteger _pos;
    CGFloat _target, _contentH; NSTimer *_tick; CFTimeInterval _last, _elapsed, _nextJump;
    BCSpeechEar *_ear; NSString *_earStatus; NSTimer *_saveTimer;
    CGFloat _vAnchor, _vRate; CFTimeInterval _vTime;
    NSInteger _rev;   // cambia con el texto o el estilo (pantallas remotas)
    NSInteger _hTask, _hSeen, _hIgnore;   // voz: petición actual, palabras ya vistas y palabras que ya no cuentan para seguir el guion   // voz: última posición oída y ritmo de lectura
    MRVideoView *_previewProgram, *_displayProgram; NSPopUpButton *_bgMode; NSSlider *_bgAlpha;
    NSWindow *_controls, *_display; BCPrompterView *_previewView, *_displayView;
    NSTableView *_table; NSTextView *_editor; NSTextField *_titleField, *_time, *_voiceState, *_sizeLabel, *_speedLabel;
    NSPopUpButton *_font, *_align, *_rotation, *_modePopup, *_mic, *_lang, *_screens;
    NSSlider *_size, *_spacing, *_margin, *_guide, *_speed; NSColorWell *_fg, *_bg, *_mark;
    NSButton *_bold, *_upper, *_mirrorH, *_mirrorV, *_dim, *_clock, *_play;
    NSTextField *_duration, *_every, *_lines;
    NSMutableArray<NSView *> *_modeRows[5];
    BOOL _loading;
    NSMenuItem *_aiUndo; NSString *_undoText; NSInteger _undoIndex;
    NSMutableArray<NSMutableDictionary *> *_marks;   // [DIAPO N]: rango, destino, y, disparada
}
+ (instancetype)shared { static BCTeleprompter *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCTeleprompter new]; }); return s; }
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _storage = [NSTextStorage new]; _layout = [NSLayoutManager new]; _container = [[NSTextContainer alloc] initWithSize:NSMakeSize(kRef, CGFLOAT_MAX)];
    _container.lineFragmentPadding = 0; [_layout addTextContainer:_container]; [_storage addLayoutManager:_layout];
    _style = [@{@"font":@"Helvetica Neue", @"size":@64, @"bold":@YES, @"fg":@"#FFFFFF", @"bg":@"#000000", @"mark":@"#FFC21A", @"spacing":@1.25,
                @"margin":@.08, @"align":@0, @"upper":@NO, @"mirrorH":@NO, @"mirrorV":@NO, @"rotation":@0, @"guide":@.33, @"dimRead":@YES, @"clock":@YES, @"bgMode":@0, @"bgAlpha":@.55,
                @"mode":@(BCPrompterSpeed), @"wpm":@140, @"duration":@300, @"every":@10, @"lines":@1, @"mic":@"", @"lang":(BCUsesEnglish()?@"en-US":@"es-ES")} mutableCopy];
    _scripts = [NSMutableArray array];
    NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[prompterDir() stringByAppendingPathComponent:@"prompter.json"]] ?: NSData.data options:0 error:nil];
    if ([saved isKindOfClass:NSDictionary.class]) {
        if ([saved[@"style"] isKindOfClass:NSDictionary.class]) [_style addEntriesFromDictionary:saved[@"style"]];
        for (NSDictionary *d in saved[@"scripts"]) if ([d isKindOfClass:NSDictionary.class]) [_scripts addObject:[d mutableCopy]];
        _current = [saved[@"current"] integerValue];
    }
    if (!_scripts.count) [_scripts addObject:[@{@"title":BCTr(@"Bienvenida"), @"text":BCTr(@"Bienvenidos a Boig Caster Pro.\n\nEste es el teleprompter: escribe o pega aquí tu guion, o impórtalo desde un archivo de texto, Word o PDF.\n\nElige cómo avanza: a una velocidad fija, en un tiempo total, a saltos cada cierto tiempo o siguiendo tu voz mientras hablas.\n\nCon el modo voz, el texto se desplaza solo a medida que lees. Si improvisas, espera a que vuelvas al guion.")} mutableCopy]];
    _current = MAX(0, MIN((NSInteger)_scripts.count - 1, _current));
    _mode = [_style[@"mode"] integerValue];
    [self rebuildText];
    _tick = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *t) { [self tick]; }];
    [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
    return self;
}

#pragma mark Texto y medidas

- (NSFont *)font {
    CGFloat size = MAX(16, MIN(220, [_style[@"size"] doubleValue]));
    NSFont *f = [NSFontManager.sharedFontManager fontWithFamily:_style[@"font"] ?: @"Helvetica Neue" traits:[_style[@"bold"] boolValue] ? NSBoldFontMask : 0 weight:5 size:size];
    return f ?: [NSFont systemFontOfSize:size weight:[_style[@"bold"] boolValue] ? NSFontWeightBold : NSFontWeightRegular];
}
- (CGFloat)lineHeight { return [_layout defaultLineHeightForFont:self.font] * MAX(1, [_style[@"spacing"] doubleValue]); }
- (void)rebuildText {
    _rev++;
    NSString *text = _current < (NSInteger)_scripts.count ? _scripts[_current][@"text"] ?: @"" : @"";
    if ([_style[@"upper"] boolValue]) text = [text uppercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"es"]];
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.lineHeightMultiple = MAX(1, [_style[@"spacing"] doubleValue]); p.paragraphSpacing = self.font.pointSize * .45;
    p.alignment = [_style[@"align"] integerValue] == 1 ? NSTextAlignmentCenter : NSTextAlignmentLeft;
    [_storage setAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName:self.font,
        NSForegroundColorAttributeName:colorOf(_style[@"fg"], NSColor.whiteColor), NSParagraphStyleAttributeName:p}]];
    // Marcas de diapositiva: [DIAPO 3], [DIAPO], [DIAPO +], [DIAPO -] (también DIAPOSITIVA o SLIDE). Se ven más pequeñas, en el color de la guía.
    NSMutableArray *marks = [NSMutableArray array];
    NSRegularExpression *mx = [NSRegularExpression regularExpressionWithPattern:@"\\[\\s*(?:DIAPO(?:SITIVA)?|SLIDE)\\s*(\\d+|\\+|-|SIGUIENTE|ANTERIOR)?\\s*\\]" options:NSRegularExpressionCaseInsensitive error:nil];
    for (NSTextCheckingResult *m in [mx matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *arg = [m rangeAtIndex:1].location != NSNotFound ? [text substringWithRange:[m rangeAtIndex:1]].lowercaseString : @"+";
        NSInteger go = [arg isEqual:@"-"] || [arg isEqual:@"anterior"] ? -1 : ([arg isEqual:@"+"] || [arg isEqual:@"siguiente"] ? 0 : MAX(1, arg.integerValue));
        [marks addObject:[@{@"range":[NSValue valueWithRange:m.range], @"go":@(go), @"fired":@NO} mutableCopy]];
        [_storage addAttributes:@{NSForegroundColorAttributeName:colorOf(_style[@"mark"], NSColor.systemYellowColor),
                                  NSFontAttributeName:[NSFont systemFontOfSize:self.font.pointSize * .55 weight:NSFontWeightBold]} range:m.range];
    }
    _container.size = NSMakeSize(kRef * (1 - 2 * MAX(0, MIN(.3, [_style[@"margin"] doubleValue]))), CGFLOAT_MAX);
    [_layout ensureLayoutForTextContainer:_container];
    for (NSMutableDictionary *mk in marks) {
        NSRange g = [_layout glyphRangeForCharacterRange:[mk[@"range"] rangeValue] actualCharacterRange:NULL];
        mk[@"y"] = @(NSMinY([_layout boundingRectForGlyphRange:g inTextContainer:_container]));
    }
    _marks = marks;
    _contentH = [_layout usedRectForTextContainer:_container].size.height;
    NSMutableArray *ns = [NSMutableArray array], *rs = [NSMutableArray array];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByWords usingBlock:^(NSString *w, NSRange r, NSRange e, BOOL *stop) {
        for (NSDictionary *mk in marks) if (NSIntersectionRange([mk[@"range"] rangeValue], r).length) return;   // las marcas no se leen
        NSString *n = norm(w); if (n.length) { [ns addObject:n]; [rs addObject:[NSValue valueWithRange:r]]; }
    }];
    _norms = ns; _ranges = rs;
    _pos = MIN(_pos, (NSInteger)ns.count); [self markRead];
    _target = MIN(_target, _contentH); _offset = MIN(_offset, _contentH);
    if (_offset <= 0) _offset = _target = self.lineHeight / 2;
    [self armMarks];
    [self redraw];
}
- (void)markRead {
    [_layout removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:NSMakeRange(0, _storage.length)];
    if (_mode != BCPrompterVoice || _pos <= 0 || !_ranges.count) return;
    NSRange last = [_ranges[MIN(_pos, (NSInteger)_ranges.count) - 1] rangeValue];
    [_layout addTemporaryAttribute:NSForegroundColorAttributeName value:[colorOf(_style[@"fg"], NSColor.whiteColor) colorWithAlphaComponent:.38]
                 forCharacterRange:NSMakeRange(0, NSMaxRange(last))];
}
- (CGFloat)wordY:(NSInteger)i {
    if (!_ranges.count) return self.lineHeight / 2;
    NSRange g = [_layout glyphRangeForCharacterRange:[_ranges[MAX(0, MIN(i, (NSInteger)_ranges.count - 1))] rangeValue] actualCharacterRange:NULL];
    return NSMidY([_layout boundingRectForGlyphRange:g inTextContainer:_container]);
}
- (CGFloat)readingY:(NSInteger)i {   // avanza a lo largo de la línea según la palabra: así el desplazamiento es continuo
    if (!_ranges.count) return self.lineHeight / 2;
    NSRange g = [_layout glyphRangeForCharacterRange:[_ranges[MAX(0, MIN(i, (NSInteger)_ranges.count - 1))] rangeValue] actualCharacterRange:NULL];
    NSRect w = [_layout boundingRectForGlyphRange:g inTextContainer:_container];
    NSRect line = [_layout lineFragmentUsedRectForGlyphAtIndex:g.location effectiveRange:NULL];
    CGFloat frac = MAX(0, MIN(1, (NSMaxX(w) - NSMinX(line)) / MAX(1, line.size.width)));
    return NSMinY(line) + line.size.height * (.2 + .6 * frac);
}
- (CGFloat)unitsPerSecond {
    if (_mode == BCPrompterSpeed) return _norms.count ? [_style[@"wpm"] doubleValue] / 60.0 * (_contentH / _norms.count) : 0;
    if (_mode == BCPrompterDuration) return _contentH / MAX(5, [_style[@"duration"] doubleValue]);
    return 0;
}

#pragma mark Avance

- (void)tick {
    CFTimeInterval now = CACurrentMediaTime(), dt = _last ? MIN(.1, now - _last) : 0; _last = now;
    if (_playing) {
        _elapsed += dt;
        if (_mode == BCPrompterSpeed || _mode == BCPrompterDuration) _target += self.unitsPerSecond * dt;
        else if (_mode == BCPrompterInterval && _elapsed >= _nextJump) {
            _target += self.lineHeight * MAX(1, [_style[@"lines"] doubleValue]);
            _nextJump = _elapsed + MAX(.5, [_style[@"every"] doubleValue]);
        }
        if (_mode == BCPrompterVoice && _vTime > 0) {
            CGFloat lh = self.lineHeight;
            if (now - _vTime < 2.5) _target = MIN(_target + _vRate * dt, MAX(_target, _vAnchor + lh * .4));   // sigue a tu ritmo entre frases
            if (_target < _vAnchor) _target += (_vAnchor - _target) * MIN(1, dt * 2.5);                         // alcanza lo que has dicho, sin saltos
        }
        if (_target >= _contentH && _mode != BCPrompterVoice) { _target = _contentH; }
    }
    _target = MAX(0, MIN(_contentH, _target));
    CGFloat before = _offset;
    BOOL smooth = _mode == BCPrompterSpeed || _mode == BCPrompterDuration;
    CGFloat k = smooth && _playing ? 20 : (_mode == BCPrompterVoice && _playing ? 3.5 : 6);
    CGFloat step = (_target - _offset) * MIN(1, dt * k);
    if (_mode == BCPrompterVoice && _playing) { CGFloat cap = self.lineHeight * 4 * dt; step = MAX(-cap, MIN(cap, step)); }   // nunca un salto brusco
    _offset += step;
    if (fabs(_offset - _target) < .05) _offset = _target;
    [self checkMarks];
    static CFTimeInterval lastClock; BOOL clock = _playing && now - lastClock > .25;
    if (fabs(before - _offset) > .01 || clock) { if (clock) lastClock = now; [self redraw]; }
}
- (void)redraw {
    _previewView.needsDisplay = YES; _displayView.needsDisplay = YES;
    if (_time) _time.stringValue = self.clockText;
}
- (NSString *)clockText {
    NSString *(^fmt)(double) = ^NSString *(double s) { s = MAX(0, s); return [NSString stringWithFormat:@"%02d:%02d", (int)(s / 60), (int)fmod(s, 60)]; };
    double rest = -1, v = self.unitsPerSecond;
    if (v > 0) rest = (_contentH - _target) / v;
    else if (_mode == BCPrompterInterval) rest = ceil((_contentH - _target) / (self.lineHeight * MAX(1, [_style[@"lines"] doubleValue]))) * MAX(.5, [_style[@"every"] doubleValue]);
    NSString *t = rest >= 0 ? [NSString stringWithFormat:BCTr(@"%@  ·  quedan %@"), fmt(_elapsed), fmt(rest)] : fmt(_elapsed);
    if (_mode == BCPrompterInterval && _playing) t = [t stringByAppendingFormat:BCTr(@"  ·  salto en %.0f s"), MAX(0, _nextJump - _elapsed)];
    if (_mode == BCPrompterVoice && _norms.count) t = [t stringByAppendingFormat:@"  ·  %ld %%", (long)(100 * _pos / (NSInteger)_norms.count)];
    return t;
}
- (void)togglePlay {
    _playing = !_playing;
    if (_playing && _mode == BCPrompterInterval) _nextJump = _elapsed + MAX(.5, [_style[@"every"] doubleValue]);
    if (_mode == BCPrompterVoice) { if (_playing) [self startEar]; else [_ear stop]; }
    [self refreshControls]; [self redraw];
}
- (void)restart {
    _elapsed = 0; _pos = 0; _offset = _target = self.lineHeight / 2; _vAnchor = _target; _vRate = 0; _vTime = 0; _nextJump = MAX(.5, [_style[@"every"] doubleValue]);
    [self markRead]; [self armMarks]; [self redraw];
}
- (void)nudge:(CGFloat)lines {
    _target = MAX(0, MIN(_contentH, _target + lines * self.lineHeight));
    if (_mode == BCPrompterVoice) {   // al mover a mano, la voz sigue desde la línea de lectura
        NSInteger best = 0; for (NSInteger i = 0; i < (NSInteger)_ranges.count; i++) if ([self wordY:i] <= _target + self.lineHeight / 2) best = i; else break;
        _pos = best; [self markRead]; _vAnchor = _target; _vRate = 0; _vTime = 0; _hIgnore = _hSeen;   // lo oído antes del ajuste ya no arrastra el texto
    }
    [self redraw];
}
- (BOOL)isPrompterWindow:(NSWindow *)w { return w && (w == _controls || w == _display); }

#pragma mark Marcas de diapositiva

// Al llegar una marca a la línea de lectura pasa la diapositiva; si vuelves atrás por encima de ella, se rearma.
- (void)checkMarks {
    if (!_marks.count) return;
    BOOL live = _playing || _mode == BCPrompterManual;
    CGFloat lh = self.lineHeight;
    for (NSMutableDictionary *mk in _marks) {
        CGFloat y = [mk[@"y"] doubleValue];
        if ([mk[@"fired"] boolValue]) { if (y > _offset + lh * .6) mk[@"fired"] = @NO; continue; }
        if (y > _offset + lh * .2) continue;
        mk[@"fired"] = @YES;
        if (!live || y < _offset - lh * 2.5) continue;   // marcas que quedaron muy atrás (saltos, reinicio): no disparan
        MREngine *e = MREngine.shared; MRInput *in = [e activeSlidesInput]; if (!in) continue;
        NSInteger go = [mk[@"go"] integerValue];
        if (go > 0) [e slideGo:go - 1 input:in]; else [e slideStep:go < 0 ? -1 : 1 input:in];
    }
}
- (void)armMarks { for (NSMutableDictionary *mk in _marks) mk[@"fired"] = @([mk[@"y"] doubleValue] <= _offset + self.lineHeight * .2); }

#pragma mark Voz

- (void)startEar {
    if (!_ear) {
        _ear = [BCSpeechEar new]; __weak BCTeleprompter *ws = self;
        _ear.onText = ^(NSString *t, NSInteger task) { [ws heard:t task:task]; };
        _ear.onStatus = ^(NSString *s, BOOL ok) { BCTeleprompter *me = ws; if (!me) return; me->_earStatus = s; me->_voiceState.stringValue = s;
            me->_voiceState.textColor = ok ? NSColor.systemGreenColor : NSColor.systemOrangeColor; if (!ok) { me->_playing = NO; [me refreshControls]; } };
    }
    _voiceState.stringValue = BCTr(@"Preparando el reconocimiento…"); _voiceState.textColor = NSColor.secondaryLabelColor;
    [_ear startWithDevice:_style[@"mic"] locale:_style[@"lang"]];
}
static NSSet *stopWords(void) {
    static NSSet *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [NSSet setWithArray:[@"a al ante con de del el ella en es esa ese eso esta este esto la las le les lo los me mi mas muy ni no o os para pero por que se si sin su sus te tu un una uno unos unas y ya yo hay fue ser son como cuando donde mas the of and to in is it that you for on with as be at this are or an we i" componentsSeparatedByString:@" "]]; });
    return s;
}
static double weightOf(NSString *w) { return w.length >= 4 && ![stopWords() containsObject:w] ? 1 : .4; }

// Órdenes habladas: «sube un poco», «baja un poco», «ir arriba», «ir abajo», «regresa», «avanza», «al principio».
- (BOOL)command:(NSArray<NSString *> *)w at:(NSUInteger)i lines:(CGFloat *)lines restart:(BOOL *)restart used:(NSUInteger *)used {
    NSString *a = w[i], *b = i + 1 < w.count ? w[i + 1] : @"", *c = i + 2 < w.count ? w[i + 2] : @"";
    if ([_style[@"lang"] hasPrefix:@"en"]) {
        if ([a isEqual:@"start"] && [b isEqual:@"over"]) { *restart = YES; *used = 2; return YES; }
        if ([a isEqual:@"scroll"] && ([b isEqual:@"up"] || [b isEqual:@"down"])) {
            *lines = [b isEqual:@"up"] ? -3 : 3; *used = 2; return YES;
        }
        return NO;
    }
    BOOL poco = ([b isEqual:@"un"] && [c isEqual:@"poco"]);
    if ([@[@"sube", @"subir", @"subé", @"sub"] containsObject:a]) { *lines = poco ? -1 : -3; *used = poco ? 3 : 1; return YES; }
    if ([@[@"baja", @"bajar"] containsObject:a]) { *lines = poco ? 1 : 3; *used = poco ? 3 : 1; return YES; }
    if ([a isEqual:@"ir"] && [@[@"arriba", @"atras"] containsObject:b]) { *lines = -3; *used = 2; return YES; }
    if ([a isEqual:@"ir"] && [@[@"abajo", @"adelante"] containsObject:b]) { *lines = 3; *used = 2; return YES; }
    if ([@[@"regresa", @"regresar", @"retrocede", @"atras"] containsObject:a]) { *lines = -2; *used = 1; return YES; }
    if ([@[@"avanza", @"avanzar", @"adelante"] containsObject:a]) { *lines = 2; *used = 1; return YES; }
    if (([a isEqual:@"al"] || [a isEqual:@"desde"]) && [b isEqual:@"principio"]) { *restart = YES; *used = 2; return YES; }
    if ([a isEqual:@"desde"] && [b isEqual:@"el"] && [c isEqual:@"principio"]) { *restart = YES; *used = 3; return YES; }
    return NO;
}
// Una orden solo vale si esas palabras no son justo lo que toca leer en el guion.
- (BOOL)scriptSays:(NSString *)word {
    for (NSInteger j = MAX(0, _pos - 2); j < MIN((NSInteger)_norms.count, _pos + 8); j++) if (similar(_norms[j], word)) return YES;
    return NO;
}
- (void)heard:(NSString *)text task:(NSInteger)task {
    if (_mode != BCPrompterVoice || !_playing || !_norms.count) return;
    NSArray<NSString *> *rec = wordsOf(text); if (!rec.count) return;
    if (task != _hTask) { _hTask = task; _hSeen = 0; _hIgnore = 0; }
    // 1) Órdenes en las palabras nuevas.
    NSUInteger startCmd = MIN((NSUInteger)MAX(0, _hSeen - 2), rec.count);   // las dos últimas pueden haberse corregido
    CGFloat move = 0; BOOL restart = NO; NSUInteger lastCmdEnd = 0;
    for (NSUInteger i = startCmd; i < rec.count; ) {
        CGFloat l = 0; BOOL rs = NO; NSUInteger used = 1;
        if ((NSInteger)i >= _hIgnore && [self command:rec at:i lines:&l restart:&rs used:&used] && ![self scriptSays:rec[i]]) {
            move += l; restart |= rs; lastCmdEnd = i + used; i += used;
        } else i++;
    }
    _hSeen = MAX(_hSeen, (NSInteger)rec.count);
    if (restart || move != 0) {
        if (restart) { [self restart]; _pos = 0; } else [self nudge:move];
        _hIgnore = MAX(_hIgnore, (NSInteger)lastCmdEnd);
        _voiceState.stringValue = restart ? BCTr(@"Orden: al principio") : [NSString stringWithFormat:BCTr(@"Orden: %@ %g línea%@"), move < 0 ? BCTr(@"subir") : BCTr(@"bajar"), fabs(move), fabs(move) == 1 ? @"" : @"s"];
        return;
    }
    // 2) Seguir el guion con las palabras oídas después del último ajuste.
    if ((NSInteger)rec.count <= _hIgnore) return;
    NSArray<NSString *> *tail = [rec subarrayWithRange:NSMakeRange(MAX(_hIgnore, (NSInteger)rec.count - 7), rec.count - MAX(_hIgnore, (NSInteger)rec.count - 7))];
    NSString *lw = tail.lastObject; NSInteger n = _norms.count;
    NSInteger from = MAX(0, _pos - 15), to = MIN(n - 1, _pos + 60), best = -1; double bestScore = 0, bestRank = -1e9;
    for (NSInteger e = from; e <= to; e++) {
        if (!similar(_norms[e], lw)) continue;
        // Las palabras anteriores deben aparecer en el mismo orden justo antes (se permiten huecos de 2).
        double score = weightOf(lw); NSInteger cur = e;
        for (NSInteger k = (NSInteger)tail.count - 2; k >= 0; k--) {
            for (NSInteger j = cur - 1; j >= MAX(0, cur - 3); j--) if (similar(_norms[j], tail[k])) { score += weightOf(tail[k]); cur = j; break; }
        }
        NSInteger d = e + 1 - _pos;
        double need = d >= -1 && d <= 6 ? 1.4 : (d > 6 && d <= 20 ? 2.4 : 3.4);   // cuanto más lejos, más seguridad
        if (d < -15 || score < need) continue;
        double rank = score - .04 * labs(d);
        if (rank > bestRank) { bestRank = rank; best = e; bestScore = score; }
    }
    if (best < 0 || best + 1 == _pos) return;
    _pos = best + 1; [self markRead];
    CFTimeInterval now = CACurrentMediaTime(); CGFloat y = [self readingY:best], lh = self.lineHeight;
    if (_vTime > 0 && now - _vTime > .05 && now - _vTime < 4 && y > _vAnchor) {
        CGFloat inst = MIN(lh * 1.5, (y - _vAnchor) / (now - _vTime));
        _vRate = _vRate > 0 ? _vRate * .6 + inst * .4 : inst;
    } else if (y <= _vAnchor) _vRate *= .5;
    if (fabs(y - _target) > lh * 3) _target = y - lh * .5;
    _vAnchor = y; _vTime = now;
    [self redraw];
}
- (void)heard:(NSString *)text { [self heard:text task:_hTask]; }   // pruebas

// Teclas del prompter, también desde la ventana de control mientras corre (salvo si estás escribiendo en el guion parado).
- (BOOL)handleKey:(NSEvent *)e {
    if (![self isPrompterWindow:e.window] || (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption))) return NO;
    BOOL typing = [e.window.firstResponder isKindOfClass:NSText.class];
    if (typing && !_playing) return NO;
    switch (e.keyCode) {
        case 126: [self nudge:-1]; return YES;
        case 125: [self nudge:1]; return YES;
        case 116: [self nudge:-5]; return YES;
        case 121: [self nudge:5]; return YES;
        case 49: if (typing) return NO; [self togglePlay]; return YES;
        case 115: if (typing) return NO; [self restart]; return YES;
    }
    return NO;
}

#pragma mark Guardar

- (void)saveSoon {
    [_saveTimer invalidate];
    _saveTimer = [NSTimer scheduledTimerWithTimeInterval:.6 repeats:NO block:^(NSTimer *t) {
        NSDictionary *d = @{@"style":self->_style, @"scripts":self->_scripts, @"current":@(self->_current)};
        [[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[prompterDir() stringByAppendingPathComponent:@"prompter.json"] atomically:YES];
    }];
}

#pragma mark Ventana de control

static NSTextField *lbl(NSView *v, NSString *t, NSRect r, CGFloat size, BOOL bold) {
    NSTextField *l = [NSTextField labelWithString:t]; l.frame = r; l.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    l.textColor = bold ? NSColor.labelColor : NSColor.secondaryLabelColor; [v addSubview:l]; return l;
}
- (NSSlider *)slider:(NSView *)v y:(CGFloat)y min:(double)a max:(double)b value:(double)x {
    NSSlider *s = [NSSlider sliderWithValue:x minValue:a maxValue:b target:self action:@selector(changed:)]; s.frame = NSMakeRect(130, y, 220, 22); s.continuous = YES; [v addSubview:s]; return s;
}
- (NSButton *)check:(NSView *)v title:(NSString *)t frame:(NSRect)r on:(BOOL)on {
    NSButton *b = [NSButton checkboxWithTitle:t target:self action:@selector(changed:)]; b.frame = r; b.state = on; [v addSubview:b]; return b;
}
- (NSColorWell *)well:(NSView *)v x:(CGFloat)x y:(CGFloat)y color:(NSColor *)c {
    NSColorWell *w = [[NSColorWell alloc] initWithFrame:NSMakeRect(x, y, 44, 24)]; w.color = c; w.target = self; w.action = @selector(changed:);
    if (@available(macOS 13.0, *)) w.colorWellStyle = NSColorWellStyleMinimal;
    [v addSubview:w]; return w;
}
- (NSPopUpButton *)popup:(NSView *)v frame:(NSRect)r items:(NSArray *)items {
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:r pullsDown:NO]; [p addItemsWithTitles:items]; p.target = self; p.action = @selector(changed:); [v addSubview:p]; return p;
}
- (NSTextField *)field:(NSView *)v frame:(NSRect)r value:(NSString *)s {
    NSTextField *f = [NSTextField textFieldWithString:s]; f.frame = r; f.target = self; f.action = @selector(changed:); f.delegate = (id)self; [v addSubview:f]; return f;
}
- (void)controlTextDidChange:(NSNotification *)n { if (n.object == _titleField) { [self titleEdited]; } else [self changed:n.object]; }

- (void)showControls {
    if (!_controls) [self buildControls];
    [_controls makeKeyAndOrderFront:nil];
}
- (void)buildControls {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1180, 740) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    w.title = BCTr(@"Boig Prompter · Teleprompter"); w.releasedWhenClosed = NO; w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.frameAutosaveName = @"BoigPrompterControls"; if (!w.frameAutosaveName.length || NSIsEmptyRect(w.frame)) [w center]; [w center];
    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 1180, 740)]; w.contentView = root;
    _loading = YES;
    // Guiones (izquierda)
    lbl(root, BCTr(@"GUIONES"), NSMakeRect(16, 708, 200, 18), 11, YES);
    NSScrollView *ts = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 92, 210, 610)];
    _table = [[NSTableView alloc] initWithFrame:ts.bounds]; NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"t"]; col.width = 190;
    [_table addTableColumn:col]; _table.headerView = nil; _table.rowHeight = 26; _table.dataSource = self; _table.delegate = self;
    ts.documentView = _table; ts.hasVerticalScroller = YES; ts.borderType = NSBezelBorder; [root addSubview:ts];
    NSButton *b;
    b = [NSButton buttonWithTitle:BCTr(@"+ Nuevo") target:self action:@selector(newScript:)]; b.frame = NSMakeRect(10, 56, 105, 30); [root addSubview:b];
    b = [NSButton buttonWithTitle:BCTr(@"Importar…") target:self action:@selector(importScript:)]; b.frame = NSMakeRect(118, 56, 106, 30); [root addSubview:b];
    b = [NSButton buttonWithTitle:BCTr(@"Borrar") target:self action:@selector(deleteScript:)]; b.frame = NSMakeRect(10, 22, 105, 30); [root addSubview:b];
    b = [NSButton buttonWithTitle:BCTr(@"Duplicar") target:self action:@selector(duplicateScript:)]; b.frame = NSMakeRect(118, 22, 106, 30); [root addSubview:b];
    // Guion y vista previa (centro)
    lbl(root, BCTr(@"Título"), NSMakeRect(238, 710, 60, 18), 12, NO);
    _titleField = [NSTextField textFieldWithString:@""]; _titleField.frame = NSMakeRect(290, 706, 370, 24); _titleField.delegate = (id)self; [root addSubview:_titleField];
    {   // Menú de IA para el guion
        NSPopUpButton *ai = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(664, 703, 100, 28) pullsDown:YES];
        [ai addItemWithTitle:BCTr(@"✨ IA")];
        for (NSArray *it in @[@[BCTr(@"Limpiar texto (espacios, saltos, restos de PDF)"), @"limpiar"], @[BCTr(@"Reorganizar ideas"), @"reorganizar"], @[BCTr(@"Hacerlo fácil de leer en voz alta"), @"decible"],
                              @[BCTr(@"Acortar a una duración…"), @"acortar"], @[BCTr(@"Corregir ortografía y puntuación"), @"corregir"]]) {
            NSMenuItem *m = [ai.menu addItemWithTitle:it[0] action:@selector(aiAction:) keyEquivalent:@""]; m.target = self; m.representedObject = it[1];
        }
        [ai.menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *mk = [ai.menu addItemWithTitle:BCTr(@"Insertar marca de diapositiva [DIAPO]") action:@selector(insertMark:) keyEquivalent:@""]; mk.target = self;
        [ai.menu addItem:NSMenuItem.separatorItem];
        _aiUndo = [ai.menu addItemWithTitle:BCTr(@"Deshacer el último cambio") action:@selector(aiUndo:) keyEquivalent:@""]; _aiUndo.target = self;
        ai.toolTip = BCTr(@"Limpiar, reorganizar o adaptar el guion con la IA de este Mac"); [root addSubview:ai];
    }
    NSScrollView *es = [[NSScrollView alloc] initWithFrame:NSMakeRect(236, 332, 526, 366)];
    _editor = [[NSTextView alloc] initWithFrame:es.bounds]; _editor.richText = NO; _editor.font = [NSFont systemFontOfSize:15]; _editor.delegate = self;
    _editor.automaticQuoteSubstitutionEnabled = NO; _editor.textContainerInset = NSMakeSize(8, 8); _editor.autoresizingMask = NSViewWidthSizable;
    es.documentView = _editor; es.hasVerticalScroller = YES; es.borderType = NSBezelBorder; [root addSubview:es];
    _previewView = [[BCPrompterView alloc] initWithFrame:NSMakeRect(0, 0, 526, 272)]; _previewView.model = self; _previewView.preview = YES;
    NSView *pbox = [self wrap:_previewView program:&_previewProgram frame:NSMakeRect(236, 52, 526, 272)];
    pbox.layer.cornerRadius = 6; pbox.layer.masksToBounds = YES; [root addSubview:pbox];
    _time = lbl(root, @"00:00", NSMakeRect(236, 20, 526, 22), 14, YES); _time.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightSemibold];
    // Ajustes (derecha)
    NSView *r = [[NSView alloc] initWithFrame:NSMakeRect(780, 0, 400, 740)]; [root addSubview:r];
    CGFloat y = 706;
    lbl(r, BCTr(@"ESTILO"), NSMakeRect(8, y, 200, 18), 11, YES); y -= 32;
    lbl(r, (BCUsesEnglish()?@"Font":@"Fuente"), NSMakeRect(8, y + 3, 110, 18), 12, NO);
    _font = [self popup:r frame:NSMakeRect(126, y - 1, 170, 26) items:@[]];
    for (NSString *f in [NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) [_font addItemWithTitle:f];
    _bold = [self check:r title:BCTr(@"Negrita") frame:NSMakeRect(304, y, 90, 22) on:[_style[@"bold"] boolValue]]; y -= 32;
    lbl(r, BCTr(@"Tamaño"), NSMakeRect(8, y + 3, 110, 18), 12, NO); _size = [self slider:r y:y min:24 max:200 value:[_style[@"size"] doubleValue]];
    _sizeLabel = lbl(r, @"", NSMakeRect(356, y + 3, 40, 18), 12, NO); y -= 32;
    lbl(r, BCTr(@"Colores"), NSMakeRect(8, y + 3, 110, 18), 12, NO);
    lbl(r, @"texto", NSMakeRect(126, y + 4, 40, 16), 11, NO); _fg = [self well:r x:162 y:y color:colorOf(_style[@"fg"], NSColor.whiteColor)];
    lbl(r, @"fondo", NSMakeRect(214, y + 4, 40, 16), 11, NO); _bg = [self well:r x:252 y:y color:colorOf(_style[@"bg"], NSColor.blackColor)];
    lbl(r, BCTr(@"guía"), NSMakeRect(304, y + 4, 34, 16), 11, NO); _mark = [self well:r x:336 y:y color:colorOf(_style[@"mark"], NSColor.systemYellowColor)]; y -= 32;
    lbl(r, BCTr(@"Fondo"), NSMakeRect(8, y + 3, 110, 18), 12, NO);
    _bgMode = [self popup:r frame:NSMakeRect(126, y - 1, 170, 26) items:@[BCTr(@"Color sólido"), BCTr(@"Programa translúcido")]];
    _bgAlpha = [NSSlider sliderWithValue:[_style[@"bgAlpha"] doubleValue] minValue:.1 maxValue:.95 target:self action:@selector(changed:)];
    _bgAlpha.frame = NSMakeRect(302, y, 92, 22); _bgAlpha.toolTip = BCTr(@"Opacidad del color de fondo sobre Programa"); [r addSubview:_bgAlpha]; y -= 32;
    lbl(r, BCTr(@"Interlineado"), NSMakeRect(8, y + 3, 110, 18), 12, NO); _spacing = [self slider:r y:y min:1 max:2.2 value:[_style[@"spacing"] doubleValue]]; y -= 30;
    lbl(r, BCTr(@"Márgenes"), NSMakeRect(8, y + 3, 110, 18), 12, NO); _margin = [self slider:r y:y min:0 max:.3 value:[_style[@"margin"] doubleValue]]; y -= 30;
    lbl(r, BCTr(@"Línea de lectura"), NSMakeRect(8, y + 3, 120, 18), 12, NO); _guide = [self slider:r y:y min:.1 max:.7 value:[_style[@"guide"] doubleValue]]; y -= 32;
    lbl(r, BCTr(@"Alineación"), NSMakeRect(8, y + 3, 110, 18), 12, NO); _align = [self popup:r frame:NSMakeRect(126, y - 1, 120, 26) items:@[BCTr(@"Izquierda"), BCTr(@"Centrada")]];
    _upper = [self check:r title:BCTr(@"MAYÚSCULAS") frame:NSMakeRect(256, y, 140, 22) on:[_style[@"upper"] boolValue]]; y -= 32;
    lbl(r, BCTr(@"Orientación"), NSMakeRect(8, y + 3, 110, 18), 12, NO);
    _rotation = [self popup:r frame:NSMakeRect(126, y - 1, 250, 26) items:@[BCTr(@"Horizontal"), BCTr(@"Vertical (girado a la derecha)"), BCTr(@"Vertical (girado a la izquierda)")]]; y -= 30;
    _mirrorH = [self check:r title:BCTr(@"Espejo horizontal (cristal)") frame:NSMakeRect(126, y, 260, 22) on:[_style[@"mirrorH"] boolValue]]; y -= 24;
    _mirrorV = [self check:r title:BCTr(@"Espejo vertical") frame:NSMakeRect(126, y, 260, 22) on:[_style[@"mirrorV"] boolValue]]; y -= 24;
    _dim = [self check:r title:BCTr(@"Atenuar lo ya leído") frame:NSMakeRect(126, y, 260, 22) on:[_style[@"dimRead"] boolValue]]; y -= 24;
    _clock = [self check:r title:BCTr(@"Reloj y tiempo restante en pantalla") frame:NSMakeRect(126, y, 260, 22) on:[_style[@"clock"] boolValue]]; y -= 38;
    lbl(r, BCTr(@"AVANCE"), NSMakeRect(8, y, 200, 18), 11, YES); y -= 32;
    lbl(r, BCTr(@"Modo"), NSMakeRect(8, y + 3, 110, 18), 12, NO);
    _modePopup = [self popup:r frame:NSMakeRect(126, y - 1, 250, 26) items:@[BCTr(@"Manual (flechas y rueda)"), BCTr(@"Velocidad fija"), BCTr(@"Por duración total"), BCTr(@"A saltos por tiempo"), BCTr(@"Sigue mi voz")]]; y -= 34;
    CGFloat modeY = y;
    for (int k = 0; k < 5; k++) _modeRows[k] = [NSMutableArray array];
    // Velocidad
    [_modeRows[BCPrompterSpeed] addObject:lbl(r, BCTr(@"Palabras/min"), NSMakeRect(8, modeY + 3, 110, 18), 12, NO)];
    _speed = [self slider:r y:modeY min:60 max:260 value:[_style[@"wpm"] doubleValue]]; [_modeRows[BCPrompterSpeed] addObject:_speed];
    _speedLabel = lbl(r, @"", NSMakeRect(356, modeY + 3, 40, 18), 12, NO); [_modeRows[BCPrompterSpeed] addObject:_speedLabel];
    // Duración
    [_modeRows[BCPrompterDuration] addObject:lbl(r, BCTr(@"Duración (mm:ss)"), NSMakeRect(8, modeY + 3, 118, 18), 12, NO)];
    _duration = [self field:r frame:NSMakeRect(130, modeY, 80, 24) value:@""]; [_modeRows[BCPrompterDuration] addObject:_duration];
    [_modeRows[BCPrompterDuration] addObject:lbl(r, BCTr(@"el guion entero en ese tiempo"), NSMakeRect(218, modeY + 4, 180, 16), 11, NO)];
    // Intervalos
    [_modeRows[BCPrompterInterval] addObject:lbl(r, BCTr(@"Cada"), NSMakeRect(8, modeY + 3, 40, 18), 12, NO)];
    _every = [self field:r frame:NSMakeRect(50, modeY, 60, 24) value:@""]; [_modeRows[BCPrompterInterval] addObject:_every];
    [_modeRows[BCPrompterInterval] addObject:lbl(r, BCTr(@"segundos, avanzar"), NSMakeRect(116, modeY + 4, 120, 16), 12, NO)];
    _lines = [self field:r frame:NSMakeRect(238, modeY, 44, 24) value:@""]; [_modeRows[BCPrompterInterval] addObject:_lines];
    [_modeRows[BCPrompterInterval] addObject:lbl(r, BCTr(@"línea(s)"), NSMakeRect(288, modeY + 4, 80, 16), 12, NO)];
    // Voz
    [_modeRows[BCPrompterVoice] addObject:lbl(r, BCTr(@"Micrófono"), NSMakeRect(8, modeY + 3, 110, 18), 12, NO)];
    _mic = [self popup:r frame:NSMakeRect(126, modeY - 1, 250, 26) items:@[BCTr(@"El del sistema")]]; [_modeRows[BCPrompterVoice] addObject:_mic];
    _mic.lastItem.representedObject = @"";
    for (NSDictionary *d in [MREngine.shared availableDevicesForKind:MRInputKindAudio]) { [_mic addItemWithTitle:d[@"name"]]; _mic.lastItem.representedObject = d[@"id"]; }
    [_modeRows[BCPrompterVoice] addObject:lbl(r, BCTr(@"Idioma"), NSMakeRect(8, modeY - 29, 110, 18), 12, NO)];
    _lang = [self popup:r frame:NSMakeRect(126, modeY - 33, 250, 26) items:@[]]; [_modeRows[BCPrompterVoice] addObject:_lang];
    for (NSArray *l in @[@[@"es-ES",BCTr(@"Español (España)")], @[@"es-MX",BCTr(@"Español (México)")], @[@"es-US",BCTr(@"Español (EE. UU.)")], @[@"es-CO",BCTr(@"Español (Colombia)")],
                         @[@"es-AR",BCTr(@"Español (Argentina)")], @[@"en-US",BCTr(@"Inglés (EE. UU.)")], @[@"en-GB",BCTr(@"Inglés (Reino Unido)")], @[@"ca-ES",BCTr(@"Catalán")], @[@"pt-BR",BCTr(@"Portugués (Brasil)")]]) {
        [_lang addItemWithTitle:l[1]]; _lang.lastItem.representedObject = l[0];
    }
    _voiceState = lbl(r, BCTr(@"Pulsa Reproducir: el texto avanzará mientras lees en voz alta."), NSMakeRect(8, modeY - 66, 384, 30), 11, NO);
    _voiceState.maximumNumberOfLines = 2; _voiceState.lineBreakMode = NSLineBreakByWordWrapping; [_modeRows[BCPrompterVoice] addObject:_voiceState];
    // Reproducción y pantalla
    _play = [NSButton buttonWithTitle:BCTr(@"▶︎  Reproducir") target:self action:@selector(playClicked:)]; _play.frame = NSMakeRect(4, 96, 150, 34); _play.keyEquivalent = @" ";
    _play.bezelColor = NSColor.systemGreenColor; [r addSubview:_play];
    b = [NSButton buttonWithTitle:BCTr(@"⟲  Inicio") target:self action:@selector(restartClicked:)]; b.frame = NSMakeRect(158, 96, 100, 34); [r addSubview:b];
    b = [NSButton buttonWithTitle:@"▲" target:self action:@selector(upClicked:)]; b.frame = NSMakeRect(262, 96, 60, 34); b.toolTip = BCTr(@"Subir una línea (↑)"); [r addSubview:b];
    b = [NSButton buttonWithTitle:@"▼" target:self action:@selector(downClicked:)]; b.frame = NSMakeRect(326, 96, 60, 34); b.toolTip = BCTr(@"Bajar una línea (↓)"); [r addSubview:b];
    lbl(r, BCTr(@"Pantalla del prompter"), NSMakeRect(8, 64, 150, 18), 12, NO);
    _screens = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(150, 58, 236, 26) pullsDown:NO]; [r addSubview:_screens];
    b = [NSButton buttonWithTitle:BCTr(@"Abrir en ventana") target:self action:@selector(openDisplay:)]; b.frame = NSMakeRect(4, 20, 190, 32); [r addSubview:b];
    b = [NSButton buttonWithTitle:BCTr(@"Pantalla completa") target:self action:@selector(fullDisplay:)]; b.frame = NSMakeRect(198, 20, 190, 32); [r addSubview:b];
    _controls = w; w.delegate = self;
    [self loadControls]; _loading = NO;
    [self loadScript];
}
- (void)loadControls {
    _loading = YES;
    [_font selectItemWithTitle:_style[@"font"]]; if (_font.indexOfSelectedItem < 0) [_font selectItemWithTitle:@"Helvetica Neue"];
    _size.doubleValue = [_style[@"size"] doubleValue]; _sizeLabel.stringValue = [NSString stringWithFormat:@"%.0f", _size.doubleValue];
    [_align selectItemAtIndex:[_style[@"align"] integerValue] == 1 ? 1 : 0];
    [_bgMode selectItemAtIndex:[_style[@"bgMode"] integerValue] == 1 ? 1 : 0]; _bgAlpha.doubleValue = [_style[@"bgAlpha"] doubleValue];
    NSInteger rot = [_style[@"rotation"] integerValue]; [_rotation selectItemAtIndex:rot == 90 ? 1 : rot == -90 ? 2 : 0];
    [_modePopup selectItemAtIndex:(NSInteger)_mode];
    _speed.doubleValue = [_style[@"wpm"] doubleValue]; _speedLabel.stringValue = [NSString stringWithFormat:@"%.0f", _speed.doubleValue];
    int d = [_style[@"duration"] intValue]; _duration.stringValue = [NSString stringWithFormat:@"%d:%02d", d / 60, d % 60];
    _every.stringValue = [NSString stringWithFormat:@"%g", [_style[@"every"] doubleValue]]; _lines.stringValue = [NSString stringWithFormat:@"%g", [_style[@"lines"] doubleValue]];
    for (NSMenuItem *it in _mic.itemArray) if ([it.representedObject isEqual:_style[@"mic"]]) [_mic selectItem:it];
    for (NSMenuItem *it in _lang.itemArray) if ([it.representedObject isEqual:_style[@"lang"]]) [_lang selectItem:it];
    [_screens removeAllItems];
    for (NSScreen *s in NSScreen.screens) [_screens addItemWithTitle:s.localizedName ?: BCTr(@"Pantalla")];
    if (NSScreen.screens.count > 1) [_screens selectItemAtIndex:NSScreen.screens.count - 1];
    _loading = NO; [self refreshControls];
}
- (void)refreshControls {
    for (int k = 0; k < 5; k++) for (NSView *v in _modeRows[k]) v.hidden = k != (int)_mode;
    _play.title = _playing ? BCTr(@"❚❚  Pausa") : BCTr(@"▶︎  Reproducir");
    _play.bezelColor = _playing ? NSColor.systemOrangeColor : NSColor.systemGreenColor;
}
- (void)changed:(id)sender {
    if (_loading) return;
    BOOL relayout = NO;
    _style[@"font"] = _font.titleOfSelectedItem ?: @"Helvetica Neue";
    _style[@"bold"] = @(_bold.state == NSControlStateValueOn);
    _style[@"size"] = @(round(_size.doubleValue)); _sizeLabel.stringValue = [NSString stringWithFormat:@"%.0f", _size.doubleValue];
    _style[@"fg"] = hexOf(_fg.color); _style[@"bg"] = hexOf(_bg.color); _style[@"mark"] = hexOf(_mark.color);
    _style[@"spacing"] = @(_spacing.doubleValue); _style[@"margin"] = @(_margin.doubleValue); _style[@"guide"] = @(_guide.doubleValue);
    _style[@"bgMode"] = @(MAX(0, _bgMode.indexOfSelectedItem)); _style[@"bgAlpha"] = @(_bgAlpha.doubleValue); [self updateProgramViews];
    _style[@"align"] = @(_align.indexOfSelectedItem); _style[@"upper"] = @(_upper.state == NSControlStateValueOn);
    _style[@"rotation"] = @[@0, @90, @-90][MAX(0, _rotation.indexOfSelectedItem)];
    _style[@"mirrorH"] = @(_mirrorH.state == NSControlStateValueOn); _style[@"mirrorV"] = @(_mirrorV.state == NSControlStateValueOn);
    _style[@"dimRead"] = @(_dim.state == NSControlStateValueOn); _style[@"clock"] = @(_clock.state == NSControlStateValueOn);
    _style[@"wpm"] = @(round(_speed.doubleValue)); _speedLabel.stringValue = [NSString stringWithFormat:@"%.0f", _speed.doubleValue];
    NSArray *mm = [_duration.stringValue componentsSeparatedByString:@":"];
    double secs = mm.count == 2 ? [mm[0] doubleValue] * 60 + [mm[1] doubleValue] : [mm.firstObject doubleValue] * 60;
    if (secs >= 5) _style[@"duration"] = @(secs);
    if (_every.doubleValue > 0) _style[@"every"] = @(_every.doubleValue);
    if (_lines.doubleValue > 0) _style[@"lines"] = @(_lines.doubleValue);
    _style[@"mic"] = _mic.selectedItem.representedObject ?: @""; _style[@"lang"] = _lang.selectedItem.representedObject ?: @"es-ES";
    BCPrompterMode m = (BCPrompterMode)MAX(0, _modePopup.indexOfSelectedItem);
    if (m != _mode) {
        if (_mode == BCPrompterVoice) [_ear stop];
        _mode = m; _style[@"mode"] = @(m); if (_playing && m == BCPrompterVoice) [self startEar];
        if (m == BCPrompterInterval) _nextJump = _elapsed + MAX(.5, [_style[@"every"] doubleValue]);
        [self markRead];
    }
    if ((sender == _mic || sender == _lang) && _playing && _mode == BCPrompterVoice) [self startEar];
    relayout = sender != _fg && sender != _bg && sender != _mark && sender != _bgMode && sender != _bgAlpha && sender != _guide && sender != _mirrorH && sender != _mirrorV && sender != _rotation && sender != _dim && sender != _clock;
    if (sender == _fg) relayout = YES;
    if (relayout) {   // conserva la palabra de la línea de lectura al cambiar tamaño o márgenes
        NSInteger anchor = 0; for (NSInteger i = 0; i < (NSInteger)_ranges.count; i++) if ([self wordY:i] <= _offset + 1) anchor = i; else break;
        [self rebuildText]; _offset = _target = _ranges.count ? [self wordY:anchor] : self.lineHeight / 2;
    }
    [self refreshControls]; [self redraw]; [self saveSoon];
}
- (void)playClicked:(id)s { [self togglePlay]; }
- (void)restartClicked:(id)s { [self restart]; }
- (void)upClicked:(id)s { [self nudge:-1]; }
- (void)downClicked:(id)s { [self nudge:1]; }

#pragma mark Guiones

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _scripts.count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row { return [_scripts[row][@"title"] length] ? _scripts[row][@"title"] : BCTr(@"Sin título"); }
- (BOOL)tableView:(NSTableView *)t shouldEditTableColumn:(NSTableColumn *)c row:(NSInteger)row { return NO; }
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    if (_loading || _table.selectedRow < 0) return;
    _current = _table.selectedRow; _pos = 0; _offset = _target = 0; _elapsed = 0; [self loadScript]; [self saveSoon];
}
- (void)loadScript {
    _loading = YES;
    NSDictionary *s = _current < (NSInteger)_scripts.count ? _scripts[_current] : nil;
    _titleField.stringValue = s[@"title"] ?: @""; _editor.string = s[@"text"] ?: @"";
    [_table reloadData]; if (_current < (NSInteger)_scripts.count) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:_current] byExtendingSelection:NO];
    _loading = NO;
    [self rebuildText]; [self restart];
}
- (void)textDidChange:(NSNotification *)n {
    if (_loading || n.object != _editor || _current >= (NSInteger)_scripts.count) return;
    _scripts[_current][@"text"] = _editor.string;
    NSInteger anchor = 0; for (NSInteger i = 0; i < (NSInteger)_ranges.count; i++) if ([self wordY:i] <= _offset + 1) anchor = i; else break;
    [self rebuildText]; if (_ranges.count) _offset = _target = [self wordY:MIN(anchor, (NSInteger)_ranges.count - 1)];
    [self saveSoon];
}
- (void)titleEdited {
    if (_loading || _current >= (NSInteger)_scripts.count) return;
    _scripts[_current][@"title"] = _titleField.stringValue; [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:_current] columnIndexes:[NSIndexSet indexSetWithIndex:0]]; [self saveSoon];
}
- (void)newScript:(id)s {
    [_scripts addObject:[@{@"title":[NSString stringWithFormat:BCTr(@"Guion %lu"), (unsigned long)_scripts.count + 1], @"text":@""} mutableCopy]];
    _current = _scripts.count - 1; [self loadScript]; [_controls makeFirstResponder:_editor]; [self saveSoon];
}
- (void)duplicateScript:(id)s {
    if (_current >= (NSInteger)_scripts.count) return;
    NSMutableDictionary *d = [_scripts[_current] mutableCopy]; d[@"title"] = [d[@"title"] stringByAppendingString:BCTr(@" (copia)")];
    [_scripts insertObject:d atIndex:_current + 1]; _current++; [self loadScript]; [self saveSoon];
}
- (void)deleteScript:(id)s {
    if (_current >= (NSInteger)_scripts.count) return;
    NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"¿Borrar «%@»?"), _scripts[_current][@"title"]]; a.informativeText = BCTr(@"El guion se borra de la biblioteca del teleprompter.");
    [a addButtonWithTitle:BCTr(@"Borrar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    [_scripts removeObjectAtIndex:_current];
    if (!_scripts.count) [_scripts addObject:[@{@"title":BCTr(@"Guion 1"), @"text":@""} mutableCopy]];
    _current = MIN(_current, (NSInteger)_scripts.count - 1); [self loadScript]; [self saveSoon];
}
- (void)importScript:(id)s {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.allowsMultipleSelection = YES;
    NSMutableArray *types = [NSMutableArray array];
    for (NSString *ext in @[@"txt", @"md", @"rtf", @"rtfd", @"docx", @"doc", @"odt", @"pdf", @"html", @"pages"]) { UTType *t = [UTType typeWithFilenameExtension:ext]; if (t) [types addObject:t]; }
    p.allowedContentTypes = types;
    [p beginSheetModalForWindow:_controls completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSMutableArray *failed = [NSMutableArray array];
        for (NSURL *u in p.URLs) {
            NSString *ext = u.pathExtension.lowercaseString, *text = nil;
            if ([ext isEqual:@"pdf"]) text = [[PDFDocument alloc] initWithURL:u].string;
            else if ([@[@"txt", @"md"] containsObject:ext]) text = [NSString stringWithContentsOfURL:u usedEncoding:NULL error:nil] ?: [NSString stringWithContentsOfURL:u encoding:NSWindowsCP1252StringEncoding error:nil];
            else text = [[NSAttributedString alloc] initWithURL:u options:@{} documentAttributes:nil error:nil].string;
            if (!text.length) { [failed addObject:u.lastPathComponent]; continue; }
            text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
            [self->_scripts addObject:[@{@"title":u.lastPathComponent.stringByDeletingPathExtension, @"text":text} mutableCopy]];
        }
        self->_current = self->_scripts.count - 1; [self loadScript]; [self saveSoon];
        if (failed.count) { NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"No se pudo leer el texto de:"); a.informativeText = [failed componentsJoinedByString:@"\n"]; [a runModal]; }
    }];
}

#pragma mark Programa detrás

- (NSView *)wrap:(BCPrompterView *)v program:(MRVideoView * __strong *)prog frame:(NSRect)f {
    NSView *box = [[NSView alloc] initWithFrame:f]; box.wantsLayer = YES; box.layer.backgroundColor = NSColor.blackColor.CGColor;
    MRVideoView *pv = [[MRVideoView alloc] initWithFrame:box.bounds]; pv.mode = MRVideoViewProgram; pv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [box addSubview:pv]; *prog = pv;
    v.frame = box.bounds; v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; v.wantsLayer = YES; v.layer.zPosition = 10; [box addSubview:v];
    [self updateProgramViews];
    return box;
}
- (void)updateProgramViews {
    BOOL see = [_style[@"bgMode"] integerValue] == 1;
    _previewProgram.hidden = !see; _displayProgram.hidden = !see;
    for (MRVideoView *pv in @[_previewProgram ?: (id)NSNull.null, _displayProgram ?: (id)NSNull.null]) {   // Programa gira y se refleja igual que el texto
        if (![pv isKindOfClass:MRVideoView.class]) continue;
        pv.rotation = [_style[@"rotation"] integerValue]; pv.mirrorH = [_style[@"mirrorH"] boolValue]; pv.mirrorV = [_style[@"mirrorV"] boolValue];
    }
    _bgAlpha.enabled = see;
    _previewView.layer.opaque = !see; _displayView.layer.opaque = !see;
}


#pragma mark Guiones para el MCP

- (NSArray<NSDictionary *> *)scriptSummaries {
    NSMutableArray *out = [NSMutableArray array]; double wpm = MAX(60, [_style[@"wpm"] doubleValue]);
    [_scripts enumerateObjectsUsingBlock:^(NSMutableDictionary *d, NSUInteger i, BOOL *stop) {
        NSUInteger w = wordsOf(d[@"text"] ?: @"").count;
        [out addObject:@{@"numero":@(i + 1), @"titulo":d[@"title"] ?: @"", @"palabras":@(w), @"minutos":[NSDecimalNumber decimalNumberWithString:[NSString stringWithFormat:@"%.1f", w / wpm] locale:@{NSLocaleDecimalSeparator:@"."}], @"activo":@((NSInteger)i == self->_current)}];
    }];
    return out;
}
- (NSDictionary *)scriptAt:(NSInteger)i { return i >= 0 && i < (NSInteger)_scripts.count ? @{@"titulo":_scripts[i][@"title"] ?: @"", @"texto":_scripts[i][@"text"] ?: @""} : nil; }
- (NSInteger)currentScript { return _current; }
- (NSInteger)addScriptTitle:(NSString *)title text:(NSString *)text {
    [_scripts addObject:[@{@"title":title.length ? title : [NSString stringWithFormat:BCTr(@"Guion %lu"), (unsigned long)_scripts.count + 1], @"text":text ?: @""} mutableCopy]];
    [_table reloadData]; [self saveSoon]; return _scripts.count - 1;
}
- (BOOL)updateScript:(NSInteger)i title:(NSString *)title text:(NSString *)text {
    if (i < 0 || i >= (NSInteger)_scripts.count) return NO;
    if (title) _scripts[i][@"title"] = title;
    if (text) _scripts[i][@"text"] = text;
    if (i == _current) {
        _loading = YES; if (title) _titleField.stringValue = title; if (text) _editor.string = text; _loading = NO;
        if (text) { NSInteger keep = _pos; [self rebuildText]; _pos = MIN(keep, (NSInteger)_norms.count); }
    }
    [_table reloadData]; if (_current < (NSInteger)_scripts.count) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:_current] byExtendingSelection:NO];
    [self saveSoon]; return YES;
}
- (BOOL)removeScript:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_scripts.count) return NO;
    [_scripts removeObjectAtIndex:i];
    if (!_scripts.count) [_scripts addObject:[@{@"title":BCTr(@"Guion 1"), @"text":@""} mutableCopy]];
    if (i <= _current) _current = MAX(0, _current - (i < _current ? 1 : 0));
    _current = MIN(_current, (NSInteger)_scripts.count - 1); [self loadScript]; [self saveSoon]; return YES;
}
- (BOOL)selectScript:(NSInteger)i {
    if (i < 0 || i >= (NSInteger)_scripts.count) return NO;
    _current = i; [self loadScript]; [self saveSoon]; return YES;
}
- (void)setMode:(BCPrompterMode)m {
    if (_mode == BCPrompterVoice && m != BCPrompterVoice) [_ear stop];
    _mode = m; _style[@"mode"] = @(m);
    if (_playing && m == BCPrompterVoice) [self startEar];
    if (m == BCPrompterInterval) _nextJump = _elapsed + MAX(.5, [_style[@"every"] doubleValue]);
    _loading = YES; [_modePopup selectItemAtIndex:m]; _loading = NO;
    [self markRead]; [self refreshControls]; [self redraw]; [self saveSoon];
}
- (void)setWordsPerMinute:(double)wpm { _style[@"wpm"] = @(MAX(60, MIN(260, wpm))); [self loadControls]; [self saveSoon]; }
- (void)setDurationSeconds:(double)secs { _style[@"duration"] = @(MAX(5, secs)); [self loadControls]; [self saveSoon]; }
- (double)remotePosition {
    NSUInteger len = _storage.length; if (!len || !_layout.numberOfGlyphs) return 0;
    NSUInteger g = [_layout glyphIndexForPoint:NSMakePoint(0, MAX(0, _offset)) inTextContainer:_container];
    NSRange gr; NSRect r = [_layout lineFragmentRectForGlyphAtIndex:g effectiveRange:&gr];
    NSRange cr = [_layout characterRangeForGlyphRange:gr actualGlyphRange:NULL];
    CGFloat next = NSMaxRange(gr) < _layout.numberOfGlyphs ? NSMinY([_layout lineFragmentRectForGlyphAtIndex:NSMaxRange(gr) effectiveRange:NULL]) : NSMaxY(r);
    double f = next > NSMinY(r) ? (_offset - NSMinY(r)) / (next - NSMinY(r)) : 0;
    return cr.location + MAX(0, MIN(1, f)) * cr.length;
}
- (NSDictionary *)remoteInfoKnowing:(NSInteger)rev {
    NSMutableDictionary *d = [@{@"rev":@(_rev), @"pos":@(self.remotePosition), @"playing":@(_playing), @"clock":self.clockText} mutableCopy];
    if (rev != _rev) {
        d[@"text"] = _storage.string.copy; d[@"title"] = _current < (NSInteger)_scripts.count ? _scripts[_current][@"title"] ?: @"" : @"";
        NSMutableDictionary *st = [NSMutableDictionary dictionary];
        for (NSString *k in @[@"font", @"size", @"bold", @"fg", @"bg", @"mark", @"spacing", @"margin", @"align", @"guide", @"dimRead"]) if (_style[k]) st[k] = _style[k];
        d[@"style"] = st;
    }
    return d;
}
- (NSDictionary *)statusInfo {
    NSArray *modes = @[@"manual", @"velocidad", @"duracion", @"saltos", @"voz"];
    return @{@"guion_activo":@(_current + 1), @"titulo":_current < (NSInteger)_scripts.count ? _scripts[_current][@"title"] ?: @"" : @"",
             @"reproduciendo":@(_playing), @"modo":modes[MAX(0, MIN(4, _mode))], @"palabras_por_minuto":_style[@"wpm"], @"duracion_s":_style[@"duration"],
             @"tiempo":self.clockText, @"pantalla_abierta":@(_display != nil), @"guiones":@(_scripts.count)};
}

#pragma mark IA del guion

+ (NSString *)cleanText:(NSString *)t {
    NSString *(^re)(NSString *, NSString *, NSString *) = ^NSString *(NSString *s, NSString *pat, NSString *tpl) {
        NSRegularExpression *x = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionAnchorsMatchLines error:nil];
        return [x stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:tpl];
    };
    t = [[t stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    t = [t stringByReplacingOccurrencesOfString:@" " withString:@" "];
    t = [t stringByReplacingOccurrencesOfString:@"​" withString:@""];
    t = [t stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    t = re(t, @"(\\p{L})-\\n(\\p{Ll})", @"$1$2");                 // pala-\nbra (cortes de PDF)
    t = re(t, @"^\\s*\\d{1,4}\\s*$", @"");                          // números de página sueltos
    t = re(t, @"[ ]{2,}", @" ");
    t = re(t, @"^[ ]+|[ ]+$", @"");
    t = re(t, @"([^.!?:;…\"»)\\n])\\n(?=\\p{Ll})", @"$1 ");          // línea partida a mitad de frase
    t = re(t, @"\\n{3,}", @"\n\n");
    t = re(t, @" ([,.;:!?…])", @"$1");
    return [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
- (void)insertMark:(id)s {
    NSInteger next = 1;   // número siguiente a la última marca antes del cursor
    NSRange sel = _editor.selectedRange; NSString *before = [_editor.string substringToIndex:MIN(sel.location, _editor.string.length)];
    for (NSDictionary *mk in _marks) if ([mk[@"range"] rangeValue].location < before.length && [mk[@"go"] integerValue] > 0) next = [mk[@"go"] integerValue] + 1;
    NSString *ins = [NSString stringWithFormat:@"[DIAPO %ld] ", (long)next];
    [_controls makeFirstResponder:_editor];
    if ([_editor shouldChangeTextInRange:sel replacementString:ins]) { [_editor replaceCharactersInRange:sel withString:ins]; [_editor didChangeText]; }
}
- (void)aiUndo:(id)s {
    if (!_undoText || _undoIndex >= (NSInteger)_scripts.count) return;
    NSString *t = _undoText; _undoText = nil; [self updateScript:_undoIndex title:nil text:t];
}
- (void)offerText:(NSString *)text title:(NSString *)what {
    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 620, 380)]; sv.hasVerticalScroller = YES; sv.borderType = NSBezelBorder;
    NSTextView *tv = [[NSTextView alloc] initWithFrame:sv.bounds]; tv.string = text; tv.font = [NSFont systemFontOfSize:14]; tv.richText = NO;
    tv.textContainerInset = NSMakeSize(6, 6); tv.autoresizingMask = NSViewWidthSizable; sv.documentView = tv;
    NSAlert *a = [NSAlert new]; a.messageText = what; a.accessoryView = sv;
    NSUInteger before = wordsOf(_editor.string).count, after = wordsOf(text).count; double wpm = MAX(60, [_style[@"wpm"] doubleValue]);
    a.informativeText = [NSString stringWithFormat:BCTr(@"%lu → %lu palabras (≈ %.1f min). Puedes retocarlo aquí antes de aplicarlo; luego «Deshacer el último cambio» lo devuelve como estaba."),
                         (unsigned long)before, (unsigned long)after, after / wpm];
    [a addButtonWithTitle:BCTr(@"Aplicar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    NSInteger idx = _current;
    [a beginSheetModalForWindow:_controls completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn || idx >= (NSInteger)self->_scripts.count) return;
        self->_undoText = self->_scripts[idx][@"text"]; self->_undoIndex = idx;
        [self updateScript:idx title:nil text:tv.string];
    }];
}
- (void)aiAction:(NSMenuItem *)item {
    NSString *kind = item.representedObject, *text = _editor.string ?: @"";
    if (!text.length) return;
    if ([kind isEqual:@"limpiar"]) { [self offerText:[BCTeleprompter cleanText:text] title:BCTr(@"Texto limpio")]; return; }
    NSString *why = [BCAssistant.shared unavailableReason];
    if (why) { NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"La IA no está disponible ahora"); a.informativeText = why; [a beginSheetModalForWindow:_controls completionHandler:nil]; return; }
    NSString *goal = nil, *title = nil;
    if ([kind isEqual:@"reorganizar"]) { goal = @"Reorganiza las ideas del guion para que tenga un orden lógico: gancho al principio, desarrollo en párrafos cortos y un cierre claro. Conserva el contenido, los datos y el tono de quien habla; no inventes nada nuevo."; title = BCTr(@"Ideas reorganizadas"); }
    else if ([kind isEqual:@"decible"]) { goal = @"Adapta el guion para leerlo en voz alta frente a cámara: frases cortas y naturales, una idea por frase, cifras, símbolos y siglas escritos como se pronuncian, sin paréntesis ni listas. Conserva el contenido y el tono; no inventes nada."; title = BCTr(@"Guion para leer en voz alta"); }
    else if ([kind isEqual:@"corregir"]) { goal = @"Corrige ortografía, tildes, puntuación y mayúsculas. No cambies palabras ni el estilo salvo errores claros."; title = BCTr(@"Guion corregido"); }
    else if ([kind isEqual:@"acortar"]) {
        NSAlert *q = [NSAlert new]; q.messageText = BCTr(@"¿Cuántos minutos debe durar?");
        double wpm = MAX(60, [_style[@"wpm"] doubleValue]);
        q.informativeText = [NSString stringWithFormat:BCTr(@"Ahora dura ≈ %.1f min a %.0f palabras por minuto."), wordsOf(text).count / wpm, wpm];
        NSTextField *f = [NSTextField textFieldWithString:@"3"]; f.frame = NSMakeRect(0, 0, 80, 24); q.accessoryView = f;
        [q addButtonWithTitle:BCTr(@"Acortar")]; [q addButtonWithTitle:BCTr(@"Cancelar")];
        [q beginSheetModalForWindow:_controls completionHandler:^(NSModalResponse r) {
            if (r != NSAlertFirstButtonReturn || f.doubleValue <= 0) return;
            NSInteger words = (NSInteger)(f.doubleValue * wpm);
            [self askAI:[NSString stringWithFormat:BCTr(@"Acorta el guion a unas %ld palabras como máximo, quedándote con lo esencial y manteniendo el gancho inicial y el cierre. Conserva el tono de quien habla; no inventes nada."), (long)words]
                  title:[NSString stringWithFormat:BCTr(@"Guion de %.1f min"), f.doubleValue] text:text];
        }];
        return;
    }
    [self askAI:goal title:title text:text];
}
- (void)askAI:(NSString *)goal title:(NSString *)title text:(NSString *)text {
    _voiceState.stringValue = @"";
    NSAlert *wait = [NSAlert new]; wait.messageText = BCTr(@"La IA está trabajando en el guion…"); wait.informativeText = BCTr(@"Se hace en este Mac, sin internet. Puede tardar un poco con guiones largos.");
    [wait addButtonWithTitle:BCTr(@"Ocultar")];
    NSProgressIndicator *spin = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(0, 0, 240, 16)]; spin.indeterminate = YES; [spin startAnimation:nil]; wait.accessoryView = spin;
    __block BOOL waiting = YES;
    [wait beginSheetModalForWindow:_controls completionHandler:^(NSModalResponse r) { waiting = NO; }];
    NSString *system = @"Eres editor de guiones para vídeo y directo. Mantén el idioma original del guion. Conserva exactamente, en su sitio, las marcas entre corchetes como [DIAPO 3]. Devuelves solo el guion final en el campo «texto», en texto plano, con párrafos separados por una línea en blanco. Sin títulos, sin comentarios, sin markdown.";
    NSInteger maxTok = MIN(6000, MAX(600, (NSInteger)(wordsOf(text).count * 2.4) + 200));
    [BCAssistant.shared askSystem:system user:[NSString stringWithFormat:@"%@\n\nGUION:\n%@", goal, text]
                           schema:@{@"type":@"object", @"properties":@{@"texto":@{@"type":@"string"}}, @"required":@[@"texto"]} keyOrder:@[@"texto"] maxTokens:maxTok
                       completion:^(NSDictionary *json, NSString *error) {
        if (waiting) [self->_controls endSheet:wait.window];
        NSString *t = [json[@"texto"] isKindOfClass:NSString.class] ? json[@"texto"] : nil;
        if (!t.length) { NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"La IA no devolvió un guion"); a.informativeText = error ?: BCTr(@"Prueba otra vez."); [a beginSheetModalForWindow:self->_controls completionHandler:nil]; return; }
        dispatch_async(dispatch_get_main_queue(), ^{ [self offerText:[BCTeleprompter cleanText:t] title:title]; });
    }];
}

#pragma mark Pantalla del prompter

- (void)showDisplay { [self openDisplay:nil]; }
- (NSScreen *)chosenScreen {
    NSInteger i = _screens.indexOfSelectedItem; NSArray *all = NSScreen.screens;
    return i >= 0 && i < (NSInteger)all.count ? all[i] : (all.lastObject ?: NSScreen.mainScreen);
}
- (void)openDisplay:(id)sender {
    if (!_display) {
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 720) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
        w.title = BCTr(@"Boig Prompter"); w.releasedWhenClosed = NO; w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary; w.backgroundColor = NSColor.blackColor;
        _displayView = [[BCPrompterView alloc] initWithFrame:w.contentView.bounds]; _displayView.model = self;
        w.contentView = [self wrap:_displayView program:&_displayProgram frame:w.contentView.bounds]; w.delegate = self; _display = w;
        NSRect f = self.chosenScreen.visibleFrame; [w setFrame:NSMakeRect(NSMidX(f) - 640, NSMidY(f) - 360, 1280, 720) display:NO];
    }
    [_display makeKeyAndOrderFront:nil]; [_display makeFirstResponder:_displayView];
}
- (void)fullDisplay:(id)sender {
    [self openDisplay:nil];
    NSScreen *s = self.chosenScreen;
    if (!(_display.styleMask & NSWindowStyleMaskFullScreen)) { [_display setFrame:s.visibleFrame display:YES]; [_display toggleFullScreen:nil]; }
}
- (void)windowWillClose:(NSNotification *)n {
    if (n.object == _display) { _display = nil; _displayView = nil; _displayProgram = nil; }
    if (n.object == _controls) { [self saveSoon]; if (_playing && _mode == BCPrompterVoice && !_display) [self togglePlay]; }
}
@end
