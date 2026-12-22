#import "BCLanguage.h"
#import "Soundboard.h"

// Keep custom names intact. Only display the factory labels in the interface language.
static NSString *BCDeckLabel(NSString *name) {
    return [@[@"Lista A", @"Lista B"] containsObject:name] ? BCTr(name) : name;
}
#import "Engine.h"
#import "ColorWell.h"
#import "SoundCards.h"
#import "BusOutputs.h"
#import "LitKey.h"
#import "AudioFX.h"
#import "DeckPlayer.h"
#import "BeatGrid.h"
#import "DJMap.h"
#import "Shortcuts.h"
#include <stdatomic.h>
#import <CoreAudio/CoreAudio.h>
#include <callback/proc.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Canales de salida propios (los de las entradas se asignan desde el 1 hacia arriba; el 0 es del stinger).
enum { kChPads = 63, kChMusic = 62, kChPreview = 61 };
static const NSInteger kPadsDefault = 32;

static NSColor *sbHex(NSString *hex, NSColor *fb) {
    if (![hex isKindOfClass:NSString.class] || hex.length != 7) return fb;
    unsigned v = 0; [[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&v];
    return [NSColor colorWithSRGBRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}
static NSString *sbHexOf(NSColor *c) {
    c = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.grayColor;
    return [NSString stringWithFormat:@"#%02X%02X%02X", (int)lround(c.redComponent * 255), (int)lround(c.greenComponent * 255), (int)lround(c.blueComponent * 255)];
}
static NSString *sbTime(double ms) {
    if (ms < 0) ms = 0; long s = (long)(ms / 1000);
    return s >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", s / 3600, (s / 60) % 60, s % 60] : [NSString stringWithFormat:@"%ld:%02ld", s / 60, s % 60];
}
static NSString *sbTimeT(double ms) { if (ms < 0) ms = 0; return [NSString stringWithFormat:@"%@,%d", sbTime(ms), (int)fmod(floor(ms / 100), 10)]; }
static double sbLin(double db) { return db <= -60 ? 0 : pow(10, db / 20); }
static NSArray<NSString *> *sbSwatches(void) {
    return @[@"#E53935", @"#FB8C00", @"#FDD835", @"#43A047", @"#00ACC1", @"#1E88E5", @"#8E24AA", @"#D81B60", @"#6D4C41", @"#90A4AE"];
}
static NSArray<NSString *> *sbAudioExtensions(void) {
    return @[@"mp3", @"wav", @"aif", @"aiff", @"m4a", @"aac", @"flac", @"ogg", @"opus", @"caf", @"mp4", @"mov", @"m4v", @"webm", @"mkv"];
}

#pragma mark - Reproductor (una fuente ffmpeg privada)

// Nivel de cada reproductor para el medidor del canal DJ Caster de la mesa (se lee en el hilo de audio).
struct sbPeak { _Atomic float peak; };
static void sbPeakCapture(void *param, obs_source_t *src, const struct audio_data *a, bool muted) {
    struct sbPeak *pk = param; if (!a || muted) return;
    float m = 0;
    for (int c = 0; c < 2; c++) { const float *f = (const float *)a->data[c]; if (!f) continue; for (uint32_t i = 0; i < a->frames; i++) { float v = fabsf(f[i]); if (v > m) m = v; } }
    float old = atomic_load(&pk->peak); if (m > old) atomic_store(&pk->peak, m);
}

// Vúmetro como los de la mesa: fondo oscuro y barra verde → amarillo → rojo (−60…0 dBFS), en horizontal.
@interface BCSBMeter : NSView
@property (nonatomic) double db;
@end
@implementation BCSBMeter
- (instancetype)initWithFrame:(NSRect)f { if ((self = [super initWithFrame:f])) _db = -96; return self; }
- (void)drawRect:(NSRect)r {
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:3 yRadius:3] addClip];
    [[NSColor colorWithWhite:0 alpha:.55] setFill]; NSRectFill(self.bounds);
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height, w = W * (MAX(-60, MIN(0, _db)) + 60) / 60;
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithSRGBRed:.16 green:.78 blue:.35 alpha:1], 0.0,
                     [NSColor colorWithSRGBRed:220/255.0 green:200/255.0 blue:40/255.0 alpha:1], 0.8, [NSColor colorWithSRGBRed:.92 green:.22 blue:.2 alpha:1], 1.0, nil];
    [NSGraphicsContext saveGraphicsState]; NSRectClip(NSMakeRect(0, 0, w, H)); [g drawInRect:self.bounds angle:0]; [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithWhite:0 alpha:.35] setFill];   // marcas cada 6 dB, como una escala
    for (int d = -54; d < 0; d += 6) NSRectFill(NSMakeRect(floor(W * (d + 60) / 60), 0, 1, H));
}
@end

@interface BCSBPlayer : NSObject {
@public
    obs_source_t *src; obs_sceneitem_t *item; obs_source_t *quality; obs_source_t *eq; obs_source_t *djfx;   // eq: graves/medios/agudos del plato · djfx: filtro, eco, flanger, reverb
    NSString *file; NSString *key;
    double fade, fadeTarget, fadeStepPerSec;   // ganancia del fundido (0–1)
    double volDb; BOOL loop; int64_t inMs, outMs; double fadeOutMs;
    BOOL playing, pendingSeek, stopping, music; double startedAt, seekedAt; int seekTries;
    int64_t seekTo; double rate; BOOL keylock; // salto pendiente (ms) · velocidad (1 = normal) · Key Lock (listas)
    BOOL cue, list;                            // escucha previa (no sale al aire) · reproductor de una lista
    NSInteger deck;                            // 0 = lista A, 1 = lista B
    NSMutableArray<NSValue *> *feeds;          // salidas directas a tarjetas
    struct sbPeak *peak; double gain, deckGain;          // nivel del audio (antes del volumen) · ganancia que se le aplica
    BOOL park, parkAfterFade;                  // cargar: se para en cuanto está en su punto · STOP: tras el fundido se aparca en el CUE
    BCSBFeed *pflFeed;                         // 🎧 PFL del plato: copia antes del fader hacia la escucha
}
@property (nonatomic, readonly) uint64_t feedsPlayed;
@end
@implementation BCSBPlayer
- (uint64_t)feedsPlayed { uint64_t n = 0; for (NSValue *v in feeds) n += BCSBFeedFramesPlayed(v.pointerValue); return n; }
@end

#pragma mark - Lista de música (hay dos: A y B, cada una con su salida)

@class BCSBDeckView, BCSBHoldKey;

@interface BCSBDeck : NSObject {
@public
    NSInteger idx;
    BCSBPlayer *music[2]; NSInteger active; BOOL playing, paused; NSInteger index;
    NSTableView *list; NSTextField *title, *nowTitle, *nowTime; NSProgressIndicator *bar;
    BCLitButton *playBtn, *cueBtn, *fxBtn; NSButton *repeatBox; NSPopUpButton *xfadePop, *cardPop; NSSlider *vol;
    NSView *card;
    // Módulo de onda en vivo
    BCSBDeckView *view; NSSlider *pitch; NSTextField *pitchLabel, *djTitle, *djTime, *bpmLabel; BCLitButton *djLetter, *syncBtn, *keyBtn;
    NSMutableArray *taps; BOOL syncPending;    // toques de TAP · cuadrar golpes al dar PLAY
    BOOL syncLock; double syncK, syncTrim, syncErr, syncSeekAt;   // SYNC enganchado: sigue al plato que manda (múltiplo, ajuste fino, desfase medido)
    BCSBHoldKey *djCue; NSArray<BCLitButton *> *hotBtns, *loopBtns; BCLitButton *autoBtn;
    double loopBeats, loopA, loopB, loopSetAt; BOOL cueHolding, loopPending;   // bucle activo (golpes, ms, cuándo se puso) · CUE mantenido (escucha)
    double cuePos; NSString *viewFile;         // posición elegida con la lista parada · canción que se ve
    NSSlider *pflVol; NSView *djRow; NSTextField *volLabel, *pflLabel; NSView *bottom; NSScrollView *scroll;           // volumen de la previa (PFL) de esta lista · fila del módulo de onda
    double bend; int bendDir; double bendStart; // pitch bend momentáneo (%, no se guarda) · −1/0/+1 · cuándo empezó
    BOOL pflOn, cupArmed; double cueDownAt;
    double nudgePos, nudgeLast; BOOL nudging, nudgeCue, nudgeFine;   // ← → con el plato parado: mover la pausa o el CUE    // 🎧 PFL del plato · CUE invertido: al soltar arranca · cuándo se pulsó CUE
    BCLitButton *pflBtn, *stopBtn, *automixBtn, *loadBtn;   // canal y navegador
    NSPopUpButton *cratePop;                   // lista (cajón) que muestra este plato: Baladas, Salsa…
    NSSearchField *search; BCLitButton *favBtn; BOOL favOnly; NSArray<NSNumber *> *rows;   // buscador · solo favoritos · filas visibles (índices en la lista; nil = todas)
    NSSlider *eqSl[3]; BCLitButton *eqKill[3];  // ecualizador del plato: 0 agudos, 1 medios, 2 graves
    NSSlider *fxFilter, *fxAmt; BCLitButton *fxKey[3]; double fxFilterV; BOOL fxOn[3];
    NSView *eqView, *fxView; BCLitButton *fxTab;   // bloque desplegable «EQ · FX» y su pestaña   // efectos: FILTRO · ECO, FLANGER, REVERB (no se guardan encendidos)
}
@end
@implementation BCSBDeck @end

#pragma mark - Módulo de onda en vivo (una fila por lista, estilo cabina de DJ)

@interface BCSBDeckView : NSView
@property (nonatomic, strong) NSColor *color;
@property (nonatomic, copy) NSArray<NSNumber *> *peaks;      // 50 valores por segundo, 0–1
@property (nonatomic) double durationMs, posMs, inMs, outMs; // outMs 0 = hasta el final
@property (nonatomic) BOOL playing, loading;
@property (nonatomic) BOOL onAir;                             // sonando de verdad (no en pausa ni parado en el CUE): la onda no salta
@property (nonatomic, copy) void (^lockedHint)(void);         // se pulsó la onda con el plato sonando
@property (nonatomic) double rate, bpm, beatMs;               // velocidad (1 = normal) · BPM de la canción y primer golpe (0 = sin rejilla)
@property (nonatomic, copy) NSArray *beats;                   // golpes uno a uno (ms): la rejilla sigue el tempo de cada tramo
@property (nonatomic) BOOL selected; @property (nonatomic, copy) NSString *letter;   // plato elegido (Tab): marco y etiqueta bien visibles
@property (nonatomic) int dropState;                          // arrastrando una canción encima: 1 = se puede soltar · 2 = no (está sonando)
@property (nonatomic) double cueMs, loopIn, loopOut;          // punto CUE (−1 = ninguno) · bucle activo (loopOut 0 = sin bucle)
@property (nonatomic, copy) NSArray *hot;                     // 4 hot cues: ms o NSNull
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) void (^seek)(double ms);
@property (nonatomic, copy) void (^marks)(double inMs, double outMs);
@end
@implementation BCSBDeckView { int _drag; double _dragMs; BOOL _scrub, _locked; }
static const double kDeckZoomMs = 12000, kDeckPPS = 50;
static const double kEqKill = -20;   // EQ del plato: el filtro de tres bandas llega a −20 dB («quitar» la banda)
static const CGFloat kXFH = 34, kDJH = 292 + 34;   // fila del crossfader · alto del módulo de platos
static NSColor *sbHotColor(NSInteger n) {   // 1 rosa · 2 naranja · 3 violeta · 4 turquesa
    switch (n) { case 0: return [NSColor colorWithSRGBRed:1 green:.24 blue:.71 alpha:1]; case 1: return [NSColor colorWithSRGBRed:1 green:.54 blue:0 alpha:1];
                 case 2: return [NSColor colorWithSRGBRed:.61 green:.42 blue:1 alpha:1]; default: return [NSColor colorWithSRGBRed:0 green:.85 blue:.63 alpha:1]; }
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSRect)zoomRect { NSRect b = self.bounds; return NSMakeRect(0, 0, b.size.width, floor(b.size.height * .64)); }
- (NSRect)overRect { NSRect b = self.bounds, z = [self zoomRect]; return NSMakeRect(0, NSMaxY(z) + 4, b.size.width, b.size.height - NSMaxY(z) - 4); }
- (double)peakAt:(double)ms { NSInteger i = (NSInteger)(ms / 1000 * kDeckPPS); return i >= 0 && i < (NSInteger)self.peaks.count ? self.peaks[i].doubleValue : -1; }
- (double)effOut { return self.outMs > 0 ? self.outMs : self.durationMs; }
- (double)zoomMs { return kDeckZoomMs * (self.rate > 0 ? self.rate : 1); }   // 12 s de tiempo real: con dos canciones igualadas los golpes se ven a la misma distancia
- (double)shownPos { return _scrub ? _dragMs : self.posMs; }
- (void)drawRect:(NSRect)dirty {
    [self drawDeck];
    NSColor *c = self.color ?: BCLitYellow();
    NSDictionary *(^font)(CGFloat, NSColor *) = ^NSDictionary *(CGFloat sz, NSColor *col) { return @{NSFontAttributeName: [NSFont systemFontOfSize:sz weight:NSFontWeightHeavy], NSForegroundColorAttributeName: col}; };
    if (self.selected) {   // plato elegido: marco grueso de su color y etiqueta arriba a la izquierda
        [c setStroke]; NSBezierPath *b = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1.5, 1.5) xRadius:6 yRadius:6]; b.lineWidth = 3; [b stroke];
        NSString *t = [NSString stringWithFormat:BCTr(@"▶ PLATO %@ · ELEGIDO"), self.letter ?: @""]; NSDictionary *at = font(11, NSColor.blackColor);
        NSSize ts = [t sizeWithAttributes:at]; NSRect pill = NSMakeRect(6, NSMaxY(self.bounds) - ts.height - 9, ts.width + 14, ts.height + 4);
        if (self.isFlipped) pill.origin.y = 5;
        [c setFill]; [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:4 yRadius:4] fill];
        [t drawAtPoint:NSMakePoint(pill.origin.x + 7, pill.origin.y + 2) withAttributes:at];
    }
    if (self.dropState) {   // arrastrando una canción encima
        BOOL ok = self.dropState == 1; NSColor *k = ok ? c : NSColor.systemRedColor;
        [[k colorWithAlphaComponent:.22] setFill]; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill];
        [k setStroke]; NSBezierPath *b = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 2, 2) xRadius:6 yRadius:6]; b.lineWidth = 4; CGFloat dash[] = {10, 6}; [b setLineDash:dash count:2 phase:0]; [b stroke];
        NSString *t = ok ? [NSString stringWithFormat:BCTr(@"Suelta para cargar en el plato %@"), self.letter ?: @""] : [NSString stringWithFormat:BCTr(@"Plato %@ sonando: dale a STOP o pausa para cargar"), self.letter ?: @""];
        NSDictionary *at = font(16, NSColor.whiteColor); NSSize ts = [t sizeWithAttributes:at];
        [t drawAtPoint:NSMakePoint(NSMidX(self.bounds) - ts.width / 2, NSMidY(self.bounds) - ts.height / 2) withAttributes:at];
    }
}
- (void)drawDeck {
    NSColor *c = self.color ?: BCLitYellow();
    NSRect z = [self zoomRect], o = [self overRect];
    for (NSValue *v in @[[NSValue valueWithRect:z], [NSValue valueWithRect:o]]) {
        [[NSColor colorWithSRGBRed:.025 green:.028 blue:.035 alpha:1] setFill]; [[NSBezierPath bezierPathWithRoundedRect:v.rectValue xRadius:5 yRadius:5] fill];
    }
    double pos = [self shownPos], inMs = self.inMs, outMs = [self effOut];
    if (!self.peaks.count || self.durationMs <= 0) {
        NSDictionary *a = @{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:.35], NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightMedium]};
        [(self.loading ? BCTr(@"Leyendo la onda…") : BCTr(@"Sin canción: añade música a la lista y pulsa PLAY")) drawAtPoint:NSMakePoint(12, NSMidY(z) - 7) withAttributes:a];
        return;
    }
    // --- Zoom en vivo: la onda pasa bajo el cabezal fijo (centro), 12 s a la vista.
    [NSGraphicsContext saveGraphicsState]; [[NSBezierPath bezierPathWithRoundedRect:z xRadius:5 yRadius:5] addClip];
    CGFloat cx = floor(z.size.width * .5), mid = NSMidY(z), half = z.size.height / 2 - 3;
    double zoomMs = [self zoomMs], msPerPx = zoomMs / z.size.width;
    // Rejilla de golpes: una línea por golpe, más fuerte cada compás de 4.
    if (self.bpm > 40) {
        NSArray *g = self.beats.count > 1 ? self.beats : nil; long k0 = (long)floor(BCBeatCoord(g, self.bpm, self.beatMs, pos - zoomMs / 2));
        for (long k = k0; ; k++) {
            double t = BCBeatMs(g, self.bpm, self.beatMs, k); if (t > pos + zoomMs / 2) break; if (t < 0) continue;
            CGFloat x = cx + (t - pos) / msPerPx; BOOL bar = ((k % 4) + 4) % 4 == 0;
            [[NSColor colorWithWhite:1 alpha:bar ? .30 : .11] setFill]; NSRectFill(NSMakeRect(x, z.origin.y + (bar ? 0 : 6), bar ? 1.5 : 1, z.size.height - (bar ? 0 : 12)));
        }
    }
    for (CGFloat x = 0; x < z.size.width; x += 2) {
        double t = pos + (x - cx) * msPerPx; if (t < 0 || t > self.durationMs) continue;
        double pk = 0; for (double tt = t; tt < t + 2 * msPerPx; tt += 1000 / kDeckPPS) pk = MAX(pk, [self peakAt:tt]);
        BOOL inside = t >= inMs && t <= outMs, played = t < pos;
        NSColor *col = inside ? c : [NSColor colorWithWhite:.4 alpha:1];
        col = [col colorWithAlphaComponent:played ? .38 : .95];
        CGFloat h = MAX(1, pk * half);
        [col setFill]; NSRectFill(NSMakeRect(x, mid - h, 1.6, 2 * h));
        [[col colorWithAlphaComponent:played ? .2 : .55] setFill]; NSRectFill(NSMakeRect(x, mid - h * .45, 1.6, h * .9));   // núcleo más claro
    }
    // Marcas de segundo.
    NSDictionary *ta = @{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:.35], NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:8.5 weight:NSFontWeightMedium]};
    for (double t = ceil((pos - zoomMs / 2) / 1000) * 1000; t < pos + zoomMs / 2; t += 1000) {
        if (t < 0) continue; CGFloat x = cx + (t - pos) / msPerPx;
        [[NSColor colorWithWhite:1 alpha:fmod(t, 5000) < 1 ? .22 : .08] setFill]; NSRectFill(NSMakeRect(x, z.origin.y, 1, 5));
        if (fmod(t, 5000) < 1) [sbTime(t) drawAtPoint:NSMakePoint(x + 2, z.origin.y + 1) withAttributes:ta];
    }
    // Entrada (verde) y salida (roja) en el zoom.
    NSArray *mk = @[@[@(inMs), BCLitGreen(), @"IN"], @[@(outMs), BCLitRed(), @"OUT"]];
    for (NSArray *m in mk) {
        if ([m[2] isEqual:@"IN"] && inMs <= 0) continue;
        if ([m[2] isEqual:@"OUT"] && self.outMs <= 0) continue;
        CGFloat x = cx + ([m[0] doubleValue] - pos) / msPerPx; if (x < -20 || x > z.size.width + 20) continue;
        [(NSColor *)m[1] setFill]; NSRectFill(NSMakeRect(x - 1, z.origin.y, 2, z.size.height));
        NSDictionary *la = @{NSForegroundColorAttributeName: NSColor.blackColor, NSFontAttributeName: BCLitFont(9)};
        NSRect tag = NSMakeRect([m[2] isEqual:@"IN"] ? x : x - 24, NSMaxY(z) - 13, 24, 12);
        [[NSBezierPath bezierPathWithRoundedRect:tag xRadius:2 yRadius:2] fill]; [m[2] drawAtPoint:NSMakePoint(tag.origin.x + 3, tag.origin.y) withAttributes:la];
    }
    // Bucle activo: franja del color de la lista.
    if (self.loopOut > self.loopIn) {
        CGFloat x0 = cx + (self.loopIn - pos) / msPerPx, x1 = cx + (self.loopOut - pos) / msPerPx;
        [[c colorWithAlphaComponent:.18] setFill]; NSRectFillUsingOperation(NSMakeRect(x0, z.origin.y, x1 - x0, z.size.height), NSCompositingOperationSourceOver);
        [c setFill]; NSRectFill(NSMakeRect(x0, z.origin.y, 2, z.size.height)); NSRectFill(NSMakeRect(x1 - 2, z.origin.y, 2, z.size.height));
        NSDictionary *la = @{NSForegroundColorAttributeName: NSColor.blackColor, NSFontAttributeName: BCLitFont(9)};
        NSRect tag = NSMakeRect(x0, NSMaxY(z) - 13, 34, 12); [[NSBezierPath bezierPathWithRoundedRect:tag xRadius:2 yRadius:2] fill]; [@"LOOP" drawAtPoint:NSMakePoint(x0 + 3, tag.origin.y) withAttributes:la];
    }
    // Hot cues (números de color) y punto CUE (blanco).
    for (NSInteger h = 0; h < (NSInteger)self.hot.count; h++) {
        if (![self.hot[h] isKindOfClass:NSNumber.class]) continue;
        CGFloat x = cx + ([self.hot[h] doubleValue] - pos) / msPerPx; if (x < -20 || x > z.size.width + 20) continue;
        NSColor *hc = sbHotColor(h); [hc setFill]; NSRectFill(NSMakeRect(x - 1, z.origin.y, 2, z.size.height));
        NSRect tag = NSMakeRect(x, z.origin.y + 8, 13, 13); [[NSBezierPath bezierPathWithRoundedRect:tag xRadius:2 yRadius:2] fill];
        [[NSString stringWithFormat:@"%ld", (long)h + 1] drawAtPoint:NSMakePoint(x + 3, tag.origin.y) withAttributes:@{NSForegroundColorAttributeName: NSColor.blackColor, NSFontAttributeName: BCLitFont(10)}];
    }
    if (self.cueMs >= 0) {
        CGFloat x = cx + (self.cueMs - pos) / msPerPx;
        if (x > -10 && x < z.size.width + 10) {
            [[NSColor colorWithWhite:1 alpha:.85] setFill]; NSRectFill(NSMakeRect(x - .5, z.origin.y, 1, z.size.height));
            NSBezierPath *t = [NSBezierPath bezierPath]; [t moveToPoint:NSMakePoint(x - 6, NSMaxY(z))]; [t lineToPoint:NSMakePoint(x + 6, NSMaxY(z))]; [t lineToPoint:NSMakePoint(x, NSMaxY(z) - 8)]; [t closePath];
            [BCLitAmber() setFill]; [t fill];
        }
    }
    // Cabezal.
    [NSColor.whiteColor setFill]; NSRectFill(NSMakeRect(cx - 1, z.origin.y, 2, z.size.height));
    NSBezierPath *tri = [NSBezierPath bezierPath]; [tri moveToPoint:NSMakePoint(cx - 6, z.origin.y)]; [tri lineToPoint:NSMakePoint(cx + 6, z.origin.y)]; [tri lineToPoint:NSMakePoint(cx, z.origin.y + 7)]; [tri closePath]; [tri fill];
    [NSGraphicsContext restoreGraphicsState];
    // --- Vista completa: toda la canción, parte ya sonada en color, fuera del trozo oscurecida.
    NSInteger n = self.peaks.count; CGFloat omid = NSMidY(o), oh = o.size.height / 2 - 2;
    for (CGFloat x = 0; x < o.size.width; x += 1) {
        NSInteger a = (NSInteger)(x / o.size.width * n), b = MAX(a + 1, (NSInteger)((x + 1) / o.size.width * n));
        double pk = 0; for (NSInteger i = a; i < b && i < n; i++) pk = MAX(pk, self.peaks[i].doubleValue);
        double t = x / o.size.width * self.durationMs;
        BOOL inside = t >= inMs && t <= outMs, played = t <= pos;
        NSColor *col = played ? c : [c blendedColorWithFraction:.55 ofColor:[NSColor colorWithWhite:.55 alpha:1]];
        if (!inside) col = [NSColor colorWithWhite:.22 alpha:1];
        [col setFill]; CGFloat h = MAX(.5, pk * oh); NSRectFill(NSMakeRect(o.origin.x + x, omid - h, 1, 2 * h));
    }
    CGFloat (^ox)(double) = ^CGFloat(double ms) { return o.origin.x + ms / self.durationMs * o.size.width; };
    if (inMs > 0) { [BCLitGreen() setFill]; NSRectFill(NSMakeRect(ox(inMs) - 1, o.origin.y, 2, o.size.height)); NSRectFill(NSMakeRect(ox(inMs) - 1, o.origin.y, 7, 4)); }
    if (self.outMs > 0) { [BCLitRed() setFill]; NSRectFill(NSMakeRect(ox(outMs) - 1, o.origin.y, 2, o.size.height)); NSRectFill(NSMakeRect(ox(outMs) - 6, o.origin.y, 7, 4)); }
    for (NSInteger h = 0; h < (NSInteger)self.hot.count; h++) if ([self.hot[h] isKindOfClass:NSNumber.class]) { [sbHotColor(h) setFill]; NSRectFill(NSMakeRect(ox([self.hot[h] doubleValue]) - 1, o.origin.y, 2, 6)); }
    if (self.cueMs >= 0) { [BCLitAmber() setFill]; NSRectFill(NSMakeRect(ox(self.cueMs) - 1, NSMaxY(o) - 6, 3, 6)); }
    if (self.loopOut > self.loopIn) { [[c colorWithAlphaComponent:.35] setFill]; NSRectFillUsingOperation(NSMakeRect(ox(self.loopIn), o.origin.y, MAX(2, ox(self.loopOut) - ox(self.loopIn)), o.size.height), NSCompositingOperationSourceOver); }
    [NSColor.whiteColor setFill]; NSRectFill(NSMakeRect(ox(pos) - 1, o.origin.y - 1, 2, o.size.height + 2));
}
- (double)msAtOverview:(NSPoint)p { NSRect o = [self overRect]; return MAX(0, MIN(1, (p.x - o.origin.x) / o.size.width)) * self.durationMs; }
- (void)mouseDown:(NSEvent *)e {
    if (self.durationMs <= 0) return;
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; NSRect o = [self overRect];
    _drag = 0; _scrub = NO;
    // Con el plato sonando la onda NO salta (un toque sin querer movería la canción al aire). ⌥clic sí salta.
    _locked = self.onAir && !(e.modifierFlags & NSEventModifierFlagOption);
    if (p.y >= o.origin.y - 2) {   // vista completa: arrastrar marcas o saltar
        CGFloat xi = o.origin.x + self.inMs / self.durationMs * o.size.width, xo = o.origin.x + [self effOut] / self.durationMs * o.size.width;
        if (self.inMs > 0 && fabs(p.x - xi) < 7) _drag = 1;
        else if (self.outMs > 0 && fabs(p.x - xo) < 7) _drag = 2;
        else if (_locked) { if (self.lockedHint) self.lockedHint(); }
        else { _drag = 3; _scrub = YES; _dragMs = [self msAtOverview:p]; }
    } else { _drag = 4; _scrub = YES; _dragMs = self.posMs; }   // zoom: arrastrar para moverse por la canción
    self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (_drag == 1) { self.inMs = MIN([self msAtOverview:p], [self effOut] - 500); if (self.marks) self.marks(self.inMs, self.outMs); }
    else if (_drag == 2) { double ms = MAX([self msAtOverview:p], self.inMs + 500); self.outMs = ms >= self.durationMs - 50 ? 0 : ms; if (self.marks) self.marks(self.inMs, self.outMs); }
    else if (_drag == 3) _dragMs = [self msAtOverview:p];
    else if (_drag == 4) _dragMs = MAX(0, MIN(self.durationMs, _dragMs - e.deltaX * [self zoomMs] / [self zoomRect].size.width));
    self.needsDisplay = YES;
}
- (void)mouseUp:(NSEvent *)e {
    if (_scrub && self.seek && !_locked) { self.posMs = _dragMs; self.seek(_dragMs); }
    else if (_scrub && _locked && fabs(_dragMs - self.posMs) > 200 && self.lockedHint) self.lockedHint();   // solo se miró: vuelve a donde suena
    _scrub = NO; _locked = NO; _drag = 0; self.needsDisplay = YES;
}
@end

#pragma mark - Tecla que actúa al pulsar y al soltar (CUE)

@interface BCSBHoldKey : BCLitButton
@property (nonatomic, copy) void (^down)(NSEventModifierFlags mods);
@property (nonatomic, copy) void (^up)(void);
@end
@implementation BCSBHoldKey
- (void)mouseDown:(NSEvent *)e {
    self.cell.highlighted = YES; self.needsDisplay = YES;
    if (self.down) self.down(e.modifierFlags);
    while (YES) { NSEvent *ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged]; if (!ev || ev.type == NSEventTypeLeftMouseUp) break; }
    self.cell.highlighted = NO; self.needsDisplay = YES;
    if (self.up) self.up();
}
@end

#pragma mark - Vista de forma de onda con entrada y salida

@interface BCSBWave : NSView
@property (nonatomic, copy) NSArray<NSNumber *> *peaks;     // 0–1
@property (nonatomic) double durationMs, inMs, outMs;       // outMs 0 = hasta el final
@property (nonatomic) double playheadMs;                    // −1 sin cabezal
@property (nonatomic, strong) NSColor *tint;
@property (nonatomic, copy) void (^changed)(void);
@property (nonatomic, copy) void (^seek)(double ms);        // clic lejos de las marcas: escuchar desde ahí
@property (nonatomic, copy) void (^key)(NSString *chars);    // espacio, I, O, flechas
@end
@implementation BCSBWave { int _drag; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)keyDown:(NSEvent *)e {
    NSString *c = e.charactersIgnoringModifiers.lowercaseString;
    if (e.keyCode == 123) c = @"←"; else if (e.keyCode == 124) c = @"→";
    if (self.key && c.length) self.key(c); else [super keyDown:e];
}
- (BOOL)isFlipped { return YES; }
- (double)xToMs:(CGFloat)x { return MAX(0, MIN(1, x / self.bounds.size.width)) * self.durationMs; }
- (CGFloat)msToX:(double)ms { return self.durationMs > 0 ? ms / self.durationMs * self.bounds.size.width : 0; }
- (void)drawRect:(NSRect)r {
    NSRect b = self.bounds;
    [[NSColor colorWithWhite:.06 alpha:1] setFill]; [[NSBezierPath bezierPathWithRoundedRect:b xRadius:6 yRadius:6] fill];
    double outMs = self.outMs > 0 ? self.outMs : self.durationMs;
    CGFloat xi = [self msToX:self.inMs], xo = [self msToX:outMs];
    [[self.tint colorWithAlphaComponent:.16] setFill]; NSRectFill(NSMakeRect(xi, 0, MAX(0, xo - xi), b.size.height));
    NSUInteger n = self.peaks.count; CGFloat mid = b.size.height / 2;
    if (n) {
        CGFloat w = b.size.width / n;
        for (NSUInteger i = 0; i < n; i++) {
            CGFloat x = i * w, h = MAX(1, self.peaks[i].doubleValue * (b.size.height - 8));
            BOOL inside = x >= xi && x <= xo;
            [(inside ? self.tint : [NSColor colorWithWhite:.35 alpha:1]) setFill];
            NSRectFill(NSMakeRect(x, mid - h / 2, MAX(1, w - .5), h));
        }
    } else {
        NSDictionary *a = @{NSForegroundColorAttributeName: NSColor.secondaryLabelColor, NSFontAttributeName: [NSFont systemFontOfSize:12]};
        [BCTr(@"Leyendo la forma de onda…") drawAtPoint:NSMakePoint(12, mid - 8) withAttributes:a];
    }
    for (NSNumber *x in @[@(xi), @(xo)]) {
        [NSColor.whiteColor setFill]; NSRectFill(NSMakeRect(x.doubleValue - 1, 0, 2, b.size.height));
        NSBezierPath *grip = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x.doubleValue - 6, 0, 12, 14) xRadius:3 yRadius:3]; [grip fill];
    }
    // Regla de tiempos abajo.
    if (self.durationMs > 0) {
        double step = 1000; while (self.durationMs / step > b.size.width / 60) step *= (step == 1000 || step == 10000 || step == 60000) ? 5 : 2;
        NSDictionary *ta = @{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:.4], NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium]};
        for (double t = step; t < self.durationMs; t += step) {
            CGFloat x = [self msToX:t]; [[NSColor colorWithWhite:1 alpha:.18] setFill]; NSRectFill(NSMakeRect(x, b.size.height - 6, 1, 6));
            [sbTime(t) drawAtPoint:NSMakePoint(x + 2, b.size.height - 15) withAttributes:ta];
        }
    }
    if (self.playheadMs >= 0) {
        CGFloat x = [self msToX:self.playheadMs];
        [BCLitYellow() setFill]; NSRectFill(NSMakeRect(x - 1, 0, 2, b.size.height));
        NSBezierPath *tri = [NSBezierPath bezierPath]; [tri moveToPoint:NSMakePoint(x - 6, 0)]; [tri lineToPoint:NSMakePoint(x + 6, 0)]; [tri lineToPoint:NSMakePoint(x, 8)]; [tri closePath]; [tri fill];
    }
    if (self.window.firstResponder == self) {
        NSBezierPath *fr = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:6 yRadius:6]; fr.lineWidth = 1.5;
        [[BCLitYellow() colorWithAlphaComponent:.45] setStroke]; [fr stroke];
    }
}
- (void)mouseDown:(NSEvent *)e {
    [self.window makeFirstResponder:self];
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    double outMs = self.outMs > 0 ? self.outMs : self.durationMs;
    CGFloat di = fabs(p.x - [self msToX:self.inMs]), dout = fabs(p.x - [self msToX:outMs]);
    if (MIN(di, dout) > 9 && self.durationMs > 0) { _drag = 0; if (self.seek) self.seek([self xToMs:p.x]); return; }
    _drag = di <= dout ? 1 : 2; [self mouseDragged:e];
}
- (void)mouseDragged:(NSEvent *)e {
    if (self.durationMs <= 0 || !_drag) return;
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; double ms = [self xToMs:p.x];
    double outMs = self.outMs > 0 ? self.outMs : self.durationMs;
    if (_drag == 1) self.inMs = MIN(ms, outMs - 100);
    else { double o = MAX(ms, self.inMs + 100); self.outMs = o >= self.durationMs - 30 ? 0 : o; }
    self.needsDisplay = YES; if (self.changed) self.changed();
}
@end

#pragma mark - Botón de vidrio

@class BCSoundboard;
@interface BCSBPad : NSView
@property (nonatomic, weak) BCSoundboard *board;
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) NSDictionary *pad;
@property (nonatomic) BOOL playing; @property (nonatomic) double progress; @property (nonatomic, copy) NSString *timeText;
@property (nonatomic) double pulse;
@property (nonatomic) BOOL hot;
@property (nonatomic) BOOL cueOn;      // sonando en la escucha previa
@property (nonatomic) BOOL pflMode;    // la botonera está en modo previa
@property (nonatomic) BOOL pressed;
@end

@interface BCSoundboard ()
- (void)padClicked:(BCSBPad *)pad;
- (void)padMenu:(BCSBPad *)pad event:(NSEvent *)e;
- (void)pad:(BCSBPad *)pad droppedFile:(NSString *)path;
- (BOOL)isEditing;
- (void)padEdit:(BCSBPad *)pad;
@end

@implementation BCSBPad
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) { self.wantsLayer = YES; [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]]; }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)drawRect:(NSRect)dirty {
    NSRect b = NSInsetRect(self.bounds, 3, 3);
    NSString *file = self.pad[@"file"]; BOOL empty = !file.length;
    NSColor *c = sbHex(self.pad[@"color"], BCLitBlue());
    BOOL small = b.size.height < 80;
    if (empty) {   // tecla sin asignar: apagada del todo
        NSRect cap = BCLitKeyDraw(b, [NSColor colorWithWhite:.45 alpha:1], 0, NO, YES);
        if (self.hot) { NSBezierPath *hp = [NSBezierPath bezierPathWithRoundedRect:cap xRadius:6 yRadius:6]; hp.lineWidth = 2; [BCLitYellow() setStroke]; [hp stroke]; }
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter;
        NSDictionary *a = @{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:self.hot ? .7 : .22], NSFontAttributeName: BCLitFont(small ? 10 : 11), NSParagraphStyleAttributeName: ps};
        NSString *hint = small ? @"＋" : BCTr(@"＋\nARRASTRA\nUN SONIDO");
        CGFloat hh = small ? 14 : 44;
        [hint drawInRect:NSMakeRect(cap.origin.x, NSMidY(cap) - hh / 2, cap.size.width, hh) withAttributes:a];
        NSDictionary *ka = @{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:.25], NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium]};
        [[NSString stringWithFormat:@"%ld", (long)self.index + 1] drawAtPoint:NSMakePoint(cap.origin.x + 5, cap.origin.y + 3) withAttributes:ka];
        return;
    }
    // Asignada: a media luz en reposo (como un switcher), encendida del todo al sonar.
    CGFloat lit = self.playing ? .86 + .14 * self.pulse : (self.cueOn ? .55 : .30);
    NSRect cap = BCLitKeyDraw(b, c, lit, self.pressed, YES);
    if (self.playing && self.progress > 0) {   // barra de progreso dentro de la tapa
        NSRect bar = NSMakeRect(cap.origin.x + 4, NSMaxY(cap) - 6, (cap.size.width - 8), 3);
        [[NSColor colorWithWhite:0 alpha:.35] setFill]; [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1.5 yRadius:1.5] fill];
        bar.size.width *= MIN(1, self.progress);
        [[NSColor colorWithWhite:lit > .5 ? 0 : 1 alpha:.75] setFill]; [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1.5 yRadius:1.5] fill];
    }
    if (self.cueOn || self.pflMode) {   // escucha previa: aro ámbar (continuo sonando, discontinuo en modo previa)
        NSBezierPath *cb = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, -1, -1) xRadius:9 yRadius:9];
        cb.lineWidth = self.cueOn ? 2.5 : 1.2;
        if (!self.cueOn) { CGFloat d[] = {5, 4}; [cb setLineDash:d count:2 phase:0]; }
        [[BCLitAmber() colorWithAlphaComponent:self.cueOn ? 1 : .7] setStroke]; [cb stroke];
    }
    NSString *name = [self.pad[@"name"] length] ? self.pad[@"name"] : file.lastPathComponent.stringByDeletingPathExtension;
    CGFloat fs = MAX(10, MIN(15, MIN(cap.size.height * .16, cap.size.width * .11)));
    NSRect labelBox = NSInsetRect(cap, 0, small ? 6 : 12);
    BCLitKeyLabel(labelBox, name.uppercaseString, c, lit, fs, YES);
    BOOL darkInk = lit > .5 && ({ NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace]; (.2126 * s.redComponent + .7152 * s.greenComponent + .0722 * s.blueComponent) > .45; });
    NSColor *ink = darkInk ? [NSColor colorWithWhite:0 alpha:.7] : [NSColor colorWithWhite:1 alpha:.6];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter; ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableArray *tags = [NSMutableArray array];
    if ([self.pad[@"loop"] boolValue]) [tags addObject:@"∞"];
    if ([self.pad[@"in"] doubleValue] > 0 || [self.pad[@"out"] doubleValue] > 0) [tags addObject:@"✂︎"];
    if (self.cueOn) [tags insertObject:@"🎧" atIndex:0];
    NSString *sub = self.playing && self.timeText.length ? self.timeText : [tags componentsJoinedByString:@"  "];
    NSDictionary *sa = @{NSForegroundColorAttributeName: ink, NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:small ? 9 : 10.5 weight:NSFontWeightBold], NSParagraphStyleAttributeName: ps};
    [sub drawInRect:NSMakeRect(cap.origin.x + 4, NSMaxY(cap) - (small ? 17 : 21), cap.size.width - 8, 14) withAttributes:sa];
    NSDictionary *ka = @{NSForegroundColorAttributeName: ink, NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightBold]};
    [[NSString stringWithFormat:@"%ld", (long)self.index + 1] drawAtPoint:NSMakePoint(cap.origin.x + 5, cap.origin.y + 3) withAttributes:ka];
    if (self.board && [self.board isEditing]) {   // modo edición: lápiz en la esquina
        NSDictionary *ea = @{NSForegroundColorAttributeName: BCLitYellow(), NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightBold]};
        [@"✎" drawAtPoint:NSMakePoint(NSMaxX(cap) - 15, cap.origin.y + 2) withAttributes:ea];
    }
}
- (void)setPlaying:(BOOL)p {
    if (_playing == p) return; _playing = p; self.needsDisplay = YES;
}
- (void)mouseDown:(NSEvent *)e {
    if (e.modifierFlags & NSEventModifierFlagControl) { [self.board padMenu:self event:e]; return; }
    if ((e.modifierFlags & NSEventModifierFlagOption) || self.board.isEditing) { [self.board padEdit:self]; return; }
    self.pressed = YES; self.needsDisplay = YES;
    [self.board padClicked:self];
}
- (void)mouseUp:(NSEvent *)e { if (self.pressed) { self.pressed = NO; self.needsDisplay = YES; } }
- (void)rightMouseDown:(NSEvent *)e { [self.board padMenu:self event:e]; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { self.hot = YES; self.needsDisplay = YES; return NSDragOperationCopy; }
- (void)draggingExited:(id<NSDraggingInfo>)info { self.hot = NO; self.needsDisplay = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    self.hot = NO; self.needsDisplay = YES;
    NSURL *u = [[info.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}] firstObject];
    if (!u) return NO; [self.board pad:self droppedFile:u.path]; return YES;
}
@end

#pragma mark - Pestaña de vidrio

@interface BCSBTab : NSButton
@property (nonatomic, strong) NSColor *tint; @property (nonatomic) BOOL selectedTab; @property (nonatomic) BOOL active;
@property (nonatomic, copy) void (^onRight)(NSEvent *e);
@end
@implementation BCSBTab
- (void)drawRect:(NSRect)dirty {
    NSRect b = NSInsetRect(self.bounds, 2, 3);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:b.size.height / 2 yRadius:b.size.height / 2];
    NSColor *c = self.tint ?: NSColor.systemBlueColor;
    [[c blendedColorWithFraction:self.selectedTab ? .25 : .78 ofColor:NSColor.blackColor] setFill]; [p fill];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:self.selectedTab ? .28 : .1] endingColor:[NSColor colorWithWhite:1 alpha:0]] drawInBezierPath:p angle:-90];
    p.lineWidth = self.selectedTab ? 1.6 : 1; [[c colorWithAlphaComponent:self.selectedTab ? 1 : .5] setStroke]; [p stroke];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter;
    NSString *t = self.active ? [@"● " stringByAppendingString:self.title] : self.title;
    [t drawInRect:NSMakeRect(b.origin.x + 6, NSMidY(b) - 9, b.size.width - 12, 18) withAttributes:@{NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:self.selectedTab ? 1 : .7], NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold], NSParagraphStyleAttributeName: ps}];
}
- (void)rightMouseDown:(NSEvent *)e { if (self.onRight) self.onRight(e); }
@end

#pragma mark - Vista con fondo de cristal oscuro

@interface BCSBFlip : NSView @end
@implementation BCSBFlip
- (BOOL)isFlipped { return YES; }
@end
// Fila de un plato que acepta canciones arrastradas (desde las listas o desde el Finder).
@interface BCSBDeckRow : BCSBFlip
@property (nonatomic, copy) NSDragOperation (^enter)(id<NSDraggingInfo> info);
@property (nonatomic, copy) BOOL (^drop)(id<NSDraggingInfo> info);
@property (nonatomic, copy) void (^exit)(void);
@end

// Navegador (en el sitio de la botonera): busca en TODAS las listas o en una carpeta del disco; se arrastra a un plato
// o a una lista, o doble clic para cargar en el plato elegido.
@interface BCSBBrowser : BCSBFlip <NSTableViewDataSource, NSTableViewDelegate>
@property (nonatomic, copy) NSArray<NSDictionary *> *(^allLists)(void);     // [{path, where}]
@property (nonatomic, copy) NSDictionary *(^meta)(NSString *path);
@property (nonatomic, copy) double (^bpm)(NSString *path);
@property (nonatomic, copy) void (^load)(NSString *path);
@property (nonatomic, copy) void (^folderChanged)(NSString *dir);
@property (nonatomic, copy) NSString *folder;
@property (nonatomic, strong) NSSearchField *search; @property (nonatomic, strong) NSSegmentedControl *mode; @property (nonatomic, strong) NSTableView *table;
@property (nonatomic, strong) NSButton *folderBtn; @property (nonatomic, strong) NSTextField *info;
@property (nonatomic, strong) NSArray<NSDictionary *> *rows, *folderItems; @property (nonatomic) BOOL scanning;
- (void)refresh;
@end
@implementation BCSBBrowser
static NSString *sbBrFold(NSString *s) { return [s ?: @"" stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil]; }
- (instancetype)initWithFrame:(NSRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    CGFloat W = f.size.width;
    _mode = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Todas las listas"), BCTr(@"Carpeta")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(modeChanged:)];
    _mode.frame = NSMakeRect(0, 4, 250, 28); _mode.selectedSegment = 0; [self addSubview:_mode];
    _search = [[NSSearchField alloc] initWithFrame:NSMakeRect(260, 4, W - 260 - 170, 28)]; _search.placeholderString = BCTr(@"Buscar título, artista o archivo en todas las listas");
    _search.autoresizingMask = NSViewWidthSizable; _search.target = self; _search.action = @selector(refresh); _search.sendsSearchStringImmediately = YES; [self addSubview:_search];
    _folderBtn = [NSButton buttonWithTitle:BCTr(@"Carpeta…") target:self action:@selector(pickFolder:)]; _folderBtn.frame = NSMakeRect(W - 162, 4, 162, 28); _folderBtn.autoresizingMask = NSViewMinXMargin;
    _folderBtn.toolTip = BCTr(@"Elegir la carpeta del disco en la que buscar"); [self addSubview:_folderBtn];
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 40, W, f.size.height - 64)]; sc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    sc.hasVerticalScroller = YES; sc.drawsBackground = NO;
    _table = [NSTableView new]; _table.rowHeight = 24; _table.dataSource = self; _table.delegate = self; _table.target = self; _table.doubleAction = @selector(dbl:);
    _table.backgroundColor = NSColor.clearColor; _table.style = NSTableViewStyleFullWidth; _table.usesAlternatingRowBackgroundColors = YES;
    for (NSArray *c in @[@[@"t", BCTr(@"TÍTULO"), @260], @[@"a", BCTr(@"ARTISTA"), @150], @[@"w", BCTr(@"LISTA / CARPETA"), @150], @[@"b", @"BPM", @50]]) {
        NSTableColumn *tc = [[NSTableColumn alloc] initWithIdentifier:c[0]]; tc.title = c[1]; tc.width = [c[2] doubleValue];
        tc.headerCell.font = [NSFont systemFontOfSize:9.5 weight:NSFontWeightBold]; tc.headerCell.textColor = NSColor.secondaryLabelColor; [_table addTableColumn:tc];
    }
    [_table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:YES]; [_table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    sc.documentView = _table; [self addSubview:sc];
    _info = [NSTextField labelWithString:@""]; _info.frame = NSMakeRect(2, f.size.height - 20, W - 4, 16); _info.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _info.font = [NSFont systemFontOfSize:11]; _info.textColor = NSColor.secondaryLabelColor; [self addSubview:_info];
    return self;
}
- (BOOL)folderMode { return _mode.selectedSegment == 1; }
- (void)modeChanged:(id)s {
    _search.placeholderString = [self folderMode] ? BCTr(@"Buscar en la carpeta (y sus subcarpetas)") : BCTr(@"Buscar título, artista o archivo en todas las listas");
    if ([self folderMode] && !_folderItems) [self scanFolder]; [self refresh];
}
- (void)pickFolder:(id)s {
    NSOpenPanel *o = [NSOpenPanel openPanel]; o.canChooseDirectories = YES; o.canChooseFiles = NO; o.prompt = BCTr(@"Buscar aquí");
    if (_folder) o.directoryURL = [NSURL fileURLWithPath:_folder];
    [o beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK || !o.URL) return;
        self.folder = o.URL.path; if (self.folderChanged) self.folderChanged(self.folder);
        self.mode.selectedSegment = 1; self.folderItems = nil; [self modeChanged:nil];
    }];
}
- (void)setFolder:(NSString *)f { _folder = [f copy]; _folderBtn.title = f.length ? [@"📁 " stringByAppendingString:f.lastPathComponent] : BCTr(@"Carpeta…"); _folderBtn.toolTip = f; }
- (void)scanFolder {
    NSString *dir = _folder; if (!dir.length) { _folderItems = @[]; return; }
    _scanning = YES; _info.stringValue = BCTr(@"Leyendo la carpeta…");
    NSArray *ext = @[@"mp3", @"wav", @"aif", @"aiff", @"m4a", @"aac", @"flac", @"ogg", @"opus", @"caf"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *out = [NSMutableArray array];
        NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:dir] includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
        for (NSURL *u in en) { NSString *p = u.path; if ([p.lastPathComponent hasPrefix:@"._"] || ![ext containsObject:p.pathExtension.lowercaseString]) continue;
            NSString *rel = [p.stringByDeletingLastPathComponent substringFromIndex:MIN(dir.length, p.stringByDeletingLastPathComponent.length)];
            [out addObject:@{@"path": p, @"where": rel.length ? [rel stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]] : dir.lastPathComponent}]; }
        [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [[a[@"path"] lastPathComponent] localizedStandardCompare:[b[@"path"] lastPathComponent]]; }];
        dispatch_async(dispatch_get_main_queue(), ^{ if (![dir isEqual:self.folder]) return; self.folderItems = out; self.scanning = NO; [self refresh]; });
    });
}
- (void)refresh {
    NSArray *src = [self folderMode] ? (_folderItems ?: @[]) : (self.allLists ? self.allLists() : @[]);
    NSArray *words = [[sbBrFold(_search.stringValue) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *it in src) {
        if (words.count) {
            NSDictionary *m = self.meta ? self.meta(it[@"path"]) : nil;
            NSString *hay = sbBrFold([NSString stringWithFormat:@"%@ %@ %@ %@ %@", [it[@"path"] lastPathComponent], m[@"title"] ?: @"", m[@"artist"] ?: @"", m[@"genre"] ?: @"", it[@"where"]]);
            BOOL ok = YES; for (NSString *w in words) if (![hay containsString:w]) { ok = NO; break; }
            if (!ok) continue;
        }
        [rows addObject:it]; if (rows.count >= 3000) break;
    }
    _rows = rows; [_table reloadData];
    _info.stringValue = _scanning ? BCTr(@"Leyendo la carpeta…") : [NSString stringWithFormat:BCTr(@"%lu %@%@ · arrastra a un plato (parado) o a una lista · doble clic: cargar en el plato elegido"),
                        (unsigned long)rows.count, rows.count == 1 ? BCTr(@"canción") : BCTr(@"canciones"), rows.count >= 3000 ? BCTr(@" (las 3.000 primeras: afina la búsqueda)") : @""];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    NSTextField *f = [t makeViewWithIdentifier:c.identifier owner:self];
    if (!f) { f = [NSTextField labelWithString:@""]; f.identifier = c.identifier; f.lineBreakMode = NSLineBreakByTruncatingTail; f.font = [NSFont systemFontOfSize:12.5]; }
    NSDictionary *it = _rows[r]; NSString *p = it[@"path"]; NSDictionary *m = self.meta ? self.meta(p) : nil;
    NSString *id_ = c.identifier;
    if ([id_ isEqual:@"t"]) f.stringValue = [m[@"title"] length] ? m[@"title"] : p.lastPathComponent.stringByDeletingPathExtension;
    else if ([id_ isEqual:@"a"]) f.stringValue = m[@"artist"] ?: @"";
    else if ([id_ isEqual:@"w"]) f.stringValue = it[@"where"] ?: @"";
    else { double b = self.bpm ? self.bpm(p) : 0; f.stringValue = b > 0 ? [NSString stringWithFormat:@"%.0f", b] : @""; }
    f.textColor = [id_ isEqual:@"t"] ? NSColor.labelColor : NSColor.secondaryLabelColor;
    return f;
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)t pasteboardWriterForRow:(NSInteger)row {
    NSString *p = _rows[row][@"path"]; NSPasteboardItem *it = [NSPasteboardItem new];
    [it setString:p forType:@"bc.sb.path"]; [it setString:[NSURL fileURLWithPath:p].absoluteString forType:NSPasteboardTypeFileURL]; return it;
}
- (void)dbl:(id)s { NSInteger r = _table.clickedRow; if (r >= 0 && r < (NSInteger)_rows.count && self.load) self.load(_rows[r][@"path"]); }
@end

@implementation BCSBDeckRow
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return self.enter ? self.enter(info) : NSDragOperationNone; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return self.enter ? self.enter(info) : NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)info { if (self.exit) self.exit(); }
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info { return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { BOOL r = self.drop ? self.drop(info) : NO; if (self.exit) self.exit(); return r; }
- (void)concludeDragOperation:(id<NSDraggingInfo>)info { if (self.exit) self.exit(); }
@end

#pragma mark - Botonera

@interface BCSoundboard () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation BCSoundboard {
    NSMutableDictionary *_data;              // modelo guardado
    NSInteger _tab;
    obs_scene_t *_padScene, *_musicScene, *_cueScene;
    NSMutableDictionary<NSString *, BCSBPlayer *> *_cuePlayers;   // escucha previa: "pestaña:índice", "lista", "editor"
    BOOL _pflMode; NSButton *_pflBtn; NSScrollView *_gridScroll; NSPanel *_routes;
    NSMutableDictionary<NSString *, BCSBPlayer *> *_players;   // botones: "pestaña:índice"
    NSArray<BCSBDeck *> *_decks;             // listas de música A y B
    NSView *_dj; NSMutableDictionary<NSString *, id> *_peakCache; NSMutableSet *_bpmBusy, *_metaBusy, *_listBpmBusy; NSTimer *_listReload;
    BCDJMidi *_djMidi; BCDJMapWindow *_mapWin; id _djKeyMonitor; NSDictionary *_keyIndex;   // mapeo de DJ Caster   // módulo de onda · ondas leídas (o @NO mientras se leen)
    double _duck;                            // ganancia del ducking (lineal)
    NSMutableDictionary<NSString *, NSValue *> *_fxTemplates;   // procesador que se edita por salida (board, listA, listB)
    BOOL _editing; BCLitButton *_editBtn, *_boardFxBtn;
    NSView *_foot; BCLitButton *_padsBtn; NSInteger _selDeck; NSSlider *_xfSlider; BCSBBrowser *_browser; BOOL _browsing;   // pie · ocultar/ver botonera · lista elegida con Tab
    double _djPeakDb, _djRawPeak, _deckDb[2]; BOOL _testMute; BCSBMeter *_deckMeter[2];            // nivel de salida de DJ Caster (para el canal de la mesa) · nivel antes del volumen (pruebas)
    NSTimer *_tick; double _lastTick;
    BOOL _routed;
    // Interfaz
    NSView *_root, *_tabsBar, *_grid; NSMutableArray<BCSBPad *> *_pads; NSMutableArray<BCSBTab *> *_tabButtons;
    NSTextField *_status; NSSlider *_master; NSPopUpButton *_duckPop;
    // Editor
    NSPanel *_editor; NSInteger _editIndex; NSMutableDictionary *_editPad; BCSBWave *_wave; NSTextField *_edName, *_edIn, *_edOut, *_edFile, *_edVolLabel;
    BCColorWell *_edColor; NSSlider *_edVol, *_edFadeIn, *_edFadeOut; NSButton *_edLoop; NSPopUpButton *_edRetrig;
    BCLitButton *_edListen, *_edListenEnd; NSTextField *_edHead;
}

+ (instancetype)shared { static BCSoundboard *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCSoundboard new]; }); return s; }
static __weak NSWindow *sbDJWindow, *sbDJMapWindow;
+ (BOOL)isDJCasterWindow:(NSWindow *)w { return w && (w == sbDJWindow || w == sbDJMapWindow || w.sheetParent == sbDJWindow || w.parentWindow == sbDJWindow); }

- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1320, 1000) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    w.title = @"Boig Caster Pro · DJ Caster"; sbDJWindow = w; w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.titlebarAppearsTransparent = YES; w.backgroundColor = [NSColor colorWithSRGBRed:.035 green:.04 blue:.05 alpha:1];
    w.minSize = NSMakeSize(1120, 820); w.delegate = self; w.releasedWhenClosed = NO; w.frameAutosaveName = @"BoigSoundboard";
    _players = [NSMutableDictionary dictionary]; _cuePlayers = [NSMutableDictionary dictionary]; _duck = 1; _fxTemplates = [NSMutableDictionary dictionary];
    NSMutableArray *decks = [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) { BCSBDeck *d = [BCSBDeck new]; d->idx = i; d->index = -1; [decks addObject:d]; }
    _decks = decks;
    [self load];
    return self;
}

#pragma mark Modelo

- (NSString *)dataPath { return [MREngine.shared.supportDir stringByAppendingPathComponent:@"Botonera.json"]; }
- (NSMutableDictionary *)newTab:(NSString *)name color:(NSString *)color duck:(BOOL)duck {
    NSMutableArray *pads = [NSMutableArray array]; for (NSInteger i = 0; i < kPadsDefault; i++) [pads addObject:[NSMutableDictionary dictionary]];
    return [@{@"name": name, @"color": color, @"duck": @(duck), @"exclusive": @NO, @"size": @(kPadsDefault), @"pads": pads} mutableCopy];
}
- (NSInteger)padCount:(NSInteger)tab { NSInteger n = [self.tabs[tab][@"size"] integerValue]; return n >= 8 ? n : kPadsDefault; }
- (void)load {
    NSData *d = [NSData dataWithContentsOfFile:[self dataPath]];
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
    _data = [j isKindOfClass:NSMutableDictionary.class] ? j : nil;
    if (![_data[@"tabs"] isKindOfClass:NSArray.class] || ![_data[@"tabs"] count]) {
        _data = [@{@"tabs": [@[[self newTab:@"Efectos" color:@"#1E88E5" duck:YES], [self newTab:@"Público" color:@"#43A047" duck:YES],
                               [self newTab:@"Jingles" color:@"#FB8C00" duck:YES], [self newTab:@"Canciones" color:@"#8E24AA" duck:NO]] mutableCopy],
                   @"duckDb": @(-12), @"master": @(0)} mutableCopy];
    }
    for (NSMutableDictionary *t in _data[@"tabs"]) {   // 32 botones por pestaña (o lo que elijas)
        NSMutableArray *pads = t[@"pads"]; if (![pads isKindOfClass:NSMutableArray.class]) { pads = [NSMutableArray array]; t[@"pads"] = pads; }
        if ([t[@"size"] integerValue] < 8) t[@"size"] = @(MAX(kPadsDefault, (NSInteger)pads.count));
        while ((NSInteger)pads.count < [t[@"size"] integerValue]) [pads addObject:[NSMutableDictionary dictionary]];
        if (![_data[@"toggleV"] boolValue]) for (NSMutableDictionary *pd in pads) [pd removeObjectForKey:@"retrig"];   // ahora: pulsar otra vez = parar
    }
    _data[@"toggleV"] = @YES;
    if (![_data[@"routing"] isKindOfClass:NSMutableDictionary.class])
        _data[@"routing"] = [@{@"board": [@{@"buses": @1, @"card": @""} mutableCopy], @"music": [@{@"buses": @1, @"card": @""} mutableCopy],
                               @"cue": [@{@"card": @"", @"afl": @NO, @"vol": @0} mutableCopy]} mutableCopy];
    if (!_data[@"stopFade"]) _data[@"stopFade"] = @600;
    // Dos listas de música independientes (la lista única de antes pasa a ser la A, con su salida).
    NSMutableDictionary *(^newList)(NSString *) = ^NSMutableDictionary *(NSString *n) {
        return [@{@"name": n, @"files": [NSMutableArray array], @"xfade": @4, @"quality": @YES, @"repeat": @NO, @"volume": @0} mutableCopy]; };
    if (![_data[@"playlists"] isKindOfClass:NSMutableArray.class] || [_data[@"playlists"] count] < 2) {
        NSMutableDictionary *old = [_data[@"playlist"] isKindOfClass:NSMutableDictionary.class] ? _data[@"playlist"] : nil;
        if (old && !old[@"name"]) old[@"name"] = @"Lista A";
        _data[@"playlists"] = [@[old ?: newList(@"Lista A"), newList(@"Lista B")] mutableCopy];
        [_data removeObjectForKey:@"playlist"];
    }
    for (NSMutableDictionary *pl in _data[@"playlists"]) if (![pl[@"files"] isKindOfClass:NSMutableArray.class]) pl[@"files"] = [NSMutableArray arrayWithArray:pl[@"files"] ?: @[]];
    // Listas con nombre («cajones»: Baladas, Merengue, Salsa…). playlists[0/1] siguen siendo los platos A y B, con sus
    // ajustes (pitch, fader, AUTOMIX…); cada plato muestra un cajón ("crate"). Sus canciones, nombre y marcas se enlazan
    // en el plato (mismo objeto), así el resto del código y las versiones anteriores siguen leyendo playlists[d].
    if (![_data[@"crates"] isKindOfClass:NSMutableArray.class] || ![_data[@"crates"] count]) {
        NSMutableArray *cr = [NSMutableArray array];
        for (NSInteger d = 0; d < 2; d++) { NSMutableDictionary *pl = _data[@"playlists"][d];
            [cr addObject:[@{@"name": pl[@"name"] ?: (d ? @"Lista B" : @"Lista A"), @"files": pl[@"files"],
                             @"marks": [pl[@"marks"] isKindOfClass:NSDictionary.class] ? [pl[@"marks"] mutableCopy] : [NSMutableDictionary dictionary]} mutableCopy]];
            pl[@"crate"] = @(d); }
        _data[@"crates"] = cr;
    }
    for (NSMutableDictionary *c in _data[@"crates"]) {
        if (![c[@"files"] isKindOfClass:NSMutableArray.class]) c[@"files"] = [NSMutableArray arrayWithArray:c[@"files"] ?: @[]];
        if (![c[@"marks"] isKindOfClass:NSMutableDictionary.class]) c[@"marks"] = [NSMutableDictionary dictionaryWithDictionary:c[@"marks"] ?: @{}];
        if (![c[@"name"] length]) c[@"name"] = @"Lista";
    }
    for (NSInteger d = 0; d < 2; d++) [self linkCrate:d];
    NSMutableDictionary *r = _data[@"routing"];
    if (![r[@"listA"] isKindOfClass:NSMutableDictionary.class]) r[@"listA"] = [r[@"music"] isKindOfClass:NSDictionary.class] ? [r[@"music"] mutableCopy] : [@{@"buses": @1, @"card": @""} mutableCopy];
    if (![r[@"listB"] isKindOfClass:NSMutableDictionary.class]) r[@"listB"] = [@{@"buses": @1, @"card": @""} mutableCopy];
    [r removeObjectForKey:@"music"];
    if (![_data[@"board"] isKindOfClass:NSMutableDictionary.class]) _data[@"board"] = [@{@"quality": @NO} mutableCopy];
}
- (void)save {
    NSData *j = [NSJSONSerialization dataWithJSONObject:_data options:NSJSONWritingPrettyPrinted error:nil];
    [j writeToFile:[self dataPath] atomically:YES];
}
- (NSMutableArray *)tabs { return _data[@"tabs"]; }
- (NSMutableArray *)playlists { return _data[@"playlists"]; }
- (NSMutableDictionary *)plist:(NSInteger)d { return self.playlists[MAX(0, MIN(1, d))]; }
- (NSMutableArray *)crates { return _data[@"crates"]; }
- (NSInteger)crateOf:(NSInteger)d { NSInteger c = [[self plist:d][@"crate"] integerValue]; return c >= 0 && c < (NSInteger)self.crates.count ? c : 0; }
- (void)linkCrate:(NSInteger)d {   // el plato d muestra el cajón elegido: mismas canciones, nombre y marcas (el mismo objeto)
    NSMutableDictionary *pl = [self plist:d], *c = self.crates[[self crateOf:d]];
    pl[@"crate"] = @([self crateOf:d]); pl[@"files"] = c[@"files"]; pl[@"marks"] = c[@"marks"]; pl[@"name"] = c[@"name"];
}
- (NSString *)deckSection:(NSInteger)d { return d ? @"listB" : @"listA"; }
- (NSArray<NSString *> *)filesOf:(NSInteger)d { return [self plist:d][@"files"] ?: @[]; }
- (NSString *)deckLetter:(NSInteger)d { return d ? @"B" : @"A"; }
- (NSColor *)deckColor:(NSInteger)d { return d ? [NSColor colorWithSRGBRed:.10 green:.89 blue:1 alpha:1] : BCLitYellow(); }   // A amarillo Boig · B cian
- (NSMutableDictionary *)marksOf:(NSInteger)d file:(NSString *)f {
    NSMutableDictionary *pl = [self plist:d];
    if (![pl[@"marks"] isKindOfClass:NSMutableDictionary.class]) pl[@"marks"] = [NSMutableDictionary dictionaryWithDictionary:pl[@"marks"] ?: @{}];
    if (!f.length) return nil;
    if (!pl[@"marks"][f] && ![pl[@"files"] containsObject:f])   // canción de otra carpeta: sus marcas (CUE, hot cues…) son las de esa carpeta
        for (NSMutableDictionary *c in self.crates) if ([c[@"files"] containsObject:f] && [c[@"marks"] isKindOfClass:NSMutableDictionary.class]) {
            NSMutableDictionary *m = c[@"marks"][f];
            if (![m isKindOfClass:NSMutableDictionary.class]) { m = [NSMutableDictionary dictionaryWithDictionary:m ?: @{}]; c[@"marks"][f] = m; }
            return m;
        }
    NSMutableDictionary *m = pl[@"marks"][f];
    if (![m isKindOfClass:NSMutableDictionary.class]) { m = [NSMutableDictionary dictionaryWithDictionary:m ?: @{}]; pl[@"marks"][f] = m; }
    return m;
}
- (NSString *)crateNameOfFile:(NSString *)f { for (NSDictionary *c in self.crates) if ([c[@"files"] containsObject:f]) return c[@"name"]; return nil; }
- (double)deckRate:(NSInteger)d {
    BCSBDeck *D = _decks.count > (NSUInteger)d ? _decks[MAX(0, MIN(1, d))] : nil;
    return (1 + ([[self plist:d][@"pitch"] doubleValue] + (D ? D->bend : 0)) / 100) * (1 + (D ? D->syncTrim : 0));   // + el ajuste fino del SYNC enganchado
}
static void sbSeekNow(BCSBPlayer *p, int64_t ms) {   // reproductor de lista: salto inmediato; resto: el de OBS
    if (!p || !p->src) return;
    if (p->list) { calldata_t cd = {0}; calldata_set_int(&cd, "ms", ms); proc_handler_call(obs_source_get_proc_handler(p->src), "seek_ms", &cd); calldata_free(&cd); }
    else obs_source_media_set_time(p->src, ms);
}
- (NSMutableDictionary *)padAt:(NSInteger)tab index:(NSInteger)i {
    NSArray *t = self.tabs; if (tab < 0 || tab >= (NSInteger)t.count) return nil;
    NSArray *pads = t[tab][@"pads"]; return i >= 0 && i < (NSInteger)pads.count ? pads[i] : nil;
}

#pragma mark Motor de audio

- (BOOL)route {
    if (_routed) return YES;
    if (!MREngine.shared.started) return NO;
    _padScene = obs_scene_create_private("Botonera · Botones");
    _musicScene = obs_scene_create_private("Botonera · Música");
    _cueScene = obs_scene_create_private("Botonera · Previa");
    obs_set_output_source(kChPads, obs_scene_get_source(_padScene));
    obs_set_output_source(kChMusic, obs_scene_get_source(_musicScene));
    obs_set_output_source(kChPreview, obs_scene_get_source(_cueScene));
    _routed = YES;
    if (!_tick) {
        _tick = [NSTimer timerWithTimeInterval:1.0 / 40 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
    }
    return YES;
}
- (void)engineWillShutdown {
    [_tick invalidate]; _tick = nil;
    if (!_routed) return;
    for (BCSBPlayer *p in _players.allValues) [self releasePlayer:p];
    [_players removeAllObjects];
    for (BCSBDeck *D in _decks) for (int i = 0; i < 2; i++) { if (D->music[i]) [self releasePlayer:D->music[i]]; D->music[i] = nil; D->playing = NO; }
    for (NSValue *v in _fxTemplates.allValues) obs_source_release(v.pointerValue);
    [_fxTemplates removeAllObjects];
    for (BCSBPlayer *p in _cuePlayers.allValues) [self releasePlayer:p];
    [_cuePlayers removeAllObjects];
    obs_set_output_source(kChPads, NULL); obs_set_output_source(kChMusic, NULL); obs_set_output_source(kChPreview, NULL);
    obs_scene_release(_padScene); obs_scene_release(_musicScene); obs_scene_release(_cueScene); _padScene = _musicScene = _cueScene = NULL; _routed = NO;
    [BCSBCards.shared shutdown];
}
// Enruta un reproductor según las salidas elegidas: mezcla de la mesa, tarjeta directa y escucha previa.
- (NSMutableDictionary *)routing { return _data[@"routing"]; }
- (void)applyRouting:(BCSBPlayer *)p {
    if (!p || !p->src) return;
    for (NSValue *v in p->feeds) [BCSBCards.shared detach:v.pointerValue];
    p->feeds = [NSMutableArray array];
    NSDictionary *cue = self.routing[@"cue"], *sec = self.routing[p->list ? [self deckSection:p->deck] : @"board"];
    NSString *cueCard = [cue[@"card"] isKindOfClass:NSString.class] ? cue[@"card"] : @"";
    BOOL afl = [cue[@"afl"] boolValue];
    if (p->cue) {
        obs_source_set_audio_mixers(p->src, 0);   // nunca al aire
        obs_source_set_monitoring_type(p->src, cueCard.length ? OBS_MONITORING_TYPE_NONE : OBS_MONITORING_TYPE_MONITOR_ONLY);
        if (cueCard.length) { BCSBFeed *f = [BCSBCards.shared attach:p->src toCard:cueCard]; if (f) [p->feeds addObject:[NSValue valueWithPointer:f]]; }
        return;
    }
    obs_source_set_audio_mixers(p->src, [MREngine.shared audibleBuses:(uint32_t)[sec[@"buses"] unsignedIntegerValue] & 0x3f]);
    NSString *card = [sec[@"card"] isKindOfClass:NSString.class] ? sec[@"card"] : @"";
    BOOL soloAfl = afl && !cueCard.length;
    if (self.soloMasterUID.length && ([sec[@"buses"] unsignedIntegerValue] & 1)) {
        // App suelta: el Master ya suena por ese aparato. La tarjeta directa o la escucha AFL por el mismo sonarían dobles.
        NSString *pre = [self.soloMasterUID stringByAppendingString:@"#"];
        if ([card hasPrefix:pre]) card = @"";
        NSString *mon = MREngine.generalSettings[@"monitorDevice"];
        if (soloAfl && (!mon.length || [mon isEqual:@"default"] || [mon isEqual:self.soloMasterUID])) soloAfl = NO;
    }
    obs_source_set_monitoring_type(p->src, soloAfl ? OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT : OBS_MONITORING_TYPE_NONE);
    if (card.length) { BCSBFeed *f = [BCSBCards.shared attach:p->src toCard:card]; if (f) [p->feeds addObject:[NSValue valueWithPointer:f]]; }
    if (afl && cueCard.length) { BCSBFeed *f = [BCSBCards.shared attach:p->src toCard:cueCard]; if (f) [p->feeds addObject:[NSValue valueWithPointer:f]]; }
#ifndef BC_RELEASE
    if (getenv("BC_ROUTE_LOG")) NSLog(@"[ruta] %@ buses=%u tarjeta=%@ escucha=%d tarjetas directas=%lu", p->list ? [self deckSection:p->deck] : @"board",
                                      obs_source_get_audio_mixers(p->src), card.length ? card : @"-", (int)obs_source_get_monitoring_type(p->src), (unsigned long)p->feeds.count);
#endif
}
- (NSArray<BCSBPlayer *> *)allPlayers {
    NSMutableArray *a = [NSMutableArray arrayWithArray:_players.allValues];
    [a addObjectsFromArray:_cuePlayers.allValues];
    for (BCSBDeck *D in _decks) for (int i = 0; i < 2; i++) if (D->music[i]) [a addObject:D->music[i]];
    return a;
}
- (void)rerouteAll { for (BCSBPlayer *p in self.allPlayers) [self applyRouting:p]; for (BCSBDeck *D in _decks) if (D->pflOn) [self applyPFL:D]; }
- (void)releasePlayer:(BCSBPlayer *)p {
    if (!p) return;
    for (NSValue *v in p->feeds) [BCSBCards.shared detach:v.pointerValue];
    p->feeds = nil;
    if (p->src) obs_source_media_stop(p->src);
    if (p->pflFeed) { [BCSBCards.shared detach:p->pflFeed]; p->pflFeed = NULL; }
    if (p->src && p->peak) obs_source_remove_audio_capture_callback(p->src, sbPeakCapture, p->peak);
    free(p->peak); p->peak = NULL;
    if (p->item) { obs_sceneitem_remove(p->item); p->item = NULL; }
    if (p->quality && p->src) obs_source_filter_remove(p->src, p->quality);
    if (p->quality) { obs_source_release(p->quality); p->quality = NULL; }
    if (p->eq && p->src) obs_source_filter_remove(p->src, p->eq);
    if (p->eq) { obs_source_release(p->eq); p->eq = NULL; }
    if (p->djfx && p->src) obs_source_filter_remove(p->src, p->djfx);
    if (p->djfx) { obs_source_release(p->djfx); p->djfx = NULL; }
    if (p->src) { obs_source_release(p->src); p->src = NULL; }
}
- (obs_data_t *)mediaSettings:(NSString *)file loop:(BOOL)loop player:(BCSBPlayer *)p {
    obs_data_t *s = obs_data_create();
    if (p->list) {   // listas: reproductor propio (velocidad en vivo sin cortes, Key Lock, saltos al instante)
        obs_data_set_string(s, "local_file", file.UTF8String);
        obs_data_set_double(s, "speed", p->rate > 0 ? p->rate : 1); obs_data_set_bool(s, "keylock", p->keylock);
        return s;
    }
    obs_data_set_bool(s, "is_local_file", true); obs_data_set_string(s, "local_file", file.UTF8String);
    obs_data_set_bool(s, "looping", loop); obs_data_set_bool(s, "restart_on_activate", false);
    obs_data_set_bool(s, "close_when_inactive", false); obs_data_set_bool(s, "hw_decode", false);
    obs_data_set_bool(s, "clear_on_media_end", true);
    return s;
}
// Prepara (o reutiliza) el reproductor con un archivo y lo deja sonando desde el principio.
- (void)startPlayer:(BCSBPlayer *)p file:(NSString *)file scene:(obs_scene_t *)scene loop:(BOOL)nativeLoop {
    [self startPlayer:p file:file scene:scene loop:nativeLoop from:p->inMs];
}
- (void)startPlayer:(BCSBPlayer *)p file:(NSString *)file scene:(obs_scene_t *)scene loop:(BOOL)nativeLoop from:(int64_t)fromMs {
    obs_data_t *s = [self mediaSettings:file loop:nativeLoop player:p];
    if (!p->src) {
        p->src = obs_source_create_private(p->list ? "boig_deck_player" : "ffmpeg_source", p->key.UTF8String, s);
        obs_source_set_volume(p->src, 0);
        if (!p->cue) { p->peak = calloc(1, sizeof(struct sbPeak)); obs_source_add_audio_capture_callback(p->src, sbPeakCapture, p->peak); }
        [self applyRouting:p];   // Master/buses de la mesa, tarjeta directa y escucha
        p->item = obs_scene_add(scene, p->src);
        if (p->item) obs_sceneitem_set_visible(p->item, true);
    } else {
        obs_source_set_volume(p->src, 0);
        obs_source_update(p->src, s);
    }
    obs_data_release(s);
    p->file = file; p->playing = YES; p->stopping = NO; p->seekTo = MAX(0, fromMs); p->pendingSeek = p->seekTo > 0; p->startedAt = CACurrentMediaTime(); p->seekTries = 0;
    obs_source_media_restart(p->src);
}
#pragma mark Procesado por salida (ecualizador, compresor multibanda, limitador)

- (NSString *)fxSectionFor:(BCSBPlayer *)p { return p->list ? [self deckSection:p->deck] : @"board"; }
- (NSMutableDictionary *)fxStore:(NSString *)sec {
    if ([sec isEqual:@"board"]) return _data[@"board"];
    return [self plist:[sec isEqual:@"listB"] ? 1 : 0];
}
- (NSString *)fxTitle:(NSString *)sec {
    if ([sec isEqual:@"board"]) return BCTr(@"DJ Caster · Procesado de los botones");
    NSInteger d = [sec isEqual:@"listB"]; NSString *n = [self plist:d][@"name"] ?: @"", *l = [self deckLetter:d];
    return [n isEqual:[BCTr(@"Lista ") stringByAppendingString:l]] || !n.length ? [NSString stringWithFormat:BCTr(@"DJ Caster · Procesado de la lista %@"), l]
                                                                      : [NSString stringWithFormat:BCTr(@"DJ Caster · Procesado de la lista %@ (%@)"), l, n];
}
// Ajustes guardados de la salida; por defecto, compresor multibanda + limitador (lo que antes era «Calidad emisión»).
- (obs_data_t *)fxSettings:(NSString *)sec {
    NSString *j = [self fxStore:sec][@"fx"];
    obs_data_t *s = [j isKindOfClass:NSString.class] && j.length ? obs_data_create_from_json(j.UTF8String) : NULL;
    if (!s) { s = obs_data_create(); obs_data_set_bool(s, "eq_on", false); obs_data_set_bool(s, "mbc_on", true); obs_data_set_bool(s, "agc_on", false); obs_data_set_bool(s, "lim_on", true); }
    return s;
}
- (obs_source_t *)fxTemplate:(NSString *)sec {
    NSValue *v = _fxTemplates[sec]; if (v) return v.pointerValue;
    obs_data_t *s = [self fxSettings:sec];
    obs_source_t *f = obs_source_create_private("boig_audio_fx", "Plantilla de procesado", s); obs_data_release(s);
    if (f) _fxTemplates[sec] = [NSValue valueWithPointer:f];
    return f;
}
- (BOOL)fxOn:(NSString *)sec {
    if (![[self fxStore:sec][@"quality"] boolValue]) return NO;
    NSValue *v = _fxTemplates[sec]; return !v || obs_source_enabled(v.pointerValue);   // botón «comparar» de la ventana
}
- (void)applyFx:(BCSBPlayer *)p {
    if (!p || !p->src || p->cue) return;
    NSString *sec = [self fxSectionFor:p]; BOOL on = [self fxOn:sec];
    obs_data_t *s = [self fxSettings:sec];
    if (on && !p->quality) {
        p->quality = obs_source_create_private("boig_audio_fx", "Procesado de la botonera", s);
        if (p->quality) obs_source_filter_add(p->src, p->quality);
    } else if (p->quality) obs_source_reset_settings(p->quality, s);
    obs_data_release(s);
    if (p->quality) obs_source_set_enabled(p->quality, on);
}
- (void)fxChanged:(NSString *)sec {
    obs_source_t *tpl = [self fxTemplate:sec];
    if (tpl) { obs_data_t *s = obs_source_get_settings(tpl); const char *j = obs_data_get_json(s); [self fxStore:sec][@"fx"] = j ? @(j) : @""; obs_data_release(s); }
    [self save];
    for (BCSBPlayer *p in self.allPlayers) if (!p->cue && [[self fxSectionFor:p] isEqual:sec]) [self applyFx:p];
}
- (obs_source_t *)fxLive:(NSString *)sec {
    for (BCSBPlayer *p in self.allPlayers) if (p->playing && !p->cue && p->quality && [[self fxSectionFor:p] isEqual:sec]) return p->quality;
    return [self fxTemplate:sec];
}
- (void)setFx:(NSString *)sec on:(BOOL)on {
    [self fxStore:sec][@"quality"] = @(on); [self save];
    for (BCSBPlayer *p in self.allPlayers) if (!p->cue && [[self fxSectionFor:p] isEqual:sec]) [self applyFx:p];
    [self updateFxButtons];
}
- (void)openFx:(NSString *)sec {
    if (![self route]) { [self say:BCTr(@"La mesa aún está arrancando.")]; return; }
    obs_source_t *tpl = [self fxTemplate:sec]; if (!tpl) { NSBeep(); return; }
    if (![[self fxStore:sec][@"quality"] boolValue]) [self setFx:sec on:YES];
    __weak BCSoundboard *ws = self;
    [BCAudioFXWindow showForFilter:tpl key:[@"botonera-" stringByAppendingString:sec] title:[self fxTitle:sec]
                           changed:^{ [ws fxChanged:sec]; } stats:^obs_source_t *{ return [ws fxLive:sec]; }];
}
- (void)updateFxButtons {
    _boardFxBtn.state = [[self fxStore:@"board"][@"quality"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    for (BCSBDeck *D in _decks) D->fxBtn.state = [[self fxStore:[self deckSection:D->idx]][@"quality"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
}
- (void)fxToggle:(BCLitButton *)b {   // clic: encender/apagar · ⌥clic o clic derecho: abrir el procesador
    NSString *sec = b.identifier;
    if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption) { b.state = 1 - b.state; [self openFx:sec]; return; }
    [self setFx:sec on:b.state == NSControlStateValueOn];
    [self say:b.state == NSControlStateValueOn ? BCTr(@"Procesado encendido (ecualizador, compresor multibanda y limitador). Pulsa ⚙︎ para ajustarlo.") : BCTr(@"Procesado apagado: suena tal cual.")];
}
- (void)fxOpen:(NSButton *)b { [self openFx:b.identifier]; }
- (BOOL)padIsMusic:(NSInteger)tab { return ![self.tabs[tab][@"duck"] boolValue]; }

- (double)stopFadeFor:(NSDictionary *)pad {
    double f = [pad[@"fadeOut"] doubleValue];
    return MAX(120, f > 0 ? f : [_data[@"stopFade"] doubleValue]);
}
// Clic en un botón: si no suena, arranca; si ya suena, se para con fundido (o lo que diga el botón).
- (void)triggerTab:(NSInteger)tab index:(NSInteger)i { [self triggerTab:tab index:i cue:_pflMode]; }
- (void)triggerTab:(NSInteger)tab index:(NSInteger)i cue:(BOOL)cue {
    NSMutableDictionary *pad = [self padAt:tab index:i]; NSString *file = pad[@"file"];
    if (!file.length) return;
    if (![NSFileManager.defaultManager fileExistsAtPath:file]) { [self say:[NSString stringWithFormat:BCTr(@"No encuentro «%@». Vuelve a cargarlo con clic derecho."), file.lastPathComponent]]; return; }
    if (![self route]) { [self say:BCTr(@"La mesa aún está arrancando.")]; return; }
    NSString *key = [NSString stringWithFormat:@"%ld:%ld", (long)tab, (long)i];
    NSMutableDictionary *pool = cue ? _cuePlayers : _players;
    BCSBPlayer *p = pool[key];
    NSString *retrig = cue ? @"stop" : (pad[@"retrig"] ?: @"stop");
    if (p && p->playing && !p->stopping) {
        if ([retrig isEqual:@"stop"]) { [self fadeOut:p ms:[self stopFadeFor:pad]]; return; }
        if ([retrig isEqual:@"ignore"]) return;
    }
    if (!cue && [self.tabs[tab][@"exclusive"] boolValue])   // uno a la vez en esta pestaña
        for (NSString *k in _players) if ([k hasPrefix:[NSString stringWithFormat:@"%ld:", (long)tab]] && ![k isEqual:key] && _players[k]->playing) [self fadeOut:_players[k] ms:[self stopFadeFor:pad]];
    if (!p) { p = [BCSBPlayer new]; p->key = cue ? [BCTr(@"Previa ") stringByAppendingString:key] : key; p->cue = cue; pool[key] = p; }
    p->volDb = [pad[@"vol"] doubleValue]; p->loop = [pad[@"loop"] boolValue];
    p->inMs = (int64_t)[pad[@"in"] doubleValue]; p->outMs = (int64_t)[pad[@"out"] doubleValue]; p->fadeOutMs = [pad[@"fadeOut"] doubleValue];
    p->music = !cue && [self padIsMusic:tab];
    double fin = [pad[@"fadeIn"] doubleValue];
    p->fade = fin > 0 ? 0 : 1; p->fadeTarget = 1; p->fadeStepPerSec = fin > 0 ? 1000.0 / fin : 1000;
    BOOL nativeLoop = p->loop && p->inMs == 0 && p->outMs == 0;
    [self startPlayer:p file:file scene:cue ? _cueScene : _padScene loop:nativeLoop];
    [self applyFx:p];
    if (cue) [self say:[NSString stringWithFormat:BCTr(@"🎧 Previa: «%@» suena solo en tu escucha (%@), no sale al aire."), pad[@"name"] ?: @"", [self cueName]]];
}
// Escucha previa de cualquier archivo (lista de música, editor): no sale al aire.
- (void)cueFile:(NSString *)file key:(NSString *)key from:(double)inMs to:(double)outMs {
    if (![self route] || !file.length) return;
    BCSBPlayer *p = _cuePlayers[key];
    if (p && p->playing && !p->stopping) { [self fadeOut:p ms:250]; return; }
    if (!p) { p = [BCSBPlayer new]; p->key = [BCTr(@"Previa ") stringByAppendingString:key]; p->cue = YES; _cuePlayers[key] = p; }
    p->volDb = 0; p->loop = NO; p->inMs = (int64_t)inMs; p->outMs = (int64_t)outMs; p->fadeOutMs = 0; p->music = NO;
    p->fade = 1; p->fadeTarget = 1; p->fadeStepPerSec = 1000;
    [self startPlayer:p file:file scene:_cueScene loop:NO];
}
- (BOOL)cuePlaying:(NSString *)key { BCSBPlayer *p = _cuePlayers[key]; return p && p->playing && !p->stopping; }
- (NSString *)cueName {
    NSString *k = self.routing[@"cue"][@"card"];
    return [k length] ? ([BCSBCards nameForKey:k] ?: BCTr(@"tarjeta no conectada")) : BCTr(@"auriculares de la mesa");
}
- (void)fadeOut:(BCSBPlayer *)p ms:(double)ms {
    if (!p || !p->playing) return;
    p->stopping = YES; p->fadeTarget = 0; p->fadeStepPerSec = MAX(1, p->fade) * 1000.0 / MAX(30, ms);
}
- (void)stopPlayerNow:(BCSBPlayer *)p {
    if (!p) return;
    p->playing = NO; p->stopping = NO; p->pendingSeek = NO; p->park = NO; p->parkAfterFade = NO;
    if (p->src) { obs_source_set_volume(p->src, 0); obs_source_media_stop(p->src); }
    for (NSValue *v in p->feeds) BCSBFeedSetGain(v.pointerValue, 0);
    if (p->pflFeed) BCSBFeedSetGain(p->pflFeed, 0);
}
- (void)stopAll {
    double f = [_data[@"stopFade"] doubleValue];
    for (BCSBPlayer *p in _players.allValues) [self fadeOut:p ms:f];
    for (BCSBPlayer *p in _cuePlayers.allValues) [self fadeOut:p ms:200];
    for (BCSBDeck *D in _decks) [self deckStopNow:D];
    [self say:BCTr(@"■ Todo parado.")];
}

#pragma mark Listas de música A y B (reproducción)

- (BCSBDeck *)deckFor:(id)sender {
    if ([sender isKindOfClass:NSTableView.class]) { for (BCSBDeck *D in _decks) if (D->list == sender) return D; }
    NSInteger t = [sender respondsToSelector:@selector(tag)] ? [sender tag] : 0;
    return _decks[MAX(0, MIN(1, t))];
}
- (void)deck:(BCSBDeck *)D playIndex:(NSInteger)idx crossfade:(BOOL)xf {
    NSArray *files = [self filesOf:D->idx]; if (idx < 0 || idx >= (NSInteger)files.count) return;
    [self deck:D playFile:files[idx] index:idx crossfade:xf];
}
// idx = −1: canción de otra carpeta (arrastrada desde la otra lista); suena en el plato sin entrar en su lista.
- (void)deck:(BCSBDeck *)D playFile:(NSString *)file index:(NSInteger)idx crossfade:(BOOL)xf {
    NSInteger d = D->idx; NSDictionary *pl = [self plist:d];
    if (!file.length) return;
    if (D->syncLock) [self syncRelease:D];   // otra canción: hay que volver a darle a SYNC
    // Cada canción que se carga empieza con el pitch en el centro (0 %): no hereda el de la anterior.
    [self plist:d][@"pitch"] = @0; D->pitch.doubleValue = 0; D->bend = 0; D->bendDir = 0; D->syncTrim = 0; D->syncLock = NO;
    [self showBend:D]; [self saveSoon];
    if (![self route]) { [self say:BCTr(@"La mesa aún está arrancando.")]; return; }
    if (![NSFileManager.defaultManager fileExistsAtPath:file]) { [self say:[NSString stringWithFormat:BCTr(@"No encuentro «%@»."), file.lastPathComponent]]; return; }
    double xfMs = MAX(0, [pl[@"xfade"] doubleValue] * 1000);
    BCSBPlayer *old = D->music[D->active];
    NSInteger next = (old && old->playing) ? 1 - D->active : D->active;
    if (!D->music[next]) { BCSBPlayer *n = [BCSBPlayer new]; n->key = [NSString stringWithFormat:BCTr(@"Lista %@ · %ld"), [self deckLetter:d], (long)next + 1]; n->music = YES; n->list = YES; n->deck = d; D->music[next] = n; }
    BCSBPlayer *p = D->music[next];
    NSDictionary *mk = [self marksOf:d file:file];
    p->volDb = 0; p->loop = NO; p->inMs = (int64_t)[mk[@"in"] doubleValue]; p->outMs = (int64_t)[mk[@"out"] doubleValue]; p->fadeOutMs = 0;
    p->rate = [self deckRate:d]; p->keylock = [[self plist:d][@"keylock"] boolValue];
    BOOL doXf = xf && old && old->playing && next != D->active && xfMs > 0;
    p->fade = doXf ? 0 : 1; p->fadeTarget = 1; p->fadeStepPerSec = doXf ? 1000.0 / xfMs : 1000;
    double from = [self startPointFor:D file:file];   // posición elegida, CUE, auto cue o entrada
    D->cuePos = 0; D->loopBeats = 0;
    p->park = NO; p->parkAfterFade = NO;
    [self startPlayer:p file:file scene:_musicScene loop:NO from:(int64_t)from];
    [self applyEq:p]; [self applyDjFx:p]; [self applyFx:p]; if (D->pflOn && !p->pflFeed) [self applyPFL:D];
    if (old && old->playing && next != D->active) [self fadeOut:old ms:doXf ? xfMs : 120];
    D->active = next; D->index = idx; D->playing = YES; D->paused = NO;
    [self updateDeckUI:D];
}
// Como en una cabina: la lista solo elige; el plato CARGA la canción y la deja parada en su CUE (o en su primer sonido con
// AUTO CUE), sin que suene. PLAY la arranca. STOP la para y vuelve al CUE sin descargarla.
- (BOOL)deckOnAir:(BCSBDeck *)D { return [self deckCurrent:D] && !D->paused; }
- (BOOL)automix:(BCSBDeck *)D { return [[self plist:D->idx][@"automix"] boolValue]; }
- (void)deck:(BCSBDeck *)D load:(NSInteger)idx {
    NSArray *files = [self filesOf:D->idx]; if (idx < 0 || idx >= (NSInteger)files.count) { NSBeep(); return; }
    if ([self deckOnAir:D] && [self automix:D]) { [self deck:D playIndex:idx crossfade:YES]; return; }   // con AUTOMIX: mezcla ya hacia esa canción
    [self deck:D loadFile:files[idx] index:idx];
}
- (void)deck:(BCSBDeck *)D loadFile:(NSString *)file index:(NSInteger)idx {
    if ([self deckOnAir:D]) {
        NSBeep(); [self say:[NSString stringWithFormat:BCTr(@"La lista %@ está sonando: dale a STOP o pausa antes de cargar otra canción (o cárgala en la otra lista)."), [self deckLetter:D->idx]]]; return;
    }
    [self deck:D playFile:file index:idx crossfade:NO];
    BCSBPlayer *p = D->music[D->active]; if (!p || !p->playing) return;
    p->park = YES; D->paused = YES;   // en silencio hasta llegar a su punto; entonces se pausa (ver tick)
    if (idx >= 0) { NSInteger r = [self rowOf:D file:idx]; if (r >= 0) { [D->list selectRowIndexes:[NSIndexSet indexSetWithIndex:r] byExtendingSelection:NO]; [D->list scrollRowToVisible:r]; } }
    else [D->list deselectAll:nil];
    [self updateDeckUI:D];
    [self say:[NSString stringWithFormat:BCTr(@"Cargada en %@: «%@»%@. Lista para PLAY (o mantén CUE para escucharla)."), [self deckLetter:D->idx], file.lastPathComponent.stringByDeletingPathExtension,
               idx < 0 ? [NSString stringWithFormat:BCTr(@" (de «%@», no se añade a «%@»)"), [self crateNameOfFile:file] ?: BCTr(@"otra lista"), [self plist:D->idx][@"name"] ?: @""] : @""]];
}
// Canción arrastrada al plato (de una lista o del Finder): se carga parada, lista para PLAY. Nunca encima de un plato que suena.
- (BOOL)deck:(BCSBDeck *)D dropped:(NSPasteboard *)pb {
    if ([self deckOnAir:D]) { NSBeep(); [self say:[NSString stringWithFormat:BCTr(@"La lista %@ está sonando: dale a STOP o pausa antes de cargar otra canción."), [self deckLetter:D->idx]]]; return NO; }
    NSString *from = [pb.pasteboardItems.firstObject stringForType:@"bc.sb.row"];
    NSString *path = nil;
    NSString *brPath = [pb.pasteboardItems.firstObject stringForType:@"bc.sb.path"];
    if (brPath) {   // del navegador: se carga en el plato sin tocar ninguna lista
        if (![sbAudioExtensions() containsObject:brPath.pathExtension.lowercaseString]) { NSBeep(); return NO; }
        NSInteger here = [[self filesOf:D->idx] indexOfObject:brPath];
        if (here != NSNotFound) [self deck:D load:here]; else [self deck:D loadFile:brPath index:-1];
        BCSBPlayer *lp = [self deckCurrent:D]; return lp && [lp->file isEqual:brPath];
    }
    if (from) {
        NSArray *parts = [from componentsSeparatedByString:@":"]; NSInteger fd = [parts.firstObject integerValue], f = [parts.lastObject integerValue];
        NSArray *src = [self filesOf:fd]; if (f < 0 || f >= (NSInteger)src.count) return NO;
        if (fd == D->idx) { [self deck:D load:f]; return YES; }
        // De la otra lista (sea la carpeta que sea: salsa, merengue…): se carga en este plato tal cual, sin copiarla a su lista.
        NSString *fp = src[f]; NSInteger here = [[self filesOf:D->idx] indexOfObject:fp];
        if (here != NSNotFound) [self deck:D load:here]; else [self deck:D loadFile:fp index:-1];
        BCSBPlayer *lp = [self deckCurrent:D]; return lp && [lp->file isEqual:fp];
    } else {
        NSArray *urls = [pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
        NSMutableArray *paths = [NSMutableArray array]; for (NSURL *u in urls) [paths addObject:u.path];
        if (!paths.count) return NO;
        BOOL dir = NO;
        if (paths.count == 1 && [NSFileManager.defaultManager fileExistsAtPath:paths[0] isDirectory:&dir] && !dir) path = paths[0];
        else {   // varias o una carpeta: entran en la lista y se carga la primera
            NSInteger before = [self filesOf:D->idx].count; [self addFiles:paths toDeck:D at:-1];
            if ((NSInteger)[self filesOf:D->idx].count > before) { [self deck:D load:before]; return YES; }
            return NO;
        }
    }
    if (![sbAudioExtensions() containsObject:path.pathExtension.lowercaseString]) { NSBeep(); [self say:BCTr(@"Ese archivo no es de audio.")]; return NO; }
    NSInteger idx = [[self filesOf:D->idx] indexOfObject:path];
    if (idx == NSNotFound) { [self addFiles:@[path] toDeck:D at:-1]; idx = [[self filesOf:D->idx] indexOfObject:path]; }
    if (idx == NSNotFound) return NO;
    [self deck:D load:idx]; return YES;
}
- (void)deckLoad:(id)sender { BCSBDeck *D = [self deckFor:sender]; NSInteger r = [self fileIndex:D row:D->list.selectedRow]; if (r < 0) { NSBeep(); [self say:BCTr(@"Elige una canción de la lista para cargarla.")]; return; } [self deck:D load:r]; }
- (void)deckPlay:(id)sender {
    BCSBDeck *D = [self deckFor:sender]; BCSBPlayer *p = D->music[D->active];
    if (D->cueHolding) { D->cueHolding = NO; D->cupArmed = NO; [self updateDeckUI:D]; return; }   // PLAY con CUE pulsado: sigue sonando
    if (D->paused && p && p->playing) { p->park = NO; obs_source_media_play_pause(p->src, false); D->paused = NO; [self updateDeckUI:D]; return; }
    if (D->playing && p && p->playing) {
        if ([_data[@"playMode"] integerValue] == 1) {   // PLAY desde el CUE: vuelve a arrancar desde el último CUE
            double cue = p->file ? [self cuePointOf:D file:p->file] : -1; [self deck:D seekTo:cue >= 0 ? cue : [self startPointFor:D file:p->file]]; return;
        }
        double heard = [self deckHeardPos:D];   // se queda donde lo oíste al pulsar (no donde ya iba el reproductor)
        obs_source_media_play_pause(p->src, true); D->paused = YES; sbSeekNow(p, (int64_t)llround(heard)); [self updateDeckUI:D]; return;
    }
    NSInteger sel = D->list.selectedRow >= 0 ? [self fileIndex:D row:D->list.selectedRow] : (D->index >= 0 ? D->index : [self firstVisible:D]);   // plato vacío: carga la elegida y suena
    [self deck:D playIndex:sel crossfade:NO];
}
- (void)deckNext:(id)sender {
    BCSBDeck *D = [self deckFor:sender]; NSInteger n = [self stepFrom:D by:1];
    if (n >= (NSInteger)[self filesOf:D->idx].count) { if ([[self plist:D->idx][@"repeat"] boolValue]) n = [self firstVisible:D]; else { NSBeep(); return; } }
    if ([self deckOnAir:D] && [self automix:D]) [self deck:D playIndex:n crossfade:YES]; else [self deck:D load:n];
}
- (void)deckPrev:(id)sender {
    BCSBDeck *D = [self deckFor:sender];
    NSInteger n = [self stepFrom:D by:-1];
    if (n >= 0) { if ([self deckOnAir:D] && [self automix:D]) [self deck:D playIndex:n crossfade:YES]; else [self deck:D load:n]; } else NSBeep();
}
// STOP: para (con un fundido muy corto si sonaba) y vuelve al CUE; la canción sigue cargada. Parado en el CUE: va al principio (entrada).
- (void)deckStopNow:(BCSBDeck *)D {
    BCSBPlayer *p = [self deckCurrent:D];
    for (int i = 0; i < 2; i++) { BCSBPlayer *q = D->music[i]; if (q && q != p && q->playing) [self fadeOut:q ms:300]; }   // el que salía en un fundido
    D->cueHolding = NO; D->cupArmed = NO; D->loopBeats = 0;
    if (!p) { D->playing = NO; D->paused = NO; [self updateDeckUI:D]; return; }
    double cue = [self cuePointOf:D file:p->file], in = [[self marksOf:D->idx file:p->file][@"in"] doubleValue];
    double target = cue >= 0 ? cue : [self startPointFor:D file:p->file];
    if (D->paused) {
        if (fabs([self deckPos:D] - target) < 80) target = in;   // ya estaba en el CUE: al principio
        [self deck:D seekTo:target];
    } else {
        p->parkAfterFade = YES; p->seekTo = (int64_t)target;
        [self fadeOut:p ms:120]; D->paused = YES;
    }
    [self updateDeckUI:D];
}
- (void)deckStop:(id)sender { [self deckStopNow:[self deckFor:sender]]; }
#pragma mark Módulo de onda: saltar, entrada/salida, velocidad

- (BCSBPlayer *)deckCurrent:(BCSBDeck *)D { BCSBPlayer *p = D->music[D->active]; return D->playing && p && p->playing && p->src ? p : nil; }
- (double)deckPos:(BCSBDeck *)D {
    BCSBPlayer *p = [self deckCurrent:D]; if (!p) return D->cuePos;
    return p->pendingSeek ? p->seekTo : obs_source_media_get_time(p->src);
}
// Lo que se OYE ahora: la posición del reproductor menos lo que el audio tarda en llegar a la tarjeta (medido en marcha).
// Para todo lo que se hace «al oído» (hot cues, loops, TAP, la onda); los saltos siguen usando la posición del reproductor.
- (double)deckOutputDelayMs:(BCSBPlayer *)p {
    double d = -1; for (NSValue *v in p->feeds) { d = BCSBFeedDelayMs(v.pointerValue); if (d >= 0) break; }
    if (d < 0 && p->pflFeed) d = BCSBFeedDelayMs(p->pflFeed);
    return d > 0 ? MIN(d, 1000) : 0;
}
- (double)deckHeardPos:(BCSBDeck *)D {
    double pos = [self deckPos:D]; BCSBPlayer *p = [self deckCurrent:D];
    if (!p || D->paused || p->pendingSeek || p->park) return pos;
    double lat = [self deckOutputDelayMs:p]; if (lat <= 0) return pos;
    double h = pos - lat * [self deckRate:D->idx];
    // dentro de un loop que ya ha dado la vuelta, lo que suena es el final de la vuelta anterior
    if (D->loopBeats > 0 && !D->loopPending && h < D->loopA && CACurrentMediaTime() - D->loopSetAt > lat / 1000) h += D->loopB - D->loopA;
    return MAX(0, h);
}
- (void)deck:(BCSBDeck *)D seekTo:(double)ms {
    ms = MAX(0, ms);
    BCSBPlayer *p = [self deckCurrent:D];
    if (!p) { D->cuePos = ms; D->view.posMs = ms; [self say:[NSString stringWithFormat:BCTr(@"Lista %@: empezará en %@ al pulsar PLAY."), [self deckLetter:D->idx], sbTimeT(ms)]]; return; }
    int64_t dur = obs_source_media_get_duration(p->src); if (dur > 0) ms = MIN(ms, dur - 200);
    if (p->pendingSeek) { p->seekTo = (int64_t)ms; return; }
    sbSeekNow(p, (int64_t)ms);
}
- (void)deckSkip:(NSButton *)b {   // tag: lista*10 + (0 = atrás, 1 = adelante); ⌥ = 1 s, normal = 5 s
    BCSBDeck *D = _decks[b.tag / 10]; double step = (NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption) ? 1000 : 5000;
    [self deck:D seekTo:[self deckPos:D] + (b.tag % 10 ? step : -step)];
}
- (void)deckMark:(NSButton *)b {   // tag: lista*10 + (0 = entrada, 1 = salida); ⌥clic la quita
    BCSBDeck *D = _decks[b.tag / 10]; BOOL isOut = b.tag % 10; NSString *f = D->viewFile;
    if (!f.length) { NSBeep(); return; }
    NSMutableDictionary *m = [self marksOf:D->idx file:f];
    BOOL clear = (NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption) != 0;
    double pos = [self deckPos:D];
    if (clear) [m removeObjectForKey:isOut ? @"out" : @"in"];
    else if (isOut) { if (pos <= [m[@"in"] doubleValue] + 500) { NSBeep(); return; } m[@"out"] = @(round(pos)); }
    else { double o = [m[@"out"] doubleValue]; if (o > 0 && pos >= o - 500) { NSBeep(); return; } m[@"in"] = @(round(pos)); }
    [self applyMarks:D file:f];
    [self say:clear ? [NSString stringWithFormat:BCTr(@"Lista %@: %@ quitada."), [self deckLetter:D->idx], isOut ? BCTr(@"salida") : BCTr(@"entrada")]
                    : [NSString stringWithFormat:BCTr(@"Lista %@: %@ en %@ para «%@»."), [self deckLetter:D->idx], isOut ? BCTr(@"salida") : BCTr(@"entrada"), sbTimeT(pos), f.lastPathComponent.stringByDeletingPathExtension]];
}
- (void)applyMarks:(BCSBDeck *)D file:(NSString *)f {
    NSDictionary *m = [self marksOf:D->idx file:f];
    for (int i = 0; i < 2; i++) { BCSBPlayer *p = D->music[i]; if (p && [p->file isEqual:f]) { p->inMs = (int64_t)[m[@"in"] doubleValue]; p->outMs = (int64_t)[m[@"out"] doubleValue]; } }
    [self save];
}
- (NSString *)pitchText:(double)v { return [NSString stringWithFormat:@"%+.1f %%", v]; }
- (void)deckPitch:(NSSlider *)s { [self setDeck:_decks[s.tag] pitch:round(s.doubleValue * 10) / 10 quiet:YES]; }   // en vivo, sin cortes
- (void)deckPitchReset:(NSButton *)b { [self setDeck:_decks[b.tag] pitch:0 quiet:NO]; }
- (void)setDeck:(BCSBDeck *)D pitch:(double)v { [self setDeck:D pitch:v quiet:NO]; }
static BOOL sbSyncSetting;   // el propio SYNC mueve el pitch: no lo suelta
- (void)setDeck:(BCSBDeck *)D pitch:(double)v quiet:(BOOL)quiet {
    if (!sbSyncSetting && D->syncLock) { D->syncLock = NO; D->syncTrim = 0; D->syncErr = 0; }   // tocas el pitch a mano: deja de seguir al otro plato
    v = MAX(-16, MIN(16, v));
    [self plist:D->idx][@"pitch"] = @(v); [self saveSoon];
    D->pitch.doubleValue = v;
    [self applyDeckRate:D]; [self showBend:D];
    if (!quiet) [self say:[NSString stringWithFormat:BCTr(@"Lista %@: velocidad %@%@."), [self deckLetter:D->idx], [self pitchText:v],
                          [[self plist:D->idx][@"keylock"] boolValue] ? BCTr(@" (Key Lock: mismo tono)") : BCTr(@" (cambia también el tono, como un tocadiscos)")]];
}
- (void)applyDeckRate:(BCSBDeck *)D {
    [self applyDeckFx:D->idx];   // el eco y el flanger siguen el BPM que suena
    double r = [self deckRate:D->idx]; BOOL kl = [[self plist:D->idx][@"keylock"] boolValue];
    for (int i = 0; i < 2; i++) {
        BCSBPlayer *p = D->music[i]; if (!p || !p->src || (p->rate == r && p->keylock == kl)) continue;
        p->rate = r; p->keylock = kl;
        obs_data_t *st = obs_data_create(); obs_data_set_double(st, "speed", r); obs_data_set_bool(st, "keylock", kl); obs_source_update(p->src, st); obs_data_release(st);
    }
}
- (void)saveSoon {   // el deslizador manda muchos cambios: se guarda una vez al parar
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(save) object:nil];
    [self performSelector:@selector(save) withObject:nil afterDelay:.6];
}
- (void)deckKeyLock:(NSButton *)b {
    BCSBDeck *D = _decks[b.tag]; BOOL on = b.state == NSControlStateValueOn;
    [self plist:D->idx][@"keylock"] = @(on); [self save]; [self applyDeckRate:D];
    [self say:on ? [NSString stringWithFormat:BCTr(@"Lista %@: Key Lock activado. Cambias la velocidad sin que cambie el tono."), [self deckLetter:D->idx]]
                 : [NSString stringWithFormat:BCTr(@"Lista %@: Key Lock desactivado. La velocidad cambia también el tono."), [self deckLetter:D->idx]]];
}
// BPM de cada canción: se calcula una vez (en segundo plano) y se guarda con la botonera. TAP lo corrige a mano.
- (NSDictionary *)bpmInfo:(NSString *)file {
    if (!file.length) return nil;
    id c = _data[@"bpm"][file];
    BOOL fresh = [c isKindOfClass:NSDictionary.class] && ([c[@"v"] integerValue] >= 3 || [c[@"tap"] boolValue]);   // v3: golpe a golpe, siguiendo el tempo de cada tramo (los de antes se vuelven a analizar)
    if (fresh) return [c[@"bpm"] doubleValue] > 0 ? c : nil;
    NSDictionary *old = [c isKindOfClass:NSDictionary.class] && [c[@"bpm"] doubleValue] > 0 ? c : nil;
    if (!_bpmBusy) _bpmBusy = [NSMutableSet set];
    if ([_bpmBusy containsObject:file]) return old;
    [_bpmBusy addObject:file];
    __weak BCSoundboard *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        double bpm = 0, beat = 0; NSArray *beats = nil; BOOL ok = BCBeatAnalyze(file, &bpm, &beat, &beats);
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (!me) return; [me->_bpmBusy removeObject:file];
            [me setBpm:ok ? bpm : 0 beat:beat beats:ok ? beats : nil file:file]; });
    });
    return old;
}
- (void)setBpm:(double)bpm beat:(double)beat file:(NSString *)file { [self setBpm:bpm beat:beat beats:nil file:file]; }
- (void)setBpm:(double)bpm beat:(double)beat beats:(NSArray *)beats file:(NSString *)file {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[_data[@"bpm"] isKindOfClass:NSDictionary.class] ? _data[@"bpm"] : @{}];
    NSMutableDictionary *e = [@{@"bpm": @(bpm), @"beat": @(beat), @"v": @3} mutableCopy]; if (beats.count > 1) e[@"beats"] = beats;
    all[file] = e; _data[@"bpm"] = all; [self saveSoon];
}
// Rejilla de golpes de una canción: posición en golpes ↔ ms (sigue el tempo de cada tramo si hay lista de golpes).
- (NSArray *)gridOf:(NSDictionary *)bi { return [bi[@"beats"] isKindOfClass:NSArray.class] && [bi[@"beats"] count] > 1 ? bi[@"beats"] : nil; }
- (double)deckBpm:(BCSBDeck *)D { return [[self bpmInfo:D->viewFile][@"bpm"] doubleValue]; }
- (double)deckEffBpm:(BCSBDeck *)D { return [self deckBpm:D] * [self deckRate:D->idx]; }   // BPM que suena (con el pitch)
- (void)deckTap:(NSButton *)b {   // toca al ritmo 4 veces o más · ⌥ = ×2 · ⇧ = ÷2
    BCSBDeck *D = _decks[b.tag]; NSString *f = D->viewFile; if (!f) { NSBeep(); return; }
    NSEventModifierFlags m = NSApp.currentEvent.modifierFlags; NSDictionary *cur = [self bpmInfo:f];
    if ((m & (NSEventModifierFlagOption | NSEventModifierFlagShift)) && cur) {
        double k = (m & NSEventModifierFlagOption) ? 2 : .5;
        NSArray *g = [self gridOf:cur]; NSMutableArray *ng = nil;
        if (g) { ng = [NSMutableArray array];
            if (k == 2) { for (NSUInteger i = 0; i < g.count; i++) { [ng addObject:g[i]]; if (i + 1 < g.count) [ng addObject:@(([g[i] doubleValue] + [g[i + 1] doubleValue]) / 2)]; } }
            else for (NSUInteger i = 0; i < g.count; i += 2) [ng addObject:g[i]]; }
        [self setBpm:[cur[@"bpm"] doubleValue] * k beat:[cur[@"beat"] doubleValue] beats:ng file:f];
        [self say:[NSString stringWithFormat:BCTr(@"«%@»: %.1f BPM."), f.lastPathComponent.stringByDeletingPathExtension, [cur[@"bpm"] doubleValue] * k]]; return;
    }
    double now = CACurrentMediaTime();
    if (!D->taps || (D->taps.count && now - [D->taps.lastObject[0] doubleValue] > 2)) D->taps = [NSMutableArray array];
    [D->taps addObject:@[@(now), @([self deckHeardPos:D])]];
    NSInteger n = D->taps.count;
    if (n < 4) { [self say:[NSString stringWithFormat:BCTr(@"TAP %ld… sigue tocando al ritmo (mínimo 4)."), (long)n]]; return; }
    double secPerBeat = (now - [D->taps.firstObject[0] doubleValue]) / (n - 1);
    double bpm = round(600 / (secPerBeat / [self deckRate:D->idx])) / 10;   // BPM de la canción (sin el pitch)
    double beat = [D->taps.lastObject[1] doubleValue];
    if (![self deckCurrent:D]) beat = [cur[@"beat"] doubleValue];   // parada: solo el tempo
    double per = 60000 / bpm; beat = fmod(beat, per); if (beat < 0) beat += per;
    [self setBpm:bpm beat:beat file:f];
    { NSMutableDictionary *all = [_data[@"bpm"] mutableCopy]; NSMutableDictionary *e = [all[f] mutableCopy]; e[@"tap"] = @YES; all[f] = e; _data[@"bpm"] = all; }   // a mano: no se vuelve a analizar
    [self say:[NSString stringWithFormat:BCTr(@"«%@»: %.1f BPM por TAP."), f.lastPathComponent.stringByDeletingPathExtension, bpm]];
}
// SYNC: manda SIEMPRE el plato que suena al aire; el otro (el que no está al aire) es el que cambia de velocidad y de fase.
// Queda enganchado: golpe a golpe sigue el tempo del tramo que suena en el que manda (las orquestas de salsa aceleran y
// frenan) y corrige el desfase con ajustes finos de velocidad, sin saltos. Se suelta al tocar su pitch, al cargarle otra
// canción o cuando el que manda se para.
- (void)deckSync:(NSButton *)b { [self syncDeck:_decks[b.tag] quiet:NO]; }
- (double)deckOutGain:(BCSBDeck *)D { return sbLin([[self plist:D->idx][@"volume"] doubleValue]) * [self xfGain:D->idx]; }
- (BOOL)deckPublic:(BCSBDeck *)D { return [self deckOnAir:D] && [self deckOutGain:D] > .05; }   // suena y se oye en la salida (fader y crossfader)
- (BCSBDeck *)syncSlaveFor:(BCSBDeck *)X {
    // Jordi: SYNC solo actúa en el plato ELEGIDO (Tab), el que estás preparando; el otro es el que sale por los altavoces y no se toca nunca.
    if (_selDeck >= 0 && _selDeck < 2) return _decks[_selDeck];
    BCSBDeck *O = _decks[1 - X->idx]; BOOL px = [self deckPublic:X], po = [self deckPublic:O];
    if (px && !po) return O;
    if (po && !px) return X;
    if (px && po) {   // suenan los dos: sigue mandando el que ya mandaba; si no, el más alto; si van igual, el que lleva más rato sonando
        if (O->syncLock) return O; if (X->syncLock) return X;
        double gx = [self deckOutGain:X], go = [self deckOutGain:O];
        if (fabs(gx - go) > .1) return gx > go ? O : X;
        BCSBPlayer *a = [self deckCurrent:X], *b = [self deckCurrent:O];
        return a->startedAt <= b->startedAt ? O : X;
    }
    return X;   // no suena ninguno al aire: se ajusta el plato del SYNC que pulsas
}
// Tempo de ESTE tramo de la canción (golpes de alrededor), en BPM de la canción sin pitch.
- (double)deckLocalBpm:(BCSBDeck *)D at:(double)ms {
    NSDictionary *i = [self bpmInfo:D->viewFile]; double bpm = [i[@"bpm"] doubleValue]; if (bpm <= 0) return 0;
    NSArray *g = [self gridOf:i]; double b0 = [i[@"beat"] doubleValue], c = BCBeatCoord(g, bpm, b0, ms);
    double T = (BCBeatMs(g, bpm, b0, c + 2) - BCBeatMs(g, bpm, b0, c - 2)) / 4;
    return T > 100 && T < 1500 ? 60000 / T : bpm;
}
- (BOOL)syncDeck:(BCSBDeck *)X quiet:(BOOL)quiet {
    BCSBDeck *S = [self syncSlaveFor:X], *M = _decks[1 - S->idx];
    if (M->syncLock) { M->syncLock = NO; M->syncTrim = 0; }   // el otro plato no se toca
    double bs = [self deckLocalBpm:S at:[self deckHeardPos:S]], bm = [self deckLocalBpm:M at:[self deckHeardPos:M]];
    if (bs <= 0 || bm <= 0) { if (!quiet) { NSBeep(); [self say:BCTr(@"SYNC: falta el BPM de alguna de las dos canciones (espera a que se calcule o usa TAP).")]; } return NO; }
    double target = bm * [self deckRate:M->idx], best = 0, k = 1;
    for (NSNumber *kk in @[@1, @2, @.5]) {   // también a doble o mitad de tempo
        double pct = (target * kk.doubleValue / bs - 1) * 100;
        if (fabs(pct) <= 16 && (!best || fabs(pct) < fabs(best - 1000))) { best = pct + 1000; k = kk.doubleValue; }
    }
    if (!best) { if (!quiet) { NSBeep(); [self say:[NSString stringWithFormat:BCTr(@"SYNC: %.1f y %.1f BPM están demasiado lejos (más de ±16 %%)."), bs, target]]; } return NO; }
    S->syncTrim = 0; S->syncErr = 0;
    sbSyncSetting = YES; [self setDeck:S pitch:round((best - 1000) * 100) / 100 quiet:YES]; sbSyncSetting = NO;
    S->syncLock = YES; S->syncK = k; S->syncSeekAt = 0;   // (solo para cuadrar los golpes de este toque)
    BOOL aligned = [self alignDeck:S to:M];
    S->syncLock = NO;   // SYNC de un toque: iguala y cuadra una vez; después manda el DJ (pitch, bend y nudge a mano)
    if (!aligned && ![self deckCurrent:S]) S->syncPending = YES;   // se cuadrarán los golpes al dar PLAY
    if (getenv("BC_DEBUG_BOARD_OUT")) NSLog(@"[botonera-dj] SYNC: manda %@, sigue %@ (×%g, %.2f → %.2f BPM)", [self deckLetter:M->idx], [self deckLetter:S->idx], k, bs, target);
    if (!quiet) [self say:[NSString stringWithFormat:BCTr(@"SYNC: manda %@%@ y %@ la sigue: %.1f BPM (%@)%@."), [self deckLetter:M->idx], [self deckPublic:M] ? BCTr(@" (al aire)") : @"",
                          [self deckLetter:S->idx], bs * [self deckRate:S->idx], [self pitchText:[[self plist:S->idx][@"pitch"] doubleValue]],
                          aligned ? BCTr(@", golpes cuadrados") : S->syncPending ? BCTr(@"; los golpes se cuadran al darle PLAY") : @""]];
    [self updateSyncLit];
    return YES;
}
- (void)syncRelease:(BCSBDeck *)S {   // deja de seguir: se queda a la velocidad a la que iba (sin saltos)
    if (!S->syncLock) return;
    double eff = (1 + ([[self plist:S->idx][@"pitch"] doubleValue] + S->bend) / 100) * (1 + S->syncTrim);
    S->syncLock = NO; S->syncTrim = 0; S->syncErr = 0;
    sbSyncSetting = YES; [self setDeck:S pitch:round(((eff - 1) * 100 - S->bend) * 100) / 100 quiet:YES]; sbSyncSetting = NO;
    [self updateSyncLit];
}
- (void)updateSyncLit { for (BCSBDeck *D in _decks) { D->syncBtn.blink = NO; if (D->syncLock && !D->syncBtn.forceLit) { D->syncBtn.forceLit = YES; D->syncBtn.needsDisplay = YES; } } }
// Desfase de golpes entre los dos platos, tal como se OYEN (en golpes del que sigue, −0,5…0,5; + = el que manda va por delante).
- (BOOL)syncPhase:(BCSBDeck *)S master:(BCSBDeck *)M k:(double)k d:(double *)d periodS:(double *)TS periodM:(double *)TM coord:(double *)cSo {
    NSDictionary *is = [self bpmInfo:S->viewFile], *im = [self bpmInfo:M->viewFile]; if (!is || !im) return NO;
    NSArray *gs = [self gridOf:is], *gm = [self gridOf:im]; double bs = [is[@"bpm"] doubleValue], bm = [im[@"bpm"] doubleValue], s0 = [is[@"beat"] doubleValue], m0 = [im[@"beat"] doubleValue];
    if (bs <= 0 || bm <= 0) return NO;
    double cS = BCBeatCoord(gs, bs, s0, [self deckHeardPos:S]), cM = BCBeatCoord(gm, bm, m0, [self deckHeardPos:M]);
    double pm = cM * k; double dd = (pm - floor(pm)) - (cS - floor(cS)); if (dd > .5) dd -= 1; if (dd < -.5) dd += 1;
    *d = dd; *cSo = cS;
    *TS = (BCBeatMs(gs, bs, s0, cS + 2) - BCBeatMs(gs, bs, s0, cS - 2)) / 4;
    *TM = (BCBeatMs(gm, bm, m0, cM + 2) - BCBeatMs(gm, bm, m0, cM - 2)) / 4;
    return *TS > 100 && *TM > 100;
}
- (BOOL)alignDeck:(BCSBDeck *)X to:(BCSBDeck *)O {
    BCSBPlayer *px = [self deckCurrent:X], *po = [self deckCurrent:O];
    if (!px || !po || px->pendingSeek || po->pendingSeek || X->paused || O->paused) return NO;
    double d, TS, TM, cS; if (![self syncPhase:X master:O k:X->syncK > 0 ? X->syncK : 1 d:&d periodS:&TS periodM:&TM coord:&cS]) return NO;
    NSDictionary *ix = [self bpmInfo:px->file]; NSArray *gx = [self gridOf:ix]; double bx = [ix[@"bpm"] doubleValue], x0 = [ix[@"beat"] doubleValue];
    double shift = BCBeatMs(gx, bx, x0, cS + d) - BCBeatMs(gx, bx, x0, cS);   // lo que hay que mover lo que se oye (y el reproductor, igual)
    double posX = [self deckPos:X], target = posX + shift;
    if (getenv("BC_DEBUG_BOARD_OUT")) NSLog(@"[botonera-dj] align: d %.3f golpes → mover %.1f ms (%.0f → %.0f)", d, shift, posX, target);
    if (fabs(shift) > 3) sbSeekNow(px, (int64_t)llround(target));
    X->syncPending = NO; X->syncErr = 0; X->syncSeekAt = CACurrentMediaTime();
    return YES;
}
// Cada 1/40 s: el plato enganchado copia el tempo del tramo que suena en el que manda y se come el desfase poco a poco.
- (void)syncTick {
    double now = CACurrentMediaTime();
    for (BCSBDeck *S in _decks) {
        if (!S->syncLock) continue;
        BCSBDeck *M = _decks[1 - S->idx]; BCSBPlayer *pm = [self deckCurrent:M], *ps = [self deckCurrent:S];
        if (!pm || M->paused) { [self syncRelease:S]; continue; }   // el que manda se ha parado: este sigue solo a su velocidad
        if (!ps || S->paused || ps->pendingSeek || pm->pendingSeek || ps->park || S->syncPending || S->bendDir || now - S->syncSeekAt < .25) continue;
        double d, TS, TM, cS; if (![self syncPhase:S master:M k:S->syncK d:&d periodS:&TS periodM:&TM coord:&cS]) continue;
        double base = 1 + ([[self plist:S->idx][@"pitch"] doubleValue] + S->bend) / 100, rS = base * (1 + S->syncTrim);
        double need = TS * [self deckRate:M->idx] * S->syncK / TM;   // velocidad que iguala el tempo de este tramo
        double err = d * TS / rS;                                     // desfase en ms reales
        S->syncErr = S->syncErr * .8 + err * .2;
        if (fabs(S->syncErr) > 60 && now - S->syncSeekAt > 2) { [self alignDeck:S to:M]; continue; }   // se fue mucho (salto, hot cue): se recoloca de una vez
        double corr = MAX(-.01, MIN(.01, S->syncErr / 2000));         // 20 ms de desfase → 1 % más rápido/lento un momento
        double trim = MAX(-.06, MIN(.06, need * (1 + corr) / base - 1));
        if (fabs(trim - S->syncTrim) > .00015) { S->syncTrim = trim; [self applyDeckRate:S]; }
    }
}
#pragma mark Mapeo de DJ Caster (teclado y MIDI propios)

- (NSArray<NSString *> *)djActions {
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *L in @[@"Elegida", @"A", @"B"]) {   // «Elegida» = el plato elegido con Tab (lo que usa el teclado)
        for (NSString *x in @[@"PLAY / PAUSA", @"CUE", @"Hot cue 1", @"Hot cue 2", @"Hot cue 3", @"Hot cue 4",
                              @"Loop 1/4", @"Loop 1/2", @"Loop 1", @"Loop 2", @"Loop 4", @"Loop 8", @"Loop 16", @"Salir del loop",
                              @"SYNC", @"TAP", @"Key Lock", @"Auto cue", @"Pitch −", @"Pitch +", @"Pitch 0",
                              @"Retroceder", @"Adelantar", @"IN", @"OUT", @"Anterior", @"Siguiente", @"STOP", @"PFL", @"Cargar la seleccionada", @"Automix"])
            [a addObject:[NSString stringWithFormat:@"%@ · %@", L, x]];
    }
    for (NSString *L in @[@"A", @"B"]) for (NSString *x in @[@"Bend −", @"Bend +"]) [a addObject:[NSString stringWithFormat:@"%@ · %@", L, x]];
    [a addObjectsFromArray:@[@"Elegir lista A/B", @"Elegida · Bend −", @"Elegida · Bend +", @"Elegida · Subir en la lista", @"Elegida · Bajar en la lista",
                             @"Elegida · Pre-escucha", @"Crossfader al centro", @"Crossfader a A", @"Crossfader a B", @"Ver/ocultar botonera"]];
    [a addObjectsFromArray:@[@"Parar todo", @"Previa (PFL)"]];
    for (int i = 1; i <= 16; i++) [a addObject:[NSString stringWithFormat:BCTr(@"Botón %d"), i]];
    return a;
}
- (NSArray<NSString *> *)djContinuous { return @[@"A · Pitch (fader)", @"B · Pitch (fader)", @"A · Volumen", @"B · Volumen", @"A · Vol. PFL", @"B · Vol. PFL", @"Crossfader", @"Vol. botones", @"Máster DJ Caster"]; }
// Teclado por defecto (0.5.77 b85): las mismas teclas para los dos platos; actúan solo sobre el plato elegido con Tab.
// Mano derecha: transporte, hot cues, loops y búsqueda. Mano izquierda (lejos del transporte): pitch fijo.
- (NSDictionary *)djDefaultKeys {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSArray *loops = @[@"1", @"2", @"4", @"8", @"16"], *lk = @[@"y", @"u", @"i", @"o", @"p"];
    for (int i = 0; i < 5; i++) d[[@"Elegida · Loop " stringByAppendingString:loops[i]]] = lk[i];
    for (int i = 0; i < 4; i++) d[[NSString stringWithFormat:@"Elegida · Hot cue %d", i + 1]] = @[@"7", @"8", @"9", @"0"][i];
    [d addEntriesFromDictionary:@{@"Elegida · PLAY / PAUSA": @"espacio", @"Elegida · CUE": @"h", @"Elegida · SYNC": @"j", @"Elegida · Salir del loop": @"k", @"Elegida · PFL": @"l", @"Elegida · STOP": @"ñ",
                                  @"Elegida · Retroceder": @"n", @"Elegida · Adelantar": @"m", @"Elegida · Anterior": @",", @"Elegida · Siguiente": @".", @"Elegida · Pre-escucha": @"-",
                                  @"Elegida · Pitch −": @"a", @"Elegida · Pitch +": @"s", @"Elegida · Pitch 0": @"d",
                                  @"Elegir lista A/B": @"tab", @"Elegida · Bend −": @"izquierda", @"Elegida · Bend +": @"derecha",
                                  @"Elegida · Subir en la lista": @"arriba", @"Elegida · Bajar en la lista": @"abajo", @"Elegida · Cargar la seleccionada": @"intro"}];
    return d;
}
// Lo que traían por defecto las versiones anteriores (para cambiarlo al teclado nuevo sin tocar lo que el usuario haya elegido).
- (NSDictionary *)djOldDefaultKeys {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSArray *loops = @[@"1/4", @"1/2", @"1", @"2", @"4", @"8", @"16"], *lk = @[@"q", @"w", @"e", @"r", @"t", @"y", @"u"];
    for (int i = 0; i < 7; i++) { d[[@"A · Loop " stringByAppendingString:loops[i]]] = lk[i]; d[[@"B · Loop " stringByAppendingString:loops[i]]] = [@"shift+" stringByAppendingString:lk[i]]; }
    for (int i = 0; i < 4; i++) { d[[NSString stringWithFormat:@"A · Hot cue %d", i + 1]] = [NSString stringWithFormat:@"%d", i + 1]; d[[NSString stringWithFormat:@"B · Hot cue %d", i + 1]] = @[@"7", @"8", @"9", @"0"][i]; }
    [d addEntriesFromDictionary:@{@"A · CUE": @"a", @"A · PLAY / PAUSA": @"s", @"A · SYNC": @"d", @"A · Salir del loop": @"f", @"A · Retroceder": @"z", @"A · Adelantar": @"x", @"A · Pitch −": @"c", @"A · Pitch +": @"v",
                                  @"B · CUE": @"h", @"B · PLAY / PAUSA": @"j", @"B · SYNC": @"k", @"B · Salir del loop": @"l", @"B · Retroceder": @"n", @"B · Adelantar": @"m", @"B · Pitch −": @",", @"B · Pitch +": @".",
                                  @"Elegir lista A/B": @"tab", @"Elegida · Bend −": @"izquierda", @"Elegida · Bend +": @"derecha",
                                  @"Elegida · Subir en la lista": @"arriba", @"Elegida · Bajar en la lista": @"abajo", @"Elegida · Cargar la seleccionada": @"intro",
                                  @"A · STOP": @"g", @"B · STOP": @"ñ", @"A · PFL": @"b", @"B · PFL": @"-"}];
    return d;
}
- (NSMutableDictionary *)djMap {
    if (![_data[@"map"] isKindOfClass:NSMutableDictionary.class]) {
        NSDictionary *old = [_data[@"map"] isKindOfClass:NSDictionary.class] ? _data[@"map"] : @{};
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        m[@"keys"] = [NSMutableDictionary dictionaryWithDictionary:[old[@"keys"] isKindOfClass:NSDictionary.class] ? old[@"keys"] : [self djDefaultKeys]];
        NSMutableDictionary *mi = [NSMutableDictionary dictionaryWithDictionary:[old[@"midi"] isKindOfClass:NSDictionary.class] ? old[@"midi"] : @{@"channel": @1}];
        for (NSString *k in @[@"notes", @"ccs"]) mi[k] = [NSMutableDictionary dictionaryWithDictionary:[mi[k] isKindOfClass:NSDictionary.class] ? mi[k] : @{}];
        m[@"midi"] = mi; _data[@"map"] = m;
    }
    if ([_data[@"mapV"] integerValue] < 2) {   // 0.5.76–77: teclas nuevas (Tab, bend, flechas, Intro, STOP, PFL) si están libres en el mapeo guardado
        _data[@"mapV"] = @2; NSMutableDictionary *k0 = _data[@"map"][@"keys"];
        NSString *old = [k0 allKeysForObject:@"intro"].firstObject; (void)old;
        if (k0[@"Elegida · Lanzar la seleccionada"]) { k0[@"Elegida · Cargar la seleccionada"] = k0[@"Elegida · Lanzar la seleccionada"]; [k0 removeObjectForKey:@"Elegida · Lanzar la seleccionada"]; } NSMutableDictionary *keys = _data[@"map"][@"keys"]; NSDictionary *def = [self djDefaultKeys];
        NSSet *used = [NSSet setWithArray:keys.allValues];
        for (NSString *a in def) if (!keys[a] && ![used containsObject:def[a]]) keys[a] = def[a];
    }
    if ([_data[@"mapV"] integerValue] < 3) {   // b85: teclado nuevo (mismas teclas para el plato elegido). Lo que el usuario cambió, se respeta.
        _data[@"mapV"] = @3; NSMutableDictionary *keys = _data[@"map"][@"keys"]; NSDictionary *old = [self djOldDefaultKeys], *def = [self djDefaultKeys];
        for (NSString *a in old) if ([keys[a] isEqual:old[a]]) [keys removeObjectForKey:a];
        NSSet *used = [NSSet setWithArray:keys.allValues];
        for (NSString *a in def) if (!keys[a] && ![used containsObject:def[a]]) keys[a] = def[a];
    }
    return _data[@"map"];
}
- (void)mapChanged {
    NSMutableDictionary *idx = [NSMutableDictionary dictionary]; NSDictionary *keys = [self djMap][@"keys"];
    for (NSString *a in keys) if ([keys[a] length]) idx[keys[a]] = a;
    _keyIndex = idx;
    NSDictionary *mi = [self djMap][@"midi"];
    [_djMidi configureEnabled:[mi[@"enabled"] boolValue] device:[mi[@"device"] intValue] channel:[mi[@"channel"] intValue] ?: 1];
    [_mapWin setMidiStatus:_djMidi.status];
    [self save];
}
- (void)startDJMapping {
    if (_djMidi) return;
    _djMidi = [BCDJMidi new]; __weak BCSoundboard *ws = self;
    _djMidi.note = ^(UInt8 n, BOOL on) { BCSoundboard *me = ws; if (!me) return;
        if (on && [me->_mapWin learnNote:n]) return;
        NSString *a = [[me djMap][@"midi"][@"notes"] allKeysForObject:@(n)].firstObject; if (a) [me djAction:a down:on mods:0 value:-1]; };
    _djMidi.cc = ^(UInt8 c, UInt8 v) { BCSoundboard *me = ws; if (!me) return;
        if ([me->_mapWin learnCC:c]) return;
        NSString *a = [[me djMap][@"midi"][@"ccs"] allKeysForObject:@(c)].firstObject; if (a) [me djAction:a down:YES mods:0 value:v / 127.0]; };
    [self mapChanged];
    _djKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown | NSEventMaskKeyUp handler:^NSEvent *(NSEvent *e) {
        BCSoundboard *me = ws; return me && [me djKeyEvent:e] ? nil : e; }];
}
- (void)openMap:(id)sender {
    if (!_mapWin) {
        __weak BCSoundboard *ws = self;
        _mapWin = [[BCDJMapWindow alloc] initWithActions:[self djActions] continuous:[self djContinuous] map:[self djMap] defaults:[self djDefaultKeys] changed:^{ [ws mapChanged]; }];
        sbDJMapWindow = _mapWin.window;
    }
    [_mapWin reload]; [_mapWin setMidiStatus:_djMidi.status];
    [_mapWin.window center]; [_mapWin showWindow:nil];
}
// Teclas: solo con la ventana de DJ Caster delante y sin estar escribiendo en un campo.
// Las flechas y teclas de navegación por su código físico: con una tecla de verdad macOS las entrega como caracteres de
// control (0x1C–0x1F), no como «flecha», y el atajo «izquierda» no se reconocía nunca.
static NSString *sbKeyShortcut(NSEvent *e) {
    NSString *n = @{@123: @"izquierda", @124: @"derecha", @125: @"abajo", @126: @"arriba", @115: @"inicio", @119: @"fin", @116: @"págarriba", @121: @"págabajo"}[@(e.keyCode)];
    if (!n) return BCEventShortcut(e);
    NSMutableArray *parts = [NSMutableArray array];
    if (e.modifierFlags & NSEventModifierFlagCommand) [parts addObject:@"cmd"];
    if (e.modifierFlags & NSEventModifierFlagControl) [parts addObject:@"ctrl"];
    if (e.modifierFlags & NSEventModifierFlagOption) [parts addObject:@"alt"];
    if (e.modifierFlags & NSEventModifierFlagShift) [parts addObject:@"shift"];
    [parts addObject:n]; return BCShortcut([parts componentsJoinedByString:@"+"]);
}
- (BOOL)djKeyEvent:(NSEvent *)e {
    if (e.window != self.window || self.window.attachedSheet || NSApp.modalWindow || _mapWin.capturing) return NO;
    if ([e.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if (e.keyCode == 53) return NO;   // Esc: PARAR TODO (tecla propia del botón)
    NSString *sc = sbKeyShortcut(e); NSString *a = sc ? _keyIndex[sc] : nil; NSEventModifierFlags mods = 0;
    if (!a && (e.modifierFlags & NSEventModifierFlagShift)) {   // ⇧ + tecla de hot cue = borrarlo
        NSString *plain = [sc stringByReplacingOccurrencesOfString:@"shift+" withString:@""]; NSString *b = plain ? _keyIndex[plain] : nil;
        if ([b containsString:@"Hot cue"] || [b hasSuffix:@"CUE"] || [b containsString:@"Bend "]) { a = b; mods = NSEventModifierFlagShift; }   // ⇧ + ← →: paso fino
    }
    if (!a) return NO;
    BOOL down = e.type == NSEventTypeKeyDown;
    if (down && e.isARepeat && ![a hasSuffix:@"Pitch −"] && ![a hasSuffix:@"Pitch +"] && ![a hasSuffix:@"Retroceder"] && ![a hasSuffix:@"Adelantar"] && ![a hasSuffix:@"en la lista"]) return YES;
    [self djAction:a down:down mods:mods value:-1];
    return YES;
}
// Ejecuta una acción de DJ Caster. down NO = tecla/botón soltado (solo importa en CUE). value 0–1 para faders MIDI.
- (void)djAction:(NSString *)a down:(BOOL)down mods:(NSEventModifierFlags)mods value:(double)value {
    if (!_root) return;
    if ([a hasPrefix:@"Elegida · "]) {   // lo mismo, sobre la lista elegida con Tab
        BCSBDeck *D = _decks[_selDeck]; NSString *x = [a substringFromIndex:10];
        if ([x hasSuffix:@"en la lista"]) { if (down) [self deck:D moveSelection:[x hasPrefix:@"Subir"] ? -1 : 1]; return; }
        if ([x isEqual:@"Pre-escucha"]) { if (down) { NSButton *tg = [NSButton new]; tg.tag = D->idx; [self deckCue:tg]; } return; }
        [self djAction:[NSString stringWithFormat:@"%@ · %@", [self deckLetter:D->idx], x] down:down mods:mods value:value];
        return;
    }
    if ([a isEqual:@"Elegir lista A/B"]) { if (down) [self selectDeck:1 - _selDeck focus:YES]; return; }
    if ([a hasPrefix:@"A · "] || [a hasPrefix:@"B · "]) {
        BCSBDeck *D = _decks[[a hasPrefix:@"B"] ? 1 : 0]; NSString *x = [a substringFromIndex:4]; NSInteger d = D->idx;
        if ([x isEqual:@"CUE"]) { if (down) [self cueDown:D mods:mods]; else [self cueUp:D]; return; }
        if ([x hasPrefix:@"Bend "]) { int dir = [x hasSuffix:@"+"] ? 1 : -1; if (down) { D->nudgeFine = (mods & NSEventModifierFlagShift) != 0; [self deck:D bend:dir]; } else if (D->bendDir == dir) [self deck:D bend:0]; return; }
        if (!down) return;
        NSButton *tg = [NSButton new]; tg.tag = d;
        if ([x isEqual:@"PLAY / PAUSA"]) [self deckPlay:tg];
        else if ([x isEqual:@"PFL"]) [self setDeck:D pfl:!D->pflOn];
        else if ([x isEqual:@"Cargar la seleccionada"]) [self deckLoad:tg];
        else if ([x isEqual:@"Automix"]) [self deckAutomix:tg];
        else if ([x hasPrefix:@"Hot cue "]) [self hotCue:D index:[[x substringFromIndex:8] integerValue] - 1 mods:mods];
        else if ([x hasPrefix:@"Loop "]) { NSString *n = [x substringFromIndex:5]; double b = [n isEqual:@"1/4"] ? .25 : [n isEqual:@"1/2"] ? .5 : n.doubleValue; [self deck:D loopBeats:b]; }
        else if ([x isEqual:@"Salir del loop"]) [self loopOff:D];
        else if ([x isEqual:@"SYNC"]) [self syncDeck:D quiet:NO];
        else if ([x isEqual:@"TAP"]) [self deckTap:tg];
        else if ([x isEqual:@"Key Lock"]) { D->keyBtn.state = D->keyBtn.state == NSControlStateValueOn ? NSControlStateValueOff : NSControlStateValueOn; [self deckKeyLock:D->keyBtn]; }
        else if ([x isEqual:@"Auto cue"]) { D->autoBtn.state = D->autoBtn.state == NSControlStateValueOn ? NSControlStateValueOff : NSControlStateValueOn; [self deckAutoCue:D->autoBtn]; }
        else if ([x isEqual:@"Pitch −"] || [x isEqual:@"Pitch +"]) [self setDeck:D pitch:round(([[self plist:d][@"pitch"] doubleValue] + ([x hasSuffix:@"+"] ? 1 : -1) * [self pitchStep]) * 100) / 100 quiet:NO];
        else if ([x isEqual:@"Pitch 0"]) [self setDeck:D pitch:0 quiet:NO];
        else if ([x isEqual:@"Pitch (fader)"]) [self setDeck:D pitch:round((value * 32 - 16) * 10) / 10 quiet:YES];
        else if ([x isEqual:@"Volumen"]) { D->vol.doubleValue = -60 + value * 66; [self deckVol:D->vol]; }
        else if ([x isEqual:@"Vol. PFL"]) { D->pflVol.doubleValue = -30 + value * 36; [self deckPflVol:D->pflVol]; }
        else if ([x isEqual:@"Retroceder"] || [x isEqual:@"Adelantar"]) { tg.tag = d * 10 + ([x isEqual:@"Adelantar"] ? 1 : 0); [self deckSkip:tg]; }
        else if ([x isEqual:@"IN"] || [x isEqual:@"OUT"]) { tg.tag = d * 10 + ([x isEqual:@"OUT"] ? 1 : 0); [self deckMark:tg]; }
        else if ([x isEqual:@"Anterior"]) [self deckPrev:tg];
        else if ([x isEqual:@"Siguiente"]) [self deckNext:tg];
        else if ([x isEqual:@"STOP"]) [self deckStopNow:D];
        return;
    }
    if (!down) return;
    if ([a isEqual:@"Parar todo"]) [self stopAll];
    else if ([a isEqual:@"Previa (PFL)"]) [self togglePFL:nil];
    else if ([a isEqual:@"Vol. botones"]) { _master.doubleValue = -30 + value * 36; [self masterChanged:_master]; }
    else if ([a isEqual:@"Máster DJ Caster"]) self.masterDb = -60 + value * 70;
    else if ([a isEqual:@"Ver/ocultar botonera"]) [self togglePads:nil];
    else if ([a isEqual:@"Crossfader"]) { _xfSlider.doubleValue = value; [self xfMoved:_xfSlider]; }
    else if ([a hasPrefix:@"Crossfader "]) { _xfSlider.doubleValue = [a hasSuffix:@"A"] ? 0 : [a hasSuffix:@"B"] ? 1 : .5; [self xfMoved:_xfSlider]; }
    else if ([a hasPrefix:@"Botón "]) { NSInteger i = [[a substringFromIndex:6] integerValue] - 1; if (i >= 0 && i < [self padCount:_tab] && [[self padAt:_tab index:i][@"file"] length]) [self triggerTab:_tab index:i]; else NSBeep(); }
}

#pragma mark Opciones (como las de una cabina)

static void BCThemeMenuSafe(NSMenu *m) { (void)m; }   // DJ Caster tiene su propio aspecto: el menú queda como el del sistema

- (double)pitchStep { double v = [_data[@"pitchStep"] doubleValue]; return v > 0 ? v : .2; }
- (void)optionsMenu:(NSButton *)b {
    NSMenu *m = [NSMenu new]; m.autoenablesItems = NO;
    NSMenuItem *(^item)(NSString *, SEL, NSInteger, BOOL) = ^NSMenuItem *(NSString *t, SEL a, NSInteger tag, BOOL on) {
        NSMenuItem *it = [m addItemWithTitle:t action:a keyEquivalent:@""]; it.target = self; it.tag = tag; it.state = on ? NSControlStateValueOn : NSControlStateValueOff; return it; };
    item(BCTr(@"Teclado y mando MIDI…"), @selector(openMap:), 0, NO);
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:BCTr(@"Botón CUE") action:nil keyEquivalent:@""].enabled = NO;
    NSInteger cm = [_data[@"cueMode"] integerValue];
    item(BCTr(@"   Estándar: sonando vuelve al CUE · parado suena mientras lo mantienes"), @selector(optCueMode:), 0, cm == 0);
    item(BCTr(@"   Igual, y si lo mantienes más de 3 s sigue sonando al soltar"), @selector(optCueMode:), 1, cm == 1);
    item(BCTr(@"   Invertido: parado en el CUE mientras lo mantienes, al soltar arranca"), @selector(optCueMode:), 2, cm == 2);
    [m addItemWithTitle:BCTr(@"Botón PLAY") action:nil keyEquivalent:@""].enabled = NO;
    NSInteger pm = [_data[@"playMode"] integerValue];
    item(BCTr(@"   PLAY / PAUSA"), @selector(optPlayMode:), 0, pm == 0);
    item(BCTr(@"   Sonando, PLAY vuelve a arrancar desde el CUE"), @selector(optPlayMode:), 1, pm == 1);
    [m addItemWithTitle:BCTr(@"Paso del pitch (C V , .)") action:nil keyEquivalent:@""].enabled = NO;
    double ps = [self pitchStep];
    for (NSNumber *n in @[@.1, @.2, @.5, @1]) item([NSString stringWithFormat:@"   %@ %%", [[NSString stringWithFormat:@"%g", n.doubleValue] stringByReplacingOccurrencesOfString:@"." withString:@","]], @selector(optPitchStep:), (NSInteger)round(n.doubleValue * 10), fabs(ps - n.doubleValue) < .001);
    [m addItem:NSMenuItem.separatorItem];
    item(BCTr(@"El 🎧 PFL sigue al plato elegido con Tab"), @selector(optPflFollow:), 0, [self pflFollow]);
    BCThemeMenuSafe(m);
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, b.bounds.size.height + 4) inView:b];
}
- (void)optCueMode:(NSMenuItem *)it { _data[@"cueMode"] = @(it.tag); [self save]; [self say:@[BCTr(@"CUE estándar."), BCTr(@"CUE: si lo mantienes más de 3 s, sigue sonando al soltar."), BCTr(@"CUE invertido: parado mientras lo mantienes, al soltar arranca desde el CUE.")][MAX(0, MIN(2, it.tag))]]; }
- (void)optPlayMode:(NSMenuItem *)it { _data[@"playMode"] = @(it.tag); [self save]; [self say:it.tag ? BCTr(@"PLAY sonando: vuelve a arrancar desde el CUE.") : BCTr(@"PLAY / PAUSA.")]; }
- (void)optPitchStep:(NSMenuItem *)it { _data[@"pitchStep"] = @(it.tag / 10.0); [self save]; [self say:[NSString stringWithFormat:BCTr(@"Pitch − / + de %g %% en %g %%."), it.tag / 10.0, it.tag / 10.0]]; }
- (BOOL)pflFollow { return _data[@"pflFollow"] ? [_data[@"pflFollow"] boolValue] : YES; }   // de serie: el PFL va con el plato elegido
- (void)routePflFollow:(NSButton *)c { _data[@"pflFollow"] = @(c.state == NSControlStateValueOn); [self save]; if ([self pflFollow]) [self selectDeck:_selDeck focus:NO]; }
- (void)optPflFollow:(NSMenuItem *)it { _data[@"pflFollow"] = @(![self pflFollow]); [self save]; if ([self pflFollow]) [self selectDeck:_selDeck focus:NO]; }

#pragma mark Canal de cada plato: crossfader y 🎧 PFL

// Crossfader A ↔ B (0 = todo A, 1 = todo B). Curva «completa»: en el centro suenan las dos al 100 %.
- (double)xfPos { return _data[@"xf"] ? MAX(0, MIN(1, [_data[@"xf"] doubleValue])) : .5; }
- (double)xfGain:(NSInteger)d { double x = [self xfPos]; return d ? MIN(1, 2 * x) : MIN(1, 2 * (1 - x)); }
- (void)xfMoved:(NSSlider *)s { double v = s.doubleValue; if (fabs(v - .5) < .025) v = .5; _data[@"xf"] = @(v); s.doubleValue = v; [self saveSoon]; }
- (void)xfCenter:(id)sender { _data[@"xf"] = @.5; _xfSlider.doubleValue = .5; [self saveSoon]; }
// La escucha (auriculares): la tarjeta elegida para la previa o, si no, los auriculares de la mesa (o la salida del Mac).
static NSString *sbHeadphonesKey(NSString *cueCard) {
    if (cueCard.length) return cueCard;
    NSString *uid = MREngine.generalSettings[@"monitorDevice"];
    if (!uid.length || [uid isEqual:@"default"]) {
        AudioDeviceID dev = 0; UInt32 sz = sizeof(dev);
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, &dev) != noErr || !dev) return nil;
        CFStringRef u = NULL; sz = sizeof(u); AudioObjectPropertyAddress ua = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        if (AudioObjectGetPropertyData(dev, &ua, 0, NULL, &sz, &u) != noErr || !u) return nil;
        uid = CFBridgingRelease(u);
    }
    return [uid stringByAppendingString:@"#0"];
}
- (void)applyPFL:(BCSBDeck *)D {
    NSString *cueCard = [self.routing[@"cue"][@"card"] isKindOfClass:NSString.class] ? self.routing[@"cue"][@"card"] : @"";
    for (int i = 0; i < 2; i++) {
        BCSBPlayer *p = D->music[i]; if (!p) continue;
        if (p->pflFeed) { [BCSBCards.shared detach:p->pflFeed]; p->pflFeed = NULL; }
        if (D->pflOn && p->src) { NSString *k = sbHeadphonesKey(cueCard); if (k) { [BCSBCards.shared keepCardOpen:k]; p->pflFeed = [BCSBCards.shared attach:p->src toCard:k]; if (p->pflFeed) BCSBFeedSetGain(p->pflFeed, 0); } }
    }
    D->pflBtn.state = D->pflOn ? NSControlStateValueOn : NSControlStateValueOff;
}
- (void)setDeck:(BCSBDeck *)D pfl:(BOOL)on {
    D->pflOn = on; [self applyPFL:D];
    if (on && D->music[D->active] && !D->music[D->active]->pflFeed && [self deckCurrent:D]) [self say:BCTr(@"🎧 No encuentro la salida de escucha: elige una en 🔈 Salidas → Escucha previa.")];
    else [self say:on ? [NSString stringWithFormat:BCTr(@"🎧 PFL %@: oyes el plato %@ en tu escucha (%@) aunque su fader esté abajo."), [self deckLetter:D->idx], [self deckLetter:D->idx], [self cueName]] : [NSString stringWithFormat:BCTr(@"🎧 PFL %@ apagado."), [self deckLetter:D->idx]]];
}
- (void)deckPFL:(NSButton *)b { BCSBDeck *D = _decks[MAX(0, MIN(1, b.tag))]; [self setDeck:D pfl:!D->pflOn]; }
- (void)deckAutomix:(NSButton *)b {
    BCSBDeck *D = _decks[MAX(0, MIN(1, b.tag))]; BOOL on = ![self automix:D]; [self plist:D->idx][@"automix"] = @(on); [self save]; [self updateDeckUI:D];
    [self say:on ? [NSString stringWithFormat:BCTr(@"AUTOMIX %@: al acabar cada canción entra la siguiente sola, con su fundido."), [self deckLetter:D->idx]] : [NSString stringWithFormat:BCTr(@"AUTOMIX %@ apagado: al acabar, la canción se para y queda cargada."), [self deckLetter:D->idx]]];
}

#pragma mark Máster de DJ Caster (canal de la mesa)

- (double)masterDb { return _data[@"djMaster"] ? [_data[@"djMaster"] doubleValue] : 0; }
- (void)setMasterDb:(double)db { _data[@"djMaster"] = @(round(MAX(-60, MIN(10, db)) * 10) / 10); [self saveSoon]; }
- (BOOL)masterMuted { return [_data[@"djMute"] boolValue]; }
- (void)setMasterMuted:(BOOL)m { _data[@"djMute"] = @(m); [self save]; }
- (float)outputPeakDb { return _routed ? (float)_djPeakDb : -96; }

#pragma mark Lista elegida (Tab) y pitch bend momentáneo

// Tab elige la lista A o B (como Tab elige Previo o Programa en la mesa): las flechas, el bend y «Elegida · …» actúan sobre ella.
- (void)selectDeck:(NSInteger)d focus:(BOOL)focus {
    _selDeck = MAX(0, MIN(1, d));
    if ([self pflFollow]) for (BCSBDeck *D in _decks) if (D->pflOn != (D->idx == _selDeck)) { D->pflOn = D->idx == _selDeck; [self applyPFL:D]; }
    for (BCSBDeck *D in _decks) {
        BOOL on = D->idx == _selDeck; NSColor *c = [self deckColor:D->idx];
        D->card.layer.borderWidth = on ? 3 : 1;
        D->card.layer.borderColor = (on ? c : [NSColor colorWithSRGBRed:.165 green:.172 blue:.192 alpha:1]).CGColor;
        D->djRow.wantsLayer = YES; D->djRow.layer.cornerRadius = 8;
        D->djRow.layer.backgroundColor = on ? [c colorWithAlphaComponent:.16].CGColor : NSColor.clearColor.CGColor;
        D->djRow.layer.borderWidth = on ? 3 : 0; D->djRow.layer.borderColor = c.CGColor;
        D->view.selected = on; D->view.needsDisplay = YES;
        D->djLetter.litLevel = on ? 1 : .25; D->djLetter.needsDisplay = YES;   // la letra del plato elegido, encendida a tope
    }
    if (focus) {
        BCSBDeck *D = _decks[_selDeck];
        [self.window makeFirstResponder:D->list];
        if (D->list.selectedRow < 0 && D->list.numberOfRows > 0) { NSInteger r = MAX(0, MIN([self rowOf:D file:D->index], D->list.numberOfRows - 1)); [D->list selectRowIndexes:[NSIndexSet indexSetWithIndex:r] byExtendingSelection:NO]; [D->list scrollRowToVisible:r]; }
        [self say:[NSString stringWithFormat:BCTr(@"Lista elegida: %@ (%@). ↑ ↓ para moverte por sus canciones · ← → pitch bend · Tab cambia de lista."), [self deckLetter:_selDeck], [self plist:_selDeck][@"name"] ?: @""]];
    }
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSTableView *t = n.object; if (t.tag != _selDeck && t.selectedRow >= 0 && t.window.firstResponder == t) [self selectDeck:t.tag focus:NO];
}
- (void)deck:(BCSBDeck *)D moveSelection:(NSInteger)step {
    NSInteger n = D->list.numberOfRows; if (!n) { NSBeep(); return; }
    NSInteger r = D->list.selectedRow; r = r < 0 ? (step > 0 ? 0 : n - 1) : MAX(0, MIN(n - 1, r + step));
    [D->list selectRowIndexes:[NSIndexSet indexSetWithIndex:r] byExtendingSelection:NO]; [D->list scrollRowToVisible:r];
}
// Pitch bend: mientras se mantiene, la canción va un poco más rápida (+) o más lenta (−) y, si sigues, cada vez más;
// al soltar vuelve exactamente al pitch que tenías. No se guarda: sirve para cuadrar los golpes a mano.
static const double kBendStart = 1.5, kBendRate = 4, kBendMax = 8;   // % al pulsar · % por segundo manteniendo · tope
// Con el plato parado (pausa, CUE o vacío con la canción elegida) ← → no cambian la velocidad: mueven la posición,
// como el jog de una cabina. Un toque = 5 ms (con ⇧, 1 ms); mantenido, cada vez más deprisa. Si estaba parado justo
// en su CUE, el CUE se mueve con él; si no, se mueve la pausa (y luego CUE la fija como punto CUE).
- (BOOL)deckStill:(BCSBDeck *)D { BCSBPlayer *p = [self deckCurrent:D]; return p ? D->paused && !D->cueHolding : [self deckShownFile:D] != nil; }
- (void)deck:(BCSBDeck *)D nudgeTo:(double)ms {
    BCSBPlayer *p = [self deckCurrent:D]; NSString *f = p ? p->file : [self deckShownFile:D];
    double dur = p ? obs_source_media_get_duration(p->src) : 0; ms = MAX(0, dur > 0 ? MIN(ms, dur - 200) : ms);
    D->nudgePos = ms; D->view.posMs = ms; D->view.needsDisplay = YES;
    if (p) sbSeekNow(p, (int64_t)ms); else D->cuePos = ms;
    if (D->nudgeCue && f) [self marksOf:D->idx file:f][@"cue"] = @(round(ms * 10) / 10);
}
- (void)deck:(BCSBDeck *)D bend:(int)dir {
    if (!dir && D->nudging) {   // soltar ← →: se queda ahí
        D->nudging = NO; D->bendDir = 0; if (D->nudgeCue) [self save];
        [self say:[NSString stringWithFormat:@"%@ %@: %@%@", D->nudgeCue ? @"CUE" : BCTr(@"Pausa"), [self deckLetter:D->idx], sbTimeT(D->nudgePos), D->nudgeCue ? @"" : BCTr(@" · pulsa CUE para fijarlo como punto CUE")]];
        return;
    }
    if (dir && [self deckStill:D]) {
        BCSBPlayer *p = [self deckCurrent:D]; NSString *f = p ? p->file : [self deckShownFile:D];
        double pos = [self deckPos:D], cue = f ? [self cuePointOf:D file:f] : -1;
        if (D->nudgePos > 0 && fabs(pos - D->nudgePos) < 150) pos = D->nudgePos;   // la posición afinada (el reproductor la da en ms enteros)
        D->nudging = YES; D->bendDir = dir; D->bend = 0; D->bendStart = D->nudgeLast = CACurrentMediaTime();
        D->nudgeCue = cue >= 0 && fabs(pos - cue) < 2; if (D->nudgeCue) pos = cue;
        D->viewFile = f; [self deck:D nudgeTo:pos + dir * (D->nudgeFine ? 1 : 5)];
        return;
    }
    D->bendDir = dir; D->bendStart = CACurrentMediaTime(); D->bend = dir * kBendStart;
    if (D->paused) D->bend = 0;
    [self applyDeckRate:D]; [self showBend:D];
}
- (void)showBend:(BCSBDeck *)D {
    double v = [[self plist:D->idx][@"pitch"] doubleValue];
    D->pitchLabel.stringValue = D->bendDir ? [NSString stringWithFormat:@"%@ %@", [self pitchText:v + D->bend], D->bendDir > 0 ? @"⇡" : @"⇣"] : [self pitchText:v];
    D->pitchLabel.textColor = D->bendDir ? [self deckColor:D->idx] : NSColor.labelColor;
}
- (void)tickBend {
    double now = CACurrentMediaTime();
    for (BCSBDeck *D in _decks) if (D->loopPending) {   // loop esperando a su golpe
        BCSBPlayer *p = [self deckCurrent:D]; if (!p || D->loopBeats <= 0) { D->loopPending = NO; continue; }
        double pos = [self deckPos:D];
        if (pos < D->loopA - 4000) { D->loopPending = NO; D->loopBeats = 0; }   // un salto atrás lo cancela
        else if (pos >= D->loopA - 2) { D->loopPending = NO; if (pos < D->loopB) sbLoop(p, D->loopA, D->loopB); else D->loopBeats = 0; }
    }
    for (BCSBDeck *D in _decks) {
        if (!D->bendDir) continue;
        if (D->nudging) {   // parado: mantenido avanza o retrocede, de ¼ a 2 veces el tiempo real (con ⇧, de 1/20 a ¼)
            double held = now - D->bendStart, dt = now - D->nudgeLast; D->nudgeLast = now;
            if (held > .3) { double v = D->nudgeFine ? MIN(.25, .05 + (held - .3) * .1) : MIN(2, .25 + (held - .3) * .9); [self deck:D nudgeTo:D->nudgePos + D->bendDir * v * dt * 1000]; }
            continue;
        }
        double mag = MIN(kBendMax, kBendStart + MAX(0, now - D->bendStart - .3) * kBendRate), b = D->bendDir * mag;
        if (fabs(b - D->bend) >= .1) { D->bend = b; [self applyDeckRate:D]; [self showBend:D]; }
    }
}
- (void)windowDidResignKey:(NSNotification *)n {   // si se suelta la tecla fuera de la ventana, el bend no se queda puesto
    for (BCSBDeck *D in _decks) if (D->bendDir) [self deck:D bend:0];
}

#pragma mark CUE, hot cues, auto cue y bucles (DJ Caster)

static void sbPause(BCSBPlayer *p, BOOL paused) {   // reproductor de lista: al instante
    if (!p || !p->src) return;
    calldata_t cd = {0}; calldata_set_bool(&cd, "paused", paused); proc_handler_call(obs_source_get_proc_handler(p->src), "set_paused", &cd); calldata_free(&cd);
}
static void sbLoop(BCSBPlayer *p, double a, double b) {
    if (!p || !p->src) return;
    calldata_t cd = {0}; calldata_set_float(&cd, "start", a); calldata_set_float(&cd, "end", b); proc_handler_call(obs_source_get_proc_handler(p->src), "loop_ms", &cd); calldata_free(&cd);
}
- (NSMutableDictionary *)songMarks:(BCSBDeck *)D { return D->viewFile ? [self marksOf:D->idx file:D->viewFile] : nil; }
- (double)firstSoundMs:(NSString *)file {   // auto cue: primer sonido de verdad (salta el silencio del principio)
    NSArray *pk = [_peakCache[file] isKindOfClass:NSDictionary.class] ? _peakCache[file][@"peaks"] : nil; if (!pk.count) return 0;
    double mx = 0; for (NSNumber *v in pk) mx = MAX(mx, v.doubleValue);
    static NSMutableDictionary<NSString *, NSNumber *> *exact; if (!exact) exact = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@|%lu", file, (unsigned long)pk.count];
    if (exact[key]) return exact[key].doubleValue;
    double thr = MAX(.01, mx * .03);
    for (NSUInteger i = 0; i < pk.count; i++) if ([pk[i] doubleValue] > thr) {
        double approx = i * 1000.0 / 50, t = BCBeatFirstSound(file, approx, (float)thr);   // la onda va de 20 en 20 ms; el archivo, a la muestra
        double r = t >= 0 ? MAX(0, t - 1) : MAX(0, approx - 20); exact[key] = @(r); return r;
    }
    return 0;
}
- (double)cuePointOf:(BCSBDeck *)D file:(NSString *)f {   // −1 = ninguno
    NSDictionary *m = [self marksOf:D->idx file:f]; if (m[@"cue"]) return [m[@"cue"] doubleValue];
    if ([[self plist:D->idx][@"autocue"] boolValue]) return MAX([m[@"in"] doubleValue], [self firstSoundMs:f]);
    return -1;
}
- (double)startPointFor:(BCSBDeck *)D file:(NSString *)f {
    double in = [[self marksOf:D->idx file:f][@"in"] doubleValue];
    if (D->cuePos > 0 && [D->viewFile isEqual:f]) return D->cuePos;
    double c = [self cuePointOf:D file:f]; return c >= 0 ? MAX(c, 0) : in;
}
// Imán: un punto fijado «al oído» cae en el ataque (golpe, nota) más cercano, a menos de 40 ms. Si lo acabas de afinar con ← →, se respeta tal cual.
- (double)deck:(BCSBDeck *)D snap:(double)pos file:(NSString *)f {
    if (D->nudgePos > 0 && fabs(pos - D->nudgePos) < .6) return pos;
    double a = BCBeatNearestAttack(f, pos, 40); return a >= 0 ? a : pos;
}
// CUE estilo cabina: sonando → vuelve al punto CUE y se para. Parado → fija el CUE donde estés y, mientras lo mantienes, suena.
- (void)cueDown:(BCSBDeck *)D mods:(NSEventModifierFlags)m {
    NSString *f = [self deckShownFile:D]; if (!f) { NSBeep(); return; }
    D->viewFile = f; NSMutableDictionary *mk = [self marksOf:D->idx file:f];
    if (m & NSEventModifierFlagOption) { [mk removeObjectForKey:@"cue"]; [self save]; [self say:[NSString stringWithFormat:BCTr(@"Lista %@: punto CUE quitado."), [self deckLetter:D->idx]]]; return; }
    BCSBPlayer *p = [self deckCurrent:D];
    double cue = [self cuePointOf:D file:f];
    D->cueDownAt = CACurrentMediaTime();
    if ([_data[@"cueMode"] integerValue] == 2) {   // invertido: al CUE y parado mientras se mantiene; al soltar arranca
        double pos = [self deckPos:D];
        if (p && D->paused && (cue < 0 || fabs(pos - cue) > 1)) { pos = [self deck:D snap:pos file:f]; mk[@"cue"] = @(round(pos * 10) / 10); [self save]; cue = pos; }
        if (!p) { NSInteger r = [[self filesOf:D->idx] indexOfObject:f]; [self deck:D load:r == NSNotFound ? 0 : r]; D->cupArmed = YES; return; }
        if (!D->paused) sbPause(p, YES);
        D->paused = YES; [self deck:D seekTo:cue >= 0 ? cue : [self startPointFor:D file:f]]; D->cupArmed = YES;
        [self updateDeckUI:D]; return;
    }
    if (p && !D->paused) {   // sonando: vuelve al CUE y se para
        sbPause(p, YES); D->paused = YES;
        [self deck:D seekTo:cue >= 0 ? cue : [mk[@"in"] doubleValue]];
        [self updateDeckUI:D]; return;
    }
    double pos = [self deckPos:D];
    if (cue < 0 || fabs(pos - cue) > 1) { pos = [self deck:D snap:pos file:f]; mk[@"cue"] = @(round(pos * 10) / 10); [self save]; cue = pos;
        [self say:[NSString stringWithFormat:BCTr(@"Lista %@: punto CUE en %@. Mantén CUE para escucharlo; PLAY lanza desde ahí."), [self deckLetter:D->idx], sbTimeT(pos)]]; }
    D->cueHolding = YES;
    if (p) { [self deck:D seekTo:cue]; sbPause(p, NO); D->paused = NO; }
    else { D->cuePos = MAX(cue, 1); NSInteger r = [[self filesOf:D->idx] indexOfObject:f]; [self deck:D playIndex:r == NSNotFound ? 0 : r crossfade:NO]; D->cueHolding = YES; }
    [self updateDeckUI:D];
}
- (void)cueUp:(BCSBDeck *)D {
    if (D->cupArmed) {   // invertido: al soltar arranca desde el CUE
        D->cupArmed = NO; BCSBPlayer *p = [self deckCurrent:D];
        if (p) { p->park = NO; sbPause(p, NO); D->paused = NO; [self updateDeckUI:D]; }
        return;
    }
    if (!D->cueHolding) return;
    if ([_data[@"cueMode"] integerValue] == 1 && CACurrentMediaTime() - D->cueDownAt > 3) { D->cueHolding = NO; [self updateDeckUI:D]; return; }   // mantenido 3 s: sigue sonando
    D->cueHolding = NO;
    BCSBPlayer *p = D->music[D->active]; if (!p || !p->playing) return;
    sbPause(p, YES); D->paused = YES;
    double cue = [self cuePointOf:D file:p->file]; if (cue >= 0) [self deck:D seekTo:cue];
    [self updateDeckUI:D];
}
// Hot cue: vacío → se guarda donde esté sonando (o donde marcaste la onda). Guardado → lanza la canción desde ahí. ⌥ o ⇧: borrar.
- (void)hotCue:(BCSBDeck *)D index:(NSInteger)n mods:(NSEventModifierFlags)m {
    NSString *f = [self deckShownFile:D]; if (!f) { NSBeep(); return; }
    D->viewFile = f; NSMutableDictionary *mk = [self marksOf:D->idx file:f];
    NSMutableArray *hot = [NSMutableArray arrayWithArray:[mk[@"hot"] isKindOfClass:NSArray.class] ? mk[@"hot"] : @[]];
    while (hot.count < 4) [hot addObject:NSNull.null];
    BOOL set = [hot[n] isKindOfClass:NSNumber.class];
    if (m & (NSEventModifierFlagOption | NSEventModifierFlagShift)) {
        hot[n] = NSNull.null; mk[@"hot"] = hot; [self save]; [self say:[NSString stringWithFormat:BCTr(@"Lista %@: hot cue %ld borrado."), [self deckLetter:D->idx], (long)n + 1]]; return;
    }
    if (!set) {
        double pos = [self deck:D snap:[self deckHeardPos:D] file:f]; hot[n] = @(round(pos * 10) / 10); mk[@"hot"] = hot; [self save];
        [self say:[NSString stringWithFormat:BCTr(@"Lista %@: hot cue %ld en %@ («%@»). Púlsalo para lanzar desde ahí (⌥clic: borrar)."), [self deckLetter:D->idx], (long)n + 1, sbTimeT(pos), f.lastPathComponent.stringByDeletingPathExtension]];
        return;
    }
    double at = [hot[n] doubleValue];
    BCSBPlayer *p = [self deckCurrent:D];
    if (p) { [self deck:D seekTo:at]; if (D->paused) { sbPause(p, NO); D->paused = NO; } D->cueHolding = NO; }
    else { D->cuePos = MAX(at, 1); NSInteger r = [[self filesOf:D->idx] indexOfObject:f]; [self deck:D playIndex:r == NSNotFound ? 0 : r crossfade:NO]; }
    [self updateDeckUI:D];
}
- (void)deckAutoCue:(NSButton *)b {
    BCSBDeck *D = _decks[b.tag]; BOOL on = b.state == NSControlStateValueOn;
    [self plist:D->idx][@"autocue"] = @(on); [self save];
    [self say:on ? [NSString stringWithFormat:BCTr(@"Lista %@: AUTO CUE activado. Cada canción sin CUE arranca en su primer sonido (sin el silencio del principio)."), [self deckLetter:D->idx]]
                 : [NSString stringWithFormat:BCTr(@"Lista %@: AUTO CUE desactivado."), [self deckLetter:D->idx]]];
}
// Bucles de 1/4 a 16 golpes, cuadrados con la rejilla. Repetir el mismo tamaño lo quita; otro tamaño lo cambia sin saltar.
static const double kLoopSizes[] = {.25, .5, 1, 2, 4, 8, 16};
- (void)deck:(BCSBDeck *)D loopBeats:(double)beats {
    BCSBPlayer *p = [self deckCurrent:D]; if (!p) { NSBeep(); [self say:BCTr(@"Los loops funcionan con la canción sonando.")]; return; }
    if (D->loopBeats > 0 && fabs(D->loopBeats - beats) < .001) { [self loopOff:D]; return; }
    NSDictionary *bi = [self bpmInfo:p->file]; double bpm = [bi[@"bpm"] doubleValue], beat0 = [bi[@"beat"] doubleValue]; NSArray *g = [self gridOf:bi];
    BOOL guess = bpm <= 0; if (guess) { bpm = 120; beat0 = 0; g = nil; }
    double pos = [self deckPos:D], ca;
    if (D->loopBeats > 0) ca = BCBeatCoord(g, bpm, beat0, D->loopA);   // cambia el tamaño, mismo inicio
    else {   // cuantizado al golpe MÁS CERCANO a lo que OÍAS al pulsar (o ¼ / ½ golpe): pulsar un pelín antes no lo manda al anterior
        double unit = MIN(1, beats); ca = round(BCBeatCoord(g, bpm, beat0, [self deckHeardPos:D]) / unit) * unit;
    }
    double a = BCBeatMs(g, bpm, beat0, ca), b = BCBeatMs(g, bpm, beat0, ca + beats);   // la duración sale de los golpes de ESE tramo
    if (pos >= b) { ca += floor((BCBeatCoord(g, bpm, beat0, pos) - ca) / beats) * beats; a = BCBeatMs(g, bpm, beat0, ca); b = BCBeatMs(g, bpm, beat0, ca + beats); }   // el cabezal ya pasó el final: empieza en su vuelta actual
    if (a < 0) { b -= a; a = 0; }
    double len = b - a;
    D->loopBeats = beats; D->loopA = a; D->loopB = a + len; D->loopSetAt = CACurrentMediaTime();
    if (pos < a - 2) D->loopPending = YES;   // el golpe aún no ha llegado: el bucle se pone al llegar (ver tick), sin saltar
    else { D->loopPending = NO; sbLoop(p, a, a + len); }
    NSString *sz = beats == .25 ? @"1/4" : beats == .5 ? @"1/2" : [NSString stringWithFormat:@"%g", beats];
    [self say:[NSString stringWithFormat:BCTr(@"Lista %@: LOOP de %@ %@%@. Vuelve a pulsarlo para salir."), [self deckLetter:D->idx], sz, beats > 1 ? BCTr(@"golpes") : BCTr(@"golpe"), guess ? BCTr(@" (sin BPM: a 120)") : @""]];
}
- (void)loopOff:(BCSBDeck *)D {
    BCSBPlayer *p = D->music[D->active]; if (p) sbLoop(p, 0, 0); D->loopPending = NO;
    if (D->loopBeats > 0) [self say:[NSString stringWithFormat:BCTr(@"Lista %@: fuera del loop."), [self deckLetter:D->idx]]];
    D->loopBeats = 0;
}
- (void)deckLoopKey:(NSButton *)b { [self deck:_decks[b.tag / 10] loopBeats:kLoopSizes[b.tag % 10]]; }
- (void)deckHotKey:(NSButton *)b { [self hotCue:_decks[b.tag / 10] index:b.tag % 10 mods:NSApp.currentEvent.modifierFlags]; }

- (NSString *)deckShownFile:(BCSBDeck *)D {
    NSArray *files = [self filesOf:D->idx];
    BCSBPlayer *p = [self deckCurrent:D]; if (p) return p->file;
    NSInteger r = D->list.selectedRow >= 0 ? [self fileIndex:D row:D->list.selectedRow] : (D->index >= 0 ? D->index : [self firstVisible:D]);
    return r >= 0 && r < (NSInteger)files.count ? files[r] : nil;
}
// Onda de la canción: 50 valores por segundo, se lee una vez en segundo plano y se guarda en memoria.
- (NSDictionary *)peaksFor:(NSString *)file {
    if (!file.length) return nil;
    if (!_peakCache) _peakCache = [NSMutableDictionary dictionary];
    id c = _peakCache[file]; if ([c isKindOfClass:NSDictionary.class]) return c; if (c) return nil;
    _peakCache[file] = @NO;
    __weak BCSoundboard *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        double dur = 0; AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:file] error:nil];
        if (f && f.processingFormat.sampleRate > 0) dur = f.length / f.processingFormat.sampleRate * 1000;
        NSInteger bins = MAX(1, MIN(60000, (NSInteger)(dur / 1000 * 50)));
        NSArray *pk = dur > 0 ? [BCSoundboard peaksForFile:file bins:bins duration:&dur] : @[];
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (me) me->_peakCache[file] = @{@"peaks": pk ?: @[], @"dur": @(dur)}; });
    });
    return nil;
}
- (void)refreshDJ {
    for (BCSBDeck *D in _decks) {
        if (!D->view) continue;
        NSString *f = [self deckShownFile:D];
        if (![f isEqual:D->viewFile]) { D->viewFile = f; if (![self deckCurrent:D]) D->cuePos = 0; }
        NSDictionary *pk = [self peaksFor:f]; NSDictionary *mk = f ? [self marksOf:D->idx file:f] : nil;
        BCSBPlayer *p = [self deckCurrent:D];
        double dur = p ? obs_source_media_get_duration(p->src) : 0; if (dur <= 0) dur = [pk[@"dur"] doubleValue];
        D->view.peaks = pk[@"peaks"]; D->view.loading = f && !pk; D->view.durationMs = dur;
        D->view.posMs = [self deckHeardPos:D]; D->view.inMs = [mk[@"in"] doubleValue]; D->view.outMs = [mk[@"out"] doubleValue];
        D->view.playing = p != nil; D->view.onAir = p && !D->paused && !p->park && !p->parkAfterFade; D->view.rate = [self deckRate:D->idx];
        NSDictionary *bi = [self bpmInfo:f]; D->view.bpm = [bi[@"bpm"] doubleValue]; D->view.beatMs = [bi[@"beat"] doubleValue]; D->view.beats = [self gridOf:bi];
        NSArray *hot = [mk[@"hot"] isKindOfClass:NSArray.class] ? mk[@"hot"] : @[];
        D->view.hot = hot; D->view.cueMs = f ? [self cuePointOf:D file:f] : -1;
        if (D->loopBeats > 0 && p && !D->loopPending) { double rp = [self deckPos:D]; if (rp < D->loopA - 60 || rp > D->loopB + 60) D->loopBeats = 0; }   // un salto lo sacó del bucle
        if (D->loopBeats > 0 && !p) D->loopBeats = 0;
        D->view.loopIn = D->loopBeats > 0 ? D->loopA : 0; D->view.loopOut = D->loopBeats > 0 ? D->loopB : 0;
        for (NSInteger h = 0; h < (NSInteger)D->hotBtns.count; h++) {
            BOOL on = h < (NSInteger)hot.count && [hot[h] isKindOfClass:NSNumber.class]; BCLitButton *hb = D->hotBtns[h];
            CGFloat lv = on ? .55 : .06; if (hb.litLevel != lv) { hb.litLevel = lv; hb.needsDisplay = YES; }
        }
        for (NSInteger l = 0; l < (NSInteger)D->loopBtns.count; l++) {
            BOOL on = D->loopBeats > 0 && fabs(D->loopBeats - kLoopSizes[l]) < .001; BCLitButton *lb = D->loopBtns[l];
            if (lb.forceLit != on) { lb.forceLit = on; lb.needsDisplay = YES; }
        }
        BOOL cueLit = D->cueHolding || (D->paused && p);
        if (D->djCue.forceLit != cueLit) { D->djCue.forceLit = cueLit; D->djCue.needsDisplay = YES; }
        D->djCue.blink = D->paused && !D->cueHolding;
        D->view.needsDisplay = YES;
        if (D->syncPending && p && !p->pendingSeek && CACurrentMediaTime() - p->startedAt > .4) [self alignDeck:D to:_decks[1 - D->idx]];
        BCSBDeck *O = _decks[1 - D->idx]; double eb = [self deckEffBpm:D], ob = [self deckEffBpm:O];
        D->bpmLabel.stringValue = bi ? [NSString stringWithFormat:@"%.1f BPM", eb] : (f ? @"… BPM" : @"");
        D->bpmLabel.toolTip = bi ? [NSString stringWithFormat:BCTr(@"Canción: %.1f BPM · con el pitch: %.1f BPM"), D->view.bpm, eb] : nil;
        BOOL matched = eb > 0 && ob > 0 && (fabs(eb - ob) < .05 || fabs(eb - 2 * ob) < .1 || fabs(2 * eb - ob) < .1);
        matched = matched || D->syncLock;   // enganchado: SYNC encendido
        if (D->syncBtn.forceLit != matched) { D->syncBtn.forceLit = matched; D->syncBtn.needsDisplay = YES; }
        D->djTitle.stringValue = f ? f.lastPathComponent.stringByDeletingPathExtension : @"—";
        double pos = D->view.posMs, end = D->view.outMs > 0 ? D->view.outMs : dur;
        D->djTime.stringValue = dur > 0 ? [NSString stringWithFormat:@"%@   −%@", sbTimeT(pos), sbTime(MAX(0, end - pos))] : @"";
        D->djLetter.forceLit = p != nil; D->djLetter.blink = D->paused;
        if (D->paused) D->djLetter.needsDisplay = YES;
    }
}
- (void)buildDJ {
    _dj = [[BCSBFlip alloc] initWithFrame:NSMakeRect(14, 34, _root.bounds.size.width - 28, kDJH - 6)]; _dj.autoresizingMask = NSViewWidthSizable; [_root addSubview:_dj];
    _dj.wantsLayer = YES; _dj.layer.backgroundColor = [NSColor colorWithSRGBRed:.055 green:.058 blue:.07 alpha:1].CGColor; _dj.layer.cornerRadius = 12;
    _dj.layer.borderWidth = 1; _dj.layer.borderColor = [NSColor colorWithSRGBRed:.165 green:.172 blue:.192 alpha:1].CGColor;
    CGFloat W = _dj.bounds.size.width, rowH = (_dj.bounds.size.height - 12 - kXFH) / 2;
    __weak BCSoundboard *ws = self;
    for (BCSBDeck *D in _decks) {
        NSInteger d = D->idx; CGFloat y = 6 + d * rowH; NSColor *c = [self deckColor:d];
        BCSBDeckRow *row = [[BCSBDeckRow alloc] initWithFrame:NSMakeRect(0, y, W, rowH)]; row.autoresizingMask = NSViewWidthSizable; [_dj addSubview:row]; D->djRow = row;
        [row registerForDraggedTypes:@[NSPasteboardTypeFileURL, @"bc.sb.row", @"bc.sb.path"]];
        row.enter = ^NSDragOperation(id<NSDraggingInfo> info) { BCSoundboard *me = ws; if (!me) return NSDragOperationNone; BCSBDeck *X = me->_decks[d];
            BOOL ok = ![me deckOnAir:X]; if (X->view.dropState != (ok ? 1 : 2)) { X->view.dropState = ok ? 1 : 2; X->view.needsDisplay = YES; }
            return ok ? NSDragOperationCopy : NSDragOperationNone; };
        row.exit = ^{ BCSoundboard *me = ws; if (!me) return; BCSBDeck *X = me->_decks[d]; if (X->view.dropState) { X->view.dropState = 0; X->view.needsDisplay = YES; } };
        row.drop = ^BOOL(id<NSDraggingInfo> info) { BCSoundboard *me = ws; return me ? [me deck:me->_decks[d] dropped:info.draggingPasteboard] : NO; };
        // Izquierda: letra iluminada, título y tiempo.
        D->djLetter = [self key:[self deckLetter:d] color:c action:@selector(deckSelectKey:) in:row frame:NSMakeRect(8, 6, 46, 46) tag:d];
        D->djLetter.fontSize = 20; D->djLetter.litLevel = .25; D->djLetter.toolTip = BCTr(@"Elegir este plato (Tab): las flechas, Intro y el bend actúan sobre él. Se ilumina mientras suena.");
        D->djTitle = [self label:@"—" size:12 bold:YES]; D->djTitle.frame = NSMakeRect(60, 8, 150, 16); D->djTitle.lineBreakMode = NSLineBreakByTruncatingTail; D->djTitle.textColor = c; [row addSubview:D->djTitle];
        D->djTime = [self label:@"" size:12 bold:YES]; D->djTime.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightBold]; D->djTime.frame = NSMakeRect(60, 28, 150, 18); [row addSubview:D->djTime];
        D->bpmLabel = [self label:@"" size:12 bold:YES]; D->bpmLabel.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightHeavy]; D->bpmLabel.textColor = c; D->bpmLabel.frame = NSMakeRect(60, 48, 150, 16); [row addSubview:D->bpmLabel];
        D->syncBtn = [self key:@"SYNC" color:BCLitBlue() action:@selector(deckSync:) in:row frame:NSMakeRect(8, 70, 64, 26) tag:d]; D->syncBtn.fontSize = 11;
        D->syncBtn.toolTip = BCTr(@"SYNC (un toque): manda el plato que suena al aire; el otro iguala su tempo y cuadra los golpes una vez. Después mandas tú: pitch, bend y nudge a mano.");
        BCLitButton *tap = [self key:@"TAP" color:BCLitWhite() action:@selector(deckTap:) in:row frame:NSMakeRect(76, 70, 58, 26) tag:d]; tap.fontSize = 11;
        tap.toolTip = BCTr(@"Toca al ritmo 4 veces o más para fijar el BPM de esta canción. ⌥clic: ×2 · ⇧clic: ÷2");
        D->keyBtn = [self key:@"KEY" color:BCLitAmber() action:@selector(deckKeyLock:) in:row frame:NSMakeRect(138, 70, 64, 26) tag:d]; D->keyBtn.fontSize = 11;
        D->keyBtn.buttonType = NSButtonTypePushOnPushOff; D->keyBtn.state = [[self plist:d][@"keylock"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        D->keyBtn.toolTip = BCTr(@"Key Lock: cambia la velocidad sin que cambie el tono de la canción");
        // Centro: onda en vivo.
        D->view = [[BCSBDeckView alloc] initWithFrame:NSMakeRect(220, 4, W - 220 - 300 - 32, rowH - 44)]; D->view.color = c; D->view.letter = [self deckLetter:d]; D->view.autoresizingMask = NSViewWidthSizable; [row addSubview:D->view];
        // Ecualizador del plato: agudos, medios y graves (−20 … +6 dB). La tecla de cada banda la quita entera (KILL).
        NSView *eq = [[BCSBFlip alloc] initWithFrame:NSMakeRect(W - 300 - 30 - 128, 0, 124, rowH - 38)]; eq.autoresizingMask = NSViewMinXMargin; [row addSubview:eq]; D->eqView = eq;
        NSTextField *el = [self label:@"EQ" size:9.5 bold:YES]; el.textColor = c; el.frame = NSMakeRect(4, 2, 24, 13); [eq addSubview:el];
        NSButton *er = [self btn:@"0" action:@selector(deckEqReset:) in:eq frame:NSMakeRect(88, -1, 34, 18)]; er.tag = d; er.controlSize = NSControlSizeMini; er.font = [NSFont systemFontOfSize:9]; er.toolTip = BCTr(@"Ecualizador plano");
        CGFloat eh = eq.bounds.size.height;
        for (NSInteger b = 0; b < 3; b++) {
            NSSlider *sl = [NSSlider sliderWithValue:0 minValue:kEqKill maxValue:6 target:self action:@selector(deckEq:)];
            sl.vertical = YES; sl.frame = NSMakeRect(9 + b * 40, 16, 22, eh - 16 - 26); sl.tag = d * 10 + b; sl.continuous = YES; sl.numberOfTickMarks = 3; sl.controlSize = NSControlSizeSmall;
            sl.toolTip = [NSString stringWithFormat:BCTr(@"%@ del plato %@: de −20 dB a +6 dB (cerca del centro se queda en 0)"), @[BCTr(@"Agudos (brillo)"), BCTr(@"Medios (voces)"), BCTr(@"Graves (bombo y bajo)")][b], [self deckLetter:d]];
            [eq addSubview:sl]; D->eqSl[b] = sl;
            BCLitButton *k = [self key:@[BCTr(@"AGU"), BCTr(@"MED"), BCTr(@"GRA")][b] color:@[BCLitBlue(), BCLitGreen(), BCLitRed()][b] action:@selector(deckEqKill:) in:eq frame:NSMakeRect(1 + b * 40, eh - 24, 38, 22) tag:d * 10 + b];
            k.fontSize = 10; k.litLevel = .12; k.toolTip = [NSString stringWithFormat:BCTr(@"KILL: quita los %@ de golpe (otro clic los devuelve). ⌥clic: a 0 dB."), @[@"agudos", @"medios", @"graves"][b]];
            D->eqKill[b] = k;
        }
        [self updateEqUI:D];
        // Efectos: FILTRO (izquierda quita agudos, derecha quita graves) y ECO, FLANGER y REVERB con su cantidad.
        NSView *fv = [[BCSBFlip alloc] initWithFrame:NSMakeRect(W - 300 - 30 - 128 - 154, 0, 150, rowH - 38)]; fv.autoresizingMask = NSViewMinXMargin; [row addSubview:fv]; D->fxView = fv;
        // Pestaña que despliega o recoge el ecualizador y los efectos (recogidos, la onda ocupa todo).
        D->fxTab = [self key:@"FX" color:c action:@selector(toggleFxPanel:) in:row frame:NSMakeRect(W - 300 - 28, 4, 26, rowH - 44) tag:d];
        D->fxTab.fontSize = 10; D->fxTab.litLevel = .08; D->fxTab.autoresizingMask = NSViewMinXMargin;
        D->fxTab.toolTip = BCTr(@"Desplegar o recoger el ecualizador y los efectos (FILTRO, ECO, FLANGER, REVERB). Recogidos, la onda ocupa todo el ancho.");
        NSButton *flb = [self btn:BCTr(@"FILTRO") action:@selector(deckFxFilterReset:) in:fv frame:NSMakeRect(0, -1, 52, 16)]; flb.tag = d; flb.bordered = NO;
        flb.attributedTitle = [[NSAttributedString alloc] initWithString:BCTr(@"FILTRO") attributes:@{NSForegroundColorAttributeName: c, NSFontAttributeName: [NSFont boldSystemFontOfSize:9.5]}];
        flb.toolTip = BCTr(@"Clic: filtro abierto (al centro)");
        NSTextField *fl1 = [self label:BCTr(@"− agudos   ·   − graves") size:8.5 bold:NO]; fl1.textColor = NSColor.tertiaryLabelColor; fl1.alignment = NSTextAlignmentRight; fl1.frame = NSMakeRect(50, 1, 98, 12); [fv addSubview:fl1];
        D->fxFilter = [NSSlider sliderWithValue:0 minValue:-1 maxValue:1 target:self action:@selector(deckFxFilter:)];
        D->fxFilter.frame = NSMakeRect(0, 14, 150, 20); D->fxFilter.tag = d; D->fxFilter.continuous = YES; D->fxFilter.numberOfTickMarks = 3; D->fxFilter.controlSize = NSControlSizeSmall;
        D->fxFilter.toolTip = BCTr(@"FILTRO del plato. Al centro, abierto. A la izquierda va quitando agudos (suena apagado, como tras una pared); a la derecha va quitando graves (suena fino). Para entrar y salir de una mezcla.");
        [fv addSubview:D->fxFilter];
        NSArray *fxn = @[BCTr(@"ECO"), @"FLANGER", @"REVERB"]; CGFloat fxw[3] = {36, 56, 56}, fx0 = 0;
        for (NSInteger e = 0; e < 3; e++) {
            BCLitButton *k = [self key:fxn[e] color:@[BCLitBlue(), BCLitAmber(), BCLitGreen()][e] action:@selector(deckFxKey:) in:fv frame:NSMakeRect(fx0, 38, fxw[e], 26) tag:d * 10 + e];
            k.fontSize = 9; k.litLevel = .1; fx0 += fxw[e] + 1;
            k.toolTip = @[BCTr(@"ECO: repite lo que suena cuadrado con el BPM (¾ de golpe). Al apagarlo, la cola se va sola."), BCTr(@"FLANGER: el barrido «a avión» que sube y baja cada 8 golpes."), BCTr(@"REVERB: sala grande. Al apagarla, la cola se va sola.")][e];
            D->fxKey[e] = k;
        }
        NSTextField *fxl = [self label:@"FX" size:9.5 bold:YES]; fxl.textColor = c; fxl.frame = NSMakeRect(0, 72, 20, 13); [fv addSubview:fxl];
        D->fxAmt = [NSSlider sliderWithValue:[self fxAmount:d] minValue:0 maxValue:1 target:self action:@selector(deckFxAmt:)];
        D->fxAmt.frame = NSMakeRect(20, 68, 130, 20); D->fxAmt.tag = d; D->fxAmt.continuous = YES; D->fxAmt.controlSize = NSControlSizeSmall;
        D->fxAmt.toolTip = BCTr(@"Cuánto se oye el ECO, el FLANGER o la REVERB encendidos (y lo largo de sus colas)."); [fv addSubview:D->fxAmt];
        [self updateFxUI:D]; [self layoutFxPanel:D];
        D->view.seek = ^(double ms) { BCSoundboard *me = ws; if (me) [me deck:me->_decks[d] seekTo:ms]; };
        D->view.lockedHint = ^{ BCSoundboard *me = ws; if (me) [me say:[NSString stringWithFormat:BCTr(@"Plato %@ sonando: la onda está bloqueada para no saltar al aire. Para saltar a propósito, ⌥clic."), [me deckLetter:d]]]; };
        D->view.marks = ^(double inMs, double outMs) { BCSoundboard *me = ws; if (!me) return; BCSBDeck *DD = me->_decks[d]; NSString *f = DD->viewFile; if (!f) return;
            NSMutableDictionary *m = [me marksOf:d file:f]; if (inMs > 0) m[@"in"] = @(round(inMs)); else [m removeObjectForKey:@"in"]; if (outMs > 0) m[@"out"] = @(round(outMs)); else [m removeObjectForKey:@"out"];
            [me applyMarks:DD file:f]; };
        // Derecha: saltos, entrada/salida y velocidad.
        NSView *ctl = [[BCSBFlip alloc] initWithFrame:NSMakeRect(W - 292, floor((rowH - 40 - 80) / 2), 292, 80)]; ctl.autoresizingMask = NSViewMinXMargin; [row addSubview:ctl];
        BCLitButton *rw = [self key:@"⏪ 5 s" color:BCLitWhite() action:@selector(deckSkip:) in:ctl frame:NSMakeRect(0, 6, 62, 36) tag:d * 10]; rw.fontSize = 11; rw.toolTip = BCTr(@"Retroceder 5 s (⌥: 1 s)");
        BCLitButton *ff = [self key:@"5 s ⏩" color:BCLitWhite() action:@selector(deckSkip:) in:ctl frame:NSMakeRect(64, 6, 62, 36) tag:d * 10 + 1]; ff.fontSize = 11; ff.toolTip = BCTr(@"Adelantar 5 s (⌥: 1 s)");
        BCLitButton *in = [self key:@"IN" color:BCLitGreen() action:@selector(deckMark:) in:ctl frame:NSMakeRect(0, 44, 62, 34) tag:d * 10]; in.toolTip = BCTr(@"Entrada de la canción donde está ahora (⌥clic: quitarla). La canción empezará ahí.");
        BCLitButton *ou = [self key:@"OUT" color:BCLitRed() action:@selector(deckMark:) in:ctl frame:NSMakeRect(64, 44, 62, 34) tag:d * 10 + 1]; ou.toolTip = BCTr(@"Salida de la canción donde está ahora (⌥clic: quitarla). Al llegar, pasa a la siguiente.");
        NSTextField *pl = [self label:@"PITCH" size:9.5 bold:YES]; pl.textColor = c; pl.frame = NSMakeRect(136, 6, 60, 13); [ctl addSubview:pl];
        D->pitch = [NSSlider sliderWithValue:[[self plist:d][@"pitch"] doubleValue] minValue:-16 maxValue:16 target:self action:@selector(deckPitch:)];
        D->pitch.tag = d; D->pitch.frame = NSMakeRect(132, 20, 150, 22); D->pitch.numberOfTickMarks = 9; D->pitch.continuous = YES;
        D->pitch.toolTip = BCTr(@"Velocidad, de −16 % a +16 %, en vivo. Sin Key Lock cambia también el tono, como un tocadiscos.");
        [ctl addSubview:D->pitch];
        D->pitchLabel = [self label:[self pitchText:[[self plist:d][@"pitch"] doubleValue]] size:13 bold:YES];
        D->pitchLabel.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightBold]; D->pitchLabel.frame = NSMakeRect(132, 52, 78, 18); [ctl addSubview:D->pitchLabel];
        NSButton *z = [self btn:@"0 %" action:@selector(deckPitchReset:) in:ctl frame:NSMakeRect(210, 46, 72, 28)]; z.tag = d; z.toolTip = BCTr(@"Velocidad normal");
        // Abajo: CUE, hot cues, loops y auto cue.
        CGFloat sy = rowH - 36;
        D->djCue = [BCSBHoldKey keyWithTitle:@"CUE" color:BCLitAmber() target:nil action:nil]; D->djCue.frame = NSMakeRect(8, sy, 62, 30); D->djCue.fontSize = 12; [row addSubview:D->djCue];
        D->djCue.toolTip = BCTr(@"CUE: sonando, vuelve al punto CUE y para. Parado, fija el CUE donde estés y suena mientras lo mantienes (PLAY lo deja sonando). ⌥clic: quitar el CUE.");
        D->djCue.down = ^(NSEventModifierFlags m) { BCSoundboard *me = ws; if (me) [me cueDown:me->_decks[d] mods:m]; };
        D->djCue.up = ^{ BCSoundboard *me = ws; if (me) [me cueUp:me->_decks[d]]; };
        NSMutableArray *hb = [NSMutableArray array];
        for (NSInteger h = 0; h < 4; h++) {
            BCLitButton *k = [self key:[NSString stringWithFormat:@"%ld", (long)h + 1] color:sbHotColor(h) action:@selector(deckHotKey:) in:row frame:NSMakeRect(76 + h * 44, sy, 40, 30) tag:d * 10 + h];
            k.fontSize = 13; k.litLevel = .06; k.toolTip = [NSString stringWithFormat:BCTr(@"Hot cue %ld: vacío, lo guarda donde suena (o donde marcaste la onda). Guardado, lanza la canción desde ahí. ⌥clic: borrar."), (long)h + 1];
            [hb addObject:k];
        }
        D->hotBtns = hb;
        NSTextField *ll = [self label:@"LOOP" size:9.5 bold:YES]; ll.textColor = c; ll.frame = NSMakeRect(258, sy + 8, 36, 13); [row addSubview:ll];
        NSMutableArray *lb = [NSMutableArray array]; NSArray *names = @[@"¼", @"½", @"1", @"2", @"4", @"8", @"16"];
        for (NSInteger l = 0; l < 7; l++) {
            BCLitButton *k = [self key:names[l] color:c action:@selector(deckLoopKey:) in:row frame:NSMakeRect(294 + l * 42, sy, 38, 30) tag:d * 10 + l];
            k.fontSize = 13; k.toolTip = [NSString stringWithFormat:BCTr(@"Loop de %@ %@, cuadrado con los golpes. Púlsalo otra vez para salir."), names[l], l > 2 ? BCTr(@"golpes") : BCTr(@"golpe")];
            [lb addObject:k];
        }
        D->loopBtns = lb;
        D->autoBtn = [self key:@"AUTO CUE" color:BCLitWhite() action:@selector(deckAutoCue:) in:row frame:NSMakeRect(594, sy, 92, 30) tag:d]; D->autoBtn.fontSize = 11;
        D->autoBtn.buttonType = NSButtonTypePushOnPushOff; D->autoBtn.state = [[self plist:d][@"autocue"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        D->autoBtn.toolTip = BCTr(@"AUTO CUE: las canciones sin punto CUE se cargan en su primer sonido, sin el silencio del principio");
        // Transporte único del plato y su canal: PLAY/PAUSA, STOP, 🎧 PFL y fader al aire.
        NSView *tr = [[BCSBFlip alloc] initWithFrame:NSMakeRect(W - 392, sy - 4, 392, 38)]; tr.autoresizingMask = NSViewMinXMargin; [row addSubview:tr];
        D->playBtn = [self key:@"▶ PLAY" color:BCLitGreen() action:@selector(deckPlay:) in:tr frame:NSMakeRect(0, 2, 84, 34) tag:d]; D->playBtn.fontSize = 12;
        D->playBtn.toolTip = BCTr(@"PLAY / PAUSA. Con el plato vacío carga la canción elegida en la lista y la lanza.");
        D->stopBtn = [self key:@"■ STOP" color:BCLitRed() action:@selector(deckStop:) in:tr frame:NSMakeRect(88, 2, 68, 34) tag:d]; D->stopBtn.fontSize = 11;
        D->stopBtn.toolTip = BCTr(@"STOP: para y vuelve al CUE; la canción sigue cargada. Otra vez: al principio.");
        D->pflBtn = [self key:@"🎧 PFL" color:BCLitAmber() action:@selector(deckPFL:) in:tr frame:NSMakeRect(160, 2, 68, 34) tag:d]; D->pflBtn.fontSize = 11;
        D->pflBtn.buttonType = NSButtonTypePushOnPushOff; D->pflBtn.blink = YES;
        D->pflBtn.toolTip = BCTr(@"🎧 PFL: oyes este plato en tu escucha (auriculares) aunque su fader esté abajo. Para preparar e igualar la canción sin que salga al aire.");
        NSTextField *al = [self label:BCTr(@"AL AIRE") size:9.5 bold:YES]; al.textColor = c; al.frame = NSMakeRect(236, 0, 60, 13); [tr addSubview:al];
        D->vol = [NSSlider sliderWithValue:[[self plist:d][@"volume"] doubleValue] minValue:-60 maxValue:6 target:self action:@selector(deckVol:)];
        D->vol.tag = d; D->vol.frame = NSMakeRect(232, 13, 156, 22); D->vol.continuous = YES; [tr addSubview:D->vol];
        D->vol.toolTip = al.toolTip = BCTr(@"Fader del plato: cuánto sale al aire. Abajo del todo = silencio (el 🎧 PFL se sigue oyendo).");
    }
    // Crossfader A ↔ B (en el centro suenan las dos enteras).
    CGFloat xy = 6 + 2 * rowH + 4, xw = 676, xx = floor((W - xw) / 2);
    NSView *xf = [[BCSBFlip alloc] initWithFrame:NSMakeRect(xx, xy, xw, kXFH - 8)]; xf.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin; [_dj addSubview:xf];
    for (int i = 0; i < 2; i++) {   // vúmetro de cada plato a su lado del crossfader: lo que sale al aire de A y de B
        _deckMeter[i] = [[BCSBMeter alloc] initWithFrame:NSMakeRect(i ? 466 : 0, 5, 120, 16)]; [xf addSubview:_deckMeter[i]];
        _deckMeter[i].toolTip = [NSString stringWithFormat:BCTr(@"Nivel del plato %@ al aire (después de su fader y del crossfader)"), [self deckLetter:i]];
    }
    NSTextField *xa = [self label:@"A" size:13 bold:YES]; xa.textColor = [self deckColor:0]; xa.frame = NSMakeRect(126, 4, 16, 18); [xf addSubview:xa];
    _xfSlider = [NSSlider sliderWithValue:[self xfPos] minValue:0 maxValue:1 target:self action:@selector(xfMoved:)]; _xfSlider.frame = NSMakeRect(144, 2, 300, 22); _xfSlider.continuous = YES; _xfSlider.numberOfTickMarks = 3; [xf addSubview:_xfSlider];
    _xfSlider.toolTip = BCTr(@"Crossfader: a la izquierda solo A, a la derecha solo B, en el centro las dos enteras.");
    NSTextField *xb = [self label:@"B" size:13 bold:YES]; xb.textColor = [self deckColor:1]; xb.frame = NSMakeRect(448, 4, 16, 18); [xf addSubview:xb];
    NSButton *xc = [self btn:BCTr(@"Centro") action:@selector(xfCenter:) in:xf frame:NSMakeRect(600, 0, 72, 26)]; xc.toolTip = BCTr(@"Crossfader al centro");
}
- (void)deckSelectKey:(NSButton *)b { [self selectDeck:b.tag focus:YES]; }
// Compatibilidad: la lista A es «la música» de siempre.
- (void)musicStop:(id)sender { [self deckStopNow:_decks[0]]; }

#pragma mark Reloj (fundidos, trozos, bucles, ducking)

- (BOOL)effectActive {   // algo de una pestaña de efectos suena al aire (la previa no cuenta)
    for (BCSBPlayer *p in _players.allValues) if (p->playing && !p->music) return YES;
    return NO;
}
- (void)tick:(NSTimer *)t {
    double now = CACurrentMediaTime(), dt = _lastTick > 0 ? MIN(.2, now - _lastTick) : 1.0 / 40; _lastTick = now;
    BOOL effectOn = [self effectActive];
    // Ducking: baja la música (las dos listas y las pestañas de canciones) mientras suena un efecto.
    double duckTarget = effectOn ? sbLin([_data[@"duckDb"] doubleValue]) : 1;
    double speed = effectOn ? 1 / .25 : 1 / .9;   // baja en 0,25 s, sube en 0,9 s
    if (_duck < duckTarget) _duck = MIN(duckTarget, _duck + dt * speed); else _duck = MAX(duckTarget, _duck - dt * speed);
    double master = sbLin([_data[@"master"] doubleValue]);
    double cueVol = sbLin([self.routing[@"cue"][@"vol"] doubleValue]);
    double djMaster = [_data[@"djMute"] boolValue] ? 0 : sbLin([_data[@"djMaster"] doubleValue]);
    [self tickBend]; [self syncTick];
    double djPeak = 0;
    double dk[2] = {0, 0};
    for (BCSBPlayer *p in self.allPlayers) if (p->peak) { double v = atomic_exchange(&p->peak->peak, 0.f); if (p->playing && !p->cue) { djPeak = MAX(djPeak, v * p->gain); _djRawPeak = MAX(_djRawPeak, v); if (p->list && p->deck >= 0 && p->deck < 2) dk[p->deck] = MAX(dk[p->deck], v * p->deckGain); } }
    for (int i = 0; i < 2; i++) {   // vúmetros de los platos (tras fader y crossfader), con la caída de los de la mesa
        double db = dk[i] > 0 ? 20 * log10(dk[i]) : -96; _deckDb[i] = db >= _deckDb[i] ? db : MAX(db, _deckDb[i] - dt * 24);
        if (_deckMeter[i] && fabs(_deckMeter[i].db - _deckDb[i]) > .2) { _deckMeter[i].db = _deckDb[i]; _deckMeter[i].needsDisplay = YES; }
    }
    double djDb = djPeak > 0 ? 20 * log10(djPeak) : -96;
    _djPeakDb = djDb >= _djPeakDb ? djDb : MAX(djDb, _djPeakDb - dt * 24);   // caída suave, como un vúmetro
    for (BCSBPlayer *p in self.allPlayers) {
        if (!p->playing || !p->src) continue;
        enum obs_media_state st = obs_source_media_get_state(p->src);
        int64_t tms = obs_source_media_get_time(p->src), dur = obs_source_media_get_duration(p->src);
        if (p->pendingSeek && (st == OBS_MEDIA_STATE_PLAYING) ) { obs_source_media_set_time(p->src, p->seekTo); p->pendingSeek = NO; p->seekTries = 1; p->seekedAt = now; continue; }
        if (p->park && !p->pendingSeek && st == OBS_MEDIA_STATE_PLAYING && (p->seekTo <= 0 || tms + 400 >= p->seekTo)) {   // cargada: ya está en su punto
            sbPause(p, YES); p->park = NO; obs_source_set_volume(p->src, 0);
            continue;
        }
        // Si el decodificador aún no estaba listo, el salto a la entrada se pierde: se repite (y no suena nada antes de la entrada).
        BOOL beforeIn = p->seekTo > 0 && tms + 400 < p->seekTo && now - p->startedAt < 3;
        if (!p->pendingSeek && beforeIn && p->seekTries > 0 && p->seekTries < 6 && now - p->seekedAt > .2) { obs_source_media_set_time(p->src, p->seekTo); p->seekTries++; p->seekedAt = now; }
        if (p->pendingSeek && now - p->startedAt > 2) p->pendingSeek = NO;
        int64_t end = p->outMs > 0 ? p->outMs : dur;
        BCSBDeck *D = p->list ? _decks[MAX(0, MIN(1, p->deck))] : nil;
        NSDictionary *pl = D ? [self plist:D->idx] : nil;
        BOOL current = D && p == D->music[D->active] && D->playing;
        // Fin del trozo o del archivo.
        BOOL ended = (st == OBS_MEDIA_STATE_ENDED || st == OBS_MEDIA_STATE_STOPPED) && now - p->startedAt > .4;
        if (!ended && !p->pendingSeek && p->outMs > 0 && tms >= p->outMs) {
            if (p->loop && !p->stopping) { obs_source_media_set_time(p->src, p->inMs); continue; }   // bucle del trozo sin hueco
            ended = YES;
        }
        if (ended) {
            if (p->loop && !p->stopping) { obs_source_media_restart(p->src); p->seekTo = p->inMs; p->pendingSeek = p->inMs > 0; p->seekTries = 0; p->startedAt = now; continue; }
            [self stopPlayerNow:p];
            if (current) {
                D->playing = NO;
                NSInteger n = [self stepFrom:D by:1], count = [self filesOf:D->idx].count;
                if ([pl[@"automix"] boolValue] && (n < count || [pl[@"repeat"] boolValue])) [self deck:D playIndex:n < count ? n : [self firstVisible:D] crossfade:NO];   // AUTOMIX: la lista sigue sola
                else if (D->index < 0 && p->file) [self deck:D loadFile:p->file index:-1];   // canción de otra carpeta: queda cargada igual
                else [self deck:D load:D->index];   // sin AUTOMIX: se para y la canción queda cargada en su CUE, como en una cabina
            }
            continue;
        }
        // Fundido de salida automático al acercarse al final (sin bucle).
        if (!p->loop && !p->stopping && p->fadeOutMs > 0 && end > 0 && end - tms <= p->fadeOutMs && tms > 0) [self fadeOut:p ms:MAX(30, end - tms)];
        // Fundido cruzado de la lista: arranca la siguiente antes de que acabe esta.
        double xfMs = [pl[@"xfade"] doubleValue] * 1000;
        if (current && !D->paused && !p->stopping && [pl[@"automix"] boolValue] && xfMs > 0 && dur > xfMs * 2 && end - tms <= xfMs && tms > 0) {
            NSInteger n = [self stepFrom:D by:1], count = [self filesOf:D->idx].count;
            if (n < count || [pl[@"repeat"] boolValue]) [self deck:D playIndex:n < count ? n : [self firstVisible:D] crossfade:YES];
        }
        // Ganancia final.
        if (p->fade < p->fadeTarget) p->fade = MIN(p->fadeTarget, p->fade + dt * p->fadeStepPerSec);
        else if (p->fade > p->fadeTarget) p->fade = MAX(p->fadeTarget, p->fade - dt * p->fadeStepPerSec);
        if (p->stopping && p->fade <= 0.001 && p->parkAfterFade) {   // STOP: se queda cargada, parada en el CUE
            p->parkAfterFade = NO; p->stopping = NO; sbPause(p, YES); sbSeekNow(p, p->seekTo); p->fade = 1; p->fadeTarget = 1; p->fadeStepPerSec = 1000;
            obs_source_set_volume(p->src, 0); for (NSValue *v in p->feeds) BCSBFeedSetGain(v.pointerValue, 0); if (p->pflFeed) BCSBFeedSetGain(p->pflFeed, 0);
            continue;
        }
        if (p->stopping && p->fade <= 0.001) { [self stopPlayerNow:p]; continue; }
        double g = sbLin(p->volDb) * p->fade * (p->cue ? cueVol : (D || p->list) ? 1 : master);   // «Vol. botones» solo para los botones: los platos tienen su fader
        if (p->music) g *= _duck;
        // 🎧 PFL del plato: antes del fader y del crossfader (se oye aunque el plato esté bajado del aire).
        if (p->pflFeed) BCSBFeedSetGain(p->pflFeed, (p->park || p->pendingSeek || beforeIn) ? 0 : (float)(sbLin(p->volDb) * p->fade * cueVol * sbLin([pl[@"pflVol"] doubleValue])));
        if (D) g *= sbLin([pl[@"volume"] doubleValue]) * [self xfGain:D->idx];   // fader del canal (hasta silencio) y crossfader
        if (p->park) g = 0;
        if (p->cue && [p->key hasPrefix:@"Previa lista"]) g *= sbLin([[self plist:[p->key hasSuffix:@"B"] ? 1 : 0][@"pflVol"] doubleValue]);   // PFL propio de cada lista
        if (D && !p->cue) p->deckGain = g;   // nivel del plato tras su fader y el crossfader (vúmetro)
        if (!p->cue) g *= djMaster;   // máster de DJ Caster (canal de la mesa)
        if (p->pendingSeek || beforeIn) g = 0;
        p->gain = g;
        if (_testMute && p->list && !p->cue) g = 0;   // pruebas automáticas: los platos no suenan por los altavoces
        obs_source_set_volume(p->src, (float)g);
        for (NSValue *v in p->feeds) BCSBFeedSetGain(v.pointerValue, (float)g);   // misma ganancia en la tarjeta directa
    }
    BCSBPlayer *ed = _cuePlayers[@"editor"];
    if (_wave) {
        BOOL on = ed && ed->playing && !ed->stopping;
        double head = on ? obs_source_media_get_time(ed->src) : -1;
        if (on && ed->pendingSeek) head = ed->seekTo;
        _wave.playheadMs = head; _wave.needsDisplay = YES;
        _edListen.forceLit = on; _edListen.blink = on;
        _edHead.stringValue = on ? [NSString stringWithFormat:@"▶ %@", sbTimeT(head)] : @"";
    }
    if (self.window.isVisible) { [self refreshPadsLive]; [self refreshDJ]; if (_pflMode) _pflBtn.needsDisplay = YES; if (_editing) _editBtn.needsDisplay = YES; }
}

#pragma mark Interfaz

- (void)show {
    if (!_root) [self build];
    [self route];
    { NSString *cc = [self.routing[@"cue"][@"card"] isKindOfClass:NSString.class] ? self.routing[@"cue"][@"card"] : @"";   // la escucha elegida queda abierta: el PFL entra sin golpe
      if (cc.length) [BCSBCards.shared keepCardOpen:cc]; }
    [self reloadTabs]; [self reloadPads]; [self updateMusicUI];
    [self.window makeKeyAndOrderFront:nil];
}
- (void)say:(NSString *)s { _status.stringValue = s ?: @""; }
- (NSButton *)btn:(NSString *)t action:(SEL)a in:(NSView *)v frame:(NSRect)f {
    NSButton *b = [NSButton buttonWithTitle:t target:self action:a]; b.frame = f; [v addSubview:b]; return b;
}
- (NSTextField *)label:(NSString *)s size:(CGFloat)sz bold:(BOOL)bold {
    NSTextField *l = [NSTextField labelWithString:s]; l.font = [NSFont systemFontOfSize:sz weight:bold ? NSFontWeightSemibold : NSFontWeightRegular]; return l;
}
- (void)build {
    NSView *cv = self.window.contentView; cv.wantsLayer = YES;
    _root = [[BCSBFlip alloc] initWithFrame:cv.bounds]; _root.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [cv addSubview:_root];
    _root.wantsLayer = YES; _root.layer.backgroundColor = [NSColor colorWithSRGBRed:.035 green:.04 blue:.05 alpha:1].CGColor;
    CGFloat W = cv.bounds.size.width, H = cv.bounds.size.height, side = 380;
    // Barra superior: pestañas.
    [self buildDJ];
    _tabsBar = [[BCSBFlip alloc] initWithFrame:NSMakeRect(14, 34 + kDJH, W - side - 40, 40)]; _tabsBar.autoresizingMask = NSViewWidthSizable; [_root addSubview:_tabsBar];
    // Panel de teclas (se adapta al ancho; si no caben, se desplaza).
    _gridScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(10, 78 + kDJH, W - side - 30, H - 78 - kDJH - 112)];
    _gridScroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; _gridScroll.drawsBackground = NO; _gridScroll.hasVerticalScroller = YES; _gridScroll.autohidesScrollers = YES;
    _grid = [[BCSBFlip alloc] initWithFrame:_gridScroll.bounds]; _gridScroll.documentView = _grid; [_root addSubview:_gridScroll];
    _browser = [[BCSBBrowser alloc] initWithFrame:_gridScroll.frame]; _browser.autoresizingMask = _gridScroll.autoresizingMask; _browser.hidden = YES; [_root addSubview:_browser];
    { __weak BCSoundboard *ws = self;
      _browser.allLists = ^NSArray *{ BCSoundboard *me = ws; NSMutableArray *a = [NSMutableArray array]; NSMutableSet *seen = [NSMutableSet set];
          for (NSDictionary *c in me.crates) for (NSString *f in c[@"files"]) if (![seen containsObject:f]) { [seen addObject:f]; [a addObject:@{@"path": f, @"where": c[@"name"] ?: @""}]; }
          return a; };
      _browser.meta = ^NSDictionary *(NSString *p) { return [ws metaFor:p]; };
      _browser.bpm = ^double(NSString *p) { BCSoundboard *me = ws; id b = [me->_data[@"bpm"] isKindOfClass:NSDictionary.class] ? me->_data[@"bpm"][p] : nil; return [b isKindOfClass:NSDictionary.class] ? [b[@"bpm"] doubleValue] : 0; };
      _browser.load = ^(NSString *p) { BCSoundboard *me = ws; if (!me) return; BCSBDeck *D = me->_decks[me->_selDeck];
          NSInteger i = [[me filesOf:D->idx] indexOfObject:p]; if (i != NSNotFound) [me deck:D load:i]; else [me deck:D loadFile:p index:-1]; };
      _browser.folderChanged = ^(NSString *d) { BCSoundboard *me = ws; me->_data[@"browserDir"] = d; [me save]; };
      NSString *bd = [_data[@"browserDir"] isKindOfClass:NSString.class] ? _data[@"browserDir"] : nil;
      if (!bd && [NSFileManager.defaultManager fileExistsAtPath:@"/Volumes/SSD JB EXT/AUDIOS DJ"]) bd = @"/Volumes/SSD JB EXT/AUDIOS DJ";
      _browser.folder = bd ?: NSHomeDirectory(); }
    _pads = [NSMutableArray array];
    // Pie: fila de teclas de función iluminadas + ducking y volumen.
    NSView *foot = [[BCSBFlip alloc] initWithFrame:NSMakeRect(14, H - 108, W - side - 40, 88)]; foot.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; [_root addSubview:foot]; _foot = foot;
    BCLitButton *panic = [self key:BCTr(@"■ Parar todo") color:BCLitRed() action:@selector(stopAllAction:) in:foot frame:NSMakeRect(0, 0, 124, 44) tag:0];
    panic.litLevel = .45; panic.keyEquivalent = @"\e"; panic.toolTip = BCTr(@"Para botones y las dos listas con fundido (Esc)");
    _pflBtn = [self key:BCTr(@"🎧 Previa") color:BCLitAmber() action:@selector(togglePFL:) in:foot frame:NSMakeRect(130, 0, 104, 44) tag:0];
    _pflBtn.buttonType = NSButtonTypePushOnPushOff; ((BCLitButton *)_pflBtn).blink = YES;
    _pflBtn.toolTip = BCTr(@"Modo previa: los botones suenan solo en tu escucha (auriculares o la tarjeta que elijas), no salen al aire");
    _editBtn = [self key:BCTr(@"✎ Editar") color:BCLitYellow() action:@selector(toggleEdit:) in:foot frame:NSMakeRect(240, 0, 100, 44) tag:0];
    _editBtn.buttonType = NSButtonTypePushOnPushOff; _editBtn.blink = YES;
    _editBtn.toolTip = BCTr(@"Modo edición: al pulsar un botón se abre su editor (pre-escucha, entrada y salida) en vez de sonar. También: ⌥clic");
    BCLitButton *outs = [self key:BCTr(@"🔈 Salidas") color:BCLitBlue() action:@selector(showRouting:) in:foot frame:NSMakeRect(346, 0, 100, 44) tag:0];
    outs.toolTip = BCTr(@"Por qué tarjeta salen los botones de DJ Caster, cada lista de música y la escucha previa");
    _boardFxBtn = [self key:BCTr(@"Procesado") color:BCLitBlue() action:@selector(fxToggle:) in:foot frame:NSMakeRect(452, 0, 104, 44) tag:0];
    _boardFxBtn.buttonType = NSButtonTypePushOnPushOff; _boardFxBtn.identifier = @"board";
    _boardFxBtn.toolTip = BCTr(@"Ecualizador, compresor multibanda y limitador de los botones. Clic: encender o apagar · ⚙︎ o ⌥clic: ajustar");
    NSButton *gear = [self btn:@"⚙︎" action:@selector(fxOpen:) in:foot frame:NSMakeRect(560, 8, 36, 28)]; gear.identifier = @"board"; gear.toolTip = BCTr(@"Ajustar el procesado de los botones");
    BCLitButton *mapK = [self key:BCTr(@"Opciones ▾") color:BCLitWhite() action:@selector(optionsMenu:) in:foot frame:NSMakeRect(604, 0, 104, 44) tag:0];
    mapK.toolTip = BCTr(@"Teclado y mando MIDI de DJ Caster, cómo funcionan CUE y PLAY, paso del pitch y PFL");
    NSTextField *dl = [self label:@"Ducking" size:12 bold:NO]; dl.frame = NSMakeRect(2, 60, 56, 18); dl.toolTip = BCTr(@"Cuánto bajan las listas y las canciones cuando suena un efecto"); [foot addSubview:dl];
    _duckPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(58, 54, 96, 28) pullsDown:NO];
    for (NSString *t in @[BCTr(@"No bajar"), @"−6 dB", @"−9 dB", @"−12 dB", @"−18 dB", @"−24 dB"]) [_duckPop addItemWithTitle:t];
    _duckPop.target = self; _duckPop.action = @selector(duckChanged:); [foot addSubview:_duckPop];
    NSTextField *ml = [self label:BCTr(@"Vol. botones") size:12 bold:NO]; ml.frame = NSMakeRect(168, 60, 80, 18); [foot addSubview:ml];
    _master = [NSSlider sliderWithValue:0 minValue:-30 maxValue:6 target:self action:@selector(masterChanged:)]; _master.frame = NSMakeRect(248, 58, foot.bounds.size.width - 250 - 170, 22); _master.autoresizingMask = NSViewWidthSizable; [foot addSubview:_master];
    // Ocultar la botonera: las listas A y B ocupan todo el espacio para ver y buscar las canciones.
    _padsBtn = [self key:BCTr(@"▾ Ocultar botonera") color:BCLitYellow() action:@selector(togglePads:) in:foot frame:NSMakeRect(foot.bounds.size.width - 160, 52, 160, 32) tag:0];
    _padsBtn.fontSize = 11; _padsBtn.autoresizingMask = NSViewMinXMargin;
    _padsBtn.toolTip = BCTr(@"Oculta los botones de sonido para que las listas A y B se vean en grande. Otra pulsación los vuelve a mostrar.");
    _status = [self label:@"" size:11 bold:NO]; _status.textColor = NSColor.secondaryLabelColor; _status.frame = NSMakeRect(14, H - 18, W - side - 40, 16);
    _status.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; _status.lineBreakMode = NSLineBreakByTruncatingTail; [_root addSubview:_status];
    for (BCSBDeck *D in _decks) [self buildDeck:D];
    [self applyPadsHidden];
    [self selectDeck:0 focus:NO];
    [self updateFxButtons];
    [self startDJMapping];
    [self say:BCTr(@"Clic: suena · otro clic: para con fundido · ✎ EDITAR o ⌥clic: pre-escucha, entrada y salida · 🎧 PREVIA: escuchar sin salir al aire.")];
}
- (BOOL)isEditing { return _editing; }
- (void)toggleEdit:(NSButton *)b {
    _editing = b.state == NSControlStateValueOn;
    for (BCSBPad *v in _pads) v.needsDisplay = YES;
    [self say:_editing ? BCTr(@"✎ MODO EDICIÓN: pulsa un botón para abrir su editor (pre-escucha, entrada y salida). Vuelve a pulsar ✎ EDITAR para salir.") : BCTr(@"Modo edición apagado: los botones vuelven a sonar al pulsarlos.")];
}
- (void)padEdit:(BCSBPad *)v {
    if ([v.pad[@"file"] length]) [self openEditor:v.index]; else [self chooseFileForPad:v.index];
}
- (void)windowDidResize:(NSNotification *)n { [self applyPadsHidden]; }
- (void)ensurePadViews {
    NSInteger n = [self padCount:_tab];
    while ((NSInteger)_pads.count < n) { BCSBPad *p = [[BCSBPad alloc] initWithFrame:NSZeroRect]; p.board = self; p.index = _pads.count; [_grid addSubview:p]; [_pads addObject:p]; }
    for (BCSBPad *p in _pads) p.hidden = p.index >= n;
}
- (void)layoutPads {
    NSInteger n = [self padCount:_tab];
    CGFloat W = _gridScroll.contentSize.width, H = _gridScroll.contentSize.height;
    NSInteger cols = MAX(4, MIN(10, (NSInteger)floor(W / 118)));       // botones de ~118 px o más
    NSInteger rows = (n + cols - 1) / cols;
    CGFloat w = floor(W / cols), h = MAX(62, MIN(120, floor(H / rows)));
    _grid.frame = NSMakeRect(0, 0, W, MAX(H, rows * h));
    for (BCSBPad *p in _pads) if (p.index < n) p.frame = NSMakeRect((p.index % cols) * w, (p.index / cols) * h, w, h);
}
- (void)reloadTabs {
    for (NSView *v in _tabsBar.subviews.copy) [v removeFromSuperview];
    _tabButtons = [NSMutableArray array]; CGFloat x = 0; __weak BCSoundboard *ws = self;
    for (NSInteger i = 0; i < (NSInteger)self.tabs.count; i++) {
        NSDictionary *t = self.tabs[i];
        BCSBTab *b = [BCSBTab buttonWithTitle:([@[@"Efectos",@"Público",@"Canciones"] containsObject:t[@"name"]] ? BCTr(t[@"name"]) : t[@"name"]) target:self action:@selector(tabClicked:)];
        b.bordered = NO; b.tag = i; b.tint = sbHex(t[@"color"], NSColor.systemBlueColor); b.selectedTab = i == _tab;
        CGFloat w = MAX(96, [b.title sizeWithAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold]}].width + 44);
        b.frame = NSMakeRect(x, 2, w, 34); x += w + 4;
        b.toolTip = [t[@"duck"] boolValue] ? BCTr(@"Baja la música al sonar · clic derecho para cambiarlo") : BCTr(@"Música: no baja la música; la bajan los efectos · clic derecho para cambiarlo");
        b.onRight = ^(NSEvent *e) { [ws tabMenu:i event:e]; };
        [_tabsBar addSubview:b]; [_tabButtons addObject:b];
    }
    NSButton *add = [NSButton buttonWithTitle:@"＋" target:self action:@selector(addTab:)]; add.bezelStyle = NSBezelStyleCircular; add.frame = NSMakeRect(x + 2, 4, 32, 30);
    add.toolTip = BCTr(@"Nueva pestaña de botones"); [_tabsBar addSubview:add];
    BCLitButton *nav = [self key:BCTr(@"🔎 NAVEGADOR") color:BCLitBlue() action:@selector(toggleBrowser:) in:_tabsBar frame:NSMakeRect(_tabsBar.bounds.size.width - 150, 2, 150, 34) tag:0];
    nav.fontSize = 12; nav.autoresizingMask = NSViewMinXMargin; nav.forceLit = _browsing;
    nav.toolTip = BCTr(@"Cambia la botonera por un navegador: busca en todas las listas o en una carpeta del disco y arrastra la canción a un plato. Otro clic vuelve a la botonera.");
    for (BCSBTab *t in _tabButtons) t.selectedTab = !_browsing && t.tag == _tab;
}
- (void)toggleBrowser:(id)s {
    _browsing = !_browsing; _browser.hidden = !_browsing || [self padsHidden]; _gridScroll.hidden = _browsing || [self padsHidden];
    if (_browsing) { _browser.frame = _gridScroll.frame; [_browser refresh]; [self.window makeFirstResponder:_browser.search]; }
    [self reloadTabs];
    [self say:_browsing ? BCTr(@"🔎 Navegador: busca en todas las listas (o en una carpeta) y arrastra la canción a un plato parado. Otro clic vuelve a la botonera.") : BCTr(@"Botonera a la vista.")];
}
- (void)reloadPads {
    [self ensurePadViews]; [self layoutPads];
    NSArray *pads = self.tabs[_tab][@"pads"];
    for (NSInteger i = 0; i < (NSInteger)_pads.count && i < (NSInteger)pads.count; i++) { _pads[i].pad = pads[i]; _pads[i].playing = NO; _pads[i].pflMode = _pflMode; _pads[i].needsDisplay = YES; }
    NSInteger d = [_data[@"duckDb"] integerValue]; NSDictionary *map = @{@0: @0, @(-6): @1, @(-9): @2, @(-12): @3, @(-18): @4, @(-24): @5};
    [_duckPop selectItemAtIndex:[map[@(d)] integerValue]];
    _master.doubleValue = [_data[@"master"] doubleValue];
    [self refreshPadsLive];
}
- (void)refreshPadsLive {
    double pulse = (sin(CACurrentMediaTime() * 5) + 1) / 2;
    for (BCSBPad *v in _pads) {
        if (v.hidden) continue;
        NSString *key = [NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)v.index];
        BCSBPlayer *p = _players[key], *c = _cuePlayers[key];
        BOOL cueOn = c && c->playing && !c->stopping;
        if (cueOn && !(p && p->playing && !p->stopping)) p = c;   // muestra el progreso de la previa
        if (v.cueOn != cueOn || v.pflMode != _pflMode) { v.cueOn = cueOn; v.pflMode = _pflMode; v.needsDisplay = YES; }
        BOOL on = p && p->playing && !p->stopping;
        v.playing = on;
        if (on && p->src) {
            int64_t t = obs_source_media_get_time(p->src), d = obs_source_media_get_duration(p->src);
            int64_t start = p->inMs, end = p->outMs > 0 ? p->outMs : d;
            v.progress = end > start ? (double)(t - start) / (double)(end - start) : 0;
            v.timeText = p->loop ? BCTr(@"∞ en bucle") : [@"−" stringByAppendingString:sbTime(end - t)];
            v.pulse = pulse; v.needsDisplay = YES;
        }
    }
    for (NSInteger i = 0; i < (NSInteger)_tabButtons.count; i++) {   // pestañas con algo sonando
        BOOL any = NO; for (NSString *k in _players) if ([k hasPrefix:[NSString stringWithFormat:@"%ld:", (long)i]] && _players[k]->playing && !_players[k]->stopping) any = YES;
        if (_tabButtons[i].active != any) { _tabButtons[i].active = any; _tabButtons[i].needsDisplay = YES; }
    }
    for (BCSBDeck *D in _decks) {
        BOOL pre = [self cuePlaying:[@"lista" stringByAppendingString:[self deckLetter:D->idx]]];
        if (D->cueBtn.forceLit != pre) { D->cueBtn.forceLit = pre; D->cueBtn.blink = pre; D->cueBtn.needsDisplay = YES; }
        if (pre) D->cueBtn.needsDisplay = YES;
        if (D->pflOn) D->pflBtn.needsDisplay = YES;   // parpadeo del PFL encendido
        D->list.tag = D->idx;
        BOOL on = [self deckOnAir:D]; if (D->playBtn.forceLit != on) [self updateDeckUI:D];
    }
}
- (void)tabClicked:(BCSBTab *)b { _tab = b.tag; if (_browsing) [self toggleBrowser:nil]; [self reloadTabs]; [self reloadPads]; }
- (void)addTab:(id)sender {
    NSString *c = sbSwatches()[self.tabs.count % sbSwatches().count];
    [self.tabs addObject:[self newTab:[NSString stringWithFormat:BCTr(@"Pestaña %lu"), (unsigned long)self.tabs.count + 1] color:c duck:YES]];
    _tab = self.tabs.count - 1; [self save]; [self reloadTabs]; [self reloadPads]; [self renameTab:_tab];
}
- (void)tabMenu:(NSInteger)i event:(NSEvent *)e {
    NSMutableDictionary *t = self.tabs[i]; NSMenu *m = [NSMenu new];
    [[m addItemWithTitle:BCTr(@"Renombrar…") action:@selector(menuRenameTab:) keyEquivalent:@""] setTag:i];
    NSMenuItem *colors = [m addItemWithTitle:@"Color" action:nil keyEquivalent:@""]; NSMenu *cm = [NSMenu new];
    for (NSString *hex in sbSwatches()) { NSMenuItem *it = [cm addItemWithTitle:@"   " action:@selector(menuTabColor:) keyEquivalent:@""]; it.tag = i; it.representedObject = hex; it.target = self;
        NSImage *sw = [NSImage imageWithSize:NSMakeSize(36, 14) flipped:NO drawingHandler:^BOOL(NSRect r) { [sbHex(hex, NSColor.grayColor) setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4] fill]; return YES; }]; it.image = sw; }
    colors.submenu = cm;
    NSMenuItem *duck = [m addItemWithTitle:BCTr(@"Baja la música al sonar (efectos)") action:@selector(menuTabDuck:) keyEquivalent:@""]; duck.tag = i; duck.state = [t[@"duck"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    NSMenuItem *ex = [m addItemWithTitle:BCTr(@"Uno a la vez en esta pestaña") action:@selector(menuTabExclusive:) keyEquivalent:@""]; ex.tag = i; ex.state = [t[@"exclusive"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    NSMenuItem *sz = [m addItemWithTitle:BCTr(@"Número de botones") action:nil keyEquivalent:@""]; NSMenu *zm = [NSMenu new];
    for (NSNumber *n in @[@16, @24, @32, @48, @64]) { NSMenuItem *it = [zm addItemWithTitle:[NSString stringWithFormat:BCTr(@"%@ botones"), n] action:@selector(menuTabSize:) keyEquivalent:@""];
        it.tag = i; it.representedObject = n; it.target = self; it.state = [self padCount:i] == n.integerValue ? NSControlStateValueOn : NSControlStateValueOff; }
    sz.submenu = zm;
    [m addItem:NSMenuItem.separatorItem];
    NSMenuItem *del = [m addItemWithTitle:BCTr(@"Borrar pestaña…") action:@selector(menuDeleteTab:) keyEquivalent:@""]; del.tag = i;
    for (NSMenuItem *it in m.itemArray) if (it.action) it.target = self;
    [NSMenu popUpContextMenu:m withEvent:e forView:_tabsBar];
}
- (void)renameTab:(NSInteger)i {
    NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Nombre de la pestaña");
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)]; f.stringValue = self.tabs[i][@"name"]; a.accessoryView = f; a.window.initialFirstResponder = f;
    [a addButtonWithTitle:BCTr(@"Aceptar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn || !f.stringValue.length) return;
        self.tabs[i][@"name"] = f.stringValue; [self save]; [self reloadTabs];
    }];
}
- (void)menuRenameTab:(NSMenuItem *)m { [self renameTab:m.tag]; }
- (void)menuTabColor:(NSMenuItem *)m { self.tabs[m.tag][@"color"] = m.representedObject; [self save]; [self reloadTabs]; }
- (void)menuTabDuck:(NSMenuItem *)m { NSMutableDictionary *t = self.tabs[m.tag]; t[@"duck"] = @(![t[@"duck"] boolValue]); [self save]; [self reloadTabs];
    for (NSString *k in _players) if ([k hasPrefix:[NSString stringWithFormat:@"%ld:", (long)m.tag]]) _players[k]->music = ![t[@"duck"] boolValue]; }
- (void)menuTabSize:(NSMenuItem *)m {
    NSMutableDictionary *t = self.tabs[m.tag]; NSInteger n = [m.representedObject integerValue];
    NSMutableArray *pads = t[@"pads"];
    for (NSInteger k = n; k < (NSInteger)pads.count; k++) if ([pads[k][@"file"] length]) {   // nunca se pierden botones cargados
        [self say:[NSString stringWithFormat:BCTr(@"El botón %ld tiene sonido: vacíalo antes de dejar %ld botones."), (long)k + 1, (long)n]]; return; }
    while ((NSInteger)pads.count < n) [pads addObject:[NSMutableDictionary dictionary]];
    if ((NSInteger)pads.count > n) [pads removeObjectsInRange:NSMakeRange(n, pads.count - n)];
    t[@"size"] = @(n); [self save]; [self reloadPads];
}
- (void)menuTabExclusive:(NSMenuItem *)m { NSMutableDictionary *t = self.tabs[m.tag]; t[@"exclusive"] = @(![t[@"exclusive"] boolValue]); [self save]; }
- (void)menuDeleteTab:(NSMenuItem *)m {
    if (self.tabs.count <= 1) { [self say:BCTr(@"Tiene que quedar al menos una pestaña.")]; return; }
    NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"¿Borrar la pestaña «%@»?"), self.tabs[m.tag][@"name"]];
    a.informativeText = BCTr(@"Se quitan sus botones de DJ Caster (tus archivos de sonido no se borran)."); [a addButtonWithTitle:BCTr(@"Borrar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    NSInteger i = m.tag;
    for (NSString *k in _players.allKeys) if ([k hasPrefix:[NSString stringWithFormat:@"%ld:", (long)i]]) { [self releasePlayer:_players[k]]; [_players removeObjectForKey:k]; }
    // Los reproductores de las pestañas siguientes cambian de índice: se paran y se sueltan.
    for (NSString *k in _players.allKeys) if ([[k componentsSeparatedByString:@":"].firstObject integerValue] > i) { [self releasePlayer:_players[k]]; [_players removeObjectForKey:k]; }
    for (NSString *k in _cuePlayers.allKeys) if ([k containsString:@":"] && [[k componentsSeparatedByString:@":"].firstObject integerValue] >= i) { [self releasePlayer:_cuePlayers[k]]; [_cuePlayers removeObjectForKey:k]; }
    [self.tabs removeObjectAtIndex:i]; _tab = MIN(_tab, (NSInteger)self.tabs.count - 1); [self save]; [self reloadTabs]; [self reloadPads];
}
- (void)stopAllAction:(id)sender { [self stopAll]; }
- (void)duckChanged:(NSPopUpButton *)p { _data[@"duckDb"] = @[@0, @(-6), @(-9), @(-12), @(-18), @(-24)][p.indexOfSelectedItem]; [self save]; }
- (void)masterChanged:(NSSlider *)s { _data[@"master"] = @(round(s.doubleValue)); [self save]; [self say:[NSString stringWithFormat:BCTr(@"Volumen de los botones: %+.0f dB"), round(s.doubleValue)]]; }

#pragma mark Botones

- (void)padClicked:(BCSBPad *)v {
    if (![v.pad[@"file"] length]) { _editIndex = v.index; [self chooseFileForPad:v.index]; return; }
    [self triggerTab:_tab index:v.index];
}
- (void)pad:(BCSBPad *)v droppedFile:(NSString *)path { [self setFile:path tab:_tab index:v.index]; }
- (void)setFile:(NSString *)path tab:(NSInteger)tab index:(NSInteger)i {
    if (![sbAudioExtensions() containsObject:path.pathExtension.lowercaseString]) { [self say:BCTr(@"Ese archivo no parece de audio (MP3, WAV, AIFF, M4A, FLAC, OGG…).")]; return; }
    NSMutableDictionary *pad = [self padAt:tab index:i];
    BOOL wasEmpty = ![pad[@"file"] length];
    pad[@"file"] = path;
    if (wasEmpty || ![pad[@"name"] length]) pad[@"name"] = path.lastPathComponent.stringByDeletingPathExtension;
    if (wasEmpty) { pad[@"color"] = self.tabs[tab][@"color"] ?: @"#1E88E5"; [pad removeObjectForKey:@"in"]; [pad removeObjectForKey:@"out"]; }
    [self save]; [self reloadPads];
    [self say:[NSString stringWithFormat:BCTr(@"«%@» cargado en el botón %ld."), pad[@"name"], (long)i + 1]];
}
- (void)chooseFileForPad:(NSInteger)i {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.message = BCTr(@"Elige un sonido o una canción");
    p.allowedContentTypes = @[UTTypeAudio, UTTypeMovie];
    NSInteger tab = _tab;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK && p.URL) [self setFile:p.URL.path tab:tab index:i]; }];
}
- (void)padMenu:(BCSBPad *)v event:(NSEvent *)e {
    NSMenu *m = [NSMenu new]; NSInteger i = v.index; BOOL has = [v.pad[@"file"] length] > 0;
    [[m addItemWithTitle:has ? BCTr(@"Cambiar archivo…") : BCTr(@"Cargar archivo…") action:@selector(menuLoad:) keyEquivalent:@""] setTag:i];
    if (has) {
        [[m addItemWithTitle:BCTr(@"✎ Editar: pre-escucha, entrada y salida, color, bucle…") action:@selector(menuEdit:) keyEquivalent:@""] setTag:i];
        NSMenuItem *colors = [m addItemWithTitle:@"Color" action:nil keyEquivalent:@""]; NSMenu *cm = [NSMenu new];
        for (NSString *hex in sbSwatches()) { NSMenuItem *it = [cm addItemWithTitle:@"   " action:@selector(menuPadColor:) keyEquivalent:@""]; it.tag = i; it.representedObject = hex; it.target = self;
            it.image = [NSImage imageWithSize:NSMakeSize(36, 14) flipped:NO drawingHandler:^BOOL(NSRect r) { [sbHex(hex, NSColor.grayColor) setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4] fill]; return YES; }]; }
        colors.submenu = cm;
        NSMenuItem *loop = [m addItemWithTitle:BCTr(@"En bucle") action:@selector(menuLoop:) keyEquivalent:@""]; loop.tag = i; loop.state = [v.pad[@"loop"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
        [m addItem:NSMenuItem.separatorItem];
        [[m addItemWithTitle:BCTr(@"▶ Reproducir al aire") action:@selector(menuPlay:) keyEquivalent:@""] setTag:i];
        [[m addItemWithTitle:BCTr(@"🎧 Escuchar en previa (no sale al aire)") action:@selector(menuCue:) keyEquivalent:@""] setTag:i];
        [[m addItemWithTitle:BCTr(@"■ Parar") action:@selector(menuStop:) keyEquivalent:@""] setTag:i];
        [m addItem:NSMenuItem.separatorItem];
        [[m addItemWithTitle:BCTr(@"Mostrar en el Finder") action:@selector(menuReveal:) keyEquivalent:@""] setTag:i];
        [[m addItemWithTitle:BCTr(@"Vaciar botón") action:@selector(menuClear:) keyEquivalent:@""] setTag:i];
    }
    for (NSMenuItem *it in m.itemArray) if (it.action) it.target = self;
    [NSMenu popUpContextMenu:m withEvent:e forView:v];
}
- (void)menuLoad:(NSMenuItem *)m { [self chooseFileForPad:m.tag]; }
- (void)menuEdit:(NSMenuItem *)m { [self openEditor:m.tag]; }
- (void)menuPadColor:(NSMenuItem *)m { [self padAt:_tab index:m.tag][@"color"] = m.representedObject; [self save]; [self reloadPads]; }
- (void)menuLoop:(NSMenuItem *)m { NSMutableDictionary *p = [self padAt:_tab index:m.tag]; p[@"loop"] = @(![p[@"loop"] boolValue]); [self save]; [self reloadPads];
    BCSBPlayer *pl = _players[[NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)m.tag]]; if (pl) pl->loop = [p[@"loop"] boolValue]; }
- (void)menuPlay:(NSMenuItem *)m { BCSBPlayer *pl = _players[[NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)m.tag]]; if (pl && pl->playing) [self stopPlayerNow:pl]; [self triggerTab:_tab index:m.tag cue:NO]; }
- (void)menuCue:(NSMenuItem *)m { [self triggerTab:_tab index:m.tag cue:YES]; }
- (void)menuStop:(NSMenuItem *)m {
    NSString *k = [NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)m.tag]; double f = [self stopFadeFor:[self padAt:_tab index:m.tag]];
    [self fadeOut:_players[k] ms:f]; [self fadeOut:_cuePlayers[k] ms:f];
}
- (void)togglePFL:(id)sender {
    _pflMode = !_pflMode; _pflBtn.state = _pflMode ? NSControlStateValueOn : NSControlStateValueOff;
    if (!_pflMode) for (BCSBPlayer *p in _cuePlayers.allValues) [self fadeOut:p ms:250];
    [self say:_pflMode ? [NSString stringWithFormat:BCTr(@"🎧 MODO PREVIA: lo que pulses suena solo en tu escucha (%@). Nada sale al aire."), [self cueName]] : BCTr(@"Modo previa apagado: los botones vuelven a salir al aire.")];
    for (BCSBPad *v in _pads) { v.pflMode = _pflMode; v.needsDisplay = YES; }
}
- (void)menuReveal:(NSMenuItem *)m { NSString *f = [self padAt:_tab index:m.tag][@"file"]; if (f) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:f]]]; }
- (void)menuClear:(NSMenuItem *)m {
    NSString *k = [NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)m.tag];
    if (_players[k]) { [self releasePlayer:_players[k]]; [_players removeObjectForKey:k]; }
    [[self padAt:_tab index:m.tag] removeAllObjects]; [self save]; [self reloadPads];
}

#pragma mark Editor del botón

+ (NSArray<NSNumber *> *)peaksForFile:(NSString *)path bins:(NSInteger)bins duration:(double *)durMs {
    NSError *e = nil; AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:&e];
    if (!f) return @[];
    AVAudioFramePosition total = f.length; double sr = f.processingFormat.sampleRate; if (durMs) *durMs = sr > 0 ? total / sr * 1000 : 0;
    if (total <= 0) return @[];
    AVAudioFrameCount chunk = (AVAudioFrameCount)MAX(1, total / bins);
    AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:MIN(chunk, (AVAudioFrameCount)(sr * 2))];
    NSMutableArray *out = [NSMutableArray array]; double mx = 1e-6;
    for (NSInteger b = 0; b < bins; b++) {
        f.framePosition = (AVAudioFramePosition)b * chunk;
        buf.frameLength = 0; if (![f readIntoBuffer:buf frameCount:buf.frameCapacity error:nil] || !buf.frameLength) { [out addObject:@0]; continue; }
        float peak = 0; float *const *ch = buf.floatChannelData;
        for (AVAudioChannelCount c = 0; c < buf.format.channelCount; c++) for (AVAudioFrameCount i = 0; i < buf.frameLength; i += 4) peak = MAX(peak, fabsf(ch[c][i]));
        [out addObject:@(peak)]; mx = MAX(mx, peak);
    }
    NSMutableArray *norm = [NSMutableArray array]; for (NSNumber *n in out) [norm addObject:@(n.doubleValue / mx)];
    return norm;
}
- (void)openEditor:(NSInteger)i {
    NSMutableDictionary *pad = [self padAt:_tab index:i]; if (!pad) return;
    _editIndex = i; _editPad = [pad mutableCopy];
    CGFloat PW = 760, PH = 590;
    NSPanel *w = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, PW, PH) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.appearance = self.window.appearance; w.backgroundColor = [NSColor colorWithSRGBRed:.05 green:.055 blue:.065 alpha:1]; _editor = w;
    BCSBFlip *v = [[BCSBFlip alloc] initWithFrame:w.contentView.bounds]; w.contentView = v;
    CGFloat y = 16;
    BCLitButton *num = [self key:[NSString stringWithFormat:@"%ld", (long)i + 1] color:sbHex(pad[@"color"], BCLitBlue()) action:nil in:v frame:NSMakeRect(18, y - 2, 44, 34) tag:0];
    num.forceLit = YES; num.fontSize = 15; num.enabled = YES;
    NSTextField *t = [self label:BCTr(@"Editar botón") size:16 bold:YES]; t.frame = NSMakeRect(72, y + 6, 300, 22); [v addSubview:t]; y += 42;
    NSTextField *nl = [self label:BCTr(@"Nombre") size:12 bold:NO]; nl.frame = NSMakeRect(20, y + 3, 70, 18); [v addSubview:nl];
    _edName = [[NSTextField alloc] initWithFrame:NSMakeRect(90, y, 340, 24)]; _edName.stringValue = pad[@"name"] ?: @""; [v addSubview:_edName];
    NSTextField *cl = [self label:@"Color" size:12 bold:NO]; cl.frame = NSMakeRect(450, y + 3, 44, 18); [v addSubview:cl];
    _edColor = [[BCColorWell alloc] initWithFrame:NSMakeRect(494, y - 2, 44, 28)]; _edColor.color = sbHex(pad[@"color"], BCLitBlue()); [v addSubview:_edColor];
    CGFloat sx = 548; for (NSString *hex in [sbSwatches() subarrayWithRange:NSMakeRange(0, 8)]) {
        NSButton *s = [NSButton buttonWithTitle:@"" target:self action:@selector(swatch:)]; s.bordered = NO; s.wantsLayer = YES; s.layer.cornerRadius = 9;
        s.layer.backgroundColor = sbHex(hex, NSColor.grayColor).CGColor; s.frame = NSMakeRect(sx, y + 3, 18, 18); s.toolTip = hex; [v addSubview:s]; sx += 24; }
    y += 34;
    _edFile = [self label:pad[@"file"] ?: @"" size:11 bold:NO]; _edFile.textColor = NSColor.secondaryLabelColor; _edFile.lineBreakMode = NSLineBreakByTruncatingMiddle; _edFile.frame = NSMakeRect(20, y + 5, PW - 160, 16); [v addSubview:_edFile];
    [self btn:BCTr(@"Cambiar…") action:@selector(editorChangeFile:) in:v frame:NSMakeRect(PW - 130, y, 110, 28)]; y += 34;
    NSTextField *wl = [self label:BCTr(@"PRE-ESCUCHA Y TROZO") size:11 bold:YES]; wl.textColor = BCLitYellow(); wl.frame = NSMakeRect(20, y, 200, 16); [v addSubview:wl];
    NSTextField *hint = [self label:BCTr(@"Clic en la onda: escuchar desde ahí · arrastra las marcas blancas · I / O: marcar entrada / salida donde suena · Espacio: escuchar o parar") size:11 bold:NO];
    hint.textColor = NSColor.secondaryLabelColor; hint.frame = NSMakeRect(170, y, PW - 190, 16); hint.lineBreakMode = NSLineBreakByTruncatingTail; [v addSubview:hint]; y += 20;
    _wave = [[BCSBWave alloc] initWithFrame:NSMakeRect(20, y, PW - 40, 140)]; _wave.tint = _edColor.color; _wave.inMs = [pad[@"in"] doubleValue]; _wave.outMs = [pad[@"out"] doubleValue]; _wave.playheadMs = -1; [v addSubview:_wave];
    __weak BCSoundboard *ws = self;
    _wave.changed = ^{ [ws updateEditorTimes]; };
    _wave.seek = ^(double ms) { [ws editorPlayFrom:ms]; };
    _wave.key = ^(NSString *c) { [ws editorKey:c]; };
    y += 150;
    // Transporte de la pre-escucha (teclas iluminadas, mismo diseño que la botonera).
    _edListen = [self key:BCTr(@"▶ Desde la entrada") color:BCLitGreen() action:@selector(editorListen:) in:v frame:NSMakeRect(20, y, 170, 38) tag:0];
    _edListen.toolTip = BCTr(@"Escucha el trozo desde la entrada. Suena solo en tu escucha previa, no en el directo.");
    _edListenEnd = [self key:BCTr(@"▶ Final del trozo") color:BCLitGreen() action:@selector(editorListenEnd:) in:v frame:NSMakeRect(196, y, 156, 38) tag:0];
    _edListenEnd.toolTip = BCTr(@"Escucha los últimos 3 segundos antes de la salida, para afinar el corte");
    [self key:BCTr(@"■ Parar") color:BCLitRed() action:@selector(editorStop:) in:v frame:NSMakeRect(358, y, 96, 38) tag:0];
    _edHead = [self label:@"" size:13 bold:YES]; _edHead.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightBold]; _edHead.textColor = BCLitYellow(); _edHead.frame = NSMakeRect(466, y + 10, 140, 20); [v addSubview:_edHead];
    [self btn:BCTr(@"Todo el archivo") action:@selector(editorResetRange:) in:v frame:NSMakeRect(PW - 150, y + 5, 130, 28)];
    y += 50;
    // Entrada y salida con ajuste fino.
    NSArray *rows = @[@[BCTr(@"ENTRADA"), @0], @[BCTr(@"SALIDA"), @1]];
    for (NSArray *r in rows) {
        NSInteger k = [r[1] integerValue]; CGFloat x = 20 + k * (PW - 40) / 2;
        NSTextField *tl = [self label:r[0] size:10 bold:YES]; tl.textColor = NSColor.secondaryLabelColor; tl.frame = NSMakeRect(x, y - 2, 80, 14); [v addSubview:tl];
        NSTextField *val = [self label:@"" size:13 bold:YES]; val.font = [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightBold]; val.frame = NSMakeRect(x, y + 13, 120, 22); [v addSubview:val];
        if (k == 0) _edIn = val; else _edOut = val;
        NSButton *m1 = [self btn:@"−0,1 s" action:@selector(editorNudge:) in:v frame:NSMakeRect(x + 112, y + 8, 64, 28)]; m1.tag = k * 2;
        NSButton *p1 = [self btn:@"+0,1 s" action:@selector(editorNudge:) in:v frame:NSMakeRect(x + 178, y + 8, 64, 28)]; p1.tag = k * 2 + 1;
        BCLitButton *mk = [self key:k ? BCTr(@"Salida aquí  O") : BCTr(@"Entrada aquí  I") color:BCLitBlue() action:k ? @selector(editorMarkOut:) : @selector(editorMarkIn:) in:v frame:NSMakeRect(x + 248, y + 4, 106, 36) tag:k];
        mk.fontSize = 10.5; mk.toolTip = k ? BCTr(@"Pone la salida donde está sonando ahora (tecla O)") : BCTr(@"Pone la entrada donde está sonando ahora (tecla I)");
    }
    y += 50;
    NSTextField *dur = [self label:@"" size:11 bold:NO]; dur.textColor = NSColor.secondaryLabelColor; dur.frame = NSMakeRect(20, y - 6, 400, 16); dur.identifier = @"dur"; [v addSubview:dur];
    y += 18;
    NSView *sep = [[NSView alloc] initWithFrame:NSMakeRect(20, y, PW - 40, 1)]; sep.wantsLayer = YES; sep.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:.08].CGColor; [v addSubview:sep]; y += 12;
    NSTextField *vl = [self label:BCTr(@"Volumen") size:12 bold:NO]; vl.frame = NSMakeRect(20, y + 3, 70, 18); [v addSubview:vl];
    _edVol = [NSSlider sliderWithValue:[pad[@"vol"] doubleValue] minValue:-30 maxValue:6 target:self action:@selector(editorVol:)]; _edVol.frame = NSMakeRect(90, y + 2, 240, 22); [v addSubview:_edVol];
    _edVolLabel = [self label:@"" size:12 bold:NO]; _edVolLabel.frame = NSMakeRect(336, y + 3, 70, 18); [v addSubview:_edVolLabel]; [self editorVol:_edVol];
    _edLoop = [NSButton checkboxWithTitle:BCTr(@"En bucle") target:nil action:nil]; _edLoop.state = [pad[@"loop"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff; _edLoop.frame = NSMakeRect(450, y + 2, 120, 22); [v addSubview:_edLoop];
    y += 34;
    NSTextField *fl = [self label:BCTr(@"Fundido de entrada") size:12 bold:NO]; fl.frame = NSMakeRect(20, y + 3, 130, 18); [v addSubview:fl];
    _edFadeIn = [NSSlider sliderWithValue:[pad[@"fadeIn"] doubleValue] / 1000 minValue:0 maxValue:5 target:nil action:nil]; _edFadeIn.frame = NSMakeRect(150, y + 2, 180, 22); [v addSubview:_edFadeIn];
    NSTextField *fo = [self label:BCTr(@"de salida") size:12 bold:NO]; fo.frame = NSMakeRect(350, y + 3, 70, 18); [v addSubview:fo];
    _edFadeOut = [NSSlider sliderWithValue:[pad[@"fadeOut"] doubleValue] / 1000 minValue:0 maxValue:5 target:nil action:nil]; _edFadeOut.frame = NSMakeRect(420, y + 2, 180, 22); [v addSubview:_edFadeOut];
    NSTextField *fs = [self label:@"0–5 s" size:11 bold:NO]; fs.textColor = NSColor.secondaryLabelColor; fs.frame = NSMakeRect(610, y + 4, 60, 16); [v addSubview:fs];
    y += 34;
    NSTextField *rl = [self label:BCTr(@"Al volver a pulsar mientras suena") size:12 bold:NO]; rl.frame = NSMakeRect(20, y + 4, 220, 18); [v addSubview:rl];
    _edRetrig = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(240, y, 220, 28) pullsDown:NO];
    [_edRetrig addItemsWithTitles:@[BCTr(@"Vuelve a empezar"), BCTr(@"Se para (con fundido)"), BCTr(@"No hace nada")]];
    NSString *rt = pad[@"retrig"] ?: @"stop"; NSUInteger ri = [@[@"restart", @"stop", @"ignore"] indexOfObject:rt];
    [_edRetrig selectItemAtIndex:ri == NSNotFound ? 1 : ri]; [v addSubview:_edRetrig];
    NSButton *cancel = [self btn:BCTr(@"Cancelar") action:@selector(editorCancel:) in:v frame:NSMakeRect(PW - 250, PH - 46, 110, 32)]; cancel.keyEquivalent = @"\e";
    NSButton *ok = [self btn:BCTr(@"Guardar") action:@selector(editorSave:) in:v frame:NSMakeRect(PW - 130, PH - 46, 110, 32)]; ok.keyEquivalent = @"\r";
    [self updateEditorTimes];
    NSString *file = pad[@"file"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        double dur = 0; NSArray *peaks = [BCSoundboard peaksForFile:file bins:420 duration:&dur];
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (!me || !me->_wave) return;
            me->_wave.durationMs = dur; me->_wave.peaks = peaks.count ? peaks : @[@0]; me->_wave.needsDisplay = YES; [me updateEditorTimes]; });
    });
    w.initialFirstResponder = _wave;
    [self.window beginSheet:w completionHandler:nil];
    [w makeFirstResponder:_wave];
}
- (void)swatch:(NSButton *)b { _edColor.color = sbHex(b.toolTip, NSColor.grayColor); _wave.tint = _edColor.color; _wave.needsDisplay = YES; }
- (double)editorOutMs { return _wave.outMs > 0 ? _wave.outMs : _wave.durationMs; }
- (void)updateEditorTimes {
    double outMs = [self editorOutMs];
    _edIn.stringValue = sbTimeT(_wave.inMs);
    _edOut.stringValue = _wave.outMs > 0 ? sbTimeT(outMs) : [sbTimeT(outMs) stringByAppendingString:BCTr(@" (final)")];
    for (NSView *sv in _editor.contentView.subviews) if ([sv.identifier isEqual:@"dur"])
        ((NSTextField *)sv).stringValue = [NSString stringWithFormat:BCTr(@"El trozo dura %@ de %@ del archivo"), sbTimeT(outMs - _wave.inMs), sbTimeT(_wave.durationMs)];
}
- (void)editorVol:(NSSlider *)s { _edVolLabel.stringValue = [NSString stringWithFormat:@"%+.0f dB", round(s.doubleValue)]; }
- (void)editorResetRange:(id)sender { _wave.inMs = 0; _wave.outMs = 0; _wave.needsDisplay = YES; [self updateEditorTimes]; }
- (BOOL)editorPlaying { BCSBPlayer *ed = _cuePlayers[@"editor"]; return ed && ed->playing && !ed->stopping; }
// Pre-escucha desde un punto: suena solo en la escucha previa (auriculares o la tarjeta elegida), nunca al aire.
- (void)editorPlayFrom:(double)ms {
    BCSBPlayer *ed = _cuePlayers[@"editor"]; if (ed && ed->playing) [self stopPlayerNow:ed];
    double outMs = [self editorOutMs];
    [self cueFile:_editPad[@"file"] key:@"editor" from:MAX(0, ms) to:(ms < outMs - 50 && _wave.outMs > 0) ? _wave.outMs : 0];
    [self say:[NSString stringWithFormat:BCTr(@"🎧 Pre-escucha desde %@ en %@ (no sale al aire)."), sbTimeT(ms), [self cueName]]];
}
- (void)editorListen:(id)sender { if ([self editorPlaying]) [self editorStop:nil]; else [self editorPlayFrom:_wave.inMs]; }
- (void)editorListenEnd:(id)sender { [self editorPlayFrom:MAX(_wave.inMs, [self editorOutMs] - 3000)]; }
- (void)editorStop:(id)sender { BCSBPlayer *ed = _cuePlayers[@"editor"]; if (ed) [self fadeOut:ed ms:120]; }
- (void)editorMarkIn:(id)sender {
    if (_wave.playheadMs < 0) { [self say:BCTr(@"Pon a sonar la pre-escucha y pulsa «Entrada aquí» (o la tecla I) en el momento justo.")]; NSBeep(); return; }
    _wave.inMs = MIN(_wave.playheadMs, [self editorOutMs] - 100); _wave.needsDisplay = YES; [self updateEditorTimes];
}
- (void)editorMarkOut:(id)sender {
    if (_wave.playheadMs < 0) { [self say:BCTr(@"Pon a sonar la pre-escucha y pulsa «Salida aquí» (o la tecla O) en el momento justo.")]; NSBeep(); return; }
    double o = MAX(_wave.playheadMs, _wave.inMs + 100); _wave.outMs = o >= _wave.durationMs - 30 ? 0 : o; _wave.needsDisplay = YES; [self updateEditorTimes];
    [self editorStop:nil];
}
- (void)editorNudge:(NSButton *)b {
    double d = (b.tag % 2) ? 100 : -100;
    if (b.tag < 2) _wave.inMs = MAX(0, MIN(_wave.inMs + d, [self editorOutMs] - 100));
    else { double o = MAX(_wave.inMs + 100, MIN([self editorOutMs] + d, _wave.durationMs)); _wave.outMs = o >= _wave.durationMs - 30 ? 0 : o; }
    _wave.needsDisplay = YES; [self updateEditorTimes];
    [self editorPlayFrom:b.tag < 2 ? _wave.inMs : MAX(_wave.inMs, [self editorOutMs] - 2000)];   // se oye al momento cómo queda
}
- (void)editorKey:(NSString *)c {
    if ([c isEqual:@" "]) [self editorListen:nil];
    else if ([c isEqual:@"i"]) [self editorMarkIn:nil];
    else if ([c isEqual:@"o"]) [self editorMarkOut:nil];
    else if ([c isEqual:@"←"] || [c isEqual:@"→"]) { double h = _wave.playheadMs >= 0 ? _wave.playheadMs : _wave.inMs; [self editorPlayFrom:MAX(0, h + ([c isEqual:@"→"] ? 2000 : -2000))]; }
}
- (void)editorChangeFile:(id)sender {
    NSOpenPanel *p = NSOpenPanel.openPanel; p.allowedContentTypes = @[UTTypeAudio, UTTypeMovie];
    if ([p runModal] != NSModalResponseOK || !p.URL) return;
    _editPad[@"file"] = p.URL.path; _edFile.stringValue = p.URL.path; _wave.inMs = 0; _wave.outMs = 0; _wave.peaks = nil; _wave.needsDisplay = YES;
    if (!_edName.stringValue.length) _edName.stringValue = p.URL.lastPathComponent.stringByDeletingPathExtension;
    NSString *file = p.URL.path; __weak BCSoundboard *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        double dur = 0; NSArray *peaks = [BCSoundboard peaksForFile:file bins:420 duration:&dur];
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (!me) return; me->_wave.durationMs = dur; me->_wave.peaks = peaks.count ? peaks : @[@0]; me->_wave.needsDisplay = YES; [me updateEditorTimes]; });
    });
}
- (void)closeEditor { BCSBPlayer *ed = _cuePlayers[@"editor"]; if (ed) [self fadeOut:ed ms:150]; if (_editor) [self.window endSheet:_editor]; _editor = nil; _wave = nil; _edListen = nil; _edListenEnd = nil; _edHead = nil; }
- (void)editorCancel:(id)sender { [self closeEditor]; }
- (void)editorSave:(id)sender {
    NSMutableDictionary *pad = [self padAt:_tab index:_editIndex]; if (!pad) { [self closeEditor]; return; }
    pad[@"file"] = _editPad[@"file"] ?: pad[@"file"];
    pad[@"name"] = _edName.stringValue; pad[@"color"] = sbHexOf(_edColor.color);
    pad[@"in"] = @(round(_wave.inMs)); pad[@"out"] = @(round(_wave.outMs));
    pad[@"vol"] = @(round(_edVol.doubleValue)); pad[@"loop"] = @(_edLoop.state == NSControlStateValueOn);
    pad[@"fadeIn"] = @(round(_edFadeIn.doubleValue * 1000)); pad[@"fadeOut"] = @(round(_edFadeOut.doubleValue * 1000));
    pad[@"retrig"] = @[@"restart", @"stop", @"ignore"][MAX(0, _edRetrig.indexOfSelectedItem)];
    BCSBPlayer *pl = _players[[NSString stringWithFormat:@"%ld:%ld", (long)_tab, (long)_editIndex]];
    if (pl) { pl->volDb = [pad[@"vol"] doubleValue]; pl->loop = [pad[@"loop"] boolValue]; pl->inMs = (int64_t)[pad[@"in"] doubleValue]; pl->outMs = (int64_t)[pad[@"out"] doubleValue]; pl->fadeOutMs = [pad[@"fadeOut"] doubleValue]; }
    [self save]; [self closeEditor]; [self reloadPads];
}

#pragma mark Listas de música A y B (interfaz)

- (BCLitButton *)key:(NSString *)t color:(NSColor *)c action:(SEL)a in:(NSView *)v frame:(NSRect)f tag:(NSInteger)tag {
    BCLitButton *b = [BCLitButton keyWithTitle:t color:c target:self action:a]; b.frame = f; b.tag = tag; [v addSubview:b]; return b;
}
- (void)buildDeck:(BCSBDeck *)D {
    NSInteger d = D->idx; NSString *sec = [self deckSection:d];
    NSView *card = [[BCSBFlip alloc] initWithFrame:NSMakeRect(0, 0, 380, 360)]; card.wantsLayer = YES;
    card.layer.backgroundColor = [NSColor colorWithSRGBRed:.066 green:.07 blue:.082 alpha:1].CGColor;
    card.layer.cornerRadius = 12; card.layer.borderWidth = 1; card.layer.borderColor = [NSColor colorWithSRGBRed:.165 green:.172 blue:.192 alpha:1].CGColor;
    [_root addSubview:card]; D->card = card;
    CGFloat W = 380, H = 360;
    // Cabecera: letra de la lista iluminada, nombre, añadir y quitar.
    BCLitButton *letter = [self key:[self deckLetter:d] color:[self deckColor:d] action:@selector(deckRename:) in:card frame:NSMakeRect(10, 8, 40, 34) tag:d];
    letter.forceLit = YES; letter.fontSize = 17; letter.toolTip = BCTr(@"Cambiar el nombre de la lista que se ve en este plato");
    D->title = [self label:BCDeckLabel([self plist:d][@"name"]) ?: @"" size:14 bold:YES]; D->title.frame = NSMakeRect(58, 16, W - 230, 20); D->title.lineBreakMode = NSLineBreakByTruncatingTail;
    D->title.autoresizingMask = NSViewWidthSizable;   // ya no se ve: el nombre va en el desplegable de listas
    D->cratePop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(56, 10, W - 230, 28) pullsDown:NO]; D->cratePop.tag = d;
    D->cratePop.font = [NSFont systemFontOfSize:13 weight:NSFontWeightBold]; D->cratePop.autoresizingMask = NSViewWidthSizable;
    D->cratePop.target = self; D->cratePop.action = @selector(crateChosen:);
    D->cratePop.toolTip = BCTr(@"Elige qué lista ves en este plato (Baladas, Salsa, Tecno…). Lo que suena en el plato no se corta.");
    [card addSubview:D->cratePop];
    NSButton *add = [self btn:BCTr(@"＋ Añadir") action:@selector(deckAdd:) in:card frame:NSMakeRect(W - 170, 10, 86, 28)]; add.tag = d; add.toolTip = BCTr(@"Añadir canciones o carpetas enteras (o arrástralas a la lista)");
    NSButton *rm = [self btn:BCTr(@"Quitar") action:@selector(deckRemove:) in:card frame:NSMakeRect(W - 82, 10, 72, 28)]; rm.tag = d;
    add.autoresizingMask = rm.autoresizingMask = NSViewMinXMargin;
    // Salida propia: tarjeta de sonido + procesado.
    // (La tarjeta de salida de cada lista se elige solo en 🔈 Salidas: aquí sobraba.)
    D->fxBtn = [self key:BCTr(@"Procesado") color:BCLitBlue() action:@selector(fxToggle:) in:card frame:NSMakeRect(W - 152, 44, 104, 32) tag:d];
    D->fxBtn.buttonType = NSButtonTypePushOnPushOff; D->fxBtn.identifier = sec; D->fxBtn.fontSize = 11; D->fxBtn.autoresizingMask = NSViewMinXMargin;
    D->fxBtn.toolTip = BCTr(@"Ecualizador, compresor multibanda y limitador de esta lista. Clic: encender o apagar · ⚙︎ o ⌥clic: ajustar");
    NSButton *gear = [self btn:@"⚙︎" action:@selector(fxOpen:) in:card frame:NSMakeRect(W - 46, 46, 36, 28)]; gear.identifier = sec; gear.toolTip = BCTr(@"Ajustar ecualizador y compresor multibanda"); gear.autoresizingMask = NSViewMinXMargin;
    // Lista.
    NSTableView *list = [NSTableView new]; list.rowHeight = 24; list.dataSource = self; list.delegate = self; list.target = self; list.doubleAction = @selector(deckDouble:);
    list.backgroundColor = NSColor.clearColor; list.style = NSTableViewStyleFullWidth; list.allowsMultipleSelection = YES; list.tag = d;
    // Columnas: título (o nombre del archivo), artista, género y BPM. Lo que el archivo no trae queda en blanco;
    // el BPM, si no viene en el archivo, es el del análisis de la propia app.
    for (NSArray *col in @[@[@"f", @"★", @22, @22], @[@"t", BCTr(@"TÍTULO"), @110, @70], @[@"a", BCTr(@"ARTISTA"), @88, @44], @[@"g", BCTr(@"GÉNERO"), @66, @40], @[@"b", @"BPM", @38, @34]]) {
        NSTableColumn *tc = [[NSTableColumn alloc] initWithIdentifier:col[0]]; tc.title = col[1]; tc.width = [col[2] doubleValue]; tc.minWidth = [col[3] doubleValue];
        tc.headerCell.font = [NSFont systemFontOfSize:9.5 weight:NSFontWeightBold]; tc.headerCell.textColor = NSColor.secondaryLabelColor;
        tc.resizingMask = [col[0] isEqual:@"t"] ? NSTableColumnAutoresizingMask | NSTableColumnUserResizingMask : ([col[0] isEqual:@"f"] ? NSTableColumnNoResizing : NSTableColumnUserResizingMask);
        if ([col[0] isEqual:@"f"]) { tc.maxWidth = 22; tc.headerToolTip = BCTr(@"Favoritas de esta lista"); }
        [list addTableColumn:tc];
    }
    list.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle; list.autosaveName = [NSString stringWithFormat:@"BCDeckListas%ld", (long)d]; list.autosaveTableColumns = YES;
    [list registerForDraggedTypes:@[NSPasteboardTypeFileURL, @"bc.sb.row"]]; [list setDraggingSourceOperationMask:NSDragOperationMove | NSDragOperationCopy forLocal:YES];
    // Buscador y «solo favoritos».
    D->search = [[NSSearchField alloc] initWithFrame:NSMakeRect(10, 82, W - 20 - 118, 26)]; D->search.tag = d; D->search.placeholderString = BCTr(@"Buscar título, artista o género");
    D->search.target = self; D->search.action = @selector(deckSearch:); D->search.delegate = (id<NSSearchFieldDelegate>)self; D->search.sendsSearchStringImmediately = YES;
    D->search.autoresizingMask = NSViewWidthSizable; [card addSubview:D->search];
    D->favBtn = [self key:BCTr(@"★ FAVORITOS") color:BCLitYellow() action:@selector(deckFavOnly:) in:card frame:NSMakeRect(W - 120, 81, 110, 28) tag:d]; D->favBtn.fontSize = 10.5;
    D->favBtn.autoresizingMask = NSViewMinXMargin; D->favBtn.toolTip = BCTr(@"Ver solo las favoritas de esta lista (☆ en cada canción). Otro clic: todas.");
    NSScrollView *sc = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 114, W - 16, H - 114 - 160)]; sc.drawsBackground = NO; sc.hasVerticalScroller = YES; sc.documentView = list;
    sc.autoresizingMask = NSViewHeightSizable | NSViewWidthSizable; [card addSubview:sc]; D->list = list; D->scroll = sc;
    // Pie de la lista (navegador): qué hay en el plato, CARGAR, PRE-ESCUCHA, AUTOMIX y el volumen de tu escucha.
    NSView *bottom = [[BCSBFlip alloc] initWithFrame:NSMakeRect(0, H - 100, W, 100)]; bottom.autoresizingMask = NSViewMinYMargin | NSViewWidthSizable; [card addSubview:bottom]; D->bottom = bottom;
    D->nowTitle = [self label:@"—" size:12 bold:YES]; D->nowTitle.lineBreakMode = NSLineBreakByTruncatingTail; D->nowTitle.frame = NSMakeRect(12, 2, W - 24, 17); D->nowTitle.autoresizingMask = NSViewWidthSizable; [bottom addSubview:D->nowTitle];
    CGFloat by = 24, kw = floor((W - 20 - 2 * 6) / 3);
    D->loadBtn = [self key:[NSString stringWithFormat:BCTr(@"⇥ CARGAR EN %@"), [self deckLetter:d]] color:[self deckColor:d] action:@selector(deckLoad:) in:bottom frame:NSMakeRect(10, by, kw, 36) tag:d]; D->loadBtn.fontSize = 11;
    D->loadBtn.toolTip = BCTr(@"Carga la canción elegida en el plato, parada en su CUE (no suena). También: Intro o doble clic.");
    D->cueBtn = [self key:BCTr(@"🎧 PRE-ESCUCHA") color:BCLitAmber() action:@selector(deckCue:) in:bottom frame:NSMakeRect(10 + kw + 6, by, kw, 36) tag:d]; D->cueBtn.fontSize = 11;
    D->cueBtn.toolTip = BCTr(@"Escucha la canción elegida en la lista sin cargarla (solo en tu escucha). Otro clic la para.");
    D->automixBtn = [self key:@"AUTOMIX" color:BCLitBlue() action:@selector(deckAutomix:) in:bottom frame:NSMakeRect(10 + 2 * (kw + 6), by, kw, 36) tag:d]; D->automixBtn.fontSize = 11;
    D->automixBtn.toolTip = BCTr(@"AUTOMIX: al acabar cada canción entra la siguiente sola, con el fundido elegido. Apagado: se para al final, como en una cabina.");
    for (NSView *k in @[D->loadBtn, D->cueBtn, D->automixBtn]) k.autoresizingMask = NSViewWidthSizable | NSViewMinXMargin | NSViewMaxXMargin;
    by += 44;
    D->xfadePop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(10, by, 118, 26) pullsDown:NO];
    for (NSNumber *n in @[@0, @2, @4, @6, @8, @12]) [D->xfadePop addItemWithTitle:n.intValue ? [NSString stringWithFormat:BCTr(@"Fundido %d s"), n.intValue] : BCTr(@"Sin fundido")];
    D->xfadePop.target = self; D->xfadePop.action = @selector(deckXfade:); D->xfadePop.tag = d; D->xfadePop.toolTip = BCTr(@"AUTOMIX: fundido cruzado entre canciones"); [bottom addSubview:D->xfadePop];
    D->repeatBox = [NSButton checkboxWithTitle:BCTr(@"Repetir") target:self action:@selector(deckRepeat:)]; D->repeatBox.tag = d; D->repeatBox.frame = NSMakeRect(134, by + 2, 74, 22); [bottom addSubview:D->repeatBox];
    D->repeatBox.toolTip = BCTr(@"AUTOMIX: al acabar la lista vuelve a empezar");
    NSTextField *pfl = [self label:BCTr(@"🎧 Escucha") size:11 bold:NO]; pfl.frame = NSMakeRect(212, by + 5, 70, 16); [bottom addSubview:pfl];
    D->pflVol = [NSSlider sliderWithValue:[[self plist:d][@"pflVol"] doubleValue] minValue:-30 maxValue:6 target:self action:@selector(deckPflVol:)];
    D->pflVol.tag = d; D->pflVol.frame = NSMakeRect(282, by + 2, W - 294, 22); D->pflVol.autoresizingMask = NSViewWidthSizable; [bottom addSubview:D->pflVol];
    pfl.toolTip = D->pflVol.toolTip = BCTr(@"Volumen en tu escucha del 🎧 PFL de este plato y de la PRE-ESCUCHA de esta lista. No cambia lo que sale al aire."); D->pflLabel = pfl;
}
- (void)layoutDeckBottom:(BCSBDeck *)D {
    NSRect c = D->card.bounds; CGFloat W = c.size.width, BH = 100;
    D->bottom.frame = NSMakeRect(0, c.size.height - BH, W, BH);
    D->scroll.frame = NSMakeRect(8, 114, W - 16, MAX(0, c.size.height - 114 - BH));
}
- (void)deckPflVol:(NSSlider *)s { [self plist:s.tag][@"pflVol"] = @(round(s.doubleValue)); [self saveSoon]; [self say:[NSString stringWithFormat:BCTr(@"Volumen PFL de la lista %@: %+.0f dB (solo en tu escucha)."), [self deckLetter:s.tag], round(s.doubleValue)]]; }
- (BOOL)padsHidden { return [_data[@"padsHidden"] boolValue]; }
- (void)layoutDecks {
    NSRect b = _root.bounds; CGFloat side = 380, gap = 10, top = 34 + kDJH;
    if ([self padsHidden]) {   // sin botonera: A y B, una al lado de la otra, a todo lo ancho y hasta el pie
        CGFloat w = floor((b.size.width - 28 - gap) / 2), h = NSMinY(_foot.frame) - 10 - top;
        for (BCSBDeck *D in _decks) { D->card.frame = NSMakeRect(14 + D->idx * (w + gap), top, w, h); [self layoutDeckBottom:D]; }
        return;
    }
    CGFloat x = b.size.width - side - 14, h = floor((b.size.height - top - 14 - gap) / 2);
    for (BCSBDeck *D in _decks) { D->card.frame = NSMakeRect(x, top + D->idx * (h + gap), side, h); [self layoutDeckBottom:D]; }
}
- (void)applyPadsHidden {
    BOOL hide = [self padsHidden]; CGFloat W = _root.bounds.size.width;
    _tabsBar.hidden = hide; _gridScroll.hidden = hide || _browsing; _browser.hidden = hide || !_browsing;
    NSRect f = _foot.frame; f.size.width = hide ? W - 28 : W - 380 - 40; _foot.frame = f;
    NSRect st = _status.frame; st.size.width = f.size.width; _status.frame = st;
    _padsBtn.title = hide ? BCTr(@"▴ Ver botonera") : BCTr(@"▾ Ocultar botonera"); _padsBtn.forceLit = hide; _padsBtn.needsDisplay = YES;
    [self layoutDecks];
    if (!hide) [self layoutPads];
}
- (void)togglePads:(id)sender {
    _data[@"padsHidden"] = @(![self padsHidden]); [self save];
    [self applyPadsHidden];
    [self say:[self padsHidden] ? BCTr(@"Botonera oculta: las listas A y B ocupan la ventana. «▴ Ver botonera» la vuelve a mostrar.") : BCTr(@"Botonera a la vista.")];
}
- (void)updateDeckUI:(BCSBDeck *)D {
    NSDictionary *pl = [self plist:D->idx];
    NSInteger xi = [@[@0, @2, @4, @6, @8, @12] indexOfObject:@([pl[@"xfade"] integerValue])]; [D->xfadePop selectItemAtIndex:xi == NSNotFound ? 2 : xi];
    D->repeatBox.state = [pl[@"repeat"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL am = [pl[@"automix"] boolValue];
    D->automixBtn.forceLit = am; D->automixBtn.needsDisplay = YES; D->xfadePop.enabled = am; D->repeatBox.enabled = am;
    D->vol.doubleValue = [pl[@"volume"] doubleValue]; D->pflVol.doubleValue = [pl[@"pflVol"] doubleValue];
    D->title.stringValue = BCDeckLabel(pl[@"name"]) ?: @"";
    [self fillCratePop:D];
    BCSBPlayer *p = [self deckCurrent:D]; BOOL on = p && !D->paused;
    D->playBtn.forceLit = on; D->playBtn.blink = NO;
    D->playBtn.title = on ? BCTr(@"⏸ PAUSA") : @"▶ PLAY";
    D->pflBtn.state = D->pflOn ? NSControlStateValueOn : NSControlStateValueOff;
    NSArray *files = [self filesOf:D->idx];
    NSString *L = [self deckLetter:D->idx];
    D->nowTitle.stringValue = p && p->file ? [NSString stringWithFormat:BCTr(@"%@ En el plato %@: %@"), on ? @"▶" : @"⏸", L, p->file.lastPathComponent.stringByDeletingPathExtension]
                                            : (files.count ? [NSString stringWithFormat:BCTr(@"Plato %@ vacío · Intro, doble clic o ⇥ CARGAR"), L] : BCTr(@"Arrastra canciones aquí"));
    [D->list reloadData];
    [self updateFxButtons];
}
- (void)updateMusicUI { for (BCSBDeck *D in _decks) [self updateDeckUI:D]; }
- (void)deckRename:(NSButton *)b {
    NSInteger d = b.tag; NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"Nombre de la lista %@"), [self deckLetter:d]];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)]; f.stringValue = [self plist:d][@"name"] ?: @""; a.accessoryView = f; a.window.initialFirstResponder = f;
    [a addButtonWithTitle:BCTr(@"Aceptar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSAlertFirstButtonReturn || !f.stringValue.length) return;
        self.crates[[self crateOf:d]][@"name"] = f.stringValue;
        for (NSInteger k = 0; k < 2; k++) [self linkCrate:k];
        [self save]; [self updateMusicUI];
    }];
}
#pragma mark Listas con nombre (cajones)
- (void)fillCratePop:(BCSBDeck *)D {
    NSPopUpButton *p = D->cratePop; if (!p) return;
    [p removeAllItems]; NSInteger cur = [self crateOf:D->idx];
    for (NSInteger i = 0; i < (NSInteger)self.crates.count; i++) {
        NSDictionary *c = self.crates[i];
        [p addItemWithTitle:[NSString stringWithFormat:@"%@  ·  %lu", BCDeckLabel(c[@"name"]), (unsigned long)[c[@"files"] count]]];
        p.lastItem.tag = i;
        if (i == [self crateOf:1 - D->idx] && i != cur) p.lastItem.toolTip = [NSString stringWithFormat:BCTr(@"Es la que se ve en el plato %@"), [self deckLetter:1 - D->idx]];
    }
    [p.menu addItem:NSMenuItem.separatorItem];
    [p addItemWithTitle:BCTr(@"＋ Nueva lista…")]; p.lastItem.tag = -1;
    [p addItemWithTitle:[NSString stringWithFormat:BCTr(@"Renombrar «%@»…"), BCDeckLabel(self.crates[cur][@"name"])]]; p.lastItem.tag = -2;
    [p addItemWithTitle:[NSString stringWithFormat:BCTr(@"Borrar «%@»…"), BCDeckLabel(self.crates[cur][@"name"])]]; p.lastItem.tag = -3; p.lastItem.enabled = self.crates.count > 1;
    p.autoenablesItems = NO;
    [p selectItemWithTag:cur];
}
- (void)showCrate:(NSInteger)c onDeck:(BCSBDeck *)D {
    NSInteger d = D->idx; [self plist:d][@"crate"] = @(c); [self linkCrate:d];
    // La canción del plato sigue sonando: solo cambia la lista que se ve. Si también está en esta lista, se marca.
    BCSBPlayer *p = [self deckCurrent:D]; NSArray *files = [self filesOf:d];
    D->index = p && p->file ? (NSInteger)[files indexOfObject:p->file] : -1; if (D->index == NSNotFound) D->index = -1;
    [D->list deselectAll:nil]; [D->list reloadData];
    [self save]; [self updateDeckUI:D];
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@: lista «%@» (%lu canciones).%@"), [self deckLetter:d], self.crates[c][@"name"], (unsigned long)files.count,
               p ? BCTr(@" Lo que suena en el plato sigue sonando.") : @""]];
}
- (void)crateChosen:(NSPopUpButton *)pop {
    BCSBDeck *D = _decks[MAX(0, MIN(1, pop.tag))]; NSInteger t = pop.selectedTag, cur = [self crateOf:D->idx];
    if (t >= 0) { if (t != cur) [self showCrate:t onDeck:D]; return; }
    [pop selectItemWithTag:cur];
    if (t == -2) { [self deckRename:(NSButton *)pop]; return; }
    if (t == -1) {
        NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Nueva lista"); a.informativeText = BCTr(@"Por ejemplo: Baladas, Merengue, Salsa, Tecno…");
        NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)]; f.placeholderString = BCTr(@"Nombre de la lista"); a.accessoryView = f; a.window.initialFirstResponder = f;
        [a addButtonWithTitle:BCTr(@"Crear")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
        [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
            NSString *n = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (r != NSAlertFirstButtonReturn || !n.length) return;
            [self.crates addObject:[@{@"name": n, @"files": [NSMutableArray array], @"marks": [NSMutableDictionary dictionary]} mutableCopy]];
            [self showCrate:self.crates.count - 1 onDeck:D];
            [self updateMusicUI];
            [self say:[NSString stringWithFormat:BCTr(@"Lista «%@» creada en el plato %@. Añade canciones o una carpeta entera con «＋ Añadir»."), n, [self deckLetter:D->idx]]];
        }];
        return;
    }
    if (t == -3 && self.crates.count > 1) {
        NSAlert *a = [NSAlert new]; a.messageText = [NSString stringWithFormat:BCTr(@"¿Borrar la lista «%@»?"), BCDeckLabel(self.crates[cur][@"name"])];
        a.informativeText = BCTr(@"Se quita la lista y sus puntos CUE. Tus archivos de música no se borran.");
        [a addButtonWithTitle:BCTr(@"Borrar")]; [a addButtonWithTitle:BCTr(@"Cancelar")]; a.buttons.firstObject.hasDestructiveAction = YES;
        [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
            if (r != NSAlertFirstButtonReturn || self.crates.count < 2) return;
            NSString *n = self.crates[cur][@"name"];
            [self.crates removeObjectAtIndex:cur];
            for (BCSBDeck *DD in self->_decks) {   // los platos que la mostraban pasan a otra; los demás conservan la suya
                NSInteger c = [[self plist:DD->idx][@"crate"] integerValue];
                NSInteger nc = c == cur ? MIN(cur, (NSInteger)self.crates.count - 1) : (c > cur ? c - 1 : c);
                if (c == cur) [self showCrate:nc onDeck:DD]; else { [self plist:DD->idx][@"crate"] = @(nc); [self linkCrate:DD->idx]; }
            }
            [self save]; [self updateMusicUI];
            [self say:[NSString stringWithFormat:BCTr(@"Lista «%@» borrada."), n]];
        }];
    }
}
- (void)deckXfade:(NSPopUpButton *)p { [self plist:p.tag][@"xfade"] = @[@0, @2, @4, @6, @8, @12][p.indexOfSelectedItem]; [self save]; }
- (void)deckRepeat:(NSButton *)b { [self plist:b.tag][@"repeat"] = @(b.state == NSControlStateValueOn); [self save]; }
- (void)deckVol:(NSSlider *)s {
    double v = round(s.doubleValue); if (v <= -59) v = -60;
    [self plist:s.tag][@"volume"] = @(v); [self saveSoon];
    [self say:v <= -60 ? [NSString stringWithFormat:BCTr(@"Plato %@ fuera del aire (fader abajo). Con 🎧 PFL lo sigues oyendo tú."), [self deckLetter:s.tag]] : [NSString stringWithFormat:BCTr(@"Fader del plato %@: %+.0f dB"), [self deckLetter:s.tag], v]];
}
- (void)deckDouble:(NSTableView *)t { BCSBDeck *D = [self deckFor:t]; if (t.clickedRow >= 0) [self deck:D load:[self fileIndex:D row:t.clickedRow]]; }   // doble clic: cargar en el plato
- (void)addFiles:(NSArray<NSString *> *)given toDeck:(BCSBDeck *)D at:(NSInteger)row {
    // Una carpeta entra entera (con sus subcarpetas), ordenada por nombre como en el Finder.
    NSMutableArray<NSString *> *paths = [NSMutableArray array]; NSInteger folders = 0;
    for (NSString *g in given) {
        BOOL dir = NO; if (![NSFileManager.defaultManager fileExistsAtPath:g isDirectory:&dir] || !dir) { [paths addObject:g]; continue; }
        folders++; NSMutableArray *found = [NSMutableArray array];
        NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:g] includingPropertiesForKeys:nil
                                     options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants errorHandler:nil];
        for (NSURL *u in en) if ([sbAudioExtensions() containsObject:u.pathExtension.lowercaseString]) [found addObject:u.path];
        [found sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [a localizedStandardCompare:b]; }];
        [paths addObjectsFromArray:found];
    }
    NSMutableArray *files = [self plist:D->idx][@"files"];
    NSInteger at = row < 0 ? files.count : MIN(row, (NSInteger)files.count), added = 0;
    for (NSString *p in paths) if ([sbAudioExtensions() containsObject:p.pathExtension.lowercaseString]) { [files insertObject:p atIndex:at + added]; added++; }
    if (D->index >= at && added) D->index += added;
    [self save]; [self updateDeckUI:D];
    [self updateMusicUI];   // el número de canciones del desplegable, en los dos platos
    [self say:added ? [NSString stringWithFormat:BCTr(@"%ld canciones añadidas a «%@»%@."), (long)added, [self plist:D->idx][@"name"] ?: @"", folders ? BCTr(@" (de las carpetas, también subcarpetas)") : @""]
               : (folders ? BCTr(@"En esa carpeta no hay archivos de audio.") : BCTr(@"Ninguno de esos archivos es de audio."))];
}
- (void)deckAdd:(NSButton *)sender {
    BCSBDeck *D = [self deckFor:sender];
    NSOpenPanel *p = NSOpenPanel.openPanel; p.allowsMultipleSelection = YES; p.canChooseDirectories = YES; p.allowedContentTypes = @[UTTypeAudio, UTTypeMovie, UTTypeFolder];
    p.message = [NSString stringWithFormat:BCTr(@"Canciones o carpetas para «%@» (plato %@)"), [self plist:D->idx][@"name"] ?: @"", [self deckLetter:D->idx]];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return; NSMutableArray *a = [NSMutableArray array]; for (NSURL *u in p.URLs) [a addObject:u.path]; [self addFiles:a toDeck:D at:-1]; }];
}
- (void)deckRemove:(NSButton *)sender {
    BCSBDeck *D = [self deckFor:sender];
    NSMutableIndexSet *sel = [NSMutableIndexSet indexSet];
    [D->list.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) { NSInteger i = [self fileIndex:D row:r]; if (i >= 0) [sel addIndex:i]; }];
    if (!sel.count) return;
    NSMutableArray *files = [self plist:D->idx][@"files"];
    if ([sel containsIndex:D->index] && D->playing) [self deckStopNow:D];
    NSUInteger before = [sel countOfIndexesInRange:NSMakeRange(0, MAX(0, D->index))];
    [files removeObjectsAtIndexes:sel]; if (D->index >= 0) D->index -= before;
    [self save]; [self updateDeckUI:D];
}
#pragma mark Etiquetas de las canciones (título, artista, género, BPM)
static NSString *sbGenreName(NSString *g) {   // ID3: «(143)», «143» → nombre; textos basura → vacío
    NSString *s = [g stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ()"]];
    if (!s.length || [s.lowercaseString isEqual:@"genre"] || [s.lowercaseString isEqual:@"other"] || [s.lowercaseString hasPrefix:@"desconocid"] || [s.lowercaseString isEqual:@"unknown"]
        || [s.lowercaseString containsString:@".com"] || [s.lowercaseString containsString:@"www."] || [s.lowercaseString containsString:@"remix"] || s.length > 28) return @"";
    NSCharacterSet *nd = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
    if ([s rangeOfCharacterFromSet:nd].location == NSNotFound) {
        NSDictionary *id3 = @{@"0": @"Blues", @"2": @"Country", @"7": @"Hip-Hop", @"8": @"Jazz", @"9": @"Metal", @"12": BCTr(@"Otros"), @"13": @"Pop", @"15": @"Rap", @"16": @"Reggae", @"17": @"Rock",
                              @"18": @"Techno", @"24": BCTr(@"Banda sonora"), @"26": @"Ambient", @"31": @"Trance", @"35": @"House", @"52": BCTr(@"Electrónica"), @"60": @"Top 40", @"86": @"Latin", @"88": BCTr(@"Celta"),
                              @"98": @"Easy Listening", @"114": @"Folklore", @"125": @"Dance Hall", @"127": @"Drum & Bass", @"142": @"Merengue", @"143": @"Salsa", @"148": @"Cumbia"};
        return id3[@(s.integerValue).stringValue] ?: @"";
    }
    return s.length > 1 ? [[s substringToIndex:1].uppercaseString stringByAppendingString:[s substringFromIndex:1]] : s;
}
- (NSDictionary *)metaFor:(NSString *)file {   // de la caché guardada; si no está, se lee en segundo plano (una vez)
    if (!file.length) return nil;
    id c = [_data[@"meta"] isKindOfClass:NSDictionary.class] ? _data[@"meta"][file] : nil;
    if ([c isKindOfClass:NSDictionary.class] && [c[@"v"] integerValue] >= 2) return c;   // v2: géneros basura ya limpiados
    if (!_metaBusy) _metaBusy = [NSMutableSet set];
    if ([_metaBusy containsObject:file]) return [c isKindOfClass:NSDictionary.class] ? c : nil;
    [_metaBusy addObject:file];
    static dispatch_queue_t q; static dispatch_once_t once; dispatch_once(&once, ^{ q = dispatch_queue_create("bc.sb.meta", DISPATCH_QUEUE_SERIAL); });
    __weak BCSoundboard *ws = self;
    dispatch_async(q, ^{
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:file] options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSMutableArray *items = [NSMutableArray arrayWithArray:a.commonMetadata ?: @[]];
        for (NSString *fmt in a.availableMetadataFormats) [items addObjectsFromArray:[a metadataForFormat:fmt] ?: @[]];
        for (AVMetadataItem *it in items) {
            id v = it.value; NSString *sv = [v isKindOfClass:NSString.class] ? v : ([v isKindOfClass:NSNumber.class] ? [v stringValue] : nil);
            sv = [sv stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; if (!sv.length) continue;
            NSString *k = [NSString stringWithFormat:@"%@|%@", it.commonKey ?: @"", it.identifier ?: @""];
            NSString *slot = nil;
            if ([k containsString:@"title"] || [k containsString:@"TIT2"] || [k containsString:@"%A9nam"]) slot = @"t";
            else if ([k containsString:@"artist"] || [k containsString:@"TPE1"] || [k containsString:@"%A9ART"]) slot = @"a";
            else if ([k containsString:@"TCON"] || [k containsString:@"%A9gen"] || [k containsString:@"gnre"] || [k containsString:@"commondata/type"] || [k containsString:@"|common/type"] || [k hasPrefix:@"type|"]) slot = @"g";
            else if ([k containsString:@"TBPM"] || [k containsString:@"tmpo"]) slot = @"bpm";
            if (slot && !m[slot]) m[slot] = sv;
        }
#pragma clang diagnostic pop
        if (m[@"g"]) m[@"g"] = sbGenreName(m[@"g"]);
        m[@"v"] = @2;
        if (m[@"bpm"]) { double b = [m[@"bpm"] doubleValue]; if (b >= 40 && b <= 250) m[@"bpm"] = @(b); else [m removeObjectForKey:@"bpm"]; }
        for (NSString *k in @[@"t", @"a"]) if ([m[k] hasSuffix:@".mp3"] || [m[k] hasSuffix:@".MP3"] || [m[k] isEqual:@"artist"] || [m[k] isEqual:@"title"] || [m[k] hasPrefix:@"Unknown"]) [m removeObjectForKey:k];
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (!me) return;
            [me->_metaBusy removeObject:file];
            NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[me->_data[@"meta"] isKindOfClass:NSDictionary.class] ? me->_data[@"meta"] : @{}];
            all[file] = m; me->_data[@"meta"] = all; [me saveSoon]; [me reloadListsSoon]; });
    });
    return [c isKindOfClass:NSDictionary.class] ? c : nil;   // mientras se relee, lo que ya había
}
- (double)listBpm:(NSString *)file {   // BPM de la lista: el del análisis, uno a uno en segundo plano para no cargar el Mac
    id c = [_data[@"bpm"] isKindOfClass:NSDictionary.class] ? _data[@"bpm"][file] : nil;
    if ([c isKindOfClass:NSDictionary.class] && [c[@"bpm"] doubleValue] > 0) return [c[@"bpm"] doubleValue];
    if ([c isKindOfClass:NSDictionary.class] || [_bpmBusy containsObject:file]) return 0;   // ya analizada sin tempo claro, o analizándose
    if (!_listBpmBusy) _listBpmBusy = [NSMutableSet set];
    if ([_listBpmBusy containsObject:file] || ![NSFileManager.defaultManager fileExistsAtPath:file]) return 0;
    [_listBpmBusy addObject:file];
    static dispatch_queue_t q; static dispatch_once_t once; dispatch_once(&once, ^{ q = dispatch_queue_create("bc.sb.listbpm", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_BACKGROUND, 0)); });
    __weak BCSoundboard *ws = self;
    dispatch_async(q, ^{
        double bpm = 0, beat = 0; NSArray *beats = nil; BOOL ok = BCBeatAnalyze(file, &bpm, &beat, &beats);
        dispatch_async(dispatch_get_main_queue(), ^{ BCSoundboard *me = ws; if (!me) return; [me->_listBpmBusy removeObject:file];
            if (![me->_data[@"bpm"][file] isKindOfClass:NSDictionary.class]) [me setBpm:ok ? bpm : 0 beat:beat beats:ok ? beats : nil file:file];
            [me reloadListsSoon]; });
    });
    return 0;
}
- (void)reloadListsSoon {   // las etiquetas llegan de una en una: se repinta la lista como mucho dos veces por segundo
    if (_listReload) return;
    __weak BCSoundboard *ws = self;
    _listReload = [NSTimer scheduledTimerWithTimeInterval:.5 repeats:NO block:^(NSTimer *t) { BCSoundboard *me = ws; if (!me) return; me->_listReload = nil;
        for (BCSBDeck *D in me->_decks) [me reloadDeckList:D]; }];
}
#pragma mark Buscador y favoritos
static NSString *sbFold(NSString *s) { return [s ?: @"" stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil]; }
- (NSMutableArray *)favsOf:(NSInteger)d {   // favoritos de la lista que se ve en el plato (van con la lista, no con el plato)
    NSMutableDictionary *c = self.crates[[self crateOf:d]];
    if (![c[@"favs"] isKindOfClass:NSMutableArray.class]) c[@"favs"] = [NSMutableArray arrayWithArray:[c[@"favs"] isKindOfClass:NSArray.class] ? c[@"favs"] : @[]];
    return c[@"favs"];
}
- (BOOL)filtering:(BCSBDeck *)D { return D->favOnly || D->search.stringValue.length > 0; }
- (void)refilter:(BCSBDeck *)D {   // filas visibles según el buscador y «solo favoritos»
    if (![self filtering:D]) { D->rows = nil; return; }
    NSArray *files = [self filesOf:D->idx]; NSSet *favs = [NSSet setWithArray:[self favsOf:D->idx]];
    NSArray *words = [[sbFold(D->search.stringValue) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)files.count; i++) {
        if (D->favOnly && ![favs containsObject:files[i]]) continue;
        if (words.count) {
            NSDictionary *m = [self metaFor:files[i]];
            NSString *hay = sbFold([NSString stringWithFormat:@"%@ %@ %@ %@", [files[i] lastPathComponent], m[@"t"] ?: @"", m[@"a"] ?: @"", m[@"g"] ?: @""]);
            BOOL all = YES; for (NSString *w in words) if (![hay containsString:w]) { all = NO; break; }
            if (!all) continue;
        }
        [rows addObject:@(i)];
    }
    D->rows = rows;
}
- (NSInteger)fileIndex:(BCSBDeck *)D row:(NSInteger)r {   // fila de la tabla → posición en la lista
    if (r < 0) return -1;
    if (!D->rows) return r;
    return r < (NSInteger)D->rows.count ? D->rows[r].integerValue : -1;
}
- (NSInteger)rowOf:(BCSBDeck *)D file:(NSInteger)i {   // posición en la lista → fila de la tabla (−1 si está oculta)
    if (i < 0) return -1;
    if (!D->rows) return i;
    NSUInteger r = [D->rows indexOfObject:@(i)]; return r == NSNotFound ? -1 : (NSInteger)r;
}
- (NSInteger)stepFrom:(BCSBDeck *)D by:(NSInteger)step {   // siguiente/anterior: con filtro, dentro de lo que se ve
    NSInteger count = [self filesOf:D->idx].count;
    if (!D->rows.count) return D->index + step;
    NSInteger r = [self rowOf:D file:D->index];
    if (r < 0) { for (NSInteger k = 0; k < (NSInteger)D->rows.count; k++) if (step > 0 ? D->rows[k].integerValue > D->index : D->rows[k].integerValue >= D->index) { r = step > 0 ? k - 1 : k; break; } if (r < 0) r = step > 0 ? (NSInteger)D->rows.count - 1 : 0; }
    NSInteger n = r + step;
    if (n >= (NSInteger)D->rows.count) return count;   // fin de lo visible: lo trata como fin de lista (Repetir vuelve al primero)
    if (n < 0) return -1;
    return D->rows[n].integerValue;
}
- (NSInteger)firstVisible:(BCSBDeck *)D { return D->rows.count ? D->rows[0].integerValue : 0; }
- (void)deckSearch:(NSSearchField *)f {
    BCSBDeck *D = _decks[MAX(0, MIN(1, f.tag))];
    [self reloadDeckList:D];
    NSInteger n = D->rows ? D->rows.count : [self filesOf:D->idx].count;
    if (f.stringValue.length) [self say:[NSString stringWithFormat:BCTr(@"Plato %@: %ld %@ con «%@». Intro carga la primera; Esc vuelve a la lista."), [self deckLetter:D->idx], (long)n, n == 1 ? BCTr(@"canción") : BCTr(@"canciones"), f.stringValue]];
}
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)cmd {
    if (![c isKindOfClass:NSSearchField.class]) return NO;
    BCSBDeck *D = _decks[MAX(0, MIN(1, c.tag))];
    if (cmd == @selector(insertNewline:)) {   // Intro: elige la primera y vuelve a la lista (otra vez Intro = cargar)
        if (D->list.numberOfRows) { [D->list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO]; [D->list scrollRowToVisible:0]; }
        [self.window makeFirstResponder:D->list]; return YES;
    }
    if (cmd == @selector(cancelOperation:)) { if (c.stringValue.length) { c.stringValue = @""; [self deckSearch:(NSSearchField *)c]; } [self.window makeFirstResponder:D->list]; return YES; }
    if (cmd == @selector(moveDown:)) { [self.window makeFirstResponder:D->list]; [self deck:D moveSelection:1]; return YES; }
    return NO;
}
- (void)deckFavOnly:(BCLitButton *)b {
    BCSBDeck *D = _decks[MAX(0, MIN(1, b.tag))]; D->favOnly = !D->favOnly;
    D->favBtn.forceLit = D->favOnly; D->favBtn.needsDisplay = YES;
    [self reloadDeckList:D];
    NSUInteger nf = [self favsOf:D->idx].count;
    [self say:D->favOnly ? (nf ? [NSString stringWithFormat:BCTr(@"Plato %@: solo favoritos de «%@» (%lu)."), [self deckLetter:D->idx], [self plist:D->idx][@"name"], (unsigned long)nf]
                                : BCTr(@"Esta lista aún no tiene favoritos: pulsa la ☆ de una canción para marcarla."))
                         : [NSString stringWithFormat:BCTr(@"Plato %@: todas las canciones de «%@»."), [self deckLetter:D->idx], [self plist:D->idx][@"name"]]];
}
- (void)toggleFav:(NSButton *)b {
    BCSBDeck *D = _decks[MAX(0, MIN(1, b.tag / 100000))]; NSInteger i = b.tag % 100000;
    NSArray *files = [self filesOf:D->idx]; if (i < 0 || i >= (NSInteger)files.count) return;
    NSMutableArray *favs = [self favsOf:D->idx]; NSString *f = files[i];
    BOOL on = ![favs containsObject:f]; if (on) [favs addObject:f]; else [favs removeObject:f];
    [self save];
    for (BCSBDeck *DD in _decks) if ([self crateOf:DD->idx] == [self crateOf:D->idx]) [self reloadDeckList:DD];
    [self say:[NSString stringWithFormat:BCTr(@"%@ «%@» %@ de «%@»."), on ? @"★" : @"☆", f.lastPathComponent.stringByDeletingPathExtension, on ? BCTr(@"añadida a favoritos") : BCTr(@"quitada de favoritos"), [self plist:D->idx][@"name"]]];
}
- (void)reloadDeckList:(BCSBDeck *)D {   // repinta la lista conservando la canción elegida aunque cambie el filtro
    NSMutableIndexSet *keep = [NSMutableIndexSet indexSet];
    [D->list.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) { NSInteger i = [self fileIndex:D row:r]; if (i >= 0) [keep addIndex:i]; }];
    [self refilter:D]; [D->list reloadData];
    NSMutableIndexSet *sel = [NSMutableIndexSet indexSet];
    [keep enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { NSInteger r = [self rowOf:D file:i]; if (r >= 0) [sel addIndex:r]; }];
    [D->list selectRowIndexes:sel byExtendingSelection:NO];
    if (sel.count) [D->list scrollRowToVisible:sel.firstIndex];
}

#pragma mark Ecualizador del plato (agudos, medios, graves)
- (NSString *)eqKey:(NSInteger)b { return @[@"eqH", @"eqM", @"eqL"][b]; }
- (double)eqDb:(NSInteger)d band:(NSInteger)b {
    NSDictionary *pl = [self plist:d];
    if ([pl[[[self eqKey:b] stringByAppendingString:@"k"]] boolValue]) return kEqKill;
    return MAX(kEqKill, MIN(6, [pl[[self eqKey:b]] doubleValue]));
}
- (void)applyEq:(BCSBPlayer *)p {
    if (!p || !p->src || p->cue || !p->list) return;
    double h = [self eqDb:p->deck band:0], m = [self eqDb:p->deck band:1], l = [self eqDb:p->deck band:2];
    BOOL flat = fabs(h) < .05 && fabs(m) < .05 && fabs(l) < .05;
    if (flat && !p->eq) return;   // plano: sin filtro (no toca el sonido)
    obs_data_t *s = obs_data_create(); obs_data_set_double(s, "low", l); obs_data_set_double(s, "mid", m); obs_data_set_double(s, "high", h);
    if (!p->eq) { p->eq = obs_source_create_private("basic_eq_filter", "EQ del plato", s); if (p->eq) obs_source_filter_add(p->src, p->eq); }
    else obs_source_update(p->eq, s);
    obs_data_release(s);
}
- (void)applyDeckEq:(NSInteger)d { for (BCSBDeck *D in _decks) if (D->idx == d) for (int i = 0; i < 2; i++) if (D->music[i]) [self applyEq:D->music[i]]; }
- (void)updateEqUI:(BCSBDeck *)D {
    for (NSInteger b = 0; b < 3; b++) {
        if (!D->eqSl[b]) continue;
        BOOL k = [[self plist:D->idx][[[self eqKey:b] stringByAppendingString:@"k"]] boolValue];
        D->eqSl[b].doubleValue = MAX(kEqKill, MIN(6, [[self plist:D->idx][[self eqKey:b]] doubleValue])); D->eqSl[b].enabled = !k;
        D->eqKill[b].forceLit = k; D->eqKill[b].needsDisplay = YES;
    }
}
- (void)deckEq:(NSSlider *)sl {
    NSInteger d = sl.tag / 10, b = sl.tag % 10; double v = round(sl.doubleValue * 2) / 2; if (fabs(v) < .75) v = 0;   // cerca del centro, se queda en 0
    [self plist:d][[self eqKey:b]] = @(v); [self applyDeckEq:d]; [self saveSoon]; [self updateFxUI:_decks[d]];
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@ · %@: %@"), [self deckLetter:d], @[@"agudos", @"medios", @"graves"][b], v <= kEqKill ? @"fuera" : (v == 0 ? BCTr(@"0 dB (plano)") : [NSString stringWithFormat:@"%+.1f dB", v])]];
}
- (void)deckEqKill:(BCLitButton *)k {   // clic: quita la banda entera (y otro clic la devuelve como estaba) · ⌥clic: vuelve a 0
    NSInteger d = k.tag / 10, b = k.tag % 10; NSString *kk = [[self eqKey:b] stringByAppendingString:@"k"];
    if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagOption) { [self plist:d][kk] = @NO; [self plist:d][[self eqKey:b]] = @0; }
    else [self plist:d][kk] = @(![[self plist:d][kk] boolValue]);
    [self applyDeckEq:d]; [self updateEqUI:_decks[d]]; [self updateFxUI:_decks[d]]; [self saveSoon];
    BOOL on = [[self plist:d][kk] boolValue];
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@: %@ %@"), [self deckLetter:d], @[@"agudos", @"medios", @"graves"][b], on ? BCTr(@"fuera (KILL). Otro clic los devuelve.") : BCTr(@"de vuelta.")]];
}
- (void)deckEqReset:(NSButton *)b {
    NSInteger d = b.tag; for (NSInteger i = 0; i < 3; i++) { [self plist:d][[self eqKey:i]] = @0; [self plist:d][[[self eqKey:i] stringByAppendingString:@"k"]] = @NO; }
    [self applyDeckEq:d]; [self updateEqUI:_decks[d]]; [self updateFxUI:_decks[d]]; [self saveSoon]; [self say:[NSString stringWithFormat:BCTr(@"Plato %@: ecualizador plano."), [self deckLetter:d]]];
}
#pragma mark Efectos del plato (FILTRO, ECO, FLANGER, REVERB)
- (double)fxAmount:(NSInteger)d { id v = [self plist:d][@"fxAmt"]; return v ? MAX(0, MIN(1, [v doubleValue])) : 0.5; }
- (void)applyDjFx:(BCSBPlayer *)p {
    if (!p || !p->src || p->cue || !p->list || p->deck < 0 || p->deck > 1) return;
    BCSBDeck *D = _decks[p->deck];
    BOOL neutral = fabs(D->fxFilterV) < .02 && !D->fxOn[0] && !D->fxOn[1] && !D->fxOn[2];
    if (neutral && !p->djfx) return;   // sin efectos: sin filtro (no toca el sonido)
    double bpm = p->file ? [[self bpmInfo:p->file][@"bpm"] doubleValue] * [self deckRate:p->deck] : 0;
    obs_data_t *s = obs_data_create();
    obs_data_set_double(s, "filter", D->fxFilterV); obs_data_set_double(s, "amount", [self fxAmount:p->deck]); obs_data_set_double(s, "bpm", bpm);
    obs_data_set_bool(s, "echo", D->fxOn[0]); obs_data_set_bool(s, "flanger", D->fxOn[1]); obs_data_set_bool(s, "reverb", D->fxOn[2]);
    if (!p->djfx) { p->djfx = obs_source_create_private("boig_dj_fx", "Efectos DJ del plato", s); if (p->djfx) obs_source_filter_add(p->src, p->djfx); }
    else obs_source_update(p->djfx, s);
    obs_data_release(s);
}
- (void)applyDeckFx:(NSInteger)d { if (d < 0 || d > 1) return; BCSBDeck *D = _decks[d]; for (int i = 0; i < 2; i++) if (D->music[i]) [self applyDjFx:D->music[i]]; }
- (BOOL)fxPanelOpen { return [_data[@"djFxOpen"] boolValue]; }
- (void)layoutFxPanel:(BCSBDeck *)D {   // recogido: la onda llega hasta la pestaña · desplegado: deja sitio al EQ y a los efectos
    BOOL open = [self fxPanelOpen]; CGFloat W = D->djRow.bounds.size.width;
    D->eqView.hidden = D->fxView.hidden = !open;
    NSRect f = D->view.frame; f.size.width = MAX(120, W - 220 - 300 - 32 - (open ? 128 + 154 : 0)); D->view.frame = f; D->view.needsDisplay = YES;
    D->fxTab.title = open ? @"▸" : @"FX";
}
- (void)toggleFxPanel:(id)sender {
    _data[@"djFxOpen"] = @(![self fxPanelOpen]); [self saveSoon];
    for (BCSBDeck *D in _decks) [self layoutFxPanel:D];
    BOOL on = NO; for (BCSBDeck *D in _decks) on |= fabs(D->fxFilterV) > .02 || D->fxOn[0] || D->fxOn[1] || D->fxOn[2];
    [self say:[self fxPanelOpen] ? BCTr(@"Ecualizador y efectos a la vista.") : (on ? BCTr(@"Ecualizador y efectos recogidos (siguen sonando los que estén puestos; la pestaña se ilumina).") : BCTr(@"Ecualizador y efectos recogidos: la onda ocupa todo el ancho."))];
}
- (void)updateFxUI:(BCSBDeck *)D {
    D->fxFilter.doubleValue = D->fxFilterV; D->fxAmt.doubleValue = [self fxAmount:D->idx];
    for (int k = 0; k < 3; k++) { D->fxKey[k].forceLit = D->fxOn[k]; D->fxKey[k].needsDisplay = YES; }
    BOOL busy = fabs(D->fxFilterV) > .02 || D->fxOn[0] || D->fxOn[1] || D->fxOn[2];   // la pestaña se ilumina si hay algo puesto
    for (int b = 0; b < 3; b++) busy |= [self eqDb:D->idx band:b] != 0;
    D->fxTab.forceLit = busy; D->fxTab.needsDisplay = YES;
}
- (NSString *)filterText:(double)v {
    if (fabs(v) < .02) return BCTr(@"abierto (sin filtro)");
    double t = fabs(v), hz = v < 0 ? 20000 * pow(150 / 20000.0, t) : 20 * pow(6000 / 20.0, t);
    NSString *f = hz >= 1000 ? [NSString stringWithFormat:@"%.1f kHz", hz / 1000] : [NSString stringWithFormat:@"%.0f Hz", hz];
    return v < 0 ? [NSString stringWithFormat:BCTr(@"quita agudos (corta por encima de %@)"), f] : [NSString stringWithFormat:BCTr(@"quita graves (corta por debajo de %@)"), f];
}
- (void)deckFxFilter:(NSSlider *)sl {
    BCSBDeck *D = _decks[MAX(0, MIN(1, sl.tag))]; double v = sl.doubleValue; if (fabs(v) < .07) v = 0;   // cerca del centro, abierto
    D->fxFilterV = v; [self applyDeckFx:D->idx]; [self updateFxUI:D]; D->fxFilter.doubleValue = sl.doubleValue;
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@ · FILTRO: %@"), [self deckLetter:D->idx], [self filterText:v]]];
}
- (void)deckFxFilterReset:(NSButton *)b { BCSBDeck *D = _decks[MAX(0, MIN(1, b.tag))]; D->fxFilterV = 0; [self applyDeckFx:D->idx]; [self updateFxUI:D]; [self say:[NSString stringWithFormat:BCTr(@"Plato %@: filtro abierto."), [self deckLetter:D->idx]]]; }
- (void)deckFxKey:(BCLitButton *)k {
    BCSBDeck *D = _decks[MAX(0, MIN(1, k.tag / 10))]; NSInteger e = k.tag % 10; if (e < 0 || e > 2) return;
    D->fxOn[e] = !D->fxOn[e]; [self applyDeckFx:D->idx]; [self updateFxUI:D];
    NSString *name = @[BCTr(@"ECO"), @"FLANGER", @"REVERB"][e];
    double bpm = [self deckEffBpm:D];
    NSString *extra = e == 0 ? (bpm >= 40 ? [NSString stringWithFormat:BCTr(@" (¾ de golpe a %.0f BPM)"), bpm] : BCTr(@" (sin BPM: a 120)")) : @"";
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@: %@ %@%@. La perilla FX marca cuánto se oye."), [self deckLetter:D->idx], name, D->fxOn[e] ? @"encendido" : BCTr(@"apagado (la cola se apaga sola)"), D->fxOn[e] ? extra : @""]];
}
- (void)deckFxAmt:(NSSlider *)sl {
    NSInteger d = MAX(0, MIN(1, sl.tag)); [self plist:d][@"fxAmt"] = @(sl.doubleValue); [self saveSoon]; [self applyDeckFx:d];
    [self say:[NSString stringWithFormat:BCTr(@"Plato %@ · cantidad de efecto: %.0f %%"), [self deckLetter:d], sl.doubleValue * 100]];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { BCSBDeck *D = [self deckFor:t]; [self refilter:D]; return D->rows ? (NSInteger)D->rows.count : (NSInteger)[self filesOf:D->idx].count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)r {
    BCSBDeck *D = [self deckFor:t]; NSArray *files = [self filesOf:D->idx];
    r = [self fileIndex:D row:r]; if (r < 0 || r >= (NSInteger)files.count) return nil;
    if ([c.identifier isEqual:@"f"]) {   // ☆ / ★ favorito
        NSButton *b = [t makeViewWithIdentifier:@"fav" owner:self];
        if (!b) { b = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleFav:)]; b.identifier = @"fav"; b.bordered = NO; b.font = [NSFont systemFontOfSize:14]; }
        BOOL on = [[self favsOf:D->idx] containsObject:files[r]];
        b.attributedTitle = [[NSAttributedString alloc] initWithString:on ? @"★" : @"☆" attributes:@{NSForegroundColorAttributeName: on ? BCLitYellow() : NSColor.tertiaryLabelColor, NSFontAttributeName: [NSFont systemFontOfSize:14]}];
        b.tag = D->idx * 100000 + r; b.toolTip = on ? BCTr(@"Quitar de favoritos de esta lista") : BCTr(@"Marcar como favorita en esta lista");
        return b;
    }
    NSTextField *l = [t makeViewWithIdentifier:@"cell" owner:self];
    if (!l) { l = [NSTextField labelWithString:@""]; l.identifier = @"cell"; l.lineBreakMode = NSLineBreakByTruncatingTail; }
    BOOL now = r == D->index && D->playing;
    NSString *col = c.identifier ?: @"t"; NSDictionary *m = [self metaFor:files[r]];
    if ([col isEqual:@"t"]) {
        NSString *t = [m[@"t"] length] ? m[@"t"] : [files[r] lastPathComponent].stringByDeletingPathExtension;
        l.stringValue = [NSString stringWithFormat:@"%@%ld. %@", now ? @"▶ " : @"", (long)r + 1, t];
        l.toolTip = [files[r] lastPathComponent];
    } else if ([col isEqual:@"b"]) {
        double b = [m[@"bpm"] doubleValue]; if (b <= 0) b = [self listBpm:files[r]];
        l.stringValue = b > 0 ? [NSString stringWithFormat:@"%.0f", b] : @""; l.toolTip = nil;
    } else { l.stringValue = m[col] ?: @""; l.toolTip = l.stringValue.length > 12 ? l.stringValue : nil; }
    l.alignment = [col isEqual:@"b"] ? NSTextAlignmentRight : NSTextAlignmentLeft;
    l.font = [col isEqual:@"t"] ? [NSFont systemFontOfSize:12.5 weight:now ? NSFontWeightBold : NSFontWeightRegular] : [NSFont systemFontOfSize:11.5];
    l.textColor = now ? [self deckColor:D->idx] : ([NSFileManager.defaultManager fileExistsAtPath:files[r]] ? ([col isEqual:@"t"] ? NSColor.labelColor : NSColor.secondaryLabelColor) : NSColor.systemRedColor);
    return l;
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)t pasteboardWriterForRow:(NSInteger)row {
    NSPasteboardItem *it = [NSPasteboardItem new]; [it setString:[NSString stringWithFormat:@"%ld:%ld", (long)t.tag, (long)[self fileIndex:[self deckFor:t] row:row]] forType:@"bc.sb.row"]; return it;
}
- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)op {
    [t setDropRow:row dropOperation:NSTableViewDropAbove];
    NSString *from = [info.draggingPasteboard.pasteboardItems.firstObject stringForType:@"bc.sb.row"];
    return from && [[from componentsSeparatedByString:@":"].firstObject integerValue] == t.tag ? NSDragOperationMove : NSDragOperationCopy;
}
- (BOOL)tableView:(NSTableView *)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)op {
    BCSBDeck *D = [self deckFor:t]; NSPasteboard *pb = info.draggingPasteboard;
    NSString *from = [pb.pasteboardItems.firstObject stringForType:@"bc.sb.row"];
    if ([self filtering:D]) { if (from && [[from componentsSeparatedByString:@":"].firstObject integerValue] == t.tag) return NO; row = -1; }   // con filtro no se reordena: se añade al final
    if (from) {
        NSArray *parts = [from componentsSeparatedByString:@":"]; NSInteger fd = [parts.firstObject integerValue], f = [parts.lastObject integerValue];
        NSArray *src = [self filesOf:fd]; if (f < 0 || f >= (NSInteger)src.count) return NO;
        if (fd != D->idx) { [self addFiles:@[src[f]] toDeck:D at:row]; return YES; }   // de una lista a la otra: se copia
        NSMutableArray *files = [self plist:D->idx][@"files"];
        NSString *playing = D->index >= 0 && D->index < (NSInteger)files.count ? files[D->index] : nil;
        id obj = files[f]; [files removeObjectAtIndex:f]; NSInteger to = row > f ? row - 1 : row; [files insertObject:obj atIndex:MIN(to, (NSInteger)files.count)];
        if (playing) D->index = [files indexOfObjectIdenticalTo:playing];
        [self save]; [self updateDeckUI:D]; return YES;
    }
    NSArray *urls = [pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSMutableArray *paths = [NSMutableArray array]; for (NSURL *u in urls) [paths addObject:u.path];
    [self addFiles:paths toDeck:D at:row]; return paths.count > 0;
}
- (void)deckCue:(NSButton *)sender {
    BCSBDeck *D = [self deckFor:sender]; NSString *key = [@"lista" stringByAppendingString:[self deckLetter:D->idx]];
    NSArray *files = [self filesOf:D->idx];
    NSInteger r = D->list.selectedRow >= 0 ? [self fileIndex:D row:D->list.selectedRow] : D->index;
    if ([self cuePlaying:key] || r < 0 || r >= (NSInteger)files.count) { [self fadeOut:_cuePlayers[key] ms:250]; return; }
    [self cueFile:files[r] key:key from:0 to:0];
    [self say:[NSString stringWithFormat:BCTr(@"🎧 Previa de «%@» en %@ (no sale al aire). Pulsa 🎧 otra vez para pararla."), [files[r] lastPathComponent].stringByDeletingPathExtension, [self cueName]]];
}

#pragma mark Salidas (tarjetas de sonido)

- (NSPopUpButton *)cardPopup:(NSString *)current first:(NSString *)first frame:(NSRect)f in:(NSView *)v action:(SEL)a {
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:f pullsDown:NO];
    [p addItemWithTitle:first]; p.lastItem.representedObject = @"";
    BOOL found = !current.length;
    for (NSDictionary *o in BCSBCards.outputs) { [p addItemWithTitle:o[@"name"]]; p.lastItem.representedObject = o[@"key"]; if ([o[@"key"] isEqual:current]) { [p selectItem:p.lastItem]; found = YES; } }
    if (!found) { [p addItemWithTitle:BCTr(@"(tarjeta no conectada)")]; p.lastItem.representedObject = current; [p selectItem:p.lastItem]; }
    p.target = self; p.action = a; [v addSubview:p]; return p;
}
- (void)busRow:(NSString *)section y:(CGFloat)y in:(NSView *)v {
    NSTextField *l = [self label:BCTr(@"A la mesa:") size:12 bold:NO]; l.frame = NSMakeRect(36, y + 3, 90, 18); [v addSubview:l];
    NSUInteger mask = [self.routing[section][@"buses"] unsignedIntegerValue];
    NSArray *names = @[@"Master", @"Bus A", @"Bus B", @"Bus C", @"Bus D", @"Bus E"];
    for (NSUInteger b = 0; b < names.count; b++) {
        NSButton *c = [NSButton checkboxWithTitle:names[b] target:self action:@selector(routeBus:)];
        c.frame = NSMakeRect(126 + b * (b ? 66 : 80) + (b ? 14 : 0), y, b ? 64 : 76, 22); c.tag = b; c.identifier = section;
        c.state = (mask >> b) & 1 ? NSControlStateValueOn : NSControlStateValueOff; [v addSubview:c];
    }
}
- (void)showRouting:(id)sender {
    NSPanel *w = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 600, 596) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.appearance = self.window.appearance; _routes = w;
    BCSBFlip *v = [[BCSBFlip alloc] initWithFrame:w.contentView.bounds]; w.contentView = v;
    CGFloat y = 18;
    NSTextField *t = [self label:BCTr(@"Salidas de DJ Caster") size:16 bold:YES]; t.frame = NSMakeRect(20, y, 400, 22); [v addSubview:t]; y += 26;
    NSTextField *sub = [self label:BCTr(@"Cada salida es independiente: puedes mandar lo mismo a la mezcla de la mesa y a una tarjeta a la vez.") size:11 bold:NO];
    sub.textColor = NSColor.secondaryLabelColor; sub.frame = NSMakeRect(20, y, 560, 16); [v addSubview:sub]; y += 30;
    NSArray *secs = @[@[@"board", BCTr(@"🔊 Botones")], @[@"listA", [NSString stringWithFormat:BCTr(@"🅰 Lista A · %@"), [self plist:0][@"name"]]], @[@"listB", [NSString stringWithFormat:BCTr(@"🅱 Lista B · %@"), [self plist:1][@"name"]]]];
    for (NSArray *sec in secs) {
        NSTextField *h = [self label:sec[1] size:13 bold:YES]; h.frame = NSMakeRect(20, y, 300, 18); [v addSubview:h]; y += 24;
        [self busRow:sec[0] y:y in:v]; y += 30;
        NSTextField *l = [self label:BCTr(@"Y además por:") size:12 bold:NO]; l.frame = NSMakeRect(36, y + 4, 90, 18); [v addSubview:l];
        NSPopUpButton *p = [self cardPopup:self.routing[sec[0]][@"card"] first:BCTr(@"Ninguna tarjeta directa") frame:NSMakeRect(124, y, 330, 28) in:v action:@selector(routeCard:)];
        p.identifier = sec[0]; y += 42;
    }
    NSTextField *h = [self label:BCTr(@"🎧 Escucha previa (solo / PFL)") size:13 bold:YES]; h.frame = NSMakeRect(20, y, 300, 18); [v addSubview:h]; y += 24;
    NSTextField *l = [self label:BCTr(@"Se oye por:") size:12 bold:NO]; l.frame = NSMakeRect(36, y + 4, 90, 18); [v addSubview:l];
    NSPopUpButton *cp = [self cardPopup:self.routing[@"cue"][@"card"] first:BCTr(@"Auriculares de la mesa") frame:NSMakeRect(124, y, 330, 28) in:v action:@selector(routeCard:)];
    cp.identifier = @"cue"; y += 34;
    NSTextField *vl = [self label:BCTr(@"Volumen:") size:12 bold:NO]; vl.frame = NSMakeRect(36, y + 3, 90, 18); [v addSubview:vl];
    NSSlider *cv = [NSSlider sliderWithValue:[self.routing[@"cue"][@"vol"] doubleValue] minValue:-30 maxValue:6 target:self action:@selector(routeCueVol:)]; cv.frame = NSMakeRect(126, y + 2, 230, 22); [v addSubview:cv]; y += 30;
    NSButton *afl = [NSButton checkboxWithTitle:BCTr(@"Oír también en la escucha lo que sale al aire (botones y música)") target:self action:@selector(routeAFL:)];
    afl.state = [self.routing[@"cue"][@"afl"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff; afl.frame = NSMakeRect(34, y, 520, 22); [v addSubview:afl]; y += 28;
    NSButton *pf = [NSButton checkboxWithTitle:BCTr(@"El 🎧 PFL sigue al plato elegido (Tab): se enciende en el elegido y se apaga en el otro") target:self action:@selector(routePflFollow:)];
    pf.state = [self pflFollow] ? NSControlStateValueOn : NSControlStateValueOff; pf.frame = NSMakeRect(34, y, 550, 22); [v addSubview:pf]; y += 36;
    NSTextField *fl = [self label:BCTr(@"Fundido al parar un botón:") size:12 bold:NO]; fl.frame = NSMakeRect(20, y + 4, 180, 18); [v addSubview:fl];
    NSPopUpButton *fp = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(200, y, 110, 28) pullsDown:NO];
    NSArray *fades = @[@200, @400, @600, @1000, @2000, @3000];
    for (NSNumber *n in fades) { [fp addItemWithTitle:[[NSString stringWithFormat:@"%.1f s", n.doubleValue / 1000] stringByReplacingOccurrencesOfString:@"." withString:@","]]; fp.lastItem.representedObject = n; }
    NSUInteger fi = [fades indexOfObject:@([_data[@"stopFade"] integerValue])]; [fp selectItemAtIndex:fi == NSNotFound ? 2 : fi];
    fp.target = self; fp.action = @selector(routeFade:); [v addSubview:fp];
    NSButton *ok = [self btn:BCTr(@"Listo") action:@selector(closeRouting:) in:v frame:NSMakeRect(480, 548, 100, 32)]; ok.keyEquivalent = @"\r";
    [self.window beginSheet:w completionHandler:nil];
}
- (void)routingChanged { [self save]; [self rerouteAll]; }
- (void)routeBus:(NSButton *)c {
    NSMutableDictionary *r = self.routing[c.identifier]; NSUInteger mask = [r[@"buses"] unsignedIntegerValue];
    mask = c.state == NSControlStateValueOn ? (mask | (1u << c.tag)) : (mask & ~(1u << c.tag)); r[@"buses"] = @(mask); [self routingChanged];
}
- (void)routeCard:(NSPopUpButton *)p {
    NSString *key = p.selectedItem.representedObject ?: @"";
    self.routing[p.identifier][@"card"] = key; [self routingChanged];
    for (BCSBDeck *D in _decks) if (D->cardPop != p && [D->cardPop.identifier isEqual:p.identifier]) { for (NSMenuItem *it in D->cardPop.itemArray) if ([it.representedObject isEqual:key]) [D->cardPop selectItem:it]; }
    if (key.length && ![BCSBCards nameForKey:key]) [self say:BCTr(@"Esa tarjeta no está conectada ahora.")];
}
- (void)routeCueVol:(NSSlider *)s { self.routing[@"cue"][@"vol"] = @(round(s.doubleValue)); [self save]; }
- (void)routeAFL:(NSButton *)b { self.routing[@"cue"][@"afl"] = @(b.state == NSControlStateValueOn); [self routingChanged]; }
- (void)routeFade:(NSPopUpButton *)p { _data[@"stopFade"] = p.selectedItem.representedObject; [self save]; }
- (void)closeRouting:(id)sender { if (_routes) [self.window endSheet:_routes]; _routes = nil;
    for (BCSBDeck *D in _decks) { NSString *k = self.routing[[self deckSection:D->idx]][@"card"] ?: @""; for (NSMenuItem *it in D->cardPop.itemArray) if ([it.representedObject isEqual:k]) [D->cardPop selectItem:it]; } [self say:[NSString stringWithFormat:BCTr(@"Salidas guardadas · escucha previa por %@."), [self cueName]]]; }

#pragma mark Control externo

- (BOOL)triggerNamed:(NSString *)name {
    NSArray *parts = [name componentsSeparatedByString:@":"];
    if (parts.count == 2 && [parts[1] integerValue] > 0) {
        NSInteger t = NSNotFound; for (NSInteger i = 0; i < (NSInteger)self.tabs.count; i++) if ([self.tabs[i][@"name"] caseInsensitiveCompare:parts[0]] == NSOrderedSame || [parts[0] integerValue] == i + 1) t = i;
        if (t != NSNotFound && [[self padAt:t index:[parts[1] integerValue] - 1][@"file"] length]) { [self triggerTab:t index:[parts[1] integerValue] - 1]; return YES; }
    }
    for (NSInteger t = 0; t < (NSInteger)self.tabs.count; t++) for (NSInteger i = 0; i < [self padCount:t]; i++) {
        NSDictionary *p = [self padAt:t index:i];
        if ([p[@"file"] length] && [p[@"name"] localizedCaseInsensitiveContainsString:name]) { [self triggerTab:t index:i]; return YES; }
    }
    return NO;
}

#pragma mark Prueba automática

// Tercera parte: CUE, hot cues, loops, teclas y MIDI de DJ Caster.
- (void)djCueTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    // Salida directa a una tarjeta (en silencio: en pruebas los platos van a ganancia 0) para medir el retardo real hasta el oído.
    NSString *oldCard = self.routing[@"listA"][@"card"] ?: @""; NSString *anyCard = [BCSBCards.outputs.firstObject[@"key"] copy]; for (NSDictionary *o in BCSBCards.outputs) if ([o[@"key"] hasPrefix:@"BuiltInSpeaker"]) anyCard = o[@"key"];
    if (!oldCard.length && anyCard.length) { self.routing[@"listA"][@"card"] = anyCard; [self rerouteAll]; }
    [self deck:A seekTo:5000];
    after(.3, ^{
        double h = [self deckHeardPos:A], raw = [self deckPos:A]; [self hotCue:A index:0 mods:0];
        NSArray *hot = [self songMarks:A][@"hot"];
        check([NSString stringWithFormat:@"hot cue 1 guardado donde se OYE (%.0f ms; el reproductor iba por %.0f; guardado %.1f)", h, raw, [hot.firstObject doubleValue]], [hot.firstObject isKindOfClass:NSNumber.class] && fabs([hot.firstObject doubleValue] - h) <= 45);
        after(.7, ^{
            [self hotCue:A index:0 mods:0];
            after(.12, ^{
                double t = [self deckPos:A], hv = [[self songMarks:A][@"hot"][0] doubleValue];
                check([NSString stringWithFormat:@"hot cue 1 lanza desde su punto (%.0f → %.0f ms)", hv, t], t >= hv && t < hv + 250);
                // Pulsar LOOP 70 ms ANTES de un golpe: el bucle empieza en ese golpe (el más cercano), no en el anterior, y sin saltar.
                NSDictionary *bi = [self bpmInfo:A->viewFile]; double bpmT = MAX(1, [bi[@"bpm"] doubleValue]), b0 = [bi[@"beat"] doubleValue]; NSArray *gT = [self gridOf:bi];
                double beatAt = BCBeatMs(gT, bpmT, b0, ceil(BCBeatCoord(gT, bpmT, b0, t + 300))); [self deck:A seekTo:beatAt - 70];
                [log addObject:[NSString stringWithFormat:@"rejilla de prueba: %.2f BPM, %lu golpes en lista, retardo medido de salida %.0f ms (%lu salidas directas, bruto %.1f)", bpmT, (unsigned long)gT.count, [self deckOutputDelayMs:A->music[A->active]], (unsigned long)A->music[A->active]->feeds.count, A->music[A->active]->feeds.count ? BCSBFeedDelayMs([A->music[A->active]->feeds.firstObject pointerValue]) : -9.0]];
                if (!oldCard.length && anyCard.length) { self.routing[@"listA"][@"card"] = oldCard; [self rerouteAll]; }
                [self deck:A loopBeats:1];
                check([NSString stringWithFormat:@"LOOP pulsado 70 ms antes del golpe: empieza en ese golpe (%.0f, golpe %.0f) y espera a llegar", A->loopA, beatAt], fabs(A->loopA - beatAt) < 3 && A->loopPending);
                double la = A->loopA, lb = A->loopB;
                after(1.6, ^{
                    double t2 = [self deckPos:A];
                    check([NSString stringWithFormat:@"loop de 1 golpe (%.0f–%.0f ms, cabezal %.0f)", la, lb, t2], A->loopBeats == 1 && lb - la > 400 && lb - la < 560 && t2 >= la - 30 && t2 <= lb + 30);
                    [self deck:A loopBeats:.25];
                    double tq = [self deckPos:A];
                    check([NSString stringWithFormat:@"cambiar a loop de 1/4 sin saltar (%.0f–%.0f, cabezal %.0f)", A->loopA, A->loopB, tq], A->loopBeats == .25 && A->loopA >= la - 1 && tq >= A->loopA - 30 && tq <= A->loopB + 30);
                    // Teclas de DJ Caster (q = loop 1/4 de A: ya activo → sale) con la ventana de DJ Caster.
                    NSEvent *(^key)(NSString *, unsigned short, NSEventType) = ^NSEvent *(NSString *c, unsigned short code, NSEventType ty) {
                        return [NSEvent keyEventWithType:ty location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:self.window.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:code]; };
                    [self selectDeck:0 focus:NO];
                    BOOL took = [self djKeyEvent:key(@"k", 40, NSEventTypeKeyDown)];
                    check(@"tecla K (plato elegido A) sale del loop", took && A->loopBeats == 0);
                    check(@"la mesa de vídeo deja pasar las teclas de DJ Caster", [BCSoundboard isDJCasterWindow:self.window]);
                    // MIDI: nota 40 = hot cue 2 de A.
                    [self djMap][@"midi"][@"notes"][@"A · Hot cue 2"] = @40;
                    self->_djMidi.note(40, YES);
                    check(@"nota MIDI 40 → hot cue 2 de A", [[self songMarks:A][@"hot"][1] isKindOfClass:NSNumber.class]);
                    // CUE: sonando → vuelve al CUE y para. Parado → fija el CUE y suena mientras se mantiene.
                    [self cueDown:A mods:0];
                    after(.2, ^{
                        check(@"CUE sonando: para", A->paused);
                        [self deck:A seekTo:3000];
                        [self cueDown:A mods:0];
                        double cue = [[self songMarks:A][@"cue"] doubleValue];
                        after(.6, ^{
                            double t3 = [self deckPos:A];
                            check([NSString stringWithFormat:@"CUE mantenido suena desde el CUE (%.0f → %.0f ms)", cue, t3], fabs(cue - 3000) <= 41 && t3 > cue + 300 && !A->paused);
                            [self cueUp:A];
                            after(.25, ^{
                                double t4 = [self deckPos:A];
                                check([NSString stringWithFormat:@"soltar CUE vuelve al CUE y para (%.0f ms)", t4], A->paused && fabs(t4 - cue) < 60);
                                [self hotCue:A index:2 mods:0];   // para la captura: tres hot cues y un loop
                                [self deckPlay:A->playBtn];
                                after(.4, ^{ [self deck:A loopBeats:4]; [self hotCue:A index:3 mods:0];
                                    after(.6, ^{ [self djNewTest:outDir ok:ok log:log]; }); });
                            });
                        });
                    });
                });
            });
        });
    });
}
// Cuarta parte (0.5.76): Tab elige lista, pitch bend momentáneo, máster de DJ Caster, PFL por lista y botonera oculta.
- (void)djNewTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    NSEvent *(^key)(NSString *, unsigned short, NSEventType) = ^NSEvent *(NSString *c, unsigned short code, NSEventType ty) {
        return [NSEvent keyEventWithType:ty location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:self.window.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:code]; };
    [self loopOff:A];
    [self djKeyEvent:key(@"\t", 48, NSEventTypeKeyDown)]; BOOL toB = _selDeck == 1;
    [self djKeyEvent:key(@"\t", 48, NSEventTypeKeyDown)];
    check(@"Tab elige la lista B y vuelve a la A", toB && _selDeck == 0);
    [self setDeck:A pitch:2 quiet:YES];
    // Las flechas de un evento sintético no se traducen (sin teclado real): se comprueba el mapeo y se lanza la acción.
    check(@"← → y ↑ ↓ mapeadas a la lista elegida", [_keyIndex[@"derecha"] isEqual:@"Elegida · Bend +"] && [_keyIndex[@"izquierda"] isEqual:@"Elegida · Bend −"] && [_keyIndex[@"abajo"] isEqual:@"Elegida · Bajar en la lista"]);
    BCSBPlayer *m = A->music[A->active];
    [self djAction:@"Elegida · Bend +" down:YES mods:0 value:-1];
    check([NSString stringWithFormat:@"→ pitch bend: sube al pulsar (%.1f %%, velocidad %.3f)", 2 + A->bend, m ? m->rate : 0], A->bend > 1 && m && fabs(m->rate - (1 + (2 + A->bend) / 100)) < .001);
    double peak = _djRawPeak > 0 ? 20 * log10(_djRawPeak) : -96;   // la prueba suena en silencio: se mira el nivel antes del volumen
    after(1.2, ^{
        double held = A->bend;
        check([NSString stringWithFormat:@"manteniendo, el bend sigue subiendo (%.1f %%)", held], held > kBendStart + 1);
        [self djAction:@"Elegida · Bend +" down:NO mods:0 value:-1];
        BCSBPlayer *m2 = A->music[A->active];
        check([NSString stringWithFormat:@"al soltar vuelve al pitch de antes (%.1f %%)", [[self plist:0][@"pitch"] doubleValue]], A->bend == 0 && A->bendDir == 0 && [[self plist:0][@"pitch"] doubleValue] == 2 && m2 && fabs(m2->rate - 1.02) < .001);
        check([NSString stringWithFormat:@"el canal DJ Caster mide la salida (%.1f dB)", peak], peak > -40);
        self.masterDb = -60;
        after(.2, ^{
            BCSBPlayer *m3 = A->music[A->active];
            check(@"máster de DJ Caster a −∞ silencia la lista", m3 && m3->gain == 0);
            self.masterDb = 0; [self setDeck:A pitch:0 quiet:YES];
            A->pflVol.doubleValue = -12; [self deckPflVol:A->pflVol];
            [A->list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            NSButton *tg = [NSButton new]; tg.tag = 0; [self deckCue:tg];
            after(.4, ^{
                BCSBPlayer *c = self->_cuePlayers[@"listaA"]; double want = sbLin([self.routing[@"cue"][@"vol"] doubleValue]) * sbLin(-12);
                check([NSString stringWithFormat:@"PFL de la lista A con su propio volumen (%.3f)", c ? c->gain : -1], c && fabs(c->gain - want) < .01);
                [self fadeOut:c ms:100]; A->pflVol.doubleValue = 0; [self deckPflVol:A->pflVol];
                [self togglePads:nil];
                NSRect fa = A->card.frame, fb = self->_decks[1]->card.frame;
                check([NSString stringWithFormat:@"sin botonera, A y B a todo lo ancho (%.0f px cada una)", fa.size.width], self->_gridScroll.hidden && fa.size.width > 500 && NSMinX(fb) > NSMaxX(fa) && fa.size.height > 300);
                if (outDir) {
                    NSView *cv = self.window.contentView; [cv displayIfNeeded]; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
                    [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"sin-botonera.png"] atomically:YES];
                }
                [self togglePads:nil];
                check(@"la botonera vuelve", !self->_gridScroll.hidden && NSMaxX(A->card.frame) > self.window.contentView.bounds.size.width - 30);
                [self djProTest:outDir ok:ok log:log];
            });
        });
    });
}
// Quinta parte (0.5.77): como una cabina. Cargar sin sonar, STOP al CUE, 🎧 PFL del plato, fin sin AUTOMIX, crossfader, ⏭ carga.
- (void)djProTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0], *B = _decks[1]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    [self plist:0][@"automix"] = @NO; [self plist:1][@"automix"] = @NO;
    [self setDeck:B pitch:0 quiet:YES];
    if (![self deckCurrent:B]) [self deck:B playIndex:0 crossfade:NO];
    after(.5, ^{
        BOOL refused = YES; NSInteger before = B->index; [self deck:B load:0]; refused = B->paused == NO && B->index == before;
        check(@"no deja cargar encima de un plato que suena (sin AUTOMIX)", refused);
        NSPasteboard *dpb = [NSPasteboard pasteboardWithUniqueName]; [dpb clearContents]; [dpb writeObjects:@[[NSURL fileURLWithPath:[self filesOf:1].firstObject]]];
        BOOL dropRefused = ![self deck:B dropped:dpb] && !B->paused;
        check(@"arrastrar una canción del Finder a un plato que suena: no la carga", dropRefused);
        [self deckStopNow:B];
        after(.5, ^{
            BCSBPlayer *p = [self deckCurrent:B]; double t1 = [self deckPos:B];
            check([NSString stringWithFormat:BCTr(@"STOP: para, vuelve al CUE y la canción sigue cargada (%.0f ms)"), t1], p && B->paused && obs_source_media_get_state(p->src) == OBS_MEDIA_STATE_PAUSED);
            BOOL dropped = [self deck:B dropped:dpb];   // parado: arrastrar desde el Finder la carga (como «cargar»)
            check(@"arrastrar una canción del Finder al plato parado la carga", dropped);
            after(.9, ^{
                BCSBPlayer *q = [self deckCurrent:B]; double l1 = [self deckPos:B], sp = q ? [self startPointFor:B file:q->file] : -1;
                after(.4, ^{
                    double l2 = [self deckPos:B];
                    check([NSString stringWithFormat:@"cargar: queda parada en su punto sin sonar (%.0f → %.0f ms, punto %.0f)", l1, l2, sp], q && B->paused && !q->park && fabs(l2 - l1) < 5 && fabs(l1 - sp) < 400);
                    [self plist:1][@"volume"] = @(-60); [self updateDeckUI:B];
                    [self setDeck:B pfl:YES];
                    [self deckPlay:B->playBtn];
                    after(.7, ^{
                        BCSBPlayer *r = [self deckCurrent:B];
                        uint64_t fr = r && r->pflFeed ? BCSBFeedFramesPlayed(r->pflFeed) : 0;
                        check([NSString stringWithFormat:@"🎧 PFL del plato B con su fader abajo: suena en la escucha (%llu muestras) y no al aire", fr], r && r->pflFeed && fr > 0 && [self xfGain:1] * sbLin(-60) == 0 && !B->paused);
                        // Fin de la canción sin AUTOMIX: se para y queda cargada.
                        double pos = [self deckPos:B]; NSMutableDictionary *mk = [self marksOf:1 file:r ? r->file : nil]; mk[@"out"] = @(round(pos + 600)); [self applyMarks:B file:r->file];
                        after(1.8, ^{
                            BCSBPlayer *s2 = [self deckCurrent:B];
                            check([NSString stringWithFormat:BCTr(@"sin AUTOMIX, al acabar se para y queda cargada (canción %ld)"), (long)B->index], s2 && B->paused && B->index == 0);
                            [mk removeObjectForKey:@"out"]; [self applyMarks:B file:s2 ? s2->file : r->file];
                            self->_data[@"xf"] = @0; BOOL left = [self xfGain:0] == 1 && [self xfGain:1] == 0; self->_data[@"xf"] = @.5;
                            check(@"crossfader: a un lado solo suena ese plato, en el centro los dos", left && [self xfGain:0] == 1 && [self xfGain:1] == 1);
                            [self setDeck:B pfl:NO]; [self plist:1][@"volume"] = @0; [self updateDeckUI:B];
                            [self deckStopNow:A];
                            after(.4, ^{
                                NSInteger i0 = A->index; BOOL last = i0 + 1 >= (NSInteger)[self filesOf:0].count; if (last) [self deckPrev:A->playBtn]; else [self deckNext:A->playBtn];
                                after(.9, ^{
                                    check([NSString stringWithFormat:BCTr(@"⏮ ⏭ con el plato parado cargan otra canción sin sonar (%ld → %ld)"), (long)i0, (long)A->index], A->index != i0 && A->paused && [self deckCurrent:A]);
                                    // ← → con el plato parado: mueven la pausa (un toque 50 ms; mantenido, cada vez más deprisa) y sigue parado.
                                    [self selectDeck:0 focus:NO];
                                    double n0 = [self deckPos:A];
                                    // Como llega una flecha física: carácter de control 0x1D y código 124, con las marcas de tecla de función.
                                    NSEvent *(^arrow)(BOOL, BOOL, BOOL) = ^NSEvent *(BOOL right, BOOL down, BOOL shift) {
                                        NSString *ch = [NSString stringWithFormat:@"%C", (unichar)(right ? 0x1D : 0x1C)];
                                        return [NSEvent keyEventWithType:down ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint
                                                           modifierFlags:NSEventModifierFlagFunction | NSEventModifierFlagNumericPad | (shift ? NSEventModifierFlagShift : 0)
                                                               timestamp:0 windowNumber:self.window.windowNumber context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:right ? 124 : 123]; };
                                    BOOL tookR = [self djKeyEvent:arrow(YES, YES, NO)]; [self djKeyEvent:arrow(YES, NO, NO)];
                                    check([NSString stringWithFormat:BCTr(@"una flecha física (→, código 124) llega a DJ Caster como [%@] (la traducción general daba [%@])"), sbKeyShortcut(arrow(YES, YES, NO)), [BCEventShortcut(arrow(YES, YES, NO)) dataUsingEncoding:NSUTF8StringEncoding]], tookR);
                                    double n1 = A->nudgePos;
                                    check([NSString stringWithFormat:@"→ parado: un toque adelanta la pausa 5 ms (%.1f → %.1f)", n0, n1], fabs(n1 - n0 - 5) < .5 && A->paused && A->bend == 0);
                                    [self djKeyEvent:arrow(NO, YES, YES)]; [self djKeyEvent:arrow(NO, NO, YES)];
                                    check([NSString stringWithFormat:@"⇧← parado: paso fino de 1 ms (%.1f)", A->nudgePos], fabs(A->nudgePos - (n1 - 1)) < .5);
                                    double h0 = A->nudgePos; [self djAction:@"Elegida · Bend +" down:YES mods:0 value:-1];
                                    after(1.3, ^{
                                        [self djAction:@"Elegida · Bend +" down:NO mods:0 value:-1];
                                        after(.4, ^{
                                            double h1 = A->nudgePos, real = [self deckPos:A]; BCSBPlayer *ap = [self deckCurrent:A];
                                            check([NSString stringWithFormat:BCTr(@"→ mantenido parado: avanza cada vez más (%.0f → %.0f ms) y el plato sigue en pausa en ese punto (%.0f)"), h0, h1, real],
                                                  h1 - h0 > 400 && A->paused && ap && obs_source_media_get_state(ap->src) == OBS_MEDIA_STATE_PAUSED && fabs(real - h1) < 120);
                                            // Parado justo en el CUE: el CUE se mueve con él.
                                            NSMutableDictionary *mk = [self marksOf:0 file:ap->file]; mk[@"cue"] = @(round(h1));
                                            [self djAction:@"Elegida · Bend −" down:YES mods:0 value:-1]; [self djAction:@"Elegida · Bend −" down:NO mods:0 value:-1];
                                            check([NSString stringWithFormat:BCTr(@"← parado en el CUE: el CUE se mueve con él (%.0f → %@)"), h1, mk[@"cue"]], fabs([mk[@"cue"] doubleValue] - (round(h1) - 5)) < .6);
                                            [mk removeObjectForKey:@"cue"]; [self save];
                                            // Teclado nuevo: mismas teclas para el plato elegido; «Vol. botones» no toca los platos.
                                            check(@"teclado: espacio = PLAY, H = CUE, Ñ = STOP, A/S/D = pitch del plato elegido",
                                                  [self->_keyIndex[@"espacio"] isEqual:@"Elegida · PLAY / PAUSA"] && [self->_keyIndex[@"h"] isEqual:@"Elegida · CUE"] && [self->_keyIndex[@"ñ"] isEqual:@"Elegida · STOP"]
                                                  && [self->_keyIndex[@"s"] isEqual:@"Elegida · Pitch +"] && !self->_keyIndex[@"g"]);
                                            [self selectDeck:1 focus:NO];
                                            double pa = [[self plist:0][@"pitch"] doubleValue], pb = [[self plist:1][@"pitch"] doubleValue];
                                            NSEvent *sk = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:self.window.windowNumber context:nil characters:@"s" charactersIgnoringModifiers:@"s" isARepeat:NO keyCode:1];
                                            [self djKeyEvent:sk];
                                            check([NSString stringWithFormat:@"S con B elegido sube solo el pitch de B y se queda (%.1f → %.1f; A sigue en %.1f)", pb, [[self plist:1][@"pitch"] doubleValue], [[self plist:0][@"pitch"] doubleValue]],
                                                  [[self plist:1][@"pitch"] doubleValue] > pb && [[self plist:0][@"pitch"] doubleValue] == pa);
                                            [self setDeck:B pitch:0 quiet:YES]; [self selectDeck:0 focus:NO];
                                            NSString *s2 = [[self filesOf:1] firstObject]; double bb = [[self bpmInfo:s2][@"bpm"] doubleValue];
                                            check([NSString stringWithFormat:BCTr(@"tempo sin redondear: canción de 126 BPM analizada a %.3f"), bb], fabs(bb - 126) < .02);
                                            BCSBPlayer *apg = [self deckCurrent:A];
                                            check([NSString stringWithFormat:@"«Vol. botones» abajo del todo no baja los platos (ganancia de A %.2f)", apg ? apg->deckGain : -1], [self->_data[@"master"] doubleValue] <= -60 && apg && apg->deckGain > .5);
                                    if (outDir) {
                                        NSView *cv = self.window.contentView; [cv displayIfNeeded]; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
                                        [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                                        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"cabina.png"] atomically:YES];
                                    }
                                    [self crateTest:outDir ok:ok log:log];
                                        });
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    });
}
// Sexta parte: listas con nombre (cajones), carpetas enteras y onda bloqueada mientras el plato suena.
- (void)crateTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0], *B = _decks[1]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    // Carpeta con subcarpeta y un archivo que no es audio.
    NSString *song = [[self filesOf:0] firstObject];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bc-cajon-salsa"]; [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:[dir stringByAppendingPathComponent:@"Sub"] withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *n in @[@"02 Dos.wav", @"10 Diez.wav", @"Sub/01 Uno.wav"]) [NSFileManager.defaultManager copyItemAtPath:song toPath:[dir stringByAppendingPathComponent:n] error:nil];
    [@"nota" writeToFile:[dir stringByAppendingPathComponent:@"leeme.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [self setDeck:A pitch:0 quiet:YES];
    if (![self deckCurrent:A]) [self deck:A playIndex:0 crossfade:NO]; else if (A->paused) [self deckPlay:A->playBtn];   // A tiene que estar sonando
    NSInteger nA = [self filesOf:0].count, before = self.crates.count; NSString *aName = [self plist:0][@"name"];
    after(.6, ^{
        BCSBPlayer *pa = [self deckCurrent:A]; double pos0 = [self deckPos:A];
        [self.crates addObject:[@{@"name": @"Salsa", @"files": [NSMutableArray array], @"marks": [NSMutableDictionary dictionary]} mutableCopy]];
        [self showCrate:self.crates.count - 1 onDeck:A];
        check(@"lista nueva «Salsa» en el plato A", self.crates.count == before + 1 && [[self plist:0][@"name"] isEqual:@"Salsa"] && [self filesOf:0].count == 0);
        check([NSString stringWithFormat:@"cambiar de lista no corta lo que suena en A (sonando %d, en pausa %d)", pa != nil, A->paused], [self deckCurrent:A] == pa && pa && !A->paused);
        [self addFiles:@[dir] toDeck:A at:-1];
        NSArray *f = [self filesOf:0];
        check([NSString stringWithFormat:@"carpeta entera: %lu canciones, orden %@", (unsigned long)f.count, [[f valueForKey:@"lastPathComponent"] componentsJoinedByString:@", "]],
              f.count == 3 && [[f[0] lastPathComponent] isEqual:@"02 Dos.wav"] && [[f[1] lastPathComponent] isEqual:@"10 Diez.wav"] && [[f[2] lastPathComponent] isEqual:@"01 Uno.wav"]);
        check(@"el desplegable del plato A muestra «Salsa · 3»", [A->cratePop.titleOfSelectedItem hasPrefix:@"Salsa"] && [A->cratePop.titleOfSelectedItem hasSuffix:@"3"]);
        check(@"el plato B no cambia de lista", ![[self plist:1][@"name"] isEqual:@"Salsa"]);
        [self showCrate:0 onDeck:A];
        check([NSString stringWithFormat:@"volver a «%@»: sus %ld canciones y la que suena marcada", aName, (long)nA], [self filesOf:0].count == (NSUInteger)nA && A->index == 0);
        // Mismo cajón en los dos platos: comparten canciones.
        [self showCrate:self.crates.count - 1 onDeck:B];
        [self showCrate:self.crates.count - 1 onDeck:A];
        check(@"la misma lista en A y B comparte canciones", [self filesOf:0] == [self filesOf:1]);
        [self showCrate:0 onDeck:A]; [self showCrate:1 onDeck:B];
        // Onda: con A sonando, un clic en la vista completa NO salta; con ⌥ sí.
        BCSBDeckView *v = A->view; [v.window displayIfNeeded];
        double posBefore = [self deckPos:A];
        NSRect o = [v overRect]; NSPoint inV = NSMakePoint(NSMinX(o) + o.size.width * .8, NSMidY(o));
        NSPoint inW = [v convertPoint:inV toView:nil];
        NSEvent *(^ev)(NSEventType, NSEventModifierFlags) = ^NSEvent *(NSEventType t, NSEventModifierFlags m) {
            return [NSEvent mouseEventWithType:t location:inW modifierFlags:m timestamp:0 windowNumber:v.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
        [v mouseDown:ev(NSEventTypeLeftMouseDown, 0)]; [v mouseUp:ev(NSEventTypeLeftMouseUp, 0)];
        after(.4, ^{
            double posAfter = [self deckPos:A], target = v.durationMs * .8;
            check([NSString stringWithFormat:@"onda bloqueada con A sonando: clic al 80 %% no salta (%.0f → %.0f ms)", posBefore, posAfter], v.onAir && fabs(posAfter - target) > 3000 && posAfter >= posBefore);
            check(@"aviso de onda bloqueada", [self->_status.stringValue containsString:@"bloqueada"]);
            [v mouseDown:ev(NSEventTypeLeftMouseDown, NSEventModifierFlagOption)]; [v mouseUp:ev(NSEventTypeLeftMouseUp, NSEventModifierFlagOption)];
            after(.5, ^{
                double p2 = [self deckPos:A];
                check([NSString stringWithFormat:BCTr(@"⌥clic sí salta (%.0f ms, objetivo %.0f)"), p2, target], fabs(p2 - target) < 1500);
                [self deckPlay:A->playBtn];   // pausa
                after(.4, ^{
                    [v mouseDown:ev(NSEventTypeLeftMouseDown, 0)]; [v mouseUp:ev(NSEventTypeLeftMouseUp, 0)];
                    after(.4, ^{
                        double p3 = [self deckPos:A];
                        check([NSString stringWithFormat:@"en pausa el clic elige el punto como antes (%.0f ms)", p3], !v.onAir && fabs(p3 - target) < 1500);
                        // Borrar la lista de prueba.
                        [self.crates removeLastObject]; [self save]; [self updateMusicUI];
                        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
                        if (outDir) {
                            NSView *cv = self.window.contentView; [cv displayIfNeeded]; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
                            [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"listas.png"] atomically:YES];
                        }
                        [self searchFavEqTest:outDir ok:ok log:log];
                    });
                });
            });
        });
    });
}
// Séptima parte: buscador, favoritos (y «solo favoritos» con AUTOMIX) y ecualizador del plato.
- (void)searchFavEqTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    NSArray *files = [self filesOf:0]; NSInteger n = files.count;
    // Buscador: la segunda canción por su nombre, sin mayúsculas ni acentos.
    NSString *name2 = [files[1] lastPathComponent].stringByDeletingPathExtension;
    A->search.stringValue = name2.uppercaseString; [self deckSearch:A->search];
    check([NSString stringWithFormat:@"buscar «%@» deja %ld fila(s) y es la 2.ª", name2.uppercaseString, (long)A->list.numberOfRows], A->list.numberOfRows >= 1 && [self fileIndex:A row:0] == 1);
    [A->list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    check(@"con filtro, la fila elegida apunta a la canción correcta", [[self deckShownFile:A] isEqual:files[1]] || [self deckCurrent:A]);
    A->search.stringValue = @"zzzz-no-existe"; [self deckSearch:A->search];
    check(@"buscar algo que no está: lista vacía", A->list.numberOfRows == 0);
    A->search.stringValue = @""; [self deckSearch:A->search];
    check(@"borrar la búsqueda: vuelven todas", A->list.numberOfRows == n);
    // Favoritos.
    NSButton *fb = [NSButton new]; fb.tag = 0 * 100000 + (n - 1); [self toggleFav:fb];
    check(@"☆ marca la última como favorita de esta lista", [[self favsOf:0] containsObject:files[n - 1]]);
    [self deckFavOnly:A->favBtn];
    check([NSString stringWithFormat:@"«★ FAVORITOS» deja solo esa (%ld fila)", (long)A->list.numberOfRows], A->list.numberOfRows == 1 && [self fileIndex:A row:0] == n - 1);
    check(@"siguiente con «solo favoritos»: no sale de los favoritos", [self stepFrom:A by:1] >= n);
    [self deckFavOnly:A->favBtn]; [self toggleFav:fb];
    check(@"quitar favorito y volver a ver todas", ![[self favsOf:0] containsObject:files[n - 1]] && A->list.numberOfRows == n);
    // Ecualizador: con A sonando, quitar las tres bandas baja el nivel; ⌥… y «0» lo devuelven.
    [self setDeck:A pitch:0 quiet:YES];
    if (![self deckCurrent:A]) [self deck:A playIndex:0 crossfade:NO]; else if (A->paused) [self deckPlay:A->playBtn];
    [self deck:A seekTo:500];   // desde el principio: la canción de prueba es corta
    __block double lvl0 = -96, lvl1 = -96, lvl2 = -96;
    after(1.4, ^{
        lvl0 = self->_deckDb[0];
        for (NSInteger b = 0; b < 3; b++) [self deckEqKill:A->eqKill[b]];
        [self deck:A seekTo:500];   // mismo tramo de la canción para comparar
        BCSBPlayer *p = [self deckCurrent:A];
        check(@"KILL de las tres bandas pone el filtro EQ en el plato", p && p->eq);
        after(1.4, ^{
            lvl1 = self->_deckDb[0];
            check([NSString stringWithFormat:@"EQ: sin agudos, medios ni graves el plato baja (%.1f → %.1f dB)", lvl0, lvl1], lvl0 > -40 && lvl1 < lvl0 - 10);
            NSButton *z = [NSButton new]; z.tag = 0; [self deckEqReset:z]; [self deck:A seekTo:500];
            after(1.4, ^{
                lvl2 = self->_deckDb[0];
                check([NSString stringWithFormat:BCTr(@"«0» devuelve el EQ plano (%.1f dB, posición %.0f ms)"), lvl2, [self deckPos:A]], fabs(lvl2 - lvl0) < 4 && ![[self plist:0][@"eqLk"] boolValue]);
                A->eqSl[2].doubleValue = -8; [self deckEq:A->eqSl[2]];
                check(@"graves a −8 dB se guardan en el plato", fabs([[self plist:0][@"eqL"] doubleValue] + 8) < .01);
                [self deckEqReset:z];
                [self fxTest:outDir ok:ok log:log ref:lvl0];
            });
        });
    });
}
// Octava parte: efectos del plato. El nivel se mide en el mismo tramo de la canción y en estable:
// varias muestras tras el salto, quedándose con la más baja (el medidor guarda picos y el salto da un clic).
- (void)measureDeck:(BCSBDeck *)D then:(void (^)(double))done {
    [self deck:D seekTo:500];
    __block double lo = 0;
    for (int k = 0; k < 6; k++)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1.0 + k * 0.15) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            lo = k == 0 ? self->_deckDb[D->idx] : MIN(lo, self->_deckDb[D->idx]);
            if (k == 5) done(lo);
        });
}
- (void)fxTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log ref:(double)ref0 {
    BCSBDeck *A = _decks[0]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    [self measureDeck:A then:^(double ref) {
        A->fxFilter.doubleValue = 1; [self deckFxFilter:A->fxFilter];
        check(@"FILTRO crea el efecto en el plato", [self deckCurrent:A] && [self deckCurrent:A]->djfx);
        [self measureDeck:A then:^(double hp) {
            check([NSString stringWithFormat:@"FILTRO a la derecha quita graves: baja el nivel (%.1f → %.1f dB)", ref, hp], hp < ref - 6);
            A->fxFilter.doubleValue = 0.03; [self deckFxFilter:A->fxFilter];
            check(@"FILTRO cerca del centro se queda abierto", A->fxFilterV == 0);
            A->fxAmt.doubleValue = 1; [self deckFxAmt:A->fxAmt];
            [self deckFxKey:A->fxKey[0]];
            [self measureDeck:A then:^(double e0) {
                check([NSString stringWithFormat:@"ECO a tope sin pasarse (%.1f dB; limpio %.1f)", e0, ref], isfinite(e0) && fabs(e0 - ref) < 6);
                [self deckFxKey:A->fxKey[0]]; [self deckFxKey:A->fxKey[1]];
                [self measureDeck:A then:^(double e1) {
                    check([NSString stringWithFormat:@"FLANGER a tope sin pasarse (%.1f dB; limpio %.1f)", e1, ref], isfinite(e1) && fabs(e1 - ref) < 6);
                    [self deckFxKey:A->fxKey[1]]; [self deckFxKey:A->fxKey[2]];
                    [self measureDeck:A then:^(double e2) {
                        check([NSString stringWithFormat:@"REVERB a tope sin pasarse (%.1f dB; limpio %.1f)", e2, ref], isfinite(e2) && fabs(e2 - ref) < 6);
                        [self deckFxKey:A->fxKey[2]];
                        A->fxAmt.doubleValue = .5; [self deckFxAmt:A->fxAmt];
                        check(@"apagar los efectos: teclas apagadas", !A->fxOn[0] && !A->fxOn[1] && !A->fxOn[2]);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{   // las colas se apagan solas
                            [self measureDeck:A then:^(double back) {
                                check([NSString stringWithFormat:@"sin efectos vuelve el sonido limpio (%.1f dB)", back], fabs(back - ref) < 3);
                                [self djSyncTest:outDir ok:ok log:log];
                            }];
                        });
                    }];
                }];
            }];
        }];
    }];
}
// SYNC (0.5.93): manda el plato al aire, el otro lo sigue enganchado aunque cambie el tempo; arrastre entre listas distintas.
- (void)djSyncTest:(NSString *)outDir ok:(BOOL)ok0 log:(NSMutableArray *)log {
    BCSBDeck *A = _decks[0], *B = _decks[1]; __block BOOL ok = ok0;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    void (^after)(double, dispatch_block_t) = ^(double sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
    double (^phaseMs)(void) = ^double { double d, TS, TM, cS; if (![self syncPhase:B master:A k:B->syncK ?: 1 d:&d periodS:&TS periodM:&TM coord:&cS]) return 999; return d * TS / [self deckRate:1]; };
    [self plist:0][@"automix"] = @NO; [self plist:1][@"automix"] = @NO;
    [self setDeck:A pitch:0 quiet:YES]; [self setDeck:B pitch:0 quiet:YES];
    [self selectDeck:1 focus:NO];   // B elegido desde el principio (con su 🎧 PFL encendido y ya medido, como al pinchar)
    [self deckStopNow:A]; [self deckStopNow:B];
    NSMutableDictionary *mA = [self marksOf:0 file:[self filesOf:0].firstObject]; id outA = mA[@"out"]; [mA removeObjectForKey:@"out"];   // sin salida: A suena el rato entero
    [self deck:A playIndex:0 crossfade:NO]; [self deck:B playIndex:0 crossfade:NO];
    _xfSlider.doubleValue = 0; [self xfMoved:_xfSlider];   // crossfader a A: A al aire, B solo en cascos
    after(1.2, ^{
        [self deck:A seekTo:1600]; [self deck:B seekTo:3300];   // la canción de prueba A dura 12 s
        after(.8, ^{
            check([NSString stringWithFormat:BCTr(@"al aire: A sí, B no (crossfader a A)")], [self deckPublic:A] && ![self deckPublic:B]);
            [self selectDeck:1 focus:NO]; BOOL sy = [self syncDeck:A quiet:YES];   // B elegido: aunque se pulse SYNC de A, solo se mueve B
            check([NSString stringWithFormat:@"SYNC pulsado en A (al aire): A no cambia (%.2f %%) y B se iguala (%.2f %%, %.1f BPM)", [[self plist:0][@"pitch"] doubleValue], [[self plist:1][@"pitch"] doubleValue], [self deckEffBpm:B]],
                  sy && [[self plist:0][@"pitch"] doubleValue] == 0 && !A->syncLock && fabs([self deckEffBpm:B] - [self deckEffBpm:A]) < .3);
            check(@"SYNC de un toque: no se queda enganchado", !B->syncLock);
            after(1.5, ^{
                double e1 = phaseMs();
                check([NSString stringWithFormat:@"golpes de B sobre los de A, como se oyen (desfase %.1f ms)", e1], fabs(e1) < 8);
                double rb0 = [self deckRate:1];
                [self setDeck:A pitch:3 quiet:YES];   // A cambia de tempo: B NO se toca sola (manda el DJ)
                after(1.5, ^{
                    check([NSString stringWithFormat:@"A acelera: B no se mueve sola (velocidad %.4f → %.4f)", rb0, [self deckRate:1]], fabs([self deckRate:1] - rb0) < 1e-6 && [self deckCurrent:B] && !B->paused);
                    [self setDeck:A pitch:0 quiet:YES];
                    // Ahora B al aire y A en cascos: SYNC en B → manda B, se ajusta A.
                    self->_xfSlider.doubleValue = 1; [self xfMoved:self->_xfSlider];
                    after(.3, ^{
                                double pBb = [[self plist:1][@"pitch"] doubleValue];
                                [self selectDeck:0 focus:NO]; [self syncDeck:B quiet:YES];   // A elegido: solo se mueve A
                                check([NSString stringWithFormat:@"con B al aire, SYNC en B ajusta A (B sigue en %.2f %%, A %.2f %%)", [[self plist:1][@"pitch"] doubleValue], [[self plist:0][@"pitch"] doubleValue]], [[self plist:1][@"pitch"] doubleValue] == pBb && fabs([self deckEffBpm:A] - [self deckEffBpm:B]) < .3 && !A->syncLock);
                                // Arrastre entre carpetas distintas: canción de la lista A (su carpeta) al plato B, sin copiarla a la de B.
                                [self deckStopNow:B];
                                after(.4, ^{
                                    [self setDeck:B pitch:5.5 quiet:YES];   // pitch heredado de la canción anterior
                                    NSUInteger nB = [self filesOf:1].count; NSString *fa = [self filesOf:0].firstObject;
                                    BOOL other = ![[self filesOf:1] containsObject:fa];
                                    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName]; [pb clearContents];
                                    NSPasteboardItem *it = [NSPasteboardItem new]; [it setString:@"0:0" forType:@"bc.sb.row"]; [pb writeObjects:@[it]];
                                    BOOL dr = [self deck:B dropped:pb];
                                    after(.8, ^{
                                        BCSBPlayer *q = [self deckCurrent:B];
                                        check([NSString stringWithFormat:BCTr(@"arrastrar de la lista A (otra carpeta: %@) al plato B la carga sin añadirla a la de B (%lu → %lu canciones)"), other ? @"sí" : @"no", (unsigned long)nB, (unsigned long)[self filesOf:1].count],
                                              dr && q && [q->file isEqual:fa] && B->paused && [self filesOf:1].count == nB && B->index == (other ? -1 : B->index));
                                        check([NSString stringWithFormat:BCTr(@"al cargar otra canción el pitch vuelve al centro (%.2f %%, velocidad %.4f)"), [[self plist:1][@"pitch"] doubleValue], q ? q->rate : -1], [[self plist:1][@"pitch"] doubleValue] == 0 && q && fabs(q->rate - 1) < 1e-6 && B->pitch.doubleValue == 0);
                                        check(@"la canción de otra carpeta usa sus propias marcas", [self marksOf:1 file:fa] == [self marksOf:0 file:fa] || !other);
                                        [self deckStopNow:A]; [self deckStopNow:B];
                                        // Navegador: búsqueda general en todas las listas y arrastre al plato.
                                        [self toggleBrowser:nil];
                                        self->_browser.mode.selectedSegment = 0; self->_browser.search.stringValue = @"cancion2"; [self->_browser refresh];
                                        NSUInteger hits = self->_browser.rows.count; NSString *hp = hits ? self->_browser.rows.firstObject[@"path"] : nil;
                                        check([NSString stringWithFormat:@"🔎 navegador: busca en todas las listas («cancion2»: %lu resultado; en la lista %@)", (unsigned long)hits, hits ? self->_browser.rows.firstObject[@"where"] : @"—"], hits >= 1 && [hp.lastPathComponent isEqual:@"cancion2.wav"] && !self->_browser.hidden && self->_gridScroll.hidden);
                                        NSPasteboard *bp = [NSPasteboard pasteboardWithUniqueName]; [bp clearContents];
                                        id<NSPasteboardWriting> w = [self->_browser tableView:self->_browser.table pasteboardWriterForRow:0]; [bp writeObjects:@[w]];
                                        NSUInteger nA = [self filesOf:0].count;
                                        BOOL bd = [self deck:A dropped:bp];
                                        after(.8, ^{
                                            BCSBPlayer *qa = [self deckCurrent:A];
                                            check([NSString stringWithFormat:@"arrastrar del navegador al plato A: carga «%@» sin tocar la lista A (%lu canciones)", qa ? qa->file.lastPathComponent : @"—", (unsigned long)[self filesOf:0].count], bd && qa && [qa->file isEqual:hp] && [self filesOf:0].count == nA);
                                            NSView *cv = self.window.contentView; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds]; [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                                            if (outDir) [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"navegador.png"] atomically:YES];
                                            [self toggleBrowser:nil];
                                            check(@"otro clic vuelve a la botonera", self->_browser.hidden && !self->_gridScroll.hidden);
                                            [self deckStopNow:A];
                                            self->_xfSlider.doubleValue = .5; [self xfMoved:self->_xfSlider];
                                            if (outA) mA[@"out"] = outA;
                                            [self finishDJTest:outDir ok:ok log:log];
                                        });
                                    });
                                });
                    });
                });
            });
        });
    });
}
- (void)finishDJTest:(NSString *)outDir ok:(BOOL)ok log:(NSArray *)log {
    if (outDir) {
        NSView *cv = self.window.contentView; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
        [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"modulo-dj.png"] atomically:YES];
    }
    if (outDir) {
        [self openMap:nil]; NSView *mv = _mapWin.window.contentView; [mv displayIfNeeded];
        NSBitmapImageRep *r2 = [mv bitmapImageRepForCachingDisplayInRect:mv.bounds]; [mv cacheDisplayInRect:mv.bounds toBitmapImageRep:r2];
        [[r2 representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"mapeo.png"] atomically:YES];
        [_mapWin close];
    }
    [self setDeck:_decks[1] pitch:0]; [self stopAll]; _data[@"master"] = @0; [self save];
    NSLog(@"[botonera-dj] %@ · %@", ok ? @"TODO OK" : @"FALLO", [log componentsJoinedByString:@" · "]);
}
// Segunda parte (con BC_DEBUG_BOARD_OUT): las dos listas sonando en el módulo de onda, saltos, entrada/salida y velocidad.
- (void)djSelfTest:(NSString *)outDir {
    BCSBDeck *A = _decks[0], *B = _decks[1];
    NSString *song = [[self filesOf:0] firstObject], *song2 = [[self filesOf:1] firstObject];
    NSMutableArray *log = [NSMutableArray array]; __block BOOL ok = YES;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    NSMutableDictionary *m = [self marksOf:0 file:song]; m[@"in"] = @1500; m[@"out"] = @10500;
    _data[@"master"] = @(-60);   // en silencio
    [self deck:A playIndex:0 crossfade:NO];
    [B->list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self peaksFor:song]; [self peaksFor:song2];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        double t0 = [self deckPos:A];
        check([NSString stringWithFormat:@"la lista A empieza en su entrada (%.0f ms)", t0], t0 >= 1400 && t0 <= 2800);
        [self deck:B seekTo:3000];   // parada: elige desde dónde empezará
        [self deckPlay:B->playBtn];
        [self deck:A seekTo:6000];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            double ta = [self deckPos:A], tb = [self deckPos:B];
            check([NSString stringWithFormat:@"saltar en la lista A (%.0f ms)", ta], ta >= 5900 && ta <= 7500);
            check([NSString stringWithFormat:BCTr(@"la lista B empieza donde se marcó parada (%.0f ms)"), tb], tb >= 2900 && tb <= 4500);
            double tb1 = [self deckPos:B], w1 = CACurrentMediaTime();
            [self setDeck:B pitch:8];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                BCSBPlayer *pb = [self deckCurrent:B]; double tb2 = [self deckPos:B], adv = (tb2 - tb1) / ((CACurrentMediaTime() - w1) * 1000);
                check([NSString stringWithFormat:BCTr(@"vúmetros de A y B se mueven con las dos sonando (%.1f / %.1f dB)"), self->_deckDb[0], self->_deckDb[1]], self->_deckDb[0] > -40 && self->_deckDb[1] > -40 && self->_deckMeter[0].db > -40);
                check([NSString stringWithFormat:@"pitch +8 %% en vivo sin saltar: avanza a %.2f× (%.0f → %.0f ms)", adv, tb1, tb2], pb && fabs(pb->rate - 1.08) < .001 && adv > 1.02 && adv < 1.14);
                double ba = [self deckBpm:A], bb = [self deckBpm:B];
                check([NSString stringWithFormat:BCTr(@"BPM por canción: A %.1f, B %.1f"), ba, bb], fabs(ba - 120) < 1.5 && fabs(bb - 126) < 1.5);
                [self selectDeck:1 focus:NO]; BOOL sy = [self syncDeck:B quiet:YES]; [self selectDeck:0 focus:NO];
                double pitchB = [[self plist:1][@"pitch"] doubleValue];
                check([NSString stringWithFormat:@"SYNC: B a %.2f %% para ir a %.1f BPM", pitchB, [self deckEffBpm:B]], sy && fabs([self deckEffBpm:B] - [self deckEffBpm:A]) < .2);
                [self deckSkip:(NSButton *)({ NSButton *x = [NSButton new]; x.tag = 1; x; })];   // A adelanta 5 s
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    double ta2 = [self deckPos:A];
                    check([NSString stringWithFormat:@"adelantar 5 s (%.0f ms)", ta2], ta2 >= 10000 || ![self deckCurrent:A] || A->index == 1);
                    [self deck:A seekTo:4000];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self selectDeck:1 focus:NO]; [self syncDeck:B quiet:YES]; [self selectDeck:0 focus:NO]; });
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        [self refreshDJ];
                        NSDictionary *ia = [self bpmInfo:A->viewFile], *ib = [self bpmInfo:B->viewFile];
                        double pa = 60000 / [ia[@"bpm"] doubleValue], pb2 = 60000 / [ib[@"bpm"] doubleValue];
                        double fa = ([self deckPos:A] - [ia[@"beat"] doubleValue]) / pa, fb = ([self deckPos:B] - [ib[@"beat"] doubleValue]) / pb2;
                        double dph = (fa - floor(fa)) - (fb - floor(fb)); if (dph > .5) dph -= 1; if (dph < -.5) dph += 1;
                        check([NSString stringWithFormat:BCTr(@"golpes cuadrados tras SYNC según el reloj (desfase %.0f ms)"), dph * pa], fabs(dph * pa) < 25);
                        check(@"onda de la lista A leída", A->view.peaks.count > 100);
                        check(@"rejilla de golpes en la onda", A->view.bpm > 0 && B->view.bpm > 0);
                        // Y en el audio real: golpes de A y de B durante 1,2 s.
                        static SBOnsets oa, ob; oa = (SBOnsets){0, 0, [NSMutableArray array]}; ob = (SBOnsets){0, 0, [NSMutableArray array]};
                        obs_source_t *sa = [self deckCurrent:A]->src, *sb = [self deckCurrent:B]->src;
                        obs_source_add_audio_capture_callback(sa, sbOnsetCB, &oa); obs_source_add_audio_capture_callback(sb, sbOnsetCB, &ob);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            obs_source_remove_audio_capture_callback(sa, sbOnsetCB, &oa); obs_source_remove_audio_capture_callback(sb, sbOnsetCB, &ob);
                            NSMutableArray *diffs = [NSMutableArray array];
                            for (NSNumber *ta in oa.hits) { double best = 1e9; for (NSNumber *tb in ob.hits) { double dd = ((double)tb.unsignedLongLongValue - (double)ta.unsignedLongLongValue) / 1e6; dd -= round(dd / pa) * pa; if (fabs(dd) < fabs(best)) best = dd; } if (best < 1e8) [diffs addObject:@(best)]; }
                            [diffs sortUsingSelector:@selector(compare:)];
                            double med = diffs.count ? [diffs[diffs.count / 2] doubleValue] : 1e9;
                            check([NSString stringWithFormat:@"golpes cuadrados en el audio real (%lu golpes, desfase %.1f ms)", (unsigned long)diffs.count, med], diffs.count >= 2 && fabs(med) < 12);
                            // Key Lock: misma velocidad (+8 %) sin cambiar el tono; sigue sonando y avanza a 1,08×.
                            [self setDeck:B pitch:8 quiet:YES]; B->keyBtn.state = NSControlStateValueOn; [self deckKeyLock:B->keyBtn];
                            double k0 = [self deckPos:B], w0 = CACurrentMediaTime();
                            static SBOnsets ok2; ok2 = (SBOnsets){0, 0, [NSMutableArray array]};
                            obs_source_add_audio_capture_callback(sb, sbOnsetCB, &ok2);
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                obs_source_remove_audio_capture_callback(sb, sbOnsetCB, &ok2);
                                double adv = ([self deckPos:B] - k0) / ((CACurrentMediaTime() - w0) * 1000);
                                check([NSString stringWithFormat:@"Key Lock +8 %%: avanza a %.2f× y suena (%lu golpes)", adv, (unsigned long)ok2.hits.count], adv > 1.0 && adv < 1.16 && ok2.hits.count >= 1);
                                B->keyBtn.state = NSControlStateValueOff; [self deckKeyLock:B->keyBtn];
                                [self djCueTest:outDir ok:ok log:log];
                            });
                        });
                    });
                });
            });
        });
    });
}

// Prueba: golpes detectados en el audio que sale de verdad de cada reproductor (marca de tiempo del sistema, ns).
typedef struct { double prev; uint64_t last; NSMutableArray *hits; } SBOnsets;
static void sbOnsetCB(void *param, obs_source_t *src, const struct audio_data *a, bool muted) {
    SBOnsets *o = param; if (!a->data[0] || !a->frames) return;
    const float *x = (const float *)a->data[0]; uint32_t win = 96;   // 2 ms
    for (uint32_t i = 0; i + win <= a->frames; i += win) {
        double e = 0; for (uint32_t j = 0; j < win; j++) e += x[i + j] * x[i + j]; e /= win;
        uint64_t t = a->timestamp + (uint64_t)(i * 1e9 / 48000);
        if (e > 2.5 * o->prev && e > 1e-5 && t > o->last + 200000000ULL) { o->last = t; @synchronized (o->hits) { [o->hits addObject:@(t)]; } }
        o->prev = e;
    }
}
static double sbToneBeat = .5;   // golpe cada 0,5 s = 120 BPM
static NSString *sbWriteTone(NSString *dir, NSString *name, double seconds, double hz) {
    NSString *path = [dir stringByAppendingPathComponent:name];
    AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    AVAudioFile *f = [[AVAudioFile alloc] initForWriting:[NSURL fileURLWithPath:path] settings:fmt.settings error:nil]; if (!f) return nil;
    AVAudioFrameCount n = (AVAudioFrameCount)(48000 * seconds);
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:n]; b.frameLength = n;
    for (AVAudioFrameCount i = 0; i < n; i++) {
        double t = i / 48000.0, env = (.25 + .75 * exp(-fmod(t, sbToneBeat) * 7)) * (.55 + .45 * sin(t * .9));
        float v = (float)(.3 * env * sin(2 * M_PI * hz * t)); b.floatChannelData[0][i] = v; b.floatChannelData[1][i] = v; }
    [f writeFromBuffer:b error:nil];
    return path;
}
- (void)debugSelfTest:(NSString *)outDir {
    NSString *dir = outDir ?: NSTemporaryDirectory(); _testMute = YES;
    NSString *fx = sbWriteTone(dir, @"efecto.wav", 2, 880), *song = sbWriteTone(dir, @"cancion.wav", 12, 220), *song2 = (sbToneBeat = 60.0 / 126, sbWriteTone(dir, @"cancion2.wav", 30, 330)); sbToneBeat = .5;
    NSMutableArray *log = [NSMutableArray array]; __block BOOL ok = YES;
    [self show];
    [self setFile:fx tab:0 index:0];
    if (outDir) {   // botones de ejemplo para la captura
        NSArray *demo = @[@[@"Aplausos", @"#43A047"], @[@"Fanfarria", @"#FDD835"], @[@"Redoble", @"#E53935"], @[@"Risas", @"#FB8C00"], @[@"Gritos", @"#D81B60"], @[@"Campana", @"#00ACC1"], @[@"Suspense", @"#8E24AA"], @[@"Intro", @"#1E88E5"]];
        for (NSUInteger k = 0; k < demo.count; k++) { [self setFile:(k == 0 ? song : fx) tab:0 index:k + 1]; NSMutableDictionary *d = [self padAt:0 index:k + 1]; d[@"name"] = demo[k][0]; d[@"color"] = demo[k][1]; }
        [self padAt:0 index:0][@"name"] = @"Efecto de prueba"; [self reloadPads];
    }
    NSMutableDictionary *pad = [self padAt:0 index:0]; pad[@"in"] = @500; pad[@"out"] = @1500; pad[@"loop"] = @YES;
    _data[@"duckDb"] = @(-12);
    BCSBDeck *A = _decks[0], *B = _decks[1];
    [[self plist:0][@"files"] removeAllObjects]; [self addFiles:@[song, song2] toDeck:A at:-1]; [self plist:0][@"xfade"] = @2;
    [[self plist:1][@"files"] removeAllObjects]; [self addFiles:@[song2] toDeck:B at:-1];
    [self plist:0][@"quality"] = @YES; [self plist:0][@"automix"] = @YES;   // la prueba del fundido usa AUTOMIX
    [self deck:A playIndex:0 crossfade:NO];
    __weak BCSoundboard *ws = self;
    void (^check)(NSString *, BOOL) = ^(NSString *what, BOOL good) { ok &= good; [log addObject:[NSString stringWithFormat:@"%@: %@", what, good ? @"sí" : @"NO"]]; };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BCSoundboard *me = ws; BCSBPlayer *m = A->music[A->active];
        check(@"la lista suena", m && m->playing && obs_source_media_get_state(m->src) == OBS_MEDIA_STATE_PLAYING);
        [me triggerTab:0 index:0];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            BCSBPlayer *p = me->_players[@"0:0"];
            int64_t t = p ? obs_source_media_get_time(p->src) : -1;
            check([NSString stringWithFormat:@"el efecto empieza en la entrada (%lld ms)", t], t >= 450 && t <= 1500);
            check([NSString stringWithFormat:BCTr(@"la música baja con el efecto (%.2f)"), me->_duck], me->_duck < .4);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                int64_t t2 = p ? obs_source_media_get_time(p->src) : -1;
                check([NSString stringWithFormat:@"bucle dentro del trozo (%lld ms)", t2], p->playing && t2 >= 400 && t2 <= 1600);
                [me triggerTab:0 index:0];   // bucle: volver a pulsar lo para
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    check(@"volver a pulsar un bucle lo para", !p->playing);
                    check([NSString stringWithFormat:BCTr(@"la música vuelve a subir (%.2f)"), me->_duck], me->_duck > .9);
                    [me deckNext:A->playBtn];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        BOOL both = A->music[0]->playing && A->music[1]->playing;
                        check(@"fundido cruzado: suenan las dos a la vez", both);
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            check(@"tras el fundido queda solo la siguiente", A->index == 1 && !A->music[1 - A->active]->playing);
                            // Lista B a la vez que la A, cada una por su camino.
                            [me deck:B playIndex:0 crossfade:NO];
                            BCSBPlayer *bp = B->music[B->active];
                            check(@"la lista B suena a la vez que la A", bp && bp->playing && A->music[A->active]->playing);
                            check(@"la lista B es un reproductor propio (lista 1)", bp && bp->list && bp->deck == 1);
                            BCSBPlayer *ap = A->music[A->active];
                            check(@"procesado (EQ + compresor multibanda) puesto en la lista A", ap->quality && obs_source_enabled(ap->quality));
                            check(@"la lista B sin procesado si está apagado", ![[me plist:1][@"quality"] boolValue] ? (!bp->quality || !obs_source_enabled(bp->quality)) : YES);
                            [me deckStopNow:B];
                            [me musicStop:nil];
                            // Botón normal: clic arranca, otro clic para con fundido.
                            [me padAt:0 index:1][@"loop"] = @NO; [me padAt:0 index:1][@"in"] = @0; [me padAt:0 index:1][@"out"] = @0;
                            [me triggerTab:0 index:1 cue:NO];
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                BCSBPlayer *q = me->_players[@"0:1"];
                                check(@"clic arranca", q && q->playing);
                                [me triggerTab:0 index:1 cue:NO];
                                check(@"otro clic empieza a fundir (no corta)", q->playing && q->stopping);
                                // Previa: suena pero no va a la mezcla de la mesa.
                                [me triggerTab:0 index:2 cue:YES];
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    check(@"tras el fundido el botón está parado", !q->playing);
                                    BCSBPlayer *c = me->_cuePlayers[@"0:2"];
                                    check(@"la previa suena", c && c->playing && obs_source_media_get_state(c->src) == OBS_MEDIA_STATE_PLAYING);
                                    check(@"la previa no sale al aire (sin buses)", c && obs_source_get_audio_mixers(c->src) == 0 && !me->_players[@"0:2"]);
                                    check(@"la previa no baja la música", ![me effectActive]);
                                    [me fadeOut:c ms:100];
                                    // Tarjeta directa: la botonera también sale por la primera tarjeta (en silencio para la prueba).
                                    NSString *card = [BCSBCards.outputs.firstObject objectForKey:@"key"];
                                    NSNumber *oldMaster = me->_data[@"master"]; me->_data[@"master"] = @(-60);
                                    me.routing[@"board"][@"card"] = card ?: @""; [me rerouteAll];
                                    [me triggerTab:0 index:1 cue:NO];
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        BCSBPlayer *q2 = me->_players[@"0:1"];
                                        uint64_t frames = q2.feedsPlayed;
                                        check([NSString stringWithFormat:@"sale por la tarjeta «%@» (%llu muestras)", [BCSBCards nameForKey:card ?: @""] ?: @"ninguna", frames], card && frames > 20000);
                                        [me stopAll];
                                        me.routing[@"board"][@"card"] = @""; me->_data[@"master"] = oldMaster; [me rerouteAll]; [me save];
                            if (outDir) {
                                NSView *cv = me.window.contentView; NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
                                [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"botonera.png"] atomically:YES];
                                [me showRouting:nil];
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    NSView *rv = me->_routes.contentView.superview ?: me->_routes.contentView; NSBitmapImageRep *rr = [rv bitmapImageRepForCachingDisplayInRect:rv.bounds]; [rv cacheDisplayInRect:rv.bounds toBitmapImageRep:rr];
                                    [[rr representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"salidas.png"] atomically:YES];
                                    [me closeRouting:nil];
                                    [me openEditor:1];
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                        [me editorPlayFrom:3000];
                                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                            NSLog(@"[botonera-test] editor: cabezal %.0f ms tras escuchar desde 3000", me->_wave.playheadMs);
                                            NSView *ev = me->_editor.contentView.superview ?: me->_editor.contentView; NSBitmapImageRep *er = [ev bitmapImageRepForCachingDisplayInRect:ev.bounds]; [ev cacheDisplayInRect:ev.bounds toBitmapImageRep:er];
                                            [[er representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"editor-boton.png"] atomically:YES];
                                            [me closeEditor];
                                            [me openFx:@"listA"];
                                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                                for (NSWindow *fw in NSApp.windows) if ([fw.title hasPrefix:@"DJ Caster · Procesado de la lista A"] && fw.isVisible) {
                                                    NSView *fv = fw.contentView.superview ?: fw.contentView; NSBitmapImageRep *fr = [fv bitmapImageRepForCachingDisplayInRect:fv.bounds]; [fv cacheDisplayInRect:fv.bounds toBitmapImageRep:fr];
                                                    [[fr representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[outDir stringByAppendingPathComponent:@"procesado-lista.png"] atomically:YES];
                                                    NSLog(@"[botonera-test] ventana de procesado de la lista A abierta"); [fw close]; }
                                                [me djSelfTest:outDir];
                                            }); });
                                    }); });
                            }
                            [me stopAll];
                            NSLog(@"[botonera-test] %@ · %@", ok ? @"TODO OK" : @"FALLO", [log componentsJoinedByString:@" · "]);
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    });
}
@end
