#import "Podcast.h"
#import "RecordingRescue.h"
#import "LoadAlerts.h"
#import "LoadPlan.h"
#import "StopConfirmation.h"
#import "RecordingJournal.h"
#import "VolumeSpace.h"
#import "RecordingPlan.h"
#import "BCLanguage.h"
#import <WebKit/WebKit.h>
#import "Whiteboard.h"
#import <QuartzCore/QuartzCore.h>
#import "Graphics.h"
#import "GuestInput.h"
#import "PreviewGuides.h"
#import "VirtualOutput.h"
#import "CameraExtension.h"
#import "StudioSettings.h"
#import "PlaylistPanel.h"
#import "Soundboard.h"
#import "Recovery.h"
#import "StudioCheck.h"
#import "WebRemote.h"
#import "RemotePanel.h"
#import "Shortcuts.h"
#import "ControlSurface.h"
#import "MCPServer.h"
#import "MCPRelay.h"
#import "PresetMedia.h"
#import "InputSelector.h"
#import "SystemStats.h"
#import "AudioFX.h"
#import "Compositions.h"
#import "Slides.h"
#import "Teleprompter.h"
#import "Captions.h"
#import "StreamDeckAPI.h"
#import "NDI.h"
#import "BrandKitWindow.h"
#import "TitleDesigner.h"
#import "AssistantPanel.h"
#import "AIModels.h"
#import "Voice.h"
#import "License.h"
#import "Updater.h"
// MainWindow.m — interfaz de realización estilo vMix (preview/programa, entradas, mezclador).
#import <Cocoa/Cocoa.h>
#import <Security/Security.h>
#import "Engine.h"
#import "Theme.h"
#import "AudioMatrix.h"
#import "BusOutputs.h"
#import "TransitionEditor.h"
#import "OutputEditor.h"

#define RGB(r, g, b) [NSColor colorWithSRGBRed:(r) / 255.0 green:(g) / 255.0 blue:(b) / 255.0 alpha:1]
static NSColor *mrBg, *mrPanel, *mrPanel2, *mrText, *mrDim, *mrOrange, *mrGreen, *mrRed, *mrBlue, *mrBtn;

static NSColor *previewTint, *programTint;
static NSColor *tallyColour(NSNumber *packed) {
    uint32_t v=packed.unsignedIntValue; return RGB((v&255),((v>>8)&255),((v>>16)&255));
}
static void initColours(void)
{
    // Estilo DJ Caster: fondo casi negro, tarjetas opacas con borde fino y teclas retroiluminadas.
    mrBg = RGB(9, 10, 13);
    mrPanel = RGB(17, 18, 21);
    mrPanel2 = RGB(24, 25, 29);
    mrBtn = RGB(30, 32, 36);
    mrText = RGB(233, 238, 245);
    mrDim = RGB(139, 151, 168);
    mrOrange = RGB(255, 168, 28);
    mrGreen = RGB(28, 196, 112);
    mrRed = RGB(236, 44, 58);
    mrBlue = RGB(27, 136, 220); previewTint=tallyColour(MREngine.generalSettings[@"previewColor"]); programTint=tallyColour(MREngine.generalSettings[@"programColor"]);
}

#pragma mark - Botón plano

@interface MRButton : NSControl
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSColor *bg, *onColour;
@property (nonatomic) BOOL on, dualTally;
@property (nonatomic) CGFloat fontSize;
@property (nonatomic) BOOL tinted, bgSet, pressed;   // color propio (tecla a media luz) · pulsada
@property (nonatomic, copy, nullable) void (^handler)(MRButton *b);
@property (nonatomic, copy, nullable) void (^rightHandler)(MRButton *b, NSEvent *e);
@end

static void tallyOverlay(MRButton *b, BOOL live, BOOL staged){
    NSColor *color=live?mrRed:staged?mrGreen:mrBtn;
    if(b.onColour!=color || b.dualTally!=(live && staged)){
        b.dualTally=live && staged;b.onColour=color;b.tinted=NO;b.needsDisplay=YES;
    }
    b.on=live || staged;
}
static NSColor *MRLitFamily(NSColor *c);
@implementation MRButton
+ (instancetype)title:(NSString *)t handler:(void (^)(MRButton *))h
{
    MRButton *b = [[MRButton alloc] initWithFrame:NSMakeRect(0, 0, 60, 22)];
    b.title = t;
    b.handler = h;
    b.bg = mrBtn; b.bgSet = NO;
    b.onColour = mrGreen; b.tinted = NO;
    b.fontSize = 11;
    return b;
}
- (BOOL)isFlipped { return YES; }
- (void)setTitle:(NSString *)title { if([_title isEqualToString:title])return; _title = [title copy]; self.needsDisplay = YES; }
- (void)setOn:(BOOL)on
{
    if (_on != on) {
        _on = on;
        self.needsDisplay = YES;
        [self updateGlow];
    }
}
- (void)viewDidMoveToSuperview { [super viewDidMoveToSuperview]; [self updateGlow]; }
- (void)setOnColour:(NSColor *)c { _onColour = c; _tinted = YES; [self updateGlow]; }
- (void)setBg:(NSColor *)c { _bg = c; _bgSet = c && c != mrBtn && c != mrPanel2 && c != mrPanel; self.needsDisplay = YES; }
- (void)setEnabled:(BOOL)en { if(self.isEnabled==en)return; [super setEnabled:en]; self.needsDisplay = YES; }
// Halo exterior de la tecla encendida (la propia tecla ya dibuja su luz dentro).
- (void)updateGlow
{
    self.wantsLayer = YES; self.layer.masksToBounds = NO;
    self.layer.shadowOffset = CGSizeZero;
    self.layer.shadowColor = MRLitFamily(self.onColour).CGColor;
    self.layer.shadowRadius = 6;
    self.layer.shadowOpacity = self.on ? 0.55 : 0;
}
// Colores de la familia de teclas (rojo programa, verde previo, azul utilidades, ámbar, amarillo Boig).
static NSColor *MRLitFamily(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!s) return BCLitWhite();
    CGFloat h, sat, br, al; [s getHue:&h saturation:&sat brightness:&br alpha:&al];
    if (sat < .25 || br < .15) return BCLitWhite();
    if (h < .04 || h > .93) return BCLitRed();
    if (h < .12) return BCLitAmber();
    if (h < .19) return BCLitYellow();
    if (h < .47) return BCLitGreen();
    if (h < .72) return BCLitBlue();
    return [NSColor colorWithHue:h saturation:MAX(sat, .7) brightness:1 alpha:1];
}
static NSColor *mix(NSColor *c, NSColor *with, CGFloat f) { return [c blendedColorWithFraction:f ofColor:with] ?: c; }
- (void)drawRect:(NSRect)r
{
    // Tecla retroiluminada (LitKey): apagada en gris, a media luz si tiene color propio, encendida al estar activa.
    NSColor *key = self.on ? MRLitFamily(self.onColour) : self.bgSet ? MRLitFamily(self.bg) : self.tinted ? MRLitFamily(self.onColour) : BCLitWhite();
    CGFloat lit = self.on ? 1 : (self.bgSet ? .34 : self.tinted ? .2 : .1);
    if (!self.enabled) lit = 0;
    NSRect cap = BCLitKeyDraw(self.bounds, key, lit, self.pressed, YES);
    if(self.dualTally){
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(0,0,NSWidth(self.bounds)/2,NSHeight(self.bounds)));
        BCLitKeyDraw(self.bounds,BCLitGreen(),lit,self.pressed,YES);
        [NSGraphicsContext restoreGraphicsState];
    }
    NSString *t = self.title.uppercaseString; if (!t.length) return;
    CGFloat lum = 0; { NSColor *k = [key colorUsingColorSpace:NSColorSpace.sRGBColorSpace]; lum = .2126 * k.redComponent + .7152 * k.greenComponent + .0722 * k.blueComponent; }
    BOOL darkInk = lit > .5 && lum > .45;
    NSColor *ink = !self.enabled ? [NSColor colorWithWhite:.6 alpha:.45] : darkInk ? [NSColor colorWithSRGBRed:.04 green:.045 blue:.05 alpha:.92]
                 : (lit > .5 ? NSColor.whiteColor : [NSColor colorWithWhite:.93 alpha:.78 + .2 * lit]);
    CGFloat fs = self.fontSize > 0 ? self.fontSize : 11;
    NSMutableDictionary *a = [@{NSFontAttributeName: BCLitFont(fs), NSForegroundColorAttributeName: ink, NSKernAttributeName: @(.3)} mutableCopy];
    NSSize sz = [t sizeWithAttributes:a];
    CGFloat room = cap.size.width - 6;
    while (sz.width > room && fs > 7) { fs -= .5; a[NSFontAttributeName] = BCLitFont(fs); sz = [t sizeWithAttributes:a]; }
    if (!darkInk) { NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:.6]; sh.shadowBlurRadius = 2; sh.shadowOffset = NSMakeSize(0, 1); a[NSShadowAttributeName] = sh; }
    [NSGraphicsContext saveGraphicsState]; NSRectClip(cap);
    [t drawAtPoint:NSMakePoint(NSMidX(cap) - MIN(sz.width, room) / 2, NSMidY(cap) - sz.height / 2) withAttributes:a];
    [NSGraphicsContext restoreGraphicsState];
    (void)mix;
}
- (void)mouseDown:(NSEvent *)e
{
    if (!self.enabled) return;
    self.pressed = YES; [self display];
    __weak MRButton *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ ws.pressed = NO; ws.needsDisplay = YES; });
    if (self.handler) self.handler(self);
}
- (void)rightMouseDown:(NSEvent *)e
{
    if (self.rightHandler) self.rightHandler(self, e);
    else [super rightMouseDown:e];
}
@end

// Nombres cortos para los botones de plano del set.
static NSString *shotLabel(NSString *name)
{
    NSDictionary *short_=@{@"Close Up":BCTr(@"Corto"),@"Medium Shot":BCTr(@"Medio"),@"Full":BCTr(@"General"),@"Wide":BCTr(@"Abierto"),@"Left":BCTr(@"Izq."),@"Right":BCTr(@"Der.")};
    return short_[name] ?: (name.length>8?[[name substringToIndex:7] stringByAppendingString:@"…"]:name);
}

static NSTextField *mkLabel(NSString *s, CGFloat size, NSColor *col)
{
    NSTextField *l = [NSTextField labelWithString:s ?: @""];
    l.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    l.textColor = col;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    return l;
}

@interface MRFlippedPanel : NSView
@end
@implementation MRFlippedPanel
- (BOOL)isFlipped { return YES; }
@end

static void styleCard(NSView *view) {
    view.wantsLayer=YES;view.layer.cornerRadius=12;view.layer.borderWidth=1;
    view.layer.borderColor=BCThemeBorder().CGColor;view.layer.masksToBounds=YES;
}
// Marco iluminado de los monitores de Preview y Programa.
static void styleMonitorGlow(NSView *view, NSColor *tint) {
    view.wantsLayer=YES;view.layer.cornerRadius=9;view.layer.borderWidth=2;
    view.layer.borderColor=tint.CGColor;view.layer.backgroundColor=NSColor.blackColor.CGColor;
    view.layer.shadowColor=tint.CGColor;view.layer.shadowOpacity=.55;view.layer.shadowRadius=14;view.layer.shadowOffset=CGSizeZero;
}
static NSView *mkPanel(NSColor *c)
{
    NSView *v = [MRFlippedPanel new];
    v.wantsLayer = YES;
    v.layer.backgroundColor = c.CGColor;
    return v;
}

// Se dibujan en la ventana del operador, fuera de los lienzos de grabación.
static NSString *mediaClockText(int64_t seconds)
{
    if (seconds >= 3600)
        return [NSString stringWithFormat:@"%lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60];
    return [NSString stringWithFormat:@"%02lld:%02lld", seconds / 60, seconds % 60];
}

static void showRemaining(NSTextField *label, MRMediaTime time)
{
    int64_t left = time.durationMs - time.elapsedMs;
    label.stringValue = [@"−" stringByAppendingString:mediaClockText((left + 999) / 1000)];
    label.textColor = left <= 5000 ? RGB(255, 99, 99) : NSColor.whiteColor;
}

// Franja bajo cada monitor: tiempos del clip y línea de progreso, fuera de la imagen.
@interface MRMonitorTimes : MRFlippedPanel
@property (nonatomic, strong) NSColor *tint;
@property (nonatomic, copy) void (^onSeek)(double fraction); // arrastrar la línea de progreso
- (void)showTime:(MRMediaTime)time;
@end

@implementation MRMonitorTimes {
    NSArray<NSTextField *> *_names, *_values;
    double _progress; BOOL _media, _dragging; NSTimeInterval _lastSeek;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSRect)hitZone { NSRect t = self.track; return NSInsetRect(NSMakeRect(t.origin.x, 0, t.size.width, self.bounds.size.height), -6, 0); }
- (void)resetCursorRects { if (_media && self.track.size.width >= 30 && self.bounds.size.width > 420) [self addCursorRect:self.hitZone cursor:NSCursor.pointingHandCursor]; }
- (void)seekWith:(NSEvent *)e final:(BOOL)final
{
    NSRect t = self.track; NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    _progress = t.size.width > 0 ? MIN(1, MAX(0, (p.x - t.origin.x) / t.size.width)) : 0;
    self.needsDisplay = YES;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (final || now - _lastSeek > .08) { _lastSeek = now; if (self.onSeek) self.onSeek(_progress); }
}
- (void)mouseDown:(NSEvent *)e
{
    if (!_media || !self.onSeek || !NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.hitZone)) { [super mouseDown:e]; return; }
    _dragging = YES; [self seekWith:e final:NO];
}
- (void)mouseDragged:(NSEvent *)e { if (_dragging) [self seekWith:e final:NO]; }
- (void)mouseUp:(NSEvent *)e { if (_dragging) { [self seekWith:e final:YES]; _dragging = NO; } }

- (instancetype)initWithFrame:(NSRect)frame
{
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:.42].CGColor;
    self.layer.cornerRadius = 6;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [NSColor colorWithWhite:1 alpha:.1].CGColor;
    NSMutableArray *names = [NSMutableArray array], *values = [NSMutableArray array];
    for (NSString *n in @[BCTr(@"TRANSCURRIDO"), BCTr(@"RESTANTE"), BCTr(@"DURACIÓN")]) {
        NSTextField *name = mkLabel(n, 9, RGB(150, 158, 172));
        name.font = [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold];
        NSTextField *value = mkLabel(@"--:--", 14, NSColor.whiteColor);
        value.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightSemibold];
        [self addSubview:name]; [self addSubview:value]; [names addObject:name]; [values addObject:value];
    }
    _names = names; _values = values;
    return self;
}
- (NSRect)track
{
    CGFloat left = 8 + 84 + 66, right = self.bounds.size.width - 8 - 2 * (66 + 72);
    return NSMakeRect(left, floor(self.bounds.size.height / 2) - 3, MAX(0, right - left - 10), 6);
}
- (void)layout
{
    [super layout];
    CGFloat W = self.bounds.size.width, y = floor((self.bounds.size.height - 18) / 2);
    BOOL roomy = W > 420;
    CGFloat x[3] = {8, W - 2 * (66 + 72) + 4, W - (66 + 72) + 4};
    for (int i = 0; i < 3; i++) {
        _names[i].hidden = !roomy;
        _names[i].frame = NSMakeRect(x[i], y + 4, 82, 12);
        _values[i].frame = NSMakeRect(x[i] + (roomy ? (i == 0 ? 84 : 66) : 0), y, 76, 18);
    }
    if (!roomy) { // estrecho: solo los valores, repartidos
        CGFloat w = W / 3;
        for (int i = 0; i < 3; i++) _values[i].frame = NSMakeRect(8 + i * w, y, w - 8, 18);
    }
}
- (void)drawRect:(NSRect)dirty
{
    NSRect t = self.track;
    if (t.size.width < 30 || self.bounds.size.width <= 420) return;
    [[NSColor colorWithWhite:1 alpha:.1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:t xRadius:3 yRadius:3] fill];
    if (!_media) return;
    NSRect f = t; f.size.width = MAX(6, t.size.width * _progress);
    NSColor *c = self.tint ?: mrOrange;
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[c blendedColorWithFraction:.35 ofColor:NSColor.whiteColor] endingColor:c];
    [g drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:f xRadius:3 yRadius:3] angle:90];
    [[NSColor whiteColor] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(f) - 5, NSMidY(t) - 5, 10, 10)] fill];
}
- (void)showTime:(MRMediaTime)time
{
    BOOL media = time.durationMs > 0;
    double progress = media ? MIN(1, MAX(0, (double)time.elapsedMs / time.durationMs)) : 0;
    if (media) {
        _values[0].stringValue = mediaClockText(time.elapsedMs / 1000);
        showRemaining(_values[1], time);
        _values[2].stringValue = mediaClockText(time.durationMs / 1000);
    } else if (_media) {
        for (NSTextField *v in _values) { v.stringValue = @"--:--"; v.textColor = RGB(110, 116, 128); }
    }
    if (media && !_media) { _values[0].textColor = _values[2].textColor = NSColor.whiteColor; }
    if (media != _media) [self.window invalidateCursorRectsForView:self];
    if (_dragging) { _media = media; return; } // mientras se arrastra manda el ratón
    if (media != _media || fabs(progress - _progress) > .0005) { _media = media; _progress = progress; self.needsDisplay = YES; }
}
@end

// Vúmetro Master en la columna central, con indicador de emisión y grabación.
@interface MRMasterVU : MRFlippedPanel
@property (nonatomic) float l, r;
@property (nonatomic) BOOL live, recording;
@property (nonatomic, copy) NSString *production, *wallClock;
@end
@implementation MRMasterVU { float _holdL, _holdR; NSTimeInterval _holdAt[2]; float _shownL, _shownR; }
- (instancetype)initWithFrame:(NSRect)f
{
    if (!(self = [super initWithFrame:f])) return nil;
    self.wantsLayer = YES; self.layer.cornerRadius = 8; self.layer.borderWidth = 1;
    _shownL = _shownR = _holdL = _holdR = -96;
    self.toolTip = BCTr(@"Nivel del Master (programa) que sale a emisión y grabación.\nAbajo: tiempo de producción (naranja; rojo en directo o grabando) y hora local.");
    return self;
}
- (void)update:(float)l right:(float)r
{
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    // caída suave como un medidor físico; retención del pico 1,5 s
    _shownL = MAX(l, _shownL - 1.6f); _shownR = MAX(r, _shownR - 1.6f);
    if (l >= _holdL || now - _holdAt[0] > 1.5) { _holdL = l; _holdAt[0] = now; }
    if (r >= _holdR || now - _holdAt[1] > 1.5) { _holdR = r; _holdAt[1] = now; }
    self.needsDisplay = YES;
}
static CGFloat vuX(float db, CGFloat w) { return w * (MAX(-60.f, MIN(0.f, db)) + 60) / 60.0; }
- (void)drawRect:(NSRect)dirty
{
    BOOL on = self.live || self.recording;
    NSColor *state = self.live ? mrRed : self.recording ? RGB(255, 84, 84) : nil;
    self.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:.45].CGColor;
    self.layer.borderColor = (state ?: [NSColor colorWithWhite:1 alpha:.12]).CGColor;
    CGFloat W = self.bounds.size.width;
    NSString *title = self.live && self.recording ? BCTr(@"● EN DIRECTO · REC") : self.live ? BCTr(@"● EN DIRECTO") : self.recording ? BCTr(@"● GRABANDO") : @"MASTER";
    NSDictionary *a = @{NSFontAttributeName: [NSFont systemFontOfSize:10 weight:NSFontWeightBold],
                        NSForegroundColorAttributeName: on ? state : RGB(121, 222, 215)};
    [title drawAtPoint:NSMakePoint(7, 4) withAttributes:a];
    float peak = MAX(_shownL, _shownR);
    NSString *db = peak <= -59 ? @"−∞" : [NSString stringWithFormat:@"%.0f dB", peak];
    NSDictionary *b = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightSemibold],
                        NSForegroundColorAttributeName: peak > -1 ? mrRed : RGB(197, 200, 206)};
    NSSize ds = [db sizeWithAttributes:b];
    [db drawAtPoint:NSMakePoint(W - 7 - ds.width, 4) withAttributes:b];
    CGFloat bw = W - 14;
    float vals[2] = {_shownL, _shownR}, holds[2] = {_holdL, _holdR};
    NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:mrGreen, 0.0, mrGreen, .7, RGB(236, 206, 40), .88, mrRed, 1.0, nil];
    for (int i = 0; i < 2; i++) {
        NSRect track = NSMakeRect(7, 20 + i * 9, bw, 7);
        [[NSColor colorWithWhite:1 alpha:.07] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
        CGFloat w = vuX(vals[i], bw);
        if (w > 0) {
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(7, track.origin.y, w, 7) xRadius:2 yRadius:2] addClip];
            [g drawInRect:track angle:0];
            [NSGraphicsContext restoreGraphicsState];
        }
        if (holds[i] > -59) {
            [(holds[i] > -1 ? mrRed : NSColor.whiteColor) setFill];
            NSRectFill(NSMakeRect(7 + vuX(holds[i], bw) - 1, track.origin.y, 2, 7));
        }
    }
    // escala: -40, -20, -12, -6, 0
    NSDictionary *sa = @{NSFontAttributeName: [NSFont systemFontOfSize:8], NSForegroundColorAttributeName: RGB(120, 128, 140)};
    for (NSNumber *n in @[@-40, @-20, @-12, @-6, @0]) {
        CGFloat x = 7 + vuX(n.floatValue, bw);
        [[NSColor colorWithWhite:1 alpha:.22] setFill]; NSRectFill(NSMakeRect(x - .5, 38, 1, 3));
        NSString *t = n.intValue ? n.stringValue : @"0";
        NSSize sz = [t sizeWithAttributes:sa];
        [t drawAtPoint:NSMakePoint(MIN(W - 4 - sz.width, MAX(4, x - sz.width / 2)), 40) withAttributes:sa];
    }
    // Tiempo de producción y hora local
    [[NSColor colorWithWhite:1 alpha:.1] setFill]; NSRectFill(NSMakeRect(7, 53, W - 14, 1));
    NSDictionary *pa = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightBold],
                         NSForegroundColorAttributeName: on ? RGB(255, 114, 100) : mrOrange};
    NSDictionary *ca = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightMedium],
                         NSForegroundColorAttributeName: RGB(197, 200, 206)};
    [(self.production ?: @"00:00:00") drawAtPoint:NSMakePoint(7, 57) withAttributes:pa];
    NSString *clock = self.wallClock ?: @"";
    [clock drawAtPoint:NSMakePoint(W - 7 - [clock sizeWithAttributes:ca].width, 57) withAttributes:ca];
}
@end

#pragma mark - T-bar

// Palanca de transición manual. Arrastrar de un extremo al otro pasa Preview a Programa;
// la siguiente transición se hace en sentido contrario, como en una mesa física.
@interface MRTBar : NSView
@end
@implementation MRTBar {
    CGFloat _pos;      // 0 arriba … 1 abajo
    BOOL _atBottom;    // reposo actual
    float _t;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSRect)track { NSRect r = NSInsetRect(self.bounds, 0, 14); r.size.height -= 6; return r; }
- (CGFloat)restPos { return _atBottom ? 1 : 0; }
- (CGFloat)shownPos { return MREngine.shared.tbarActive ? _pos : self.restPos; }
- (void)dragTo:(NSEvent *)event
{
    NSRect tr = self.track;
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y;
    _pos = MAX(0, MIN(1, (y - NSMinY(tr)) / MAX(1, tr.size.height)));
    _t = _atBottom ? 1 - _pos : _pos;
    MREngine *e = MREngine.shared;
    if (![e tbarSet:_t]) { _pos = self.restPos; _t = 0; }
    else if (_t >= 1) { _atBottom = !_atBottom; _pos = self.restPos; _t = 0; }
    self.needsDisplay = YES;
}
- (void)mouseDown:(NSEvent *)e { if (!MREngine.shared.tbarActive) _pos = self.restPos; [self dragTo:e]; }
- (void)mouseDragged:(NSEvent *)e { [self dragTo:e]; }
- (void)mouseUp:(NSEvent *)e { [MREngine.shared tbarRelease:_t]; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty
{
    NSBezierPath *panel = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, .5, .5) xRadius:9 yRadius:9];
    NSGradient *pg = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:.10] endingColor:[NSColor colorWithWhite:0 alpha:.35]];
    [pg drawInBezierPath:panel angle:90];
    [[NSColor colorWithWhite:1 alpha:.16] setStroke]; [panel stroke];
    NSDictionary *la = @{NSFontAttributeName:[NSFont systemFontOfSize:8 weight:NSFontWeightBold], NSForegroundColorAttributeName:mrDim};
    NSSize ls = [@"T" sizeWithAttributes:la];
    [@"T" drawAtPoint:NSMakePoint(NSMidX(self.bounds) - ls.width / 2, NSMaxY(self.bounds) - ls.height - 1) withAttributes:la];
    NSRect tr = self.track;
    NSRect groove = NSMakeRect(NSMidX(tr) - 4, NSMinY(tr), 8, tr.size.height);
    NSBezierPath *g = [NSBezierPath bezierPathWithRoundedRect:groove xRadius:4 yRadius:4];
    [[NSColor colorWithWhite:0 alpha:.6] setFill]; [g fill];
    [[NSColor colorWithWhite:1 alpha:.14] setStroke]; [g stroke];
    CGFloat p = self.shownPos, hy = NSMinY(tr) + p * tr.size.height;
    BOOL active = MREngine.shared.tbarActive;
    if (active) {   // recorrido hecho, iluminado de rojo a ámbar
        CGFloat from = self.restPos * tr.size.height + NSMinY(tr);
        NSRect lit = NSMakeRect(groove.origin.x, MIN(from, hy), groove.size.width, fabs(hy - from));
        NSGradient *glow = [[NSGradient alloc] initWithStartingColor:programTint endingColor:previewTint];
        [glow drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:lit xRadius:4 yRadius:4] angle:90];
    }
    NSRect handle = NSMakeRect(2, hy - 9, self.bounds.size.width - 4, 18);
    NSBezierPath *h = [NSBezierPath bezierPathWithRoundedRect:handle xRadius:6 yRadius:6];
    NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:.7]; sh.shadowBlurRadius = 5; sh.shadowOffset = NSMakeSize(0, -2);
    [NSGraphicsContext saveGraphicsState]; [sh set];
    NSGradient *metal = [[NSGradient alloc] initWithColorsAndLocations:RGB(250, 252, 255), 0.0, RGB(196, 204, 216), 0.5, RGB(140, 150, 166), 1.0, nil];
    [metal drawInBezierPath:h angle:90];
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithWhite:1 alpha:.8] setStroke]; [h stroke];
    [[NSColor colorWithWhite:0 alpha:.35] setFill];
    NSRectFill(NSMakeRect(NSMinX(handle) + 5, hy - .5, handle.size.width - 10, 1));
}
@end

#pragma mark - Medidor

static void BCUpdateReadout(NSTextField *field,NSString *value){
    if(![field.stringValue isEqualToString:value])field.stringValue=value;
}
@interface MRMeter : NSView
@property (nonatomic) float l, r; // dBFS
@property (nonatomic) BOOL horizontal;   // barras de izquierda a derecha (filas de buses)
@end
@implementation MRMeter
// Keep the exact reading. Redraw only if the visible length of a bar changed.
- (void)setL:(float)value {
    if(fminf(0,fmaxf(-60,_l))!=fminf(0,fmaxf(-60,value)))self.needsDisplay=YES;
    _l=value;
}
- (void)setR:(float)value {
    if(fminf(0,fmaxf(-60,_r))!=fminf(0,fmaxf(-60,value)))self.needsDisplay=YES;
    _r=value;
}
- (void)drawRect:(NSRect)rect
{
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:3 yRadius:3] addClip];
    [[NSColor colorWithWhite:0 alpha:.55] setFill];
    NSRectFill(self.bounds);
    CGFloat w = (self.bounds.size.width - 1) / 2, H = self.bounds.size.height;
    float vals[2] = {self.l, self.r};
    if (self.horizontal) {
        CGFloat W = self.bounds.size.width, h = (H - 1) / 2;
        NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:mrGreen, 0.0, RGB(220, 200, 40), 0.8, mrRed, 1.0, nil];
        for (int i = 0; i < 2; i++) {
            float db = MAX(-60.0f, MIN(0.0f, vals[i]));
            NSRect bar = NSMakeRect(0, i * (h + 1), W * (db + 60) / 60.0, h);
            [NSGraphicsContext saveGraphicsState]; NSRectClip(bar);
            [g drawInRect:NSMakeRect(0, i * (h + 1), W, h) angle:0];
            [NSGraphicsContext restoreGraphicsState];
        }
        return;
    }
    for (int i = 0; i < 2; i++) {
        float db = MAX(-60.0f, MIN(0.0f, vals[i]));
        CGFloat h = H * (db + 60) / 60.0;
        NSRect bar = NSMakeRect(i * (w + 1), 0, w, h);
        NSGradient *g = [[NSGradient alloc] initWithColorsAndLocations:mrGreen, 0.0, RGB(220, 200, 40), 0.8, mrRed, 1.0, nil];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(bar);
        [g drawInRect:NSMakeRect(i * (w + 1), 0, w, H) angle:90];
        [NSGraphicsContext restoreGraphicsState];
    }
}
@end

#pragma mark - Tarjeta de entrada

@class MRMainWindowController;
@interface MRTile : NSView
@property (nonatomic, weak) MRInput *input;
@property (nonatomic, weak) MRMainWindowController *owner;
@property (nonatomic, strong) NSView *header;
@property (nonatomic, strong) NSTextField *titleLabel, *timeLabel;
@property (nonatomic, strong) MRVideoView *video;
@property (nonatomic, strong) MRMeter *vu;                       // señal que llega a esta entrada
@property (nonatomic, strong) NSMutableArray<MRButton *> *ovlButtons;
@property (nonatomic, strong) MRButton *goBtn, *cutBtn, *audioBtn, *loopBtn, *isoBtn, *closeBtn, *gearBtn, *playBtn, *stopBtn, *restartBtn, *zoomBtn;
@property (nonatomic) BOOL collapsed;                          // solo la cabecera
@property (nonatomic, strong) NSArray<NSView *> *collapsedViews; // lo que se ocultó al plegar
@property (nonatomic, strong) CATextLayer *sideTitle;           // título vertical de la caja plegada
- (void)layoutTile;
@property (nonatomic, strong) NSArray<MRButton *> *shotBtns;   // planos de un set virtual
@property (nonatomic, strong) NSArray<MRButton *> *gfxBtns;    // controles de un rótulo animado
@property (nonatomic, strong) NSArray<MRButton *> *callBtns;   // Boig Call: invitación y control de sala (o ◀ ▶ de diapositivas)
@property (nonatomic, strong) MRButton *slideCounter;
@end

@interface MRStrip : NSView
@property (nonatomic, weak) MRInput *input; // nil = master
@property (nonatomic, strong) NSTextField *name,*reading;
@property (nonatomic, strong) NSSlider *fader;
@property (nonatomic, strong) MRMeter *meter;
@property (nonatomic, strong) MRButton *muteBtn, *soloBtn, *followBtn, *gearBtn, *hpBtn;
@property (nonatomic, strong) NSArray<MRButton *> *busBtns;   // M, A, B, C, D, E
@property(nonatomic) NSUInteger outputBus;
@property(nonatomic) BOOL headphones;   // tira de salida de auriculares
@property(nonatomic) BOOL djCaster;     // tira del máster de DJ Caster
@property(nonatomic,copy) void (^openAudio)(void);
- (void)enableBusControls;   // Master: silencio, AFL y auriculares
@end

// Buses que se ven en la mesa (bit 0 = Master, 1–5 = A–E): las entradas solo muestran esos envíos.
static uint32_t gVisibleBuses = 7;

// Fila compacta de un bus auxiliar (A–E): nombre, nivel, medidor horizontal y M · AFL · AUR.
@interface MRBusRow : NSView
@property(nonatomic) NSUInteger bus;
@property(nonatomic,strong) NSTextField *name, *reading;
@property(nonatomic,strong) MRMeter *meter;
@property(nonatomic,strong) MRButton *muteBtn, *soloBtn, *hpBtn;
- (instancetype)initWithBus:(NSUInteger)bus;
- (void)refresh;
@end

@interface MRMainWindowController : NSWindowController <NSWindowDelegate>
- (void)tileClicked:(MRTile *)t;
- (void)tile:(MRTile *)t draggedTo:(NSPoint)center;   // reordenar arrastrando (coordenadas de la matriz)
- (void)tileDropped:(MRTile *)t;
- (BOOL)moveInput:(MRInput *)inp toPosition:(NSInteger)pos;
- (void)openSettings:(MRInput *)input page:(NSString *)page;
- (void)tileContextMenu:(MRTile *)t event:(NSEvent *)e;
- (NSMenu *)tileMenu:(MRTile *)t;
- (void)toggleCollapse:(MRTile *)t;
- (void)showInputMonitor:(MRInput *)input;
- (void)rebuildInputs;
- (void)rebuildMixer;
@end

@implementation MRTile {
    NSColor *_lastTally;
    BOOL _styled;
}
- (void)pickSlide:(NSMenuItem *)it { [MREngine.shared slideGo:it.tag input:self.input]; }
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithInput:(MRInput *)inp owner:(MRMainWindowController *)o
{
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 200, 176)])) return nil;
    _input = inp;
    _owner = o;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:.065].CGColor;styleCard(self);
    self.layer.masksToBounds = NO;   // deja ver el halo de estado
    _header = mkPanel(mrPanel2);
    _header.layer.cornerRadius = 11; _header.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    [self addSubview:_header];
    _titleLabel = mkLabel([NSString stringWithFormat:@"%ld  %@", (long)inp.number, inp.title], 12.5, NSColor.whiteColor);
    _titleLabel.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightBold];
    [_header addSubview:_titleLabel];
    __weak MRTile *ws = self;
    _closeBtn = [MRButton title:@"✕" handler:^(MRButton *b) {
        NSAlert *a = [NSAlert new];
        a.messageText = [NSString stringWithFormat:BCTr(@"¿Quitar la entrada %ld «%@»?"), (long)ws.input.number, ws.input.title];
        [a addButtonWithTitle:BCTr(@"Quitar")];
        [a addButtonWithTitle:BCTr(@"Cancelar")];
        if ([a runModal] == NSAlertFirstButtonReturn) {
            [[MREngine shared] removeInput:ws.input];
            [ws.owner rebuildInputs];
        }
    }];
    _gearBtn=[MRButton title:@"⚙" handler:^(MRButton *b){ [ws.owner openSettings:ws.input page:@"Fuente"]; }];
    _gearBtn.toolTip=BCTr(@"Configurar esta entrada"); [_header addSubview:_gearBtn];
    _zoomBtn=[MRButton title:@"⤢" handler:^(MRButton *b){ [ws.owner showInputMonitor:ws.input]; }];
    _zoomBtn.toolTip=BCTr(@"Ver esta entrada en grande, en una ventana aparte"); [_header addSubview:_zoomBtn];
    _collapsed=[inp.settingsSnapshot[@"mesaCollapsed"] boolValue];
    _vu=[[MRMeter alloc] initWithFrame:NSZeroRect]; _vu.l=_vu.r=-96;
    _vu.toolTip=BCTr(@"Señal de audio que llega a esta entrada (antes del fader)");
    _vu.hidden=(inp.volmeter==NULL);
    _closeBtn.bg = mrPanel2;
    [_header addSubview:_closeBtn];

    _video = [[MRVideoView alloc] initWithFrame:NSMakeRect(0, 20, 200, 112)];
    _video.mode = MRVideoViewInput;
    _video.input = inp;
    [self addSubview:_video];
    _timeLabel = mkLabel(@"", 12, mrText);
    _timeLabel.alignment = NSTextAlignmentCenter;
    _timeLabel.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
    _timeLabel.drawsBackground = YES;
    _timeLabel.backgroundColor = [NSColor colorWithWhite:0 alpha:0.6];
    _timeLabel.hidden = YES;
    [self addSubview:_timeLabel];
    [self addSubview:_vu];

    _ovlButtons = [NSMutableArray array];
    for (int i = 1; i <= 8; i++) {
        MRButton *b = [MRButton title:[NSString stringWithFormat:@"%d", i] handler:^(MRButton *bb) {
            [[MREngine shared] toggleOverlay:i input:ws.input];
        }];
        b.fontSize = 9;
        b.onColour = mrRed;
        b.rightHandler=^(MRButton *button,NSEvent *ev){ [MREngine.shared stageOverlay:i input:ws.input]; };
        b.toolTip=BCTr(@"Clic derecho · Previo. Clic izquierdo · Programa.");
        [_ovlButtons addObject:b];
        [self addSubview:b];
    }
    _goBtn = [MRButton title:@"GO" handler:^(MRButton *b) { [[MREngine shared] quickPlay:ws.input]; }];
    _cutBtn = [MRButton title:@"Cut" handler:^(MRButton *b) { [[MREngine shared] cutTo:ws.input]; }];
    _audioBtn = [MRButton title:@"Audio" handler:^(MRButton *b) {
        MREngine *e = [MREngine shared];
        [e setMuted:![e isMuted:ws.input] input:ws.input];
    }];
    _audioBtn.hidden = (inp.volmeter == NULL);
    _loopBtn = [MRButton title:@"Loop" handler:^(MRButton *b) {
        MREngine *e = [MREngine shared];
        [e setLoop:![e isLoop:ws.input] input:ws.input];
    }];
    _loopBtn.onColour = mrBlue;
    _loopBtn.hidden = inp.kind != MRInputKindVideoFile;
    if(inp.kind==MRInputKindVideoFile){
        _playBtn=[MRButton title:BCTr(@"Reproducir") handler:^(MRButton *b){[MREngine.shared mediaPlayPause:ws.input];}];
        _stopBtn=[MRButton title:@"Stop" handler:^(MRButton *b){[MREngine.shared mediaStop:ws.input];}];
        _restartBtn=[MRButton title:BCTr(@"Reiniciar") handler:^(MRButton *b){[MREngine.shared mediaRestart:ws.input];}];
        _stopBtn.onColour=mrBlue;
        _stopBtn.toolTip=BCTr(@"Detener el clip y retirarlo de sus overlays");
        for(MRButton *b in @[_playBtn,_stopBtn,_restartBtn]){b.fontSize=10;[self addSubview:b];}
    }
    NSDictionary *gfx=BCGraphicState(inp.source);
    if(gfx){
        NSString *mode=gfx[@"mode"]; NSMutableArray *btns=[NSMutableArray array];
        MRButton *(^mk)(NSString *,NSString *,NSString *)=^MRButton *(NSString *t,NSString *cmd,NSString *tip){
            MRButton *b=[MRButton title:t handler:^(MRButton *bb){BCGraphicCommand(ws.input.source,cmd);}];
            b.fontSize=9; b.onColour=mrGreen; b.toolTip=tip; [btns addObject:b]; [self addSubview:b]; return b;
        };
        if([mode isEqual:BCGraphicCountdown]){
            mk(BCTr(@"Iniciar"),@"toggle",BCTr(@"Iniciar o pausar la cuenta atrás"));
            mk(BCTr(@"Reiniciar"),@"reset",BCTr(@"Volver a la duración inicial"));
        } else if([mode isEqual:BCGraphicLower]){
            if([gfx[@"rows"] integerValue]>0){
                mk(@"◀",@"prev",BCTr(@"Fila anterior del CSV"));
                mk((BCUsesEnglish()?@"Replay In":@"Entrada"),@"replay",BCTr(@"Repetir la animación de entrada"));
                mk(@"▶",@"next",BCTr(@"Fila siguiente del CSV"));
            } else mk(BCTr(@"Repetir entrada"),@"replay",BCTr(@"Repetir la animación de entrada"));
        } else {
            mk((BCUsesEnglish()?@"Replay In":@"Entrada"),@"replay",BCTr(@"Repetir la animación de entrada"));
            if([mode isEqual:BCGraphicTicker]) mk(BCTr(@"Recargar CSV"),@"reload",BCTr(@"Volver a leer el archivo de datos"));
        }
        _gfxBtns=btns;
    }
    if([inp.settingsSnapshot[@"mesaVideoCall"] boolValue] && ![inp.settingsSnapshot[@"mesaScreen"] boolValue]){
        NSMutableArray *btns=[NSMutableArray array];
        MRButton *(^mk)(NSString *,NSString *,NSString *)=^MRButton *(NSString *t,NSString *key,NSString *tip){
            MRButton *b=[MRButton title:t handler:^(MRButton *bb){
                NSString *link=BCCallLinks(ws.input.settingsSnapshot)[key]; if(!link.length){NSBeep();return;}
                [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:link forType:NSPasteboardTypeString];
                NSString *old=bb.title; bb.title=BCTr(@"Copiado ✓"); bb.on=YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{bb.title=old;bb.on=NO;});
            }];
            b.fontSize=9; b.onColour=mrGreen; b.toolTip=tip; [btns addObject:b]; [self addSubview:b]; return b;
        };
        mk(BCTr(@"Invitación"),@"invite",BCTr(@"Copiar el enlace para el invitado"));
        mk(BCTr(@"Dirección"),@"director",BCTr(@"Copiar el enlace de control de la sala (dirección)"));
        MRButton *open=[MRButton title:BCTr(@"Abrir sala") handler:^(MRButton *bb){
            NSString *link=BCCallLinks(ws.input.settingsSnapshot)[@"director"]; NSURL *u=link.length?[NSURL URLWithString:link]:nil;
            if(u)[NSWorkspace.sharedWorkspace openURL:u]; else NSBeep();
        }];
        open.fontSize=9; open.toolTip=BCTr(@"Abrir el control de la sala en el navegador"); [btns addObject:open]; [self addSubview:open];
        MRButton *screen=[MRButton title:BCTr(@"Pantalla") handler:^(MRButton *bb){
            MREngine *e=[MREngine shared]; NSString *url=BCCallLinks(ws.input.settingsSnapshot)[@"screen"];
            if(!url.length){NSBeep();return;}
            for(MRInput *i in e.inputs) if([i.settingsSnapshot[@"mesaScreenURL"] isEqual:url]){[e setPreview:i];return;} // ya existe: a previo
            MRInput *added=[e addInputKind:MRInputKindBrowser title:[ws.input.title stringByAppendingString:BCTr(@" · Pantalla")]
                settings:@{@"url":url,@"mesaScreenURL":url,@"mesaVideoCall":@YES,@"mesaScreen":@YES,@"mesaReturnFeed":@NO,@"width":@1920,@"height":@1080}];
            if(added){[ws.owner rebuildInputs];[e setPreview:added];} else NSBeep();
        }];
        screen.fontSize=9; screen.toolTip=BCTr(@"Recibir la pantalla o presentación que comparta este invitado como entrada aparte"); [btns addObject:screen]; [self addSubview:screen];
        _callBtns=btns;
    }
    if(BCIsSlidesInput(inp.settingsSnapshot)){
        // Diapositivas: primera, anterior, «3/20» (elegir) y siguiente.
        NSMutableArray *btns=[NSMutableArray array];
        MRButton *(^mk)(NSString *,NSInteger,NSString *)=^MRButton *(NSString *t,NSInteger d,NSString *tip){
            MRButton *b=[MRButton title:t handler:^(MRButton *bb){ MREngine *e=MREngine.shared; if(d==-100)[e slideGo:0 input:ws.input]; else [e slideStep:d input:ws.input]; }];
            b.fontSize=10; b.toolTip=tip; [btns addObject:b]; [self addSubview:b]; return b;
        };
        mk(@"⏮",-100,BCTr(@"Primera diapositiva"));
        mk(@"◀",-1,BCTr(@"Diapositiva anterior (Re Pág)"));
        MRButton *count=[MRButton title:@"1/1" handler:^(MRButton *bb){
            NSArray *slides=BCSlidePaths(ws.input.settingsSnapshot); NSMenu *m=[NSMenu new];
            for(NSUInteger k=0;k<slides.count;k++){
                NSMenuItem *it=[m addItemWithTitle:[NSString stringWithFormat:BCTr(@"Diapositiva %lu"),(unsigned long)k+1] action:@selector(pickSlide:) keyEquivalent:@""];
                it.target=ws; it.tag=k; it.state=k==(NSUInteger)[ws.input.settingsSnapshot[@"mesaSlideIndex"] integerValue];
                NSImage *thumb=[[NSImage alloc] initWithContentsOfFile:slides[k]]; if(thumb){ thumb.size=NSMakeSize(96,54); it.image=thumb; }
            }
            [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(bb.bounds)+2) inView:bb];
        }];
        count.fontSize=10; count.toolTip=BCTr(@"Elegir diapositiva"); [btns addObject:count]; [self addSubview:count]; _slideCounter=count;
        mk(@"▶",1,BCTr(@"Diapositiva siguiente (Av Pág)"));
        _callBtns=btns;
    }
    _isoBtn = [MRButton title:@"●" handler:^(MRButton *b) {
        MREngine *e = [MREngine shared];
        if(e.multicorderActive) return;
        NSNumber *n = @(ws.input.number);
        if ([e.multicorderInputs containsObject:n]) [e.multicorderInputs removeObject:n];
        else [e.multicorderInputs addObject:n];
    }];
    _isoBtn.onColour = mrRed;
    _isoBtn.toolTip = BCTr(@"Grabar esta entrada en el MultiCorder");
    for (MRButton *b in @[_goBtn, _cutBtn, _audioBtn, _loopBtn, _isoBtn]) {
        b.fontSize = 9;
        [self addSubview:b];
    }
    [self layoutTile];
    return self;
}

- (void)layoutTile
{
    CGFloat W = self.bounds.size.width;
    // Plegada: tira estrecha a lo alto, con el título en vertical; el resto se oculta (y el vídeo deja de dibujarse).
    if (_collapsed && !_collapsedViews) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSView *v in self.subviews) if (v != _header && !v.hidden) { [a addObject:v]; v.hidden = YES; }
        _collapsedViews = a;
    } else if (!_collapsed && _collapsedViews) { for (NSView *v in _collapsedViews) v.hidden = NO; _collapsedViews = nil; }
    _titleLabel.hidden = _collapsed; _closeBtn.hidden = _collapsed;
    if (_collapsed) {
        CGFloat H = self.bounds.size.height;
        _header.frame = NSMakeRect(0, 0, W, H);
        _header.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner | kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
        _gearBtn.frame = NSMakeRect((W - 23) / 2, H - 24, 23, 18);
        _zoomBtn.frame = NSMakeRect((W - 23) / 2, H - 46, 23, 18);
        if (!_sideTitle) {
            _sideTitle = [CATextLayer layer];
            _sideTitle.fontSize = 12.5; _sideTitle.font = (__bridge CFTypeRef)[NSFont systemFontOfSize:12.5 weight:NSFontWeightBold];
            _sideTitle.foregroundColor = NSColor.whiteColor.CGColor; _sideTitle.contentsScale = self.window.backingScaleFactor ?: 2;
            _sideTitle.truncationMode = kCATruncationEnd;
            [_header.layer addSublayer:_sideTitle];
        }
        _sideTitle.hidden = NO;
        _sideTitle.string = [NSString stringWithFormat:@"%ld  %@", (long)_input.number, _input.title];
        CGFloat len = MAX(20, H - 58);
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        _sideTitle.bounds = CGRectMake(0, 0, len, 18);
        _sideTitle.position = CGPointMake(W / 2 + 1, _header.isFlipped ? 8 + len / 2 : H - 8 - len / 2);
        _sideTitle.affineTransform = CGAffineTransformMakeRotation(_header.isFlipped ? M_PI_2 : -M_PI_2);
        [CATransaction commit];
        return;
    }
    _sideTitle.hidden = YES;
    _header.frame = NSMakeRect(0, 0, W, 24);
    _header.layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    _titleLabel.frame = NSMakeRect(8, 3, W - 84, 18);
    _zoomBtn.frame=NSMakeRect(W-73,3,23,18);
    _gearBtn.frame=NSMakeRect(W-48,3,23,18);
    _closeBtn.frame = NSMakeRect(W - 22, 4, 16, 16);
    CGFloat vh = floor(W * 9 / 16);
    _video.frame = NSMakeRect(0, 24, W, vh);
    _timeLabel.frame = NSMakeRect(W - 88, 24 + vh - 20, 72, 17);
    _vu.frame = NSMakeRect(W - 13, 27, 10, vh - 6);
    CGFloat y1 = 24 + vh + 4, y2 = y1 + 19, bw = 17;
    BOOL compact=MREngine.shared.compactOverlays;
    for(int i=0;i<8;i++){
        _ovlButtons[i].hidden=compact && i>=4;
        _ovlButtons[i].fontSize=compact?12:9;
        _ovlButtons[i].frame=compact?NSMakeRect(3+(i%2)*38,i<2?y1:y2,36,17):NSMakeRect(3+(i%4)*(bw+2),i<4?y1:y2,bw,17);
    }
    CGFloat x = 3 + 4 * (bw + 2) + 4;
    _goBtn.frame = NSMakeRect(x, y1, 30, 17);
    _cutBtn.frame = NSMakeRect(x + 32, y1, 30, 17);
    _isoBtn.frame = NSMakeRect(x + 64, y1, 20, 17);
    _audioBtn.frame = NSMakeRect(x, y2, 40, 17);
    _loopBtn.frame = NSMakeRect(x + 42, y2, 36, 17);
    if(_shotBtns.count){
        NSUInteger n=_shotBtns.count; CGFloat w=floor((W-4-2*(n-1))/n), y=y2+19;
        for(NSUInteger k=0;k<n;k++) _shotBtns[k].frame=NSMakeRect(3+k*(w+2),y,w,18);
    }
    if(_gfxBtns.count){
        NSUInteger n=_gfxBtns.count; CGFloat w=floor((W-4-2*(n-1))/n), y=y2+19;
        for(NSUInteger k=0;k<n;k++) _gfxBtns[k].frame=NSMakeRect(3+k*(w+2),y,w,18);
    }
    if(_callBtns.count){
        NSUInteger n=_callBtns.count; CGFloat w=floor((W-4-2*(n-1))/n), y=y2+19;
        for(NSUInteger k=0;k<n;k++) _callBtns[k].frame=NSMakeRect(3+k*(w+2),y,w,18);
    }
    if(_stopBtn){
        CGFloat w=floor((W-10)/3), y=y2+19;
        _playBtn.frame=NSMakeRect(3,y,w,18); _stopBtn.frame=NSMakeRect(5+w,y,w,18); _restartBtn.frame=NSMakeRect(7+2*w,y,w,18);
    }
}

- (void)setFrameSize:(NSSize)s
{
    [super setFrameSize:s];
    [self layoutTile];
}

- (void)refresh
{
    MREngine *e = [MREngine shared];
    [_video syncTileVisibility];
    if(self.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(self.visibleRect))return;
    MRInput *inp = self.input;
    if (!inp.source) return;
    BOOL onAir = e.programInput == inp, cued = e.previewInput == inp;
    NSColor *hc = onAir ? programTint : cued ? previewTint : nil;
    // Cabecera con el color de estado y halo alrededor de la miniatura, como un piloto de tally.
    if(!_styled || _lastTally!=hc){
        _lastTally=hc;_styled=YES;
        self.header.layer.backgroundColor = hc ? [hc colorWithAlphaComponent:.78].CGColor : [NSColor colorWithWhite:1 alpha:.09].CGColor;
        self.layer.borderWidth = hc ? 2 : 1;
        self.layer.borderColor = hc ? hc.CGColor : [NSColor colorWithWhite:1 alpha:.13].CGColor;
        self.layer.shadowColor = (hc ?: NSColor.blackColor).CGColor;
        self.layer.shadowOpacity = onAir ? .9 : cued ? .7 : .5;
        self.layer.shadowRadius = hc ? 12 : 6;
        self.layer.shadowOffset = hc ? CGSizeZero : CGSizeMake(0, -3);
    }
    NSString *name=[NSString stringWithFormat:@"%ld  %@",(long)inp.number,inp.title];
    if(![self.titleLabel.stringValue isEqual:name])self.titleLabel.stringValue=name;
    if (self.slideCounter) {
        NSString *t = [NSString stringWithFormat:@"%ld/%lu", (long)[inp.settingsSnapshot[@"mesaSlideIndex"] integerValue] + 1, (unsigned long)BCSlidePaths(inp.settingsSnapshot).count];
        if (![self.slideCounter.title isEqual:t]) self.slideCounter.title = t;
    }
    for (int i = 0; i < 8; i++)
        tallyOverlay(self.ovlButtons[i],[e overlayInput:i+1]==inp,[e previewOverlay:i+1]==inp);
    if (inp.volmeter) self.audioBtn.on = ![e isMuted:inp];
    if (inp.volmeter) {
        BOOL fresh = NSProcessInfo.processInfo.systemUptime - inp.peakTime < .35; // sin datos = sin señal
        float l = fresh ? inp.inputPeakL : -96, r = fresh ? inp.inputPeakR : -96;
        if (fabsf(l - self.vu.l) > .3 || fabsf(r - self.vu.r) > .3) { self.vu.l = l; self.vu.r = r; self.vu.needsDisplay = YES; }
    }
    if (inp.kind == MRInputKindVideoFile) {
        enum obs_media_state state=obs_source_media_get_state(inp.source);
        self.stopBtn.on=state==OBS_MEDIA_STATE_STOPPED;
        NSString *transport=state==OBS_MEDIA_STATE_PLAYING?BCTr(@"Pausa"):BCTr(@"Reproducir");
        if(![self.playBtn.title isEqual:transport]){self.playBtn.title=transport;self.playBtn.needsDisplay=YES;}
        self.loopBtn.on = [e isLoop:inp];
        MRMediaTime time = [e mediaTimeForInput:inp];
        self.timeLabel.hidden = time.durationMs <= 0;
        if (!self.timeLabel.hidden) showRemaining(self.timeLabel, time);
    }
    NSDictionary *gfx=self.gfxBtns.count?BCGraphicState(inp.source):nil;
    if([gfx[@"mode"] isEqual:BCGraphicCountdown]){
        MRButton *b=self.gfxBtns.firstObject; BOOL run=[gfx[@"running"] boolValue];
        NSString *t=run?BCTr(@"Pausa"):BCTr(@"Iniciar"); b.on=run;
        if(![b.title isEqual:t]){b.title=t;b.needsDisplay=YES;}
        long left=(long)ceil([gfx[@"remaining"] doubleValue]);
        self.timeLabel.hidden=NO; self.timeLabel.stringValue=[NSString stringWithFormat:@"%02ld:%02ld",left/60,left%60];
    } else if([gfx[@"rows"] integerValue]>0 && self.gfxBtns.count==3){
        self.timeLabel.hidden=NO; self.timeLabel.stringValue=[NSString stringWithFormat:@"%@/%@",gfx[@"row"],gfx[@"rows"]];
    }
    if(self.shotBtns.count){
        NSUInteger shot=[inp.settingsSnapshot[@"shot"] unsignedIntegerValue];
        for(NSUInteger k=0;k<self.shotBtns.count;k++) self.shotBtns[k].on=k==shot;
    }
    if (self.collapsed) self.timeLabel.hidden = YES;
    self.isoBtn.on = [e.multicorderInputs containsObject:@(inp.number)];
    self.isoBtn.enabled=!e.multicorderActive; self.closeBtn.enabled=!(e.multicorderActive && self.isoBtn.on);
}

- (void)mouseDown:(NSEvent *)e
{
    if (e.clickCount == 2) { [[MREngine shared] quickPlay:self.input]; return; }
    // Clic: a Preview. Arrastrar: recolocar la caja en la matriz.
    NSPoint start = e.locationInWindow; NSRect origin = self.frame; BOOL dragging = NO;
    NSView *grid = self.superview;
    // La caja sigue al ratón en coordenadas de la matriz, así acompaña al desplazamiento automático
    // (arrastrar la 18 hasta la 1 aunque haya que subir); con el ratón quieto en el borde la matriz sigue desplazándose.
    NSPoint grab = [grid convertPoint:start fromView:nil]; grab.x -= origin.origin.x; grab.y -= origin.origin.y;
    NSEvent *last = nil;
    [NSEvent startPeriodicEventsAfterDelay:.05 withPeriod:.05];
    for (;;) {
        NSEvent *ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp | NSEventMaskPeriodic];
        if (ev.type == NSEventTypeLeftMouseUp) break;
        if (ev.type == NSEventTypePeriodic) { if (!dragging || !last) continue; [grid autoscroll:last]; }
        else {
            last = ev;
            CGFloat dx = ev.locationInWindow.x - start.x, dy = ev.locationInWindow.y - start.y;
            if (!dragging && hypot(dx, dy) < 6) continue;
            if (!dragging) {
                dragging = YES; [grid addSubview:self positioned:NSWindowAbove relativeTo:nil];
                self.alphaValue = .86; self.layer.zPosition = 10; [NSCursor.closedHandCursor push];
            }
            [grid autoscroll:ev];
        }
        NSPoint p = [grid convertPoint:last.locationInWindow fromView:nil];
        NSRect f = origin; f.origin.x = p.x - grab.x; f.origin.y = p.y - grab.y; self.frame = f;
        [self.owner tile:self draggedTo:NSMakePoint(NSMidX(f), NSMidY(f))];
    }
    [NSEvent stopPeriodicEvents];
    if (dragging) { [NSCursor pop]; self.alphaValue = 1; self.layer.zPosition = 0; [self.owner tileDropped:self]; }
    else [self.owner tileClicked:self];
}
- (void)rightMouseDown:(NSEvent *)e
{
    // Clic derecho en el título: plegar o desplegar la caja. En el resto: menú de la entrada.
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (NSPointInRect(p, self.header.frame)) [self.owner toggleCollapse:self];
    else [self.owner tileContextMenu:self event:e];
}
// Los clics sobre el vídeo (vista OpenGL) también seleccionan la entrada
- (NSView *)hitTest:(NSPoint)p
{
    NSView *v = [super hitTest:p];
    return (v == self.video) ? self : v;
}
@end

#pragma mark - Tira de audio

static float db_to_mul(float db) { return db <= -60 ? 0 : powf(10.0f, db / 20.0f); }
static float mul_to_db(float m) { return m <= 0.001f ? -60 : 20.0f * log10f(m); }

@implementation MRStrip
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithInput:(MRInput *)inp
{
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 66, 260)])) return nil;
    _input = inp;
    self.wantsLayer = YES;
    self.layer.backgroundColor = mrPanel.CGColor;styleCard(self);
    NSString *n = inp ? [NSString stringWithFormat:@"%ld %@", (long)inp.number, inp.title] : @"Master";
    _name = mkLabel(n, 10, inp ? mrText : mrGreen);
    _name.alignment = NSTextAlignmentCenter;
    [self addSubview:_name];
    _reading=mkLabel(@"−∞ dB",10,mrDim);_reading.alignment=NSTextAlignmentCenter;_reading.font=[NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];[self addSubview:_reading];
    _fader = [NSSlider sliderWithValue:0 minValue:-60 maxValue:10 target:self action:@selector(faderMoved:)];
    _fader.vertical = YES;_fader.trackFillColor=RGB(101,214,199);
    _fader.controlSize = NSControlSizeSmall;
    [self addSubview:_fader];
    _meter = [MRMeter new];
    [self addSubview:_meter];
    if (inp) {
        _fader.doubleValue = mul_to_db([[MREngine shared] volumeOf:inp]);
        __weak MRStrip *ws = self;
        _muteBtn = [MRButton title:@"Mute" handler:^(MRButton *b) {
            MREngine *e = [MREngine shared];
            [e setMuted:![e isMuted:ws.input] input:ws.input];
        }];
        NSMutableArray *buses=[NSMutableArray array];
        NSArray *letters=BCBusOutputs.busLetters;
        for(NSUInteger bus=0;bus<letters.count;bus++) {
            MRButton *b=[MRButton title:letters[bus] handler:^(MRButton *btn) {
                [ws.input setBus:bus on:![ws.input onBus:bus]]; [[MREngine shared] updateMixersFor:ws.input];
                if(bus>2) [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
            }];
            b.toolTip=bus?[NSString stringWithFormat:BCTr(@"Enviar al Bus %@ (pista %lu)"),letters[bus],(unsigned long)bus+1]:BCTr(@"Enviar al Master (programa, grabación, emisión)");
            [buses addObject:b];
        }
        _busBtns=buses;
        _hpBtn=[MRButton title:BCTr(@"Aur.") handler:^(MRButton *b){ ws.input.monitorWhenIdle=!ws.input.monitorWhenIdle; [MREngine.shared refreshMonitoring]; }];
        _hpBtn.toolTip=BCTr(@"Escuchar esta entrada en Auriculares (sin Solo). El volumen propio de auriculares está en ⚙.");
        _soloBtn=[MRButton title:BCTr(@"Solo") handler:^(MRButton *b){[MREngine.shared toggleSolo:ws.input additive:NO];}];
        _soloBtn.rightHandler=^(MRButton *b,NSEvent *ev){[MREngine.shared toggleSolo:ws.input additive:YES];};
        _followBtn=[MRButton title:@"Follow" handler:^(MRButton *b){ws.input.followProgram=!ws.input.followProgram;[MREngine.shared updateMixersFor:ws.input];}];
        _gearBtn=[MRButton title:@"⚙" handler:^(MRButton *b){if(ws.openAudio)ws.openAudio();}];
        _gearBtn.toolTip=BCTr(@"Ajustes de audio de esta entrada");
        _muteBtn.toolTip=BCTr(@"Silenciar esta entrada en Master y en todos sus buses");
        _soloBtn.toolTip=BCTr(@"Escuchar en auriculares. Clic derecho para añadir o quitar de una escucha múltiple.");
        _followBtn.toolTip=BCTr(@"Abrir los envíos de esta entrada al tomarla en Programa, capa visible u overlay");
        _muteBtn.onColour=mrRed;_soloBtn.onColour=mrOrange;
        _hpBtn.onColour=mrBlue;
        for (MRButton *b in [@[_muteBtn,_soloBtn,_followBtn,_hpBtn,_gearBtn] arrayByAddingObjectsFromArray:_busBtns]) {
            b.fontSize = 10;
            [self addSubview:b];
        }
    } else {
        _fader.hidden = YES;
    }
    return self;
}
- (void)enableBusControls
{
    NSUInteger bus=self.outputBus;
    _muteBtn=[MRButton title:@"M" handler:^(MRButton *b){ MREngine *e=MREngine.shared; [e setBus:bus muted:![e isBusMuted:bus]]; }];
    _soloBtn=[MRButton title:@"AFL" handler:^(MRButton *b){ [MREngine.shared toggleBusSolo:bus additive:NO]; }];
    _soloBtn.rightHandler=^(MRButton *b,NSEvent *ev){ [MREngine.shared toggleBusSolo:bus additive:YES]; };
    _hpBtn=[MRButton title:BCTr(@"AUR") handler:^(MRButton *b){ [MREngine.shared toggleBusHeadphones:bus]; }];
    _muteBtn.toolTip=bus?BCTr(@"Silenciar este bus (las entradas conservan sus envíos)"):BCTr(@"Silenciar el Master: deja de sonar en emisión, grabación y salida del Master");
    _soloBtn.toolTip=BCTr(@"AFL: escuchar solo esta mezcla en auriculares. Clic derecho para sumarla a otras escuchas.");
    _hpBtn.toolTip=BCTr(@"Escuchar esta mezcla en auriculares junto con lo demás");
    _muteBtn.onColour=mrRed; _soloBtn.onColour=mrOrange; _hpBtn.onColour=mrBlue;
    for(MRButton *b in @[_muteBtn,_soloBtn,_hpBtn]){ b.fontSize=10; [self addSubview:b]; }
    [self setFrameSize:self.frame.size];
}
- (void)setHeadphones:(BOOL)on
{
    _headphones=on;
    _fader.hidden=!on; _meter.hidden=on;
    _fader.minValue=-60; _fader.maxValue=3;
    _fader.doubleValue=mul_to_db(MREngine.shared.headphonesVolume);
    _fader.toolTip=BCTr(@"Volumen general de auriculares");
    [self setFrameSize:self.frame.size];
}
- (void)setDjCaster:(BOOL)on
{
    _djCaster=on;
    _fader.hidden=NO; _fader.minValue=-60; _fader.maxValue=10;
    _fader.doubleValue=BCSoundboard.shared.masterDb;
    _fader.trackFillColor=BCLitYellow();
    _fader.toolTip=BCTr(@"Máster de DJ Caster: todo lo que sale de sus botones y de las listas A y B");
    __weak MRStrip *ws=self;
    _muteBtn=[MRButton title:@"Mute" handler:^(MRButton *b){ BCSoundboard.shared.masterMuted=!BCSoundboard.shared.masterMuted; [ws refresh]; }];
    _muteBtn.onColour=mrRed; _muteBtn.fontSize=10; _muteBtn.toolTip=BCTr(@"Silenciar todo DJ Caster");
    _gearBtn=[MRButton title:BCTr(@"Abrir") handler:^(MRButton *b){ [BCSoundboard.shared show]; }];
    _gearBtn.fontSize=10; _gearBtn.toolTip=BCTr(@"Abrir DJ Caster");
    [self addSubview:_muteBtn]; [self addSubview:_gearBtn];
    _name.stringValue=@"DJ Caster"; _name.textColor=BCLitYellow(); _name.toolTip=BCTr(@"Máster de DJ Caster");
    [self setFrameSize:self.frame.size];
}
- (void)faderMoved:(NSSlider *)s
{
    if (self.djCaster) { BCSoundboard.shared.masterDb=s.doubleValue; return; }
    if (self.input) [[MREngine shared] setVolume:db_to_mul((float)s.doubleValue) input:self.input];
    else if (self.headphones) {
        MREngine.shared.headphonesVolume=db_to_mul((float)s.doubleValue);
        NSMutableDictionary *g=[MREngine.generalSettings mutableCopy]; g[@"headphonesVolume"]=@(MREngine.shared.headphonesVolume);
        [MREngine saveGeneralSettings:g];
    }
}
- (void)setFrameSize:(NSSize)sz
{
    [super setFrameSize:sz];
    CGFloat W = sz.width, H = sz.height;
    _name.frame = NSMakeRect(3,3,W-(self.input?24:6),15);
    if (self.djCaster) {
        _reading.frame=NSMakeRect(2,20,W-4,14);
        CGFloat top=40, bottom=52;
        _fader.frame=NSMakeRect(4,top,22,MAX(1,H-top-bottom));
        _meter.frame=NSMakeRect(32,top+4,W-38,MAX(1,H-top-bottom-8));
        _muteBtn.frame=NSMakeRect(4,H-48,W-8,20); _gearBtn.frame=NSMakeRect(4,H-25,W-8,20);
        return;
    }
    _gearBtn.frame=NSMakeRect(W-21,2,18,17);
    _reading.frame=NSMakeRect(2,20,W-4,14);
    NSMutableArray<MRButton *> *shown=[NSMutableArray array];
    for(NSUInteger k=0;k<_busBtns.count;k++){ BOOL vis=(gVisibleBuses>>k)&1; _busBtns[k].hidden=!vis; if(vis) [shown addObject:_busBtns[k]]; }
    NSUInteger rows=(shown.count+2)/3;
    CGFloat top = 40, bottom = self.input ? 4+23*rows : (!self.headphones && _muteBtn ? 74 : 10);
    _fader.frame = NSMakeRect(self.headphones?(W-22)/2:4, top, 22, MAX(1,H - top - bottom));
    _meter.frame=NSMakeRect(self.input?30:16,top+4,self.input?14:W-32,MAX(1,H-top-bottom-8));
    if (self.input) {
        CGFloat bw=W-51;
        _muteBtn.frame=NSMakeRect(47,top,bw,20);
        _soloBtn.frame=NSMakeRect(47,top+23,bw,20);
        _followBtn.frame=NSMakeRect(47,top+46,bw,20);
        _hpBtn.frame=NSMakeRect(47,top+69,bw,20);
        CGFloat w=(W-12)/3;
        for(NSUInteger k=0;k<shown.count;k++)
            shown[k].frame=NSMakeRect(3+(k%3)*(w+3),H-23*(rows-k/3)-1,w,20);
    } else if (!self.headphones && _muteBtn) {
        _muteBtn.frame=NSMakeRect(4,H-70,W-8,20); _soloBtn.frame=NSMakeRect(4,H-47,W-8,20); _hpBtn.frame=NSMakeRect(4,H-24,W-8,20);
    }
}
- (void)refresh
{
    MREngine *e = [MREngine shared];
    if (self.djCaster) {
        BCSoundboard *sb=BCSoundboard.shared; BOOL muted=sb.masterMuted; float pk=muted?-96:[sb outputPeakDb];
        self.meter.l=self.meter.r=pk;
        if(fabs(self.fader.doubleValue-sb.masterDb)>.05 && !self.fader.highlighted) self.fader.doubleValue=sb.masterDb;
        double db=sb.masterDb; BCUpdateReadout(self.reading,muted?@"Mute":db<=-60?@"−∞ dB":[NSString stringWithFormat:@"%+.1f dB",db]);
        self.muteBtn.on=muted;
        return;
    }
    if (self.headphones) {
        float db=mul_to_db(e.headphonesVolume);
        if(fabs(self.fader.doubleValue-db)>.05 && !self.fader.highlighted) self.fader.doubleValue=db;
        BCUpdateReadout(self.reading,db<=-60?@"−∞ dB":[NSString stringWithFormat:@"%.1f dB",db]);
        NSString *tip=[NSString stringWithFormat:BCTr(@"Auriculares · %@"),MREngine.generalSettings[@"monitorName"] ?: BCTr(@"Salida predeterminada del Mac")];
        if(![self.name.toolTip isEqual:tip]) self.name.toolTip=tip;
        return;
    }
    if (!self.input) {
        self.meter.l=[e busPeak:self.outputBus right:NO];
        self.meter.r=[e busPeak:self.outputBus right:YES];
        NSString *dev=[BCBusOutputs.shared deviceNameForBus:self.outputBus], *err=[BCBusOutputs.shared errorForBus:self.outputBus];
        NSString *tip=err ?: dev ? [BCTr(@"Sale por ") stringByAppendingString:dev] : BCTr(@"Sin salida física. Elige un dispositivo en Configuración → Salidas de audio.");
        if(![self.name.toolTip isEqual:tip]) self.name.toolTip=tip;
        if(self.muteBtn){ self.muteBtn.on=[e isBusMuted:self.outputBus]; self.soloBtn.on=[e busSoloActive:self.outputBus]; self.hpBtn.on=[e busInHeadphones:self.outputBus]; }
    } else {
        BOOL muted = [e isMuted:self.input];
        BOOL fresh = NSProcessInfo.processInfo.systemUptime - self.input.peakTime < .35;
        self.meter.l = (muted || !fresh) ? -96 : self.input.peakL;
        self.meter.r = (muted || !fresh) ? -96 : self.input.peakR;
        self.muteBtn.on = muted;
        self.soloBtn.on=self.input.soloActive;
        self.followBtn.on=self.input.followProgram;
        NSString *solo=self.input.soloPFL?@"Solo PFL":@"Solo AFL";
        if(![self.soloBtn.title isEqual:solo]){self.soloBtn.title=solo;self.soloBtn.needsDisplay=YES;}
        for(NSUInteger k=0;k<self.busBtns.count;k++) self.busBtns[k].on=[self.input onBus:k];
        self.hpBtn.on=self.input.monitorWhenIdle;
    }
    float db=self.input?mul_to_db([e volumeOf:self.input]):MAX(self.meter.l,self.meter.r);
    if(self.input){
        if(fabs(self.fader.doubleValue-db)>.05)self.fader.doubleValue=db;
        NSString *name=[NSString stringWithFormat:@"%ld %@",(long)self.input.number,self.input.title];if(![name isEqual:self.name.stringValue])self.name.stringValue=name;
    }
    BCUpdateReadout(self.reading,db<=-60?@"−∞ dB":[NSString stringWithFormat:@"%.1f dB",db]);
}
@end

@implementation MRBusRow
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithBus:(NSUInteger)bus
{
    if(!(self=[super initWithFrame:NSMakeRect(0,0,150,44)])) return nil;
    _bus=bus;
    _name=mkLabel([@"Bus " stringByAppendingString:BCBusOutputs.busLetters[bus]],10,mrBlue); [self addSubview:_name];
    _reading=mkLabel(@"−∞",9,mrDim); _reading.alignment=NSTextAlignmentRight;
    _reading.font=[NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular]; [self addSubview:_reading];
    _meter=[MRMeter new]; _meter.horizontal=YES; [self addSubview:_meter];
    _muteBtn=[MRButton title:@"M" handler:^(MRButton *b){ MREngine *e=MREngine.shared; [e setBus:bus muted:![e isBusMuted:bus]]; }];
    _soloBtn=[MRButton title:@"AFL" handler:^(MRButton *b){ [MREngine.shared toggleBusSolo:bus additive:NO]; }];
    _soloBtn.rightHandler=^(MRButton *b,NSEvent *ev){ [MREngine.shared toggleBusSolo:bus additive:YES]; };
    _hpBtn=[MRButton title:BCTr(@"AUR") handler:^(MRButton *b){ [MREngine.shared toggleBusHeadphones:bus]; }];
    _muteBtn.toolTip=BCTr(@"Silenciar este bus (las entradas conservan sus envíos)");
    _soloBtn.toolTip=BCTr(@"AFL: escuchar solo este bus en auriculares. Clic derecho para sumarlo a otras escuchas.");
    _hpBtn.toolTip=BCTr(@"Escuchar este bus en auriculares junto con lo demás");
    _muteBtn.onColour=mrRed; _soloBtn.onColour=mrOrange; _hpBtn.onColour=mrBlue;
    for(MRButton *b in @[_muteBtn,_soloBtn,_hpBtn]){ b.fontSize=9.5; [self addSubview:b]; }
    return self;
}
- (void)setFrameSize:(NSSize)sz
{
    [super setFrameSize:sz];
    CGFloat W=sz.width, H=sz.height, bw=30, x=W-3*bw-8;
    _name.frame=NSMakeRect(6,3,x-6,14);
    _muteBtn.frame=NSMakeRect(x,2,bw,18); _soloBtn.frame=NSMakeRect(x+bw+2,2,bw,18); _hpBtn.frame=NSMakeRect(x+2*(bw+2),2,bw,18);
    CGFloat my=MIN(H-10,26);
    _reading.frame=NSMakeRect(W-40,my-2,36,12);
    _meter.frame=NSMakeRect(6,my,W-50,7);
}
- (void)refresh
{
    MREngine *e=MREngine.shared;
    BOOL muted=[e isBusMuted:_bus];
    _meter.l=muted?-96:[e busPeak:_bus right:NO]; _meter.r=muted?-96:[e busPeak:_bus right:YES];
    float db=MAX(_meter.l,_meter.r); BCUpdateReadout(_reading,muted?@"mute":db<=-60?@"−∞":[NSString stringWithFormat:@"%.0f",db]);
    _muteBtn.on=muted; _soloBtn.on=[e busSoloActive:_bus]; _hpBtn.on=[e busInHeadphones:_bus];
    NSString *dev=[BCBusOutputs.shared deviceNameForBus:_bus], *err=[BCBusOutputs.shared errorForBus:_bus];
    NSString *tip=err ?: dev ? [BCTr(@"Sale por ") stringByAppendingString:dev] : BCTr(@"Sin salida física. Elige un dispositivo en Configuración → Salidas de audio.");
    if(![_name.toolTip isEqual:tip]) _name.toolTip=tip;
}
- (void)drawRect:(NSRect)dirty
{
    [[NSColor colorWithWhite:1 alpha:.06] setFill]; NSRectFill(NSMakeRect(4,NSHeight(self.bounds)-1,NSWidth(self.bounds)-8,1));
}
@end

#pragma mark - Ventana principal

@interface MRExternalWindow : NSWindow
@end
@implementation MRExternalWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { [self close]; }
- (void)keyDown:(NSEvent *)event
{
    if (event.keyCode==53) [self close]; else [super keyDown:event];
}
@end

@interface MRRoot : NSView
@property(nonatomic) BOOL backdrop;
@property (nonatomic, copy) void (^onLayout)(void);
@end
@interface BCCarbonView : NSView
@end
@implementation BCCarbonView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
// Fondo de las ventanas separadas (mezclador y listas): el mismo negro de DJ Caster con un filo de luz arriba.
- (void)drawRect:(NSRect)dirty
{
    [BCThemeBg() setFill]; NSRectFill(dirty);
    [[NSColor colorWithWhite:1 alpha:.06] setFill]; NSRectFill(NSMakeRect(0, 0, NSWidth(self.bounds), 1));
}
@end

@implementation MRRoot
- (BOOL)isFlipped { return YES; }
// Fondo de la mesa: negro liso, como DJ Caster.
- (void)drawRect:(NSRect)dirty
{
    if (!self.backdrop) return;
    [mrBg setFill]; NSRectFill(dirty);
}
- (void)layout
{
    [super layout];
    if (self.onLayout) self.onLayout();
}
@end

@interface BCMultiview : NSView
@property(nonatomic) NSInteger columns;

@property(nonatomic,copy) NSArray<MRVideoView *> *views;
@property(nonatomic,copy) NSArray<NSTextField *> *labels;
- (void)refresh:(MREngine *)engine;
@end

@implementation BCMultiview
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)frame columns:(NSInteger)columns {
    if(!(self=[super initWithFrame:frame])) return nil;
    _columns=columns; NSMutableArray *views=[NSMutableArray array],*labels=[NSMutableArray array];
    for(NSInteger n=0;n<columns*columns;n++) {
        MRVideoView *video=[[MRVideoView alloc] initWithFrame:NSZeroRect];
        video.mode=n==0?MRVideoViewProgram:n==1?MRVideoViewPreview:MRVideoViewInput;
        video.measurePresentation=n==0; [self addSubview:video]; [views addObject:video];
        NSTextField *label=mkLabel(@"",12,n==0?mrGreen:n==1?mrOrange:mrText);
        [self addSubview:label]; [labels addObject:label];
    }
    _views=views; _labels=labels; return self;
}
- (void)layout {
    [super layout]; CGFloat w=self.bounds.size.width/_columns,h=self.bounds.size.height/_columns;
    for(NSInteger n=0;n<_views.count;n++) {
        CGFloat x=(n%_columns)*w,y=(n/_columns)*h;
        _labels[n].frame=NSMakeRect(x+5,y+2,w-10,18);
        _views[n].frame=NSMakeRect(x+2,y+22,MAX(1,w-4),MAX(1,h-24));
    }
}
- (void)refresh:(MREngine *)engine {
    for(NSInteger n=0;n<_views.count;n++) {
        MRInput *source=n==0?engine.programInput:n==1?engine.previewInput:n-2<engine.inputs.count?engine.inputs[n-2]:nil;
        if(n>=2) _views[n].input=source;
        NSString *name=n==0?BCTr(@"Programa"):n==1?@"Preview":source?[@(source.number) stringValue]:@"";
        NSString *title=source?[NSString stringWithFormat:@"%@   %@",name,source.title]:name;
        if(![_labels[n].stringValue isEqual:title]) _labels[n].stringValue=title;
    }
}
@end

BOOL BCQuitConfirmed = NO;   // cierre ya confirmado (o pedido por la propia app)

@implementation MRMainWindowController {
    NSMutableDictionary<NSValue *, NSWindow *> *_monitors;   // ventanas de «ver en grande»
    MRRoot *_root;
    NSView *_toolbar, *_bottomBar;
    MRButton *_generalButton,*_floatList,*_floatMix,*_matrixButton;
    BCAudioMatrix *_audioMatrix;
    NSSegmentedControl *_workspaceTabs;
    NSTextField *_mixTitle;
    BCPlaylistPanel *_playlist;
    NSWindow *_mixWindow,*_listWindow;
    BOOL _listsSelected,_quitting;
    BCRecovery *_recovery;
    NSDictionary *_bootVideo, *_askedVideo;   // ajustes de vídeo con los que arrancó la mesa y los últimos por los que ya se preguntó
    NSTimer *_recoveryTimer;
    NSInteger _interval;
    BCUsageWindow *_usage;
    NSString *_spacePath;
    NSTextField *_spaceLabel,*_status, *_perf, *_clock, *_pvwLabel, *_pgmLabel, *_presetLabel;
    NSView *_pvwHeader, *_pgmHeader, *_pvwGlow, *_pgmGlow;
    MRVideoView *_pvw, *_pgm;
    NSView *_transCol;NSScrollView *_transScroll;NSTextField *_transitionLabel,*_overlayLabel;
    NSMutableArray<MRButton *> *_transButtons, *_configButtons;
    NSPopover *_transitionPopover;
    NSMutableArray<MRButton *> *_pvwOverlayButtons;
    NSScrollView *_gridScroll, *_mixScroll;
    NSView *_grid, *_mix;
    NSMutableArray<MRTile *> *_tiles;
    NSMutableArray<NSArray *> *_slots;   // huecos de la matriz: @[índice en _tiles, NSValue(rect)]
    NSSegmentedControl *_categories;
    NSPopUpButton *_moreCategories;
    NSSearchField *_inputSearch;
    NSString *_groupFilter;
    NSDictionary *_layoutSettings;
    BCControlSurface *_midi;
    NSMutableArray<MRStrip *> *_strips;
    NSView *_busRack; NSMutableArray<MRBusRow *> *_busRows;   // buses A–E en una sola columna
    MRButton *_recBtn, *_streamBtn, *_mcBtn, *_ftbBtn, *_addBtn;
    BCStudioCheck *_studioCheck;
    uint32_t _lastRenderFrames, _lastRenderLate;
    double _renderAlertUntil;
    MRButton *_checkBtn;
    NSArray<MRButton *> *_panelShortcuts; CGFloat _panelShortcutsX;
    MRTBar *_tbar;
    BOOL _tbarWasActive;
    NSMutableArray<MRButton *> *_outputButtons;
    NSMutableArray<NSTextField *> *_outputDetails;
    MRStudioSettings *_settings;
    MROutputEditor *_outputEditor;
    MRInputSelector *_inputSelector;
    NSWindow *_external;
    MRVideoView *_externalView;
    BCMultiview *_externalGrid;
    NSString *_externalMode;
    BCVirtualOutput *_virtualOut;
    NSTimeInterval _virtualStart;
    NSTimeInterval _nextDiskCheck;
    BOOL _checkingDisk;
    NSNumber *_freeBytes;
    NSTimeInterval _externalStart;
    NSTimer *_timer;
    NSString *_presetPath;
    id _keyMonitor;
    MRMonitorTimes *_pvwTimes, *_pgmTimes;
    MRMasterVU *_masterVU;
    MRButton *_audioToggle;
    BOOL _audioHidden;
    MRTile *_draggingTile;   // caja que se está recolocando
    NSTimeInterval _productionStart;
    NSDateFormatter *_wallTime;
}

- (instancetype)init
{
    initColours();
    NSRect fr = NSMakeRect(0, 0, 1600, 940);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:fr
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    w.title = @"Boig Caster Pro";
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    w.minSize = NSMakeSize(1100, 700);
    w.backgroundColor = mrBg; w.titlebarAppearsTransparent = YES; BCThemeSkipWindow(w);
    [w center];
    w.frameAutosaveName = @"MesaMainWindow";
    if (!(self = [super initWithWindow:w])) return nil;
    w.delegate = self;

    NSString *err = nil;
    if (![[MREngine shared] startWithError:&err]) {
        NSAlert *a = [NSAlert new];
        a.messageText = BCTr(@"No se pudo iniciar el motor");
        a.informativeText = err ?: @"";
        [a runModal];
    }
    [self buildUI];
    [self buildMenu]; BCThemeMenu(NSApp.mainMenu);
#if defined(BC_PANEL_TEST) && !defined(BC_RELEASE)
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--selftest-panels"]) return self;
#endif
    _recovery=[[BCRecovery alloc] initWithEngine:MREngine.shared];
    [self restoreAutosave];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 / MAX(1,[MREngine.generalSettings[@"uiHz"] intValue]) target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [self updateRecoveryTimer];
    __weak MRMainWindowController *ws = self;
    BCWebRemote.shared.snapshot=^NSDictionary *{return [ws remoteState];};
    BCWebRemote.shared.prompter=^NSDictionary *(NSInteger rev){return [BCTeleprompter.shared remoteInfoKnowing:rev];};
    BCWebRemote.shared.command=^BOOL(NSDictionary *event){return [ws remoteCommand:event];};
    BCMCPServer.shared.liveAction=^(NSString *action){ [ws performLiveAction:action]; };
    BCDeckAPI.shared.perform=^(NSString *action){ [ws performLiveAction:action]; };
    BCDeckAPI.shared.stateProvider=^NSDictionary *{ return [ws remoteState]; };
    [BCDeckAPI.shared start];
    if(BCNDIAvailable()){ [BCNDI.shared startDiscovery];
        NSString *ndiOut=[NSUserDefaults.standardUserDefaults stringForKey:@"BCNDIOutput"];
        if(ndiOut.length) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [ws startNDIOutput:ndiOut remember:NO]; }); }
    // Cámara virtual: se recuerda la última elegida y se vuelve a encender al abrir (como NDI).
    NSString *camOut=[NSUserDefaults.standardUserDefaults stringForKey:@"BCVirtualCamera"];
    if(camOut.length) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [ws restoreVirtualCamera:camOut]; });
    // Instalación de la cámara propia sin ventanas (pruebas y soporte): --instalar-camara
    if([NSProcessInfo.processInfo.arguments containsObject:@"--instalar-camara"])
        [BCCameraExtension installWithCompletion:^(NSString *why, BOOL needsApproval){ NSLog(@"[camara] instalar: %@", why ?: (needsApproval?@"falta permitirla en Ajustes del Sistema":@"lista")); }];
    BCMCPServer.shared.toggleStream=^(NSInteger index){ [ws toggleStreamAt:index]; };
    BCMCPServer.shared.moveInput=^BOOL(id input, NSInteger position){ return [ws moveInput:input toPosition:position]; };
    [BCRecordingRescue scan];
    [BCMCPServer.shared start];
    [BCMCPRelay.shared start];
    _midi=[BCControlSurface new]; _midi.perform=^(NSString *action){ [ws performLiveAction:action]; };
    _keyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        MRMainWindowController *owner=ws;if(!owner || !e.window || owner.window.attachedSheet || e.window.attachedSheet)return e;
        // Los atajos (Tab = Merge, etc.) valen en cualquier ventana de la mesa: monitor ampliado y pizarra, ajustes, rótulos…
        // Excepciones: diálogos modales y paneles de archivos, y escribir en un campo de texto.
        if(NSApp.modalWindow || [e.window isKindOfClass:NSSavePanel.class])return e;
        BOOL own=e.window==owner.window || e.window==owner->_mixWindow || e.window==owner->_listWindow;
        // En el teleprompter, espacio, flechas, páginas e Inicio son suyos; Tab y los demás atajos siguen siendo de la mesa.
        if([BCSoundboard isDJCasterWindow:e.window])return e;   // DJ Caster tiene su propio mapeo: no se pisan
        if([BCTeleprompter.shared handleKey:e])return nil;
        if([BCTeleprompter.shared isPrompterWindow:e.window] && (e.keyCode==49 || (e.keyCode>=123 && e.keyCode<=126) || e.keyCode==116 || e.keyCode==121 || e.keyCode==115) && !(e.modifierFlags&(NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption)))return e;
        if(!own && [owner typingIntoPage:e])return e;
        return [ws handleKey:e] ? nil : e;
    }];
    return self;
}

- (void)updateRecoveryTimer {
    NSInteger seconds=MAX(5,[MREngine.generalSettings[@"autosave"] integerValue]);if(_interval==seconds && _recoveryTimer)return;
    _interval=seconds;[_recoveryTimer invalidate];
    _recoveryTimer=[NSTimer timerWithTimeInterval:seconds target:self selector:@selector(autosave) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:_recoveryTimer forMode:NSRunLoopCommonModes];
}
- (void)autosave {
    [_recovery saveLayout:@{@"audio":@(_mixWindow!=nil),@"lists":@(_listWindow!=nil),@"listTab":@(_listsSelected)}];
}
- (void)restoreAutosave {
    [_recovery restore];[self rebuildInputs];
    if([_recovery.layout[@"audio"] boolValue])[self toggleDock:YES];
    if([_recovery.layout[@"lists"] boolValue])[self toggleDock:NO];
    _listsSelected=!_listWindow && [_recovery.layout[@"listTab"] boolValue];[self layoutAll];
    // Primer arranque: ofrece la IA local (opcional). No en pruebas automáticas.
    NSDictionary *env=NSProcessInfo.processInfo.environment;
    if(!env[@"BC_DEBUG_OPEN"] && !env[@"BC_NO_AI_OFFER"]){ __weak MRMainWindowController *ws=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ MRMainWindowController *me=ws; if(me && !me.window.attachedSheet) [BCAIModels.shared offerAtFirstLaunchIn:me.window]; }); }
}
// Resolución, fotogramas, reescalado, rango, refresco y búfer solo cambian al abrir la mesa: al cambiarlos, se reinicia.
static NSDictionary *videoBootKeys(NSDictionary *o) {
    NSMutableDictionary *d=[NSMutableDictionary dictionary];
    for(NSString *k in @[@"height",@"fps",@"scaling",@"videoRange",@"uiHz",@"audioBuffer",@"audioTiming"]) d[k]=o[k] ?: NSNull.null;
    return d;
}
- (void)checkVideoRestart:(NSDictionary *)options {
    NSDictionary *now=videoBootKeys(options);
    if(!_bootVideo){ _bootVideo=now; return; }
    if([now isEqual:_bootVideo] || [now isEqual:_askedVideo]) return;
    _askedVideo=now;
    MREngine *e=MREngine.shared; BOOL busy=e.recording || e.streaming || e.multicorderActive, drawing=NO;
    for(MRInput *i in e.inputs) if([BCWhiteboard hasDrawing:i]) drawing=YES;
    NSString *what=[now[@"height"] isEqual:_bootVideo[@"height"]] ? BCTr(@"Los ajustes de vídeo") : [NSString stringWithFormat:BCTr(@"El formato %@p"),now[@"height"]];
    NSAlert *a=[NSAlert new];
    a.messageText=busy?[what stringByAppendingString:BCTr(@" se aplicará al reiniciar")]:BCTr(@"Reiniciar la mesa para aplicar el cambio");
    a.informativeText=busy?BCTr(@"Hay una grabación o emisión en curso: la mesa no se reinicia sola. Cuando termines, cierra y vuelve a abrir Boig Caster Pro."):
        [NSString stringWithFormat:BCTr(@"%@ necesita volver a abrir la mesa para que Programa, capas, rótulos y salidas se rehagan a la nueva resolución. La sesión se guarda y se vuelve a abrir tal cual.%@"),what,
         drawing?BCTr(@"\n\nOjo: el dibujo de la pizarra no se guarda y se perderá."):@""];
    if(busy){ [a addButtonWithTitle:BCTr(@"Entendido")]; [a beginSheetModalForWindow:self.window completionHandler:nil]; return; }
    [a addButtonWithTitle:BCTr(@"Reiniciar ahora")]; [a addButtonWithTitle:BCTr(@"Más tarde")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){ if(r==NSAlertFirstButtonReturn) [self relaunch]; }];
}
- (void)relaunch {
    // Un proceso aparte espera a que esta mesa termine (y guarde la sesión) y la vuelve a abrir.
    NSString *script=[NSString stringWithFormat:@"while kill -0 %d 2>/dev/null; do sleep 0.3; done; sleep 0.5; /usr/bin/open -n \"$1\"",NSProcessInfo.processInfo.processIdentifier];
    NSTask *t=[NSTask new]; t.executableURL=[NSURL fileURLWithPath:@"/bin/sh"]; t.arguments=@[@"-c",script,@"sh",NSBundle.mainBundle.bundlePath];
    NSError *err=nil; if(![t launchAndReturnError:&err]){ [self alert:BCTr(@"No se pudo reiniciar") info:BCTr(@"Cierra y vuelve a abrir Boig Caster Pro para aplicar el cambio.")]; return; }
    MRLog(@"Reinicio para aplicar los ajustes de vídeo");
    BCQuitConfirmed = YES;   // ya lo eligió en «Reiniciar ahora»
    [NSApp terminate:nil];
}
- (void)prepareToTerminate {
    if(_quitting)return;_quitting=YES;[_studioCheck finish];[_recoveryTimer invalidate];[_timer invalidate];[self autosave];[_virtualOut stopCamera];[_virtualOut stopAudio];
}
#pragma mark Construcción

- (MRButton *)toolButton:(NSString *)t action:(void (^)(MRButton *))h
{
    MRButton *b = [MRButton title:t handler:h];
    b.bg = mrPanel2;
    return b;
}

static NSArray<NSString *> *BCInputCategoryKeys(void) { return @[@"Todas",@"Cámaras",@"Medios",@"Títulos",@"Invitados",@"Composiciones",@"Audio"]; }
- (void)buildUI
{
    _root = [[MRRoot alloc] initWithFrame:self.window.contentView.bounds];
    _root.wantsLayer = YES; _root.backdrop = YES;
    _root.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    self.window.contentView = _root;
    __weak MRMainWindowController *ws = self;
    _root.onLayout = ^{ [ws layoutAll]; };

    // Barra superior
    _toolbar = mkPanel(mrPanel);
    [_root addSubview:_toolbar];
    NSArray *tb = @[
        @[BCTr(@"Nuevo"), ^(MRButton *b) { [ws newPreset]; }], @[BCTr(@"Abrir"), ^(MRButton *b) { [ws openPreset]; }],
        @[BCTr(@"Guardar"), ^(MRButton *b) { [ws savePreset:NO]; }], @[BCTr(@"Guardar como"), ^(MRButton *b) { [ws savePreset:YES]; }]
    ];
    NSTextField *brand=mkLabel(@"BOIG",18,BCLitYellow());
    brand.font=BCLitFont(21);brand.frame=NSMakeRect(13,3,68,24);[_toolbar addSubview:brand];
    NSTextField *product=mkLabel(@"CASTER PRO",10,mrText);product.font=BCLitFont(10.5);product.frame=NSMakeRect(14,28,80,14);[_toolbar addSubview:product];
    NSView *divider=mkPanel([NSColor colorWithWhite:1 alpha:.14]);divider.frame=NSMakeRect(100,8,1,32);[_toolbar addSubview:divider];
    CGFloat x=110;
    for (NSArray *e in tb) {
        MRButton *b = [self toolButton:e[0] action:e[1]];
        CGFloat w = [e[0] length] * 7 + 18;
        b.frame = NSMakeRect(x, 4, w, 22);
        [_toolbar addSubview:b];
        x += w + 4;
    }
    _presetLabel = mkLabel(@"", 11, mrDim);
    _presetLabel.frame = NSMakeRect(x + 8, 7, 300, 16);
    [_toolbar addSubview:_presetLabel];

    _generalButton=[self toolButton:BCTr(@"⚙ Configuración general") action:^(MRButton *b){[ws openSettings:nil page:@"Producción"];}];
    _generalButton.toolTip=BCTr(@"Configuración general (⌘,)"); [_toolbar addSubview:_generalButton];
    _outputButtons=[NSMutableArray array];
    _outputDetails=[NSMutableArray array];
    NSArray *names=@[@"STREAM 1",@"STREAM 2",@"STREAM 3",@"EXT",@"REC"];
    for (NSInteger i=0;i<5;i++) {
        MRButton *button=[MRButton title:names[i] handler:^(MRButton *sender){
            if (i<3) [ws toggleStreamAt:i];
            else if (i==3) [ws externalMenu:sender];
            else [ws toggleRecord];
        }];
        button.rightHandler=^(MRButton *sender,NSEvent *event){
            if (i==3) [ws externalMenu:sender]; else [ws editOutput:i==4?3:i];
        };
        button.toolTip=i==3?BCTr(@"Salida limpia de Programa"):BCTr(@"Clic para activar o detener · Clic derecho para configurar");
        [_toolbar addSubview:button];[_outputButtons addObject:button];
        NSTextField *detail=mkLabel(@"",9,mrDim);
        detail.font=[NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular];
        detail.alignment=NSTextAlignmentCenter;
        detail.toolTip=i==3 ? BCTr(@"Tiempo activo y fotogramas omitidos en la presentación local") :
            BCTr(@"Tiempo de la salida y fotogramas omitidos en el Mac, más los descartes comunicados por el transporte");
        [_toolbar addSubview:detail];[_outputDetails addObject:detail];
    }

    // Preview / Programa
    _pvwHeader = mkPanel(mrPanel);_pgmHeader = mkPanel(mrPanel);
    for(NSView *head in @[_pvwHeader,_pgmHeader]){
        NSView *line=mkPanel(head==_pvwHeader?previewTint:programTint);line.frame=NSMakeRect(0,0,4,22);[head addSubview:line];
    }
    _pvwLabel = mkLabel(@"Preview", 12, NSColor.whiteColor);
    _pgmLabel = mkLabel(BCTr(@"Programa"), 12, NSColor.whiteColor);
    _pvwLabel.font = _pgmLabel.font = BCLitFont(13);
    [_pvwHeader addSubview:_pvwLabel];
    [_pgmHeader addSubview:_pgmLabel];
    [_root addSubview:_pvwHeader];
    [_root addSubview:_pgmHeader];
    _pvw = [[BCPreviewMonitor alloc] initWithFrame:NSMakeRect(0, 0, 640, 360)];
    _pvw.mode = MRVideoViewPreview;
    _pgm = [[MRVideoView alloc] initWithFrame:NSMakeRect(0, 0, 640, 360)];
    _pgm.mode = MRVideoViewProgram;
    _pvwGlow=[NSView new];_pgmGlow=[NSView new];
    styleMonitorGlow(_pvwGlow,previewTint);styleMonitorGlow(_pgmGlow,programTint);
    [_root addSubview:_pvwGlow];[_root addSubview:_pgmGlow];
    [_root addSubview:_pvw];
    [_root addSubview:_pgm];

    _pvwTimes = [[MRMonitorTimes alloc] initWithFrame:NSZeroRect];
    _pgmTimes = [[MRMonitorTimes alloc] initWithFrame:NSZeroRect];
    _pvwTimes.tint = previewTint; _pgmTimes.tint = programTint;
    _pvwTimes.onSeek = ^(double f) { MREngine *e = [MREngine shared]; [e seekInput:e.previewInput fraction:f]; };
    _pgmTimes.onSeek = ^(double f) { MREngine *e = [MREngine shared]; [e seekInput:e.programInput fraction:f]; };
    _pvwTimes.toolTip = _pgmTimes.toolTip = BCTr(@"Arrastra la línea para avanzar o retroceder el clip");
    [_root addSubview:_pvwTimes];
    [_root addSubview:_pgmTimes];

    // Columna de transiciones
    _transScroll=[NSScrollView new];_transScroll.hasVerticalScroller=YES;_transScroll.autohidesScrollers=YES;_transScroll.scrollerStyle=NSScrollerStyleOverlay;_transScroll.drawsBackground=NO;
    _transCol=mkPanel(NSColor.clearColor);_transScroll.documentView=_transCol;[_root addSubview:_transScroll];
    _transitionLabel=mkLabel(BCTr(@"TRANSICIONES"),10,BCLitYellow());_overlayLabel=mkLabel(@"OVERLAYS",10,BCLitYellow());
    _transitionLabel.font=_overlayLabel.font=BCLitFont(11.5);
    [_transCol addSubview:_transitionLabel];[_transCol addSubview:_overlayLabel];
    _transButtons = [NSMutableArray array];
    _configButtons = [NSMutableArray array];
    for (NSString *slot in MREngine.transitionSlots) {
        MRButton *button = [MRButton title:slot handler:^(MRButton *sender) {
            MREngine *e = [MREngine shared];
            if (![e takeSlot:slot input:e.previewInput] && e.previewInput)
                [ws alert:BCTr(@"No se pudo ejecutar la transición") info:BCTr(@"Comprueba el efecto y el archivo de vídeo en el desplegable del botón.")];
        }];
        button.toolTip = slot;
        if ([slot isEqual:@"Cut"]) { button.bg = BCLitRed(); button.fontSize = 13; }
        else if ([slot isEqual:@"Quick Play"]) { button.bg = BCLitGreen(); button.fontSize = 12; }
        else if ([slot isEqual:@"Fade"]) { button.bg = BCLitAmber(); button.fontSize = 12; }
        [_transCol addSubview:button];
        if ([slot isEqual:@"FTB"]) { _ftbBtn = button; button.onColour = mrRed; }
        else [_transButtons addObject:button];
        MRButton *arrow = [MRButton title:@"▾" handler:^(MRButton *sender) { [ws configureTransition:slot anchor:sender]; }];
        arrow.toolTip = [BCTr(@"Configurar ") stringByAppendingString:slot];
        [_configButtons addObject:arrow];
        [_transCol addSubview:arrow];
    }
    _tbar = [MRTBar new];
    _tbar.toolTip = BCTr(@"T-bar · arrastra para pasar Preview a Programa con el efecto de Quick Play");
    [_transCol addSubview:_tbar];
    _pvwOverlayButtons = [NSMutableArray array];
    for (int i = 1; i <= 8; i++) {
        MRButton *b = [MRButton title:[NSString stringWithFormat:@"%d", i] handler:^(MRButton *bb) {
            MREngine *e=MREngine.shared;
            MRInput *prepared=[e previewOverlay:i];
            if(prepared)[e toggleOverlay:i input:prepared];else [e pressOverlay:i];
        }];
        b.onColour = mrRed;
        b.fontSize = 10;
        b.rightHandler=^(MRButton *button,NSEvent *ev){
            MREngine *e=MREngine.shared;
            [e stageOverlay:i input:[e previewOverlay:i] ?: [e overlayMemory:i] ?: e.previewInput];
        };
        b.toolTip=BCTr(@"Clic derecho · preparar o retirar en Previo. Clic izquierdo · poner o quitar en Programa.");
        [_pvwOverlayButtons addObject:b];
        [_transCol addSubview:b];
    }
    _wallTime = [NSDateFormatter new];
    _wallTime.dateFormat = @"HH:mm:ss";
    _clock = [NSTextField wrappingLabelWithString:@""];
    _clock.maximumNumberOfLines = 3;
    _clock.textColor = mrOrange;
    _clock.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
    _clock.alignment = NSTextAlignmentCenter;
    _clock.drawsBackground = YES;
    _clock.backgroundColor = [NSColor colorWithWhite:0 alpha:.45];
    [_transCol addSubview:_clock];
    _masterVU = [[MRMasterVU alloc] initWithFrame:NSZeroRect];
    [_transCol addSubview:_masterVU];
    NSMutableArray *categoryLabels = [NSMutableArray array];
    for (NSString *key in BCInputCategoryKeys()) [categoryLabels addObject:BCTr(key)];
    _categories=[NSSegmentedControl segmentedControlWithLabels:categoryLabels trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(categoryChanged:)];
    _categories.selectedSegment=0; _groupFilter=@"Todas"; [_root addSubview:_categories];
    _categories.selectedSegmentBezelColor=[BCLitYellow() blendedColorWithFraction:.55 ofColor:NSColor.blackColor];
    _moreCategories=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    _moreCategories.target=self; _moreCategories.action=@selector(otherCategory:); [_root addSubview:_moreCategories];
    _inputSearch=[NSSearchField new]; _inputSearch.placeholderString=BCTr(@"Buscar entrada");
    _inputSearch.sendsSearchStringImmediately=YES; _inputSearch.target=self; _inputSearch.action=@selector(layoutGrid); [_root addSubview:_inputSearch];
    // Rejilla de entradas
    _gridScroll = [NSScrollView new];
    _gridScroll.hasVerticalScroller = YES;
    _gridScroll.drawsBackground = NO;
    _grid = [MRRoot new];
    _gridScroll.documentView = _grid;
    [_root addSubview:_gridScroll];
    _tiles = [NSMutableArray array];

    // Mezclador
    _mixScroll = [NSScrollView new];
    _mixScroll.hasHorizontalScroller = YES;
    _mixScroll.drawsBackground = NO;
    _mix = [MRRoot new];
    _mixScroll.documentView = _mix;
    [_root addSubview:_mixScroll];
    _strips = [NSMutableArray array];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuildMixer) name:@"BCAudioBusesChanged" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuildInputs) name:@"BCInputsChanged" object:nil];
    [NSNotificationCenter.defaultCenter addObserverForName:@"BCDebugOpenSettings" object:nil queue:nil usingBlock:^(NSNotification *n){ [self openSettings:n.object page:n.userInfo[@"page"]]; }];
    _workspaceTabs=[NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Matriz de entradas"),BCTr(@"Listas de reproducción")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(selectWorkspace:)];
    _workspaceTabs.selectedSegmentBezelColor=[BCLitYellow() blendedColorWithFraction:.55 ofColor:NSColor.blackColor];
    [_root addSubview:_workspaceTabs];
    _floatList=[self toolButton:BCTr(@"Separar listas ↗") action:^(MRButton *sender){[ws toggleDock:NO];}];[_root addSubview:_floatList];
    _matrixButton=[self toolButton:BCTr(@"Matriz audio") action:^(MRButton *sender){[ws openAudioMatrix];}];[_root addSubview:_matrixButton];
    _mixTitle=mkLabel(@"AUDIO",11,BCLitYellow());_mixTitle.font=BCLitFont(12.5);[_root addSubview:_mixTitle];
    _floatMix=[self toolButton:BCTr(@"Separar ↗") action:^(MRButton *sender){[ws toggleDock:YES];}];[_root addSubview:_floatMix];
    _audioHidden=[NSUserDefaults.standardUserDefaults boolForKey:@"BoigAudioHidden"];
    _audioToggle=[self toolButton:@"" action:^(MRButton *sender){
        MRMainWindowController *me=ws; if(!me) return;
        me->_audioHidden=!me->_audioHidden; [NSUserDefaults.standardUserDefaults setBool:me->_audioHidden forKey:@"BoigAudioHidden"]; [me layoutAll];
    }];
    _audioToggle.toolTip=BCTr(@"Ocultar o mostrar el mezclador de audio");[_root addSubview:_audioToggle];
    _playlist=[[BCPlaylistPanel alloc] initWithFrame:NSZeroRect];
    _playlist.changedInputs=^{[ws rebuildInputs];};
    _playlist.editInput=^(MRInput *i){[ws.window makeKeyAndOrderFront:nil];[ws openSettings:i page:@"Fuente"];};[_root addSubview:_playlist];

    // Barra inferior
    _bottomBar = mkPanel(mrPanel);
    [_root addSubview:_bottomBar];
    _addBtn = [MRButton title:@"Add Input" handler:^(MRButton *b) { [ws showInputSelector]; }];
    _addBtn.bg = BCLitYellow();
    _recBtn = [MRButton title:@"Record" handler:^(MRButton *b) { [ws toggleRecord]; }];
    _recBtn.onColour = mrRed;
    _recBtn.rightHandler=^(MRButton *b,NSEvent *ev){ [ws editOutput:3]; };
    _streamBtn = [MRButton title:BCTr(@"Salidas ▾") handler:^(MRButton *b) { [ws outputsMenu:b]; }];
    _streamBtn.onColour = mrRed;
    _mcBtn = [MRButton title:@"MultiCorder" handler:^(MRButton *b) { [ws toggleMultiCorder]; }];
    _mcBtn.onColour = mrRed;
    _mcBtn.toolTip=BCTr(@"Grabar o detener cada entrada seleccionada en su propio archivo (además del Programa)");
    _mcBtn.rightHandler=^(MRButton *b,NSEvent *ev){ [ws openSettings:nil page:@"MultiCorder"]; };
    MRButton *mcOptions=[MRButton title:BCTr(@"MultiCorder ⚙") handler:^(MRButton *b){ [ws openSettings:nil page:@"MultiCorder"]; }];
    mcOptions.toolTip=BCTr(@"Ajustes del MultiCorder: qué entradas se graban cada una por separado, formato, WAV y segmentos");
    MRButton *settings=[MRButton title:BCTr(@"Ajustes ⚙") handler:^(MRButton *b){ [ws openSettings:nil page:@"Producción"]; }];
    MRButton *assistant=[MRButton title:BCTr(@"✦ Asistente") handler:^(MRButton *b){ [BCAssistantPanel.shared show]; }];
    assistant.toolTip=BCTr(@"Asistente de IA local: organiza entradas, revisa la configuración y resuelve dudas, por texto o por voz (⌘J; hablar: ⌥⌘V)");
    MRButton *folder = [MRButton title:BCTr(@"Grabaciones") handler:^(MRButton *b) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[MREngine shared].recordDir]];
    }];
    CGFloat bx = 8;
    for (MRButton *b in @[_addBtn, _recBtn, _streamBtn, _mcBtn, mcOptions, folder, settings, assistant]) {
        CGFloat w = b == _addBtn ? 100 : b == _mcBtn ? 96 : b == mcOptions ? 116 : b == assistant ? 96 : 84;
        b.frame = NSMakeRect(bx, 5, w, 22);
        [_bottomBar addSubview:b];
        bx += w + 6;
    }
    // Paneles visibles en la propia ventana (antes solo estaban en la barra de menús).
    bx += 10;
    MRButton *panelsBtn=[MRButton title:BCTr(@"Paneles ▾") handler:^(MRButton *b){ [ws panelsMenu:b]; }];
    panelsBtn.toolTip=BCTr(@"Todos los paneles: Titler, Teleprompter, Subtítulos, Kit de marca, Stream Deck, matriz de audio…");
    panelsBtn.frame=NSMakeRect(bx,5,84,22); [_bottomBar addSubview:panelsBtn]; bx+=84+6;
    _checkBtn=[MRButton title:BCTr(@"Estudio") handler:^(MRButton *b){[ws openStudioCheck];}];
    _checkBtn.toolTip=BCTr(@"Comprobar mi estudio…");
    _checkBtn.onColour=mrOrange; _checkBtn.frame=NSMakeRect(bx,5,88,22); [_bottomBar addSubview:_checkBtn]; bx+=94;
    MRButton *titler=[MRButton title:@"Titler" handler:^(MRButton *b){ [BCTitleDesigner.shared showGallery]; }];
    titler.toolTip=BCTr(@"Boig Titler: rótulos y gráficos animados");
    MRButton *prompter=[MRButton title:BCTr(@"Prompter") handler:^(MRButton *b){ [BCTeleprompter.shared showControls]; }];
    prompter.toolTip=BCTr(@"Teleprompter (⇧⌘T)");
    MRButton *subs=[MRButton title:BCTr(@"Subtítulos") handler:^(MRButton *b){ [BCCaptions.shared showPanel]; }];
    subs.toolTip=BCTr(@"Subtítulos en directo (⇧⌘U)");
    MRButton *brandBtn=[MRButton title:BCTr(@"Marca") handler:^(MRButton *b){ [BCBrandKitWindow.shared show]; }];
    brandBtn.toolTip=BCTr(@"Kit de marca: colores, tipografías y logotipos");
    MRButton *djBtn=[MRButton title:@"DJ Caster" handler:^(MRButton *b){ [BCSoundboard.shared show]; }];
    djBtn.toolTip=BCTr(@"DJ Caster: botones de sonido y listas de música A y B (⇧⌘B)"); djBtn.bg=BCLitYellow();
    MRButton *markers=[MRButton title:BCTr(@"Marcadores") handler:^(MRButton *b){[BCRecordingJournal show];}];
    markers.toolTip=BCTr(@"Marcadores e informe de grabación");
    _panelShortcuts=@[djBtn,markers,titler,prompter,subs,brandBtn]; _panelShortcutsX=bx;
    for (MRButton *b in _panelShortcuts) { CGFloat w = b==markers ? 96 : b==subs ? 86 : b==prompter || b==djBtn ? 80 : 66; b.frame=NSMakeRect(bx,5,w,22); [_bottomBar addSubview:b]; bx+=w+6; }
    _usage=[BCUsageWindow new];
    _spaceLabel=mkLabel(@"",11,mrText);
    _spaceLabel.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _spaceLabel.lineBreakMode=NSLineBreakByTruncatingTail;
    [_root addSubview:_spaceLabel];
    _status = mkLabel(@"", 10, mrDim);
    _status.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];
    [_root addSubview:_status];
    _perf = mkLabel(@"", 10, mrDim);
    _perf.font = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightRegular];
    _perf.alignment = NSTextAlignmentRight;
    _perf.lineBreakMode = NSLineBreakByTruncatingHead;
    _perf.toolTip = BCTr(@"Rendimiento del Mac: CPU total (y de esta app), memoria unificada usada/total (y de esta app), GPU y memoria de GPU, disco libre en la carpeta de grabación y escritura, estado térmico.");
    [_root addSubview:_perf];
    [self rebuildInputs];
}

- (void)refreshTransitionTitles
{
    MREngine *e = [MREngine shared];
    for (NSUInteger i = 0; i < _configButtons.count; i++) {
        NSString *slot = MREngine.transitionSlots[i];
        NSString *effect = [e optionsForSlot:slot][@"effect"];
        MRButton *button = i < _transButtons.count ? _transButtons[i] : _ftbBtn;
        BOOL standard = [slot isEqual:effect] || ([slot hasPrefix:@"Stinger"] && [effect isEqual:@"Stinger"]) ||
            ([@[@"FTB", @"Quick Play"] containsObject:slot] && [effect isEqual:@"Fade"]);
        NSString *title = standard ? slot : [NSString stringWithFormat:@"%@ · %@", slot, effect];
        if (![title isEqual:button.title]) { button.title = title; button.needsDisplay = YES; }
    }
}

- (void)configureTransition:(NSString *)slot anchor:(NSView *)anchor
{
    [_transitionPopover close];
    MRTransitionEditor *editor = [[MRTransitionEditor alloc] initWithSlot:slot];
    NSPopover *popover = [NSPopover new];
    popover.contentViewController = editor;
    popover.behavior = NSPopoverBehaviorSemitransient;
    __weak NSPopover *weakPopover = popover;
    __weak MRMainWindowController *ws = self;
    editor.closeEditor = ^{ [weakPopover close]; [ws refreshTransitionTitles]; };
    editor.mapKey=^{
        MRMainWindowController *owner=ws;if(!owner)return;
        [weakPopover close];[owner openSettings:nil page:@"Atajos"];[owner->_settings captureAction:slot];
    };
    _transitionPopover = popover;
    [popover showRelativeToRect:anchor.bounds ofView:anchor preferredEdge:NSMaxXEdge];
}

- (void)layoutAll
{
    NSSize S = _root.bounds.size;
    CGFloat W = S.width, H = S.height;
    _toolbar.frame = NSMakeRect(0, 0, W, 49);
    _generalButton.frame=NSMakeRect(W-164,8,157,31);
    CGFloat chipW=MIN(133,floor((W-620)/5));
    CGFloat chipX=W-5*chipW-170;
    _presetLabel.frame=NSMakeRect(110,28,MAX(1,chipX-116),17);
    for (NSInteger i=0;i<5;i++) {
        _outputButtons[i].frame=NSMakeRect(chipX+i*chipW,3,chipW-4,23);
        _outputDetails[i].frame=NSMakeRect(chipX+i*chipW,28,chipW-4,17);
    }
    NSRect pf=_presetLabel.frame;
    pf.size.width=MAX(0,chipX-NSMinX(pf)-8); _presetLabel.frame=pf;
    CGFloat perfW = MIN(700, floor(W * 0.55));
    _status.frame = NSMakeRect(8, H - 18, W - 24 - perfW, 15);
    _perf.frame = NSMakeRect(W - 8 - perfW, H - 18, perfW, 15);
    _spaceLabel.frame=NSMakeRect(9,H-38,W-18,17);
    _bottomBar.frame = NSMakeRect(0, H - 72, W, 32);
    for (MRButton *b in _panelShortcuts) b.hidden = NSMaxX(b.frame) > W - 8;

    CGFloat top = 54, colW = 160, gap = 6;
    CGFloat vidW = floor((W - colW - gap * 4) / 2);
    CGFloat vidH = floor(vidW * 9 / 16);
    CGFloat maxVid = (H - 72 - top) * [MREngine.generalSettings[@"monitorSize"] doubleValue]/100;
    const CGFloat timesH = 28; // franja de tiempos bajo los monitores
    if (vidH + 22 + timesH > maxVid) {
        vidH = floor(maxVid - 22 - timesH);
        vidW = floor(vidH * 16 / 9);
    }
    CGFloat totalW = vidW * 2 + colW + gap * 2;
    CGFloat x0 = floor((W - totalW) / 2);
    _pvwHeader.frame = NSMakeRect(x0, top, vidW, 22);
    _pvwLabel.frame = NSMakeRect(13, 3, vidW - 20, 16);
    _pvw.frame = NSMakeRect(x0, top + 22, vidW, vidH);
    _transScroll.frame=NSMakeRect(x0+vidW+gap,top,colW,vidH+22+timesH);
    CGFloat rackHeight=MAX(360,vidH+22+timesH);
    CGFloat px = x0 + vidW + gap + colW + gap;
    _pgmHeader.frame = NSMakeRect(px, top, vidW, 22);
    _pgmLabel.frame = NSMakeRect(13, 3, vidW - 20, 16);
    _pgm.frame = NSMakeRect(px, top + 22, vidW, vidH);
    _pvwGlow.frame = NSInsetRect(_pvw.frame, -2, -2); _pgmGlow.frame = NSInsetRect(_pgm.frame, -2, -2);

    _pvwTimes.frame = NSMakeRect(x0, NSMaxY(_pvw.frame) + 3, vidW, timesH - 3);
    _pgmTimes.frame = NSMakeRect(px, NSMaxY(_pgm.frame) + 3, vidW, timesH - 3);

    _transitionLabel.frame=NSMakeRect(3,0,colW-6,16);CGFloat y=18;
    CGFloat step=MAX(18,MIN(26,floor((rackHeight-190)/_transButtons.count)));
    CGFloat tbarW = 30, bw = colW - 24 - tbarW - 4;
    _tbar.frame = NSMakeRect(colW - tbarW, y, tbarW, step * _transButtons.count - 2);
    for (NSUInteger i = 0; i < _transButtons.count; i++) {
        _transButtons[i].frame = NSMakeRect(0, y, bw, step-2);
        _configButtons[i].frame = NSMakeRect(bw + 2, y, 22, step-2);
        y += step;
    }
    _overlayLabel.frame=NSMakeRect(3,y+1,colW-6,16);y+=18;
    CGFloat ob = (colW - 6) / 4;
    BOOL compact=MREngine.shared.compactOverlays;
    for(int i=0;i<8;i++){
        _pvwOverlayButtons[i].hidden=compact && i>=4;
        _pvwOverlayButtons[i].fontSize=compact?13:10;
        _pvwOverlayButtons[i].frame=NSMakeRect((i%4)*(ob+2),y+(i/4)*22,ob,compact?42:20);
    }
    y += 48;
    _ftbBtn.frame = NSMakeRect(0, y, colW-24, 22);
    _configButtons.lastObject.frame = NSMakeRect(colW-22, y, 22, 22);
    y += 26;
    _clock.hidden = YES; // integrado en el vúmetro Master
    _masterVU.frame = NSMakeRect(0, y, colW, 74);
    y += 76;
    _transCol.frame=NSMakeRect(0,0,colW,MAX(rackHeight,y));

    CGFloat by = top + 22 + vidH + timesH + 6;
    CGFloat bh = H - 72 - by - 4;
    NSUInteger outStrips=0; for(MRStrip *strip in _strips) if(!strip.input) outStrips++;
    CGFloat mixW = MIN(W * 0.40, 68*outStrips + (_busRows.count?156:0) + 13 + 106 * MAX(1, (CGFloat)(_strips.count - outStrips)));
    BOOL audioHidden=_audioHidden && !_mixWindow;
    mixW = (_mixWindow || audioHidden)?0:MAX(mixW,190);
    CGFloat gridW=W-mixW-18; CGFloat barW=MIN(476,gridW*.62);
    _workspaceTabs.selectedSegment=_listsSelected?1:0;_workspaceTabs.frame=NSMakeRect(6,by,300,26);
    _floatList.title=_listWindow?BCTr(@"Acoplar listas ↙"):BCTr(@"Separar listas ↗");_floatList.frame=NSMakeRect(315,by+2,112,22);
    _floatList.needsDisplay=YES;
    _matrixButton.frame=NSMakeRect(_mixWindow?W-111:audioHidden?W-180:W-188,by+2,83,22);
    _audioToggle.hidden=_mixWindow!=nil; _audioToggle.title=audioHidden?@"Audio ◂":BCTr(@"Ocultar ▸");
    _audioToggle.frame=audioHidden?NSMakeRect(W-92,by+2,86,22):NSMakeRect(W-272,by+2,80,22); _audioToggle.needsDisplay=YES;
    _mixScroll.hidden=audioHidden;
    _mixTitle.hidden=_mixWindow!=nil || audioHidden || mixW<330;_floatMix.hidden=_mixWindow!=nil || audioHidden;
    if(!_mixWindow){
        CGFloat x=W-mixW-6;_mixTitle.frame=NSMakeRect(x+5,by+5,78,16);_floatMix.frame=NSMakeRect(W-97,by+2,90,22);
        _mixScroll.frame=NSMakeRect(x,by+29,mixW,MAX(1,bh-29));
    }
    by+=30;bh-=30;
    for(NSView *v in @[_categories,_moreCategories,_inputSearch,_gridScroll])v.hidden=_listsSelected;
    _categories.frame=NSMakeRect(6,by,barW,23);
    _moreCategories.frame=NSMakeRect(10+barW,by,101,23);
    _inputSearch.frame=NSMakeRect(115+barW,by,MIN(185,MAX(64,gridW-barW-110)),23);
    _gridScroll.frame=NSMakeRect(6,by+26,gridW,MAX(1,bh-26));
    if(!_listWindow){_playlist.hidden=!_listsSelected;_playlist.frame=NSMakeRect(6,by,gridW,MAX(1,bh));}
    [self layoutGrid];
    [self layoutMixer];
}

- (void)selectWorkspace:(NSSegmentedControl *)sender {
    if(sender.selectedSegment==1 && _listWindow){[_listWindow makeKeyAndOrderFront:nil];_listsSelected=NO;}
    else _listsSelected=sender.selectedSegment==1;
    [_playlist refresh];[self layoutAll];
}
- (void)openAudioMatrix {
    if(!_audioMatrix) _audioMatrix=[BCAudioMatrix new];
    [_audioMatrix refresh]; [_audioMatrix showWindow:nil]; [_audioMatrix.window makeKeyAndOrderFront:nil];
}
- (void)toggleDock:(BOOL)audio {
    NSWindow *window=audio?_mixWindow:_listWindow;
    NSView *content=audio?(NSView *)_mixScroll:_playlist;
    if(window){
        window.delegate=nil;[content removeFromSuperview];content.autoresizingMask=NSViewNotSizable;
        [_root addSubview:content];[window close];
        if(audio)_mixWindow=nil;else {_listWindow=nil;_listsSelected=YES;}
    }else{
        NSRect rect=NSMakeRect(0,0,audio?690:650,audio?460:400);
        window=[[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed=NO;window.delegate=self;window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];window.opaque=YES;window.backgroundColor=RGB(9,10,12);
        window.titlebarAppearsTransparent=YES;window.contentView=[[BCCarbonView alloc] initWithFrame:rect];
        window.title=audio?BCTr(@"Boig Caster Pro · Mezclador de audio"):BCTr(@"Boig Caster Pro · Listas de reproducción");
        window.minSize=NSMakeSize(audio?245:400,220);[window center];
        NSString *name=audio?@"BoigMixerPanel":@"BoigPlaylistPanel";[window setFrameUsingName:name];window.frameAutosaveName=name;
        BOOL visible=NO;for(NSScreen *screen in NSScreen.screens)if(NSIntersectsRect(screen.visibleFrame,NSMakeRect(NSMidX(window.frame)-30,NSMaxY(window.frame)-20,60,15)))visible=YES;
        if(!visible)[window center];
        if(audio)_mixWindow=window;else {_listWindow=window;_listsSelected=NO;}
        [content removeFromSuperview];content.hidden=NO;content.frame=window.contentView.bounds;
        content.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;[window.contentView addSubview:content];[window makeKeyAndOrderFront:nil];
    }
    [_playlist refresh];[self layoutAll];
}
- (void)windowDidResize:(NSNotification *)note {if(note.object==_mixWindow)[self layoutMixer];}
- (void)layoutGrid
{
    CGFloat m = 10, W = _gridScroll.contentSize.width - 2 * m;   // margen para el halo de las miniaturas
    CGFloat tw = [MREngine.generalSettings[@"tileSize"] doubleValue], th = 24 + floor(tw * 9 / 16) + 46, g = 12;
    int cols = MAX(1, (int)((W + g) / (tw + g)));
    tw = floor((W - g * (cols - 1)) / cols);
    BOOL hasClips=NO;
    for(MRTile *tile in _tiles) if(tile.stopBtn || tile.shotBtns.count || tile.gfxBtns.count || tile.callBtns.count){hasClips=YES;break;}
    th = 24 + floor(tw * 9 / 16) + 46 + (hasClips?21:0);
    NSInteger n=0; NSString *q=_inputSearch.stringValue;
    // Las cajas fluyen en filas; una plegada es una tira estrecha y deja sitio a las siguientes en la misma fila.
    CGFloat x=m, y=m, strip=34;
    _slots=[NSMutableArray array]; NSUInteger index=0;
    for(MRTile *tile in _tiles) {
        NSUInteger here=index++;
        MRInput *input=tile.input;
        // «Composiciones» reúne todas las tomas de todas las composiciones, sea cual sea su grupo.
        BOOL match=([_groupFilter isEqual:@"Todas"] || ([_groupFilter isEqual:@"Composiciones"] ? BCCompositionInfo(input)!=nil : [[input categoryName] isEqual:_groupFilter])) &&
            (!q.length || [input.title localizedCaseInsensitiveContainsString:q] || [@(input.number).stringValue isEqual:q]);
        tile.hidden=!match; if(!match) continue;
        CGFloat w=tile.collapsed?strip:tw;
        if(x>m && x+w>m+W+1){ x=m; y+=th+g; }
        [_slots addObject:@[@(here),[NSValue valueWithRect:NSMakeRect(x,y,w,th)]]];
        if(tile!=_draggingTile) tile.frame=NSMakeRect(x,y,w,th);
        x+=w+g; n++;
    }
    _grid.frame=NSMakeRect(0,0,W+2*m,MAX(_gridScroll.contentSize.height,(n?y+th:0)+m));
}
- (void)categoryChanged:(NSSegmentedControl *)sender {
    if(sender.selectedSegment<0) return;
    _groupFilter=BCInputCategoryKeys()[sender.selectedSegment]; [_moreCategories selectItemAtIndex:0]; [self layoutGrid];
}
- (void)otherCategory:(NSPopUpButton *)sender {
    if(sender.indexOfSelectedItem<=0) { _categories.selectedSegment=0; [self categoryChanged:_categories]; return; }
    _categories.selectedSegment=-1; _groupFilter=sender.selectedItem.representedObject; [self layoutGrid];
}
- (void)refreshCategoryMenu {
    NSString *previous=_groupFilter; [_moreCategories removeAllItems]; [_moreCategories addItemWithTitle:BCTr(@"Categorías ▾")];
    NSMutableOrderedSet *more=[NSMutableOrderedSet orderedSetWithObject:@"Otros"];
    for(MRInput *i in MREngine.shared.inputs) {
        NSString *name=[i categoryName];
        if(![BCInputCategoryKeys() containsObject:name]) [more addObject:name];
    }
    for (NSString *name in more) { NSMenuItem *item = [_moreCategories.menu addItemWithTitle:[name isEqual:@"Otros"] ? BCTr(name) : name action:nil keyEquivalent:@""]; item.representedObject=name; }
    if(_categories.selectedSegment<0) {
        if([more containsObject:previous]) [_moreCategories selectItemAtIndex:1+[more indexOfObject:previous]];
        else { _groupFilter=@"Todas"; _categories.selectedSegment=0; }
    }
}
- (void)layoutMixer
{
    CGFloat H=MAX(160,_mixScroll.contentSize.height),x=0;
    for(MRStrip *strip in _strips) if(!strip.input && !strip.djCaster && !strip.headphones){ strip.frame=NSMakeRect(x,0,66,H); x+=68; }
    if(_busRows.count){
        _busRack.frame=NSMakeRect(x,0,150,H); x+=156;
        CGFloat rh=MIN(52,MAX(36,(H-8)/_busRows.count));
        for(NSUInteger k=0;k<_busRows.count;k++) _busRows[k].frame=NSMakeRect(0,4+k*rh,150,rh);
    }
    for(MRStrip *strip in _strips) if(strip.headphones){ strip.frame=NSMakeRect(x,0,66,H); x+=68; }
    x+=5;
    for(MRStrip *strip in _strips) if(strip.djCaster) {strip.frame=NSMakeRect(x,0,74,H); x+=76;}
    for(MRStrip *strip in _strips) if(strip.input) {strip.frame=NSMakeRect(x,0,104,H); x+=106;}
    _mix.frame=NSMakeRect(0,0,MAX(_mixScroll.contentSize.width,x),H);
}

- (void)rebuildInputs
{
    [self refreshTransitionTitles];
    [self refreshCategoryMenu];
    MREngine *e = [MREngine shared];
    // Cierra los monitores grandes de entradas que ya no existen (solo se comparan punteros).
    for (NSValue *key in _monitors.allKeys) {
        BOOL alive = NO; for (MRInput *i in e.inputs) if ((__bridge void *)i == key.pointerValue) alive = YES;
        if (!alive) [_monitors[key] close];
    }
    for (MRTile *t in _tiles) [t removeFromSuperview];
    [_tiles removeAllObjects];
    for (MRInput *inp in e.inputs) {
        MRTile *t = [[MRTile alloc] initWithInput:inp owner:self];
        [_grid addSubview:t];
        [_tiles addObject:t];
    }
    [self rebuildMixer];
}

- (void)rebuildMixer
{
    MREngine *e = [MREngine shared];
    for (MRStrip *s in _strips) [s removeFromSuperview];
    [_strips removeAllObjects];
    __weak MRMainWindowController *weakOwner=self;
    // Buses que se ven: Master, A y B siempre; C–E cuando alguna entrada los usa o tienen salida física.
    NSDictionary *outputs=MREngine.generalSettings[@"busOutputs"];
    gVisibleBuses=7;
    for(NSUInteger bus=3;bus<BCBusCount;bus++){
        BOOL used=[outputs[BCBusOutputs.busNames[bus]][@"uid"] length]>0;
        for(MRInput *inp in e.inputs) if([inp onBus:bus]) used=YES;
        if(used) gVisibleBuses|=1u<<bus;
    }
    MRStrip *m = [[MRStrip alloc] initWithInput:nil];
    [m enableBusControls];
    [_mix addSubview:m];
    [_strips addObject:m];
    for (MRInput *inp in e.inputs) {
        if (!inp.volmeter) continue;
        MRStrip *s = [[MRStrip alloc] initWithInput:inp];
        __weak MRInput *weakInput=inp;
        s.openAudio=^{if(weakInput)[weakOwner openSettings:weakInput page:@"Audio"];};
        [_mix addSubview:s];
        [_strips addObject:s];
    }
    // Buses auxiliares A–E: filas compactas en una sola columna.
    [_busRack removeFromSuperview];
    _busRack=[[MRFlippedPanel alloc] initWithFrame:NSZeroRect]; _busRack.wantsLayer=YES; _busRack.layer.backgroundColor=mrPanel.CGColor; styleCard(_busRack);
    _busRows=[NSMutableArray array];
    for(NSUInteger bus=1;bus<BCBusCount;bus++) if((gVisibleBuses>>bus)&1){
        MRBusRow *row=[[MRBusRow alloc] initWithBus:bus]; [_busRack addSubview:row]; [_busRows addObject:row];
    }
    [_mix addSubview:_busRack];
    MRStrip *hp=[[MRStrip alloc] initWithInput:nil];hp.headphones=YES;
    hp.name.stringValue=BCTr(@"Auric.");hp.name.toolTip=BCTr(@"Auriculares");hp.name.textColor=mrOrange;
    [_mix addSubview:hp];[_strips addObject:hp];
    MRStrip *dj=[[MRStrip alloc] initWithInput:nil];dj.djCaster=YES;   // máster de lo que sale de DJ Caster
    [_mix addSubview:dj];[_strips addObject:dj];
    [self layoutAll];
}

#pragma mark Interacción

- (void)tileClicked:(MRTile *)t { [[MREngine shared] setPreview:t.input]; }
- (void)tile:(MRTile *)t draggedTo:(NSPoint)center
{
    // Hueco fijo de la cuadrícula más cercano (no las cajas, que se van moviendo y harían oscilar el destino);
    // el resto se reacomoda con animación.
    NSUInteger best = NSNotFound; CGFloat bestD = CGFLOAT_MAX;
    for (NSArray *slotInfo in _slots) {
        NSRect slot = [slotInfo[1] rectValue]; CGFloat d = hypot(NSMidX(slot) - center.x, NSMidY(slot) - center.y);
        if (d < bestD) { bestD = d; best = [slotInfo[0] unsignedIntegerValue]; }
    }
    if (best == NSNotFound) return;
    NSUInteger from = [_tiles indexOfObjectIdenticalTo:t];
    if (from == best) return;
    _draggingTile = t;
    [_tiles removeObjectAtIndex:from]; [_tiles insertObject:t atIndex:best];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx){ ctx.duration = .14; ctx.allowsImplicitAnimation = YES; [self layoutGrid]; }];
}
// Lleva la entrada a la posición `pos` (1…N): las demás se desplazan y todas se renumeran 1, 2, 3… según su sitio.
- (BOOL)moveInput:(MRInput *)inp toPosition:(NSInteger)pos
{
    MREngine *e = [MREngine shared];
    NSUInteger from = [e.inputs indexOfObjectIdenticalTo:inp];
    if (from == NSNotFound || !e.inputs.count) return NO;
    NSUInteger to = (NSUInteger)MIN(MAX(pos, 1), (NSInteger)e.inputs.count) - 1;
    if (to != from) { [e.inputs removeObjectAtIndex:from]; [e.inputs insertObject:inp atIndex:to]; }
    [e renumberInputsByPosition];
    [self rebuildInputs];
    return YES;
}
- (void)tileDropped:(MRTile *)t
{
    _draggingTile = nil;
    MREngine *e = [MREngine shared];
    NSMutableArray *order = [NSMutableArray array];
    for (MRTile *o in _tiles) [order addObject:o.input];
    BOOL changed = ![order isEqualToArray:e.inputs];
    if (changed) {
        [e.inputs setArray:order];
        [e renumberInputsByPosition];
        [self rebuildMixer]; [self layoutMixer];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx){ ctx.duration = .16; ctx.allowsImplicitAnimation = YES; [self layoutGrid]; }];
}

- (void)toggleCollapse:(MRTile *)t
{
    t.collapsed = !t.collapsed;
    [MREngine.shared setInput:t.input collapsed:t.collapsed];
    [t layoutTile];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx){ ctx.duration = .16; ctx.allowsImplicitAnimation = YES; [self layoutGrid]; }];
}
// Monitor grande de una entrada: ventana flotante 16:9 que se puede redimensionar y llevar a otra pantalla.
- (void)showInputMonitor:(MRInput *)input
{
    if (!input) return;
    // Ventana grande con pizarra y, en entradas web, control directo del navegador (ratón y teclado).
    [BCWhiteboard showForInput:input near:self.window]; return;
    if (!_monitors) _monitors = [NSMutableDictionary dictionary];
    NSValue *key = [NSValue valueWithNonretainedObject:input];
    NSWindow *w = _monitors[key];
    if (!w) {
        w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 540)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
            backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO; w.contentAspectRatio = NSMakeSize(16, 9); w.minSize = NSMakeSize(320, 200);
        w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.backgroundColor = NSColor.blackColor;
        w.level = NSFloatingWindowLevel; w.hidesOnDeactivate = NO; w.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
        MRVideoView *v = [[MRVideoView alloc] initWithFrame:w.contentView.bounds];
        v.mode = MRVideoViewInput; v.input = input; v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [w.contentView addSubview:v];
        NSRect f = w.frame; f.origin = NSMakePoint(NSMidX(self.window.frame) - f.size.width / 2, NSMidY(self.window.frame) - f.size.height / 2);
        [w setFrame:f display:NO];
        _monitors[key] = w;
        __weak MRMainWindowController *ws = self; __block id token = nil;
        token = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:w queue:nil usingBlock:^(NSNotification *n) {
            MRMainWindowController *me = ws; [me->_monitors removeObjectForKey:key];
            [NSNotificationCenter.defaultCenter removeObserver:token];
        }];
    }
    w.title = [NSString stringWithFormat:BCTr(@"Entrada %ld · %@"), (long)input.number, input.title];
    [w makeKeyAndOrderFront:nil];
}
- (void)tileContextMenu:(MRTile *)t event:(NSEvent *)ev
{
    // Rótulos de Boig Titler: primero el panel de personas; el menú de siempre queda en «Más opciones…».
    if ([BCTitleDesigner isTitlerInput:t.input] && !(ev.modifierFlags & NSEventModifierFlagOption)) {
        NSPoint p = [t convertPoint:ev.locationInWindow fromView:nil];
        __weak MRMainWindowController *ws = self; __weak MRTile *wt = t;
        [BCTitleDesigner showPeoplePickerForInput:t.input inView:t at:p more:^{
            MRTile *tt = wt; if (!tt) return;
            [[ws tileMenu:tt] popUpMenuPositioningItem:nil atLocation:p inView:tt];
        }];
        return;
    }
    [NSMenu popUpContextMenu:[self tileMenu:t] withEvent:ev forView:t];
}
- (NSMenu *)tileMenu:(MRTile *)t
{
    NSMenu *m = [NSMenu new];
    MRInput *inp = t.input;
    MREngine *e = [MREngine shared];
    __weak MRMainWindowController *ws = self;
    void (^add)(NSString *, void (^)(void)) = ^(NSString *title, void (^blk)(void)) {
        NSMenuItem *it = [m addItemWithTitle:title action:@selector(runBlock:) keyEquivalent:@""];
        it.target = ws;
        it.representedObject = [blk copy];
    };
    add(BCTr(@"Ajustes de la entrada…"), ^{ [ws openSettings:inp page:@"Fuente"]; });
    add(BCTr(@"Cambiar… (otra cámara, resolución, archivo, invitado)"), ^{ [ws showInputSelectorReplacing:inp]; });
    add([BCWhiteboard canNavigate:inp] ? BCTr(@"Ver en grande · navegar y pizarra…") : BCTr(@"Ver en grande · pizarra…"), ^{ [ws showInputMonitor:inp]; });
    if ([BCWhiteboard hasDrawing:inp]) add(BCTr(@"Borrar lo dibujado en la pizarra"), ^{ [BCWhiteboard clearInput:inp]; });
    add(t.collapsed ? BCTr(@"Desplegar caja") : BCTr(@"Plegar caja a un lado (clic derecho en el título)"), ^{ [ws toggleCollapse:t]; });
    if (inp.volmeter) add(BCTr(@"Ecualizador, compresor y autoganancia…"), ^{ [BCAudioFXWindow showForInput:inp]; });
    add(BCTr(@"Enviar a preview"), ^{ [e setPreview:inp]; });
    add(BCTr(@"Corte a programa"), ^{ [e cutTo:inp]; });
    add(BCTr(@"Mover a la posición…"), ^{
        NSString *n = [ws prompt:BCTr(@"Mover a la posición") info:[NSString stringWithFormat:BCTr(@"Número de 1 a %lu. Las demás entradas se desplazan y se renumeran."), (unsigned long)e.inputs.count] value:[@(inp.number) stringValue]];
        if (n.integerValue > 0) [ws moveInput:inp toPosition:n.integerValue];
    });
    if (inp.number != 1) add(BCTr(@"Mover al principio (posición 1)"), ^{ [ws moveInput:inp toPosition:1]; });
    add(BCTr(@"Renombrar…"), ^{
        NSString *n = [ws prompt:BCTr(@"Nombre de la entrada") info:@"" value:inp.title];
        if (n.length) {
            inp.title = n;
            [ws rebuildInputs];
        }
    });
    if (inp.kind == MRInputKindVideoFile) {
        add(BCTr(@"Reproducir / Pausa"), ^{ [e mediaPlayPause:inp]; });
        add(@"Stop", ^{ [e mediaStop:inp]; });
        add(BCTr(@"Reiniciar"), ^{ [e mediaRestart:inp]; });
        if (!inp.listFiles.count) add(BCTr(@"Puntos de entrada y salida…"), ^{ [ws openSettings:inp page:@"Recorte"]; });
    }
    if ([BCTitleDesigner isTitlerInput:inp]) {
        add(BCTr(@"Elegir persona…"), ^{ [BCTitleDesigner showPeoplePickerForInput:inp inView:t at:NSMakePoint(NSMidX(t.bounds), NSMidY(t.bounds)) more:nil]; });
        add(BCTr(@"Editar en Boig Titler…"), ^{ [BCTitleDesigner.shared editInput:inp]; });
    } else if (BCIsGraphic(inp.source))
        add(BCTr(@"Editar rótulo (plantilla, textos, CSV, colores)…"), ^{ [ws openSettings:inp page:@"Fuente"]; });
    else if (inp.kind == MRInputKindTitle)
        add(BCTr(@"Editar texto…"), ^{
            NSString *n = [ws prompt:BCTr(@"Texto del título") info:@"" value:inp.settingsSnapshot[@"text"] ?: @""];
            if (n) [e updateInput:inp settings:@{@"text": n}];
        });
    if (inp.kind == MRInputKindBrowser)
        add(BCTr(@"Cambiar URL…"), ^{
            if([inp.settingsSnapshot[@"mesaVideoCall"] boolValue]) { [ws openSettings:inp page:@"Fuente"]; return; }
            NSString *n = [ws prompt:@"URL" info:@"" value:inp.settingsSnapshot[@"url"] ?: @""];
            if (n.length) [e updateInput:inp settings:@{@"url": n}];
        });
    NSMenu *layers = [[NSMenu alloc] initWithTitle:BCTr(@"Capa para Merge")];
    NSMenuItem *parent = [m addItemWithTitle:BCTr(@"Capa para Merge") action:nil keyEquivalent:@""];
    parent.submenu = layers;
    for (MRInput *layer in e.inputs) {
        if (layer == inp || layer.kind == MRInputKindAudio) continue;
        NSMenuItem *choice = [layers addItemWithTitle:layer.title action:nil keyEquivalent:@""];
        NSMenu *positions = [NSMenu new];
        choice.submenu = positions;
        for (NSString *position in @[BCTr(@"Lienzo completo · 1920 × 1080"),BCTr(@"Abajo a la izquierda"), BCTr(@"Abajo a la derecha")]) {
            NSMenuItem *item = [positions addItemWithTitle:position action:@selector(runBlock:) keyEquivalent:@""];
            item.target = self;
            item.representedObject = [^{ if([position hasPrefix:@"Lienzo"]) [e configureLayer:1 onInput:inp settings:@{@"input":@(layer.number),@"x":@0,@"y":@0,@"width":@1920,@"height":@1080,@"rotation":@0,@"visible":@YES,@"left":@0,@"top":@0,@"right":@0,@"bottom":@0}]; else [e setMergeLayer:layer onInput:inp right:[position hasSuffix:@"derecha"]]; } copy];
        }
    }
    NSMenuItem *clear = [layers addItemWithTitle:BCTr(@"Quitar capa") action:@selector(runBlock:) keyEquivalent:@""];
    clear.target = self;
    clear.representedObject = [^{ [e setMergeLayer:nil onInput:inp right:NO]; } copy];
    [m addItem:[NSMenuItem separatorItem]];
    add(BCTr(@"Quitar entrada"), ^{
        [e removeInput:inp];
        [ws rebuildInputs];
    });
    return m;
}

- (void)runBlock:(NSMenuItem *)it
{
    void (^b)(void) = it.representedObject;
    if (b) b();
}

- (NSArray *)remoteActions {
    NSMutableArray *actions=[BCControlSurface.actions mutableCopy];
    if(![MREngine.generalSettings[@"webRecording"] boolValue])[actions removeObjectsInArray:@[@"Record",@"MultiCorder"]];
    return actions;
}
- (NSDictionary *)remoteState {
    MREngine *e=MREngine.shared;NSMutableArray *inputs=[NSMutableArray new],*overlays=[NSMutableArray new];
    for(MRInput *i in e.inputs){NSMutableDictionary *item=[@{@"number":@(i.number),@"name":i.title ?: @""} mutableCopy];
        if(i.volmeter)item[@"muted"]=@([e isMuted:i]);
        if(i.kind==MRInputKindTitle)item[@"text"]=i.settingsSnapshot[@"text"] ?: @"";[inputs addObject:item];}
    for(int n=1;n<=8;n++)if([e overlayInput:n])[overlays addObject:[NSString stringWithFormat:@"Overlay %d",n]];
    MRInput *slides=[e activeSlidesInput];NSDictionary *sl=slides.settingsSnapshot;
    NSDictionary *slideInfo=slides?@{@"n":@([sl[@"mesaSlideIndex"] integerValue]+1),@"total":@(BCSlidePaths(sl).count),@"name":slides.title ?: @""}:@{};
    return @{@"slides":slideInfo,@"prompter":@(BCTeleprompter.shared.playing),@"recordAllowed":@([MREngine.generalSettings[@"webRecording"] boolValue]),@"inputs":inputs,@"preview":@(e.previewInput.number),@"program":@(e.programInput.number),@"actions":self.remoteActions,@"overlays":overlays,@"record":@(e.recording),@"iso":@(e.multicorderActive),@"black":@(e.ftbActive)};
}
- (BOOL)remoteCommand:(NSDictionary *)event {
    MREngine *e=MREngine.shared;NSNumber *n=event[@"preview"] ?: event[@"title"];
    if(n){if(![n isKindOfClass:NSNumber.class] || n.integerValue!=n.doubleValue)return NO;
        for(MRInput *i in e.inputs)if(i.number==n.integerValue){
            if(event.count==1 && event[@"preview"]){[e setPreview:i];return YES;}
            NSString *t=event[@"text"];if(event.count==2 && event[@"title"] && i.kind==MRInputKindTitle && [t isKindOfClass:NSString.class] && t.length<=2000){[e updateInput:i settings:@{@"text":t}];return YES;}
        }
        return NO;
    }
    // Página para tablet, móvil u otro ordenador: entrada directa a Programa, silencio, diapositivas y guion.
    if(event.count==1){
        NSNumber *to=event[@"program"],*mute=event[@"mute"],*slide=event[@"slide"];NSString *pr=event[@"prompter"];
        if(to || mute){
            NSNumber *k=to ?: mute;if(![k isKindOfClass:NSNumber.class])return NO;
            for(MRInput *i in e.inputs)if(i.number==k.integerValue){
                if(to){[e cutTo:i];return YES;}
                if(!i.volmeter)return NO;
                [e setMuted:![e isMuted:i] input:i];return YES;
            }
            return NO;
        }
        if(slide){MRInput *i=[e activeSlidesInput];return [slide isKindOfClass:NSNumber.class] && i && [e slideStep:slide.integerValue<0?-1:1 input:i];}
        if(pr){BCTeleprompter *t=BCTeleprompter.shared;
            if([pr isEqual:@"toggle"])[t togglePlay];else if([pr isEqual:@"restart"])[t restart];
            else if([pr isEqual:@"up"])[t nudge:-1];else if([pr isEqual:@"down"])[t nudge:1];else return NO;
            return YES;}
    }
    NSString *a=event[@"action"];if(event.count!=1 || ![self.remoteActions containsObject:a ?: NSNull.null])return NO;
    if([a isEqual:@"Record"]){if(e.multiOwnsProgram)return NO;if(e.recording)return BCRequestRecordingStop(self.window,e,NO);return [e startRecording:NULL];}
    if([a isEqual:@"MultiCorder"]){if(e.multicorderActive)return BCRequestRecordingStop(self.window,e,YES);return [self confirmLoad:BCLoadMulti] && [e startMultiCorder:NULL];}
    if(!e.previewInput)return NO;[self performLiveAction:a];return YES;
}
// Acciones de teclado sobre una entrada concreta o la de Preview/Programa; YES si la reconoce.
- (BOOL)performInputAction:(NSString *)action {
    MREngine *e=MREngine.shared;
    MRInput *(^byNumber)(NSString *)=^MRInput *(NSString *prefix){
        NSInteger n=[[action substringFromIndex:prefix.length] integerValue];
        for(MRInput *i in e.inputs) if(i.number==n) return i;
        return nil;
    };
    void (^audio)(MRInput *)=^(MRInput *i){ if(i && i.volmeter) [e setMuted:![e isMuted:i] input:i]; else NSBeep(); };
    void (^master)(MRInput *)=^(MRInput *i){ if(i && i.volmeter){ i.busMaster=!i.busMaster; [e updateMixersFor:i]; } else NSBeep(); };
    BOOL (^media)(MRInput *)=^BOOL(MRInput *i){ if(i.kind==MRInputKindVideoFile) return YES; NSBeep(); return NO; };
    if([action hasPrefix:@"Audio entrada "]) audio(byNumber(@"Audio entrada "));
    else if([action hasPrefix:@"Master entrada "]) master(byNumber(@"Master entrada "));
    else if([action hasPrefix:@"Entrada "] && [action hasSuffix:@" a Programa"]) { MRInput *i=byNumber(@"Entrada "); if(i)[e cutTo:i]; else NSBeep(); }
    else if([action isEqual:@"Audio de la entrada en Preview"]) audio(e.previewInput);
    else if([action isEqual:@"Audio de la entrada en Programa"]) audio(e.programInput);
    else if([action isEqual:@"Master de la entrada en Preview"]) master(e.previewInput);
    else if([action isEqual:@"Master de la entrada en Programa"]) master(e.programInput);
    else if([action isEqual:@"Diapositiva siguiente"] || [action isEqual:@"Diapositiva anterior"]) {
        MRInput *i=[e activeSlidesInput]; if(!i || ![e slideStep:[action isEqual:@"Diapositiva siguiente"]?1:-1 input:i]) NSBeep();
    }
    else if([action isEqual:@"Reproducir/Pausa en Preview"]) { if(media(e.previewInput)) [e mediaPlayPause:e.previewInput]; }
    else if([action isEqual:@"Reproducir/Pausa en Programa"]) { if(media(e.programInput)) [e mediaPlayPause:e.programInput]; }
    else if([action isEqual:@"Reiniciar clip en Preview"]) { if(media(e.previewInput)) [e mediaRestart:e.previewInput]; }
    else if([action isEqual:@"Reiniciar clip en Programa"]) { if(media(e.programInput)) [e mediaRestart:e.programInput]; }
    else if([action isEqual:@"Stop en Preview"]) { if(media(e.previewInput)) [e mediaStop:e.previewInput]; }
    else if([action isEqual:@"Loop en Preview"]) { if(media(e.previewInput)) [e setLoop:![e isLoop:e.previewInput] input:e.previewInput]; }
    else if([action hasPrefix:@"STREAM "]) [self toggleStreamAt:[[action substringFromIndex:7] integerValue]-1];
    else if([action isEqual:@"Mostrar/ocultar mezclador de audio"]) { _audioHidden=!_audioHidden; [NSUserDefaults.standardUserDefaults setBool:_audioHidden forKey:@"BoigAudioHidden"]; [self layoutAll]; }
    else return NO;
    return YES;
}
- (void)performLiveAction:(NSString *)action {
    MREngine *e=MREngine.shared;
    NSUInteger mark=[BCMarkerActions() indexOfObject:action];
    if(mark!=NSNotFound){
        if(![BCRecordingJournal markAction:action])NSBeep();
        return;
    }
    if([self performInputAction:action]) return;
    if([action isEqual:@"Cut (alternativo)"])action=@"Cut";
    if([action isEqual:@"Fade (alternativo)"] || [action isEqual:@"Fade (teclado numérico)"])action=@"Fade";
    if([action hasPrefix:@"Entrada "]){
        NSInteger number=[[action substringFromIndex:8] integerValue];
        for(MRInput *i in e.inputs)if(i.number==number){[e setPreview:i];break;}
    }
    else if([action isEqual:@"Record"]) [self toggleRecord];
    else if([action isEqual:@"MultiCorder"]) [self toggleMultiCorder];
    else if([action hasPrefix:@"Overlay "]) [e pressOverlay:[[action substringFromIndex:8] integerValue]];
    else if([action hasPrefix:@"Preview "]) {
        if(!e.inputs.count) return;
        NSInteger index=[e.inputs indexOfObjectIdenticalTo:e.previewInput];
        if(index==NSNotFound) index=0;
        else index=(index+([action isEqual:@"Preview anterior"]?-1:1)+(NSInteger)e.inputs.count)%(NSInteger)e.inputs.count;
        [e setPreview:e.inputs[index]];
    } else [e takeSlot:action input:e.previewInput];
}
// Fuera de la ventana principal: si el foco está en una web o en la pizarra en modo navegar, las teclas de escribir
// (letras, números, espacio, flechas, intro, borrar) van a la página; Tab, F1–F12 y combinaciones con ⌃⌥⌘ siguen siendo de la mesa.
- (BOOL)typingIntoPage:(NSEvent *)e
{
    NSResponder *r=e.window.firstResponder; BOOL page=NO;
    for(NSView *v=[r isKindOfClass:NSView.class]?(NSView *)r:nil; v; v=v.superview)
        if([v isKindOfClass:WKWebView.class] || ([v respondsToSelector:@selector(owner)] && [[(id)v owner] respondsToSelector:NSSelectorFromString(@"navigating")] && [[[(id)v owner] valueForKey:@"navigating"] boolValue])){ page=YES; break; }
    if(!page) return NO;
    NSString *key=BCEventShortcut(e); if(!key) return YES;
    if([key containsString:@"+"]) return NO;
    return key.length==1 || [@[@"espacio",@"intro",@"izquierda",@"derecha",@"arriba",@"abajo",@"borrar",@"retroceso",@"suprimir",@"inicio",@"fin",@"págarriba",@"págabajo"] containsObject:key];
}
- (BOOL)handleKey:(NSEvent *)e
{
    if ([e.window.firstResponder isKindOfClass:[NSTextView class]]) return NO;
    if(self.window.attachedSheet) return NO;
    // ← → pasan diapositivas cuando hay una entrada de diapositivas: la de la ventana ampliada que tengas delante,
    // si no la de Programa/Preview (o dentro de la composición en Programa), si no la primera de la mesa.
    if((e.keyCode==123 || e.keyCode==124) && !(e.modifierFlags & (NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption|NSEventModifierFlagShift))){
        MREngine *en=MREngine.shared; MRInput *s=nil;
        for(id c in @[e.window.windowController ?: NSNull.null, e.window.delegate ?: NSNull.null])
            if([c respondsToSelector:@selector(input)]){ id i=[c input]; if([i isKindOfClass:MRInput.class] && BCIsSlidesInput([i settingsSnapshot])) s=i; }
        if(!s) s=[en activeSlidesInput];
        if(s){ if(!e.isARepeat) [en slideStep:e.keyCode==124?1:-1 input:s]; return YES; }
    }
    NSString *key=BCEventShortcut(e);
    NSDictionary *keys=MREngine.generalSettings[@"shortcuts"];
    if(!key)return NO;
    for(NSString *action in keys) if([key isEqual:keys[action]]){
        if(!e.isARepeat)[self performLiveAction:action];return YES;
    }
    return NO;
}

- (NSString *)prompt:(NSString *)title info:(NSString *)info value:(NSString *)value
{
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = info ?: @"";
    [a addButtonWithTitle:BCTr(@"Aceptar")];
    [a addButtonWithTitle:BCTr(@"Cancelar")];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 420, 24)];
    f.stringValue = value ?: @"";
    a.accessoryView = f;
    a.window.initialFirstResponder = f;
    if ([a runModal] != NSAlertFirstButtonReturn) return nil;
    return f.stringValue;
}

#pragma mark Añadir entradas

- (NSMenuItem *)item:(NSString *)t block:(void (^)(void))b
{
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:t action:@selector(runBlock:) keyEquivalent:@""];
    it.target = self;
    it.representedObject = [b copy];
    return it;
}

- (void)added:(MRInput *)i
{
    if (!i) {
        NSAlert *a = [NSAlert new];
        a.messageText = BCTr(@"No se pudo crear la entrada");
        a.informativeText = BCTr(@"Revisa el registro en ~/Library/Application Support/MesaRealizacion/logs");
        [a runModal];
        return;
    }
    [self rebuildInputs];
    if (![MREngine shared].previewInput) [[MREngine shared] setPreview:i];
}

- (void)showInputSelectorReplacing:(MRInput *)input
{
    if (self.window.attachedSheet || !input) return;
    [_inputSelector.window close];
    __weak MRMainWindowController *ws = self;
    _inputSelector = [[MRInputSelector alloc] initWithEngine:MREngine.shared added:^(MRInput *i) { [ws rebuildInputs]; }];
    _inputSelector.replacing = input;
    [_inputSelector presentFor:self.window];
}
- (void)showInputSelector
{
    if (self.window.attachedSheet) return;
    if (_inputSelector.window.isVisible && !_inputSelector.replacing) { [_inputSelector.window makeKeyAndOrderFront:nil]; return; }
    [_inputSelector.window close];
    __weak MRMainWindowController *ws = self;
    _inputSelector = [[MRInputSelector alloc] initWithEngine:MREngine.shared added:^(MRInput *input) { [ws added:input]; }];
    [_inputSelector presentFor:self.window];
}

#pragma mark Presets

- (void)newPreset
{
    if(MREngine.shared.multicorderActive) { [self alert:BCTr(@"MultiCorder activo") info:BCTr(@"Detén la toma antes de sustituir las entradas.")]; return; }
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"¿Empezar un preset nuevo?");
    a.informativeText = BCTr(@"Se quitarán todas las entradas actuales.");
    [a addButtonWithTitle:BCTr(@"Nuevo")];
    [a addButtonWithTitle:BCTr(@"Cancelar")];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    MREngine *e = [MREngine shared];
    for (MRInput *i in [e.inputs copy]) [e removeInput:i];
    [e.multicorderInputs removeAllObjects];
    [e resetTransitionOptions];
    [_recovery allowNewSession];_presetPath = nil;
    [self rebuildInputs];
}

- (void)openPreset {
    if(MREngine.shared.multicorderActive) { [self alert:BCTr(@"MultiCorder activo") info:BCTr(@"Detén la toma antes de sustituir las entradas.")]; return; }
    NSOpenPanel *p=NSOpenPanel.openPanel; p.canChooseDirectories=YES;
    if([p runModal]!=NSModalResponseOK) return;
    NSURL *url=p.URL.hasDirectoryPath?[p.URL URLByAppendingPathComponent:@"Mesa.mesapreset"]:p.URL;
    if(![MREngine.shared loadPresetFrom:url.path]) { [self alert:BCTr(@"No se pudo abrir la producción") info:BCTr(@"Comprueba el preset y los archivos de su carpeta Medios.")]; return; }
    [_recovery allowNewSession];_presetPath=url.path; [self rebuildInputs];
}
- (void)exportProduction {
    NSSavePanel *panel=NSSavePanel.savePanel; panel.nameFieldStringValue=BCTr(@"Producción portátil");
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
        if(response!=NSModalResponseOK) return;
        NSURL *dest=panel.URL; NSFileManager *fm=NSFileManager.defaultManager;
        if([fm fileExistsAtPath:dest.path]) { [self alert:BCTr(@"Elige un nombre nuevo") info:BCTr(@"Ya existe un archivo o carpeta con ese nombre.")]; return; }
        NSURL *staging=[dest.URLByDeletingLastPathComponent URLByAppendingPathComponent:[@".boig-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSError *err=nil;
        if(![fm createDirectoryAtURL:staging withIntermediateDirectories:NO attributes:nil error:&err]) { [self alert:BCTr(@"No se pudo preparar la carpeta") info:err.localizedDescription]; return; }
        if(![MREngine.shared savePresetTo:[staging URLByAppendingPathComponent:@"Mesa.mesapreset"].path]) {
            [fm removeItemAtURL:staging error:nil]; [self alert:BCTr(@"No se pudo guardar el preset") info:BCTr(@"Comprueba el espacio de disco.")]; return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            NSError *failure=nil; BOOL ok=[BCPresetMedia packageAt:staging destination:dest error:&failure];
            if(!ok) [fm removeItemAtURL:staging error:nil];
            dispatch_async(dispatch_get_main_queue(),^{ if(ok) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[dest]];
                else [self alert:BCTr(@"No se pudo exportar la producción") info:failure.localizedDescription]; });
        });
    }];
}

- (void)savePreset:(BOOL)as
{
    if (!_presetPath || as) {
        NSSavePanel *p = [NSSavePanel savePanel];
        p.nameFieldStringValue = @"Preset.mesapreset";
        if ([p runModal] != NSModalResponseOK) return;
        _presetPath = p.URL.path;
    }
    if(![MREngine.shared savePresetTo:_presetPath]) [self alert:BCTr(@"No se pudo guardar el preset") info:BCTr(@"Comprueba la carpeta de destino.")];
}

#pragma mark Grabación / emisión

// Captura de pantalla: macOS exige el permiso "Grabación de pantalla" para esta app
- (BOOL)checkScreenPermission
{
    if (CGPreflightScreenCaptureAccess()) return YES;
    CGRequestScreenCaptureAccess();
    NSAlert *a = [NSAlert new];
    a.messageText = BCTr(@"Falta el permiso de Grabación de pantalla");
    a.informativeText = BCTr(@"Activa «Boig Caster Pro» en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema, y vuelve a abrir la app.");
    [a addButtonWithTitle:BCTr(@"Abrir Ajustes")];
    [a addButtonWithTitle:BCTr(@"Cancelar")];
    if ([a runModal] == NSAlertFirstButtonReturn)
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
    return NO;
}

- (void)alert:(NSString *)msg info:(NSString *)info
{
    NSAlert *a = [NSAlert new];
    a.messageText = msg;
    a.informativeText = info ?: @"";
    [a runModal];
}

- (BOOL)confirmLoad:(BCLoadTarget)target {
    BCLoadPlan *plan=[BCLoadPlan forEngine:MREngine.shared target:target stream:nil];
    NSString *disk=BCWriteWarning(MREngine.shared,target==BCLoadMulti);
    if (!plan.risk && !disk) return YES;
    NSAlert *alert=[NSAlert new];
    alert.messageText=BCTr(@"Revisa la carga antes de grabar");
    alert.informativeText=disk ? (plan.risk ? [NSString stringWithFormat:@"%@\n\n%@",disk,plan.detail] : disk) : plan.detail;
    [alert addButtonWithTitle:BCTr(@"Cancelar")];
    [alert addButtonWithTitle:BCTr(@"Grabar de todos modos")];
    return alert.runModal==NSAlertSecondButtonReturn;
}
- (void)toggleRecord
{
    MREngine *e = [MREngine shared];
    if (e.multiOwnsProgram) {
        [self alert:BCTr(@"El programa ya se está grabando con el MultiCorder") info:BCTr(@"Para parar, pulsa MultiCorder.")];
        return;
    }
    if (e.recording) BCRequestRecordingStop(self.window,e,NO);
    else {
        NSString *err;
        if (![self confirmLoad:BCLoadRecording]) return;
        if (![e startRecording:&err]) [self alert:BCTr(@"No se pudo grabar") info:err];
    }
}

- (void)toggleMultiCorder
{
    MREngine *e = [MREngine shared];
    if (e.multicorderActive) BCRequestRecordingStop(self.window,e,YES);
    else {
        NSString *err;
        NSDictionary *settings=MREngine.generalSettings;
        BOOL waves=NO; for(NSString *bus in BCBusOutputs.busNames) waves|=[settings[[@"wave" stringByAppendingString:bus]] boolValue];
        if (!e.multicorderInputs.count && !waves) { [self openSettings:nil page:@"MultiCorder"]; return; }
        if (![self confirmLoad:BCLoadMulti]) return;
        if (![e startMultiCorder:&err]) [self alert:@"MultiCorder" info:err];
    }
}

- (void)openSettings:(MRInput *)input page:(NSString *)page
{
    if(self.window.attachedSheet) return;
    if(_settings.window.isVisible){
        if(_settings.input==input){ [_settings showPage:page]; return; }
        [_settings.window close];
    }
    _settings=[[MRStudioSettings alloc] initWithInput:input page:page];
    __weak MRMainWindowController *weakSelf=self;
    _settings.openMatrix=^{[weakSelf openAudioMatrix];};
    _settings.changeSource=^(MRInput *i){ [weakSelf showInputSelectorReplacing:i]; };
    _settings.openOutput=^(NSInteger index){ [weakSelf editOutput:index]; };
    if(input) _settings.onClose=^{ [weakSelf settingsSheetEnded:nil]; };
    [_settings presentFor:self.window];
}
- (void)settingsSheetEnded:(NSNotification *)note {
    [self refreshCategoryMenu]; [self layoutGrid];
}
- (void)editOutput:(NSInteger)index
{
    [_outputEditor close];
    _outputEditor=[[MROutputEditor alloc] initWithIndex:index];
    [_outputEditor showWindow:nil];
    [_outputEditor.window makeKeyAndOrderFront:nil];
}

- (void)toggleStreamAt:(NSInteger)index
{
    MREngine *e=MREngine.shared;
    MRStreamOutput *out=e.streams[index];
    if (out.busy) { [out stop];return; }
    NSDictionary *s=out.settings;
    NSString *provider=s[@"provider"];
    NSDictionary *secrets=[MROutputEditor credentialsFor:index provider:provider];
    NSString *server=[MRStreamOutput platformServer:provider] ?: secrets[@"server"];
    NSString *key=secrets[@"key"] ?: @"";
    if (!server.length || (![provider isEqual:@"SRT"] && !key.length)) { [self editOutput:index];return; }
    BCLoadPlan *plan=[BCLoadPlan forEngine:e target:BCLoadStream stream:s];
    s=[plan resolve:s];
    if (plan.risk) {
        NSAlert *a=[NSAlert new];
        a.messageText=BCTr(@"Revisa la carga antes de emitir");
        a.informativeText=plan.detail;
        [a addButtonWithTitle:BCTr(@"Cancelar")];
        [a addButtonWithTitle:[NSString stringWithFormat:BCTr(@"Emitir con %@"),s[@"encoder"]]];
        if (![s[@"encoder"] isEqual:plan.recommended])
            [a addButtonWithTitle:[NSString stringWithFormat:BCTr(@"Usar %@ solo esta vez"),plan.recommended]];
        NSModalResponse choice=a.runModal;
        if (choice==NSAlertThirdButtonReturn) {
            NSMutableDictionary *once=s.mutableCopy; once[@"encoder"]=plan.recommended; s=once;
        } else if (choice!=NSAlertSecondButtonReturn) return;
    }
    NSString *reason=nil;
    if (![e startStream:index server:server key:key settings:s error:&reason])
        [self alert:BCTr(@"No se pudo iniciar la emisión") info:reason];
}

- (void)openStudioCheck {
    if(!_studioCheck) _studioCheck=[[BCStudioCheck alloc] initWithEngine:MREngine.shared recovery:_recovery];
    [_studioCheck showCheck];
}

- (NSMenu *)buildPanelsMenu
{
    NSMenu *panels=[[NSMenu alloc] initWithTitle:BCTr(@"Paneles")];
    __weak typeof(self) ws=self;
    [panels addItem:[ws item:BCTr(@"Podcast automático…") block:^{[BCPodcast show];}]];
    [panels addItem:[ws item:BCTr(@"Comprobar mi estudio…") block:^{[ws openStudioCheck];}]];
    [panels addItem:[ws item:BCTr(@"Matriz de canales de audio") block:^{[ws openAudioMatrix];}]];
    [panels addItem:[ws item:BCTr(@"Separar / acoplar audio") block:^{[ws toggleDock:YES];}]];
    [panels addItem:[ws item:BCTr(@"Separar / acoplar listas") block:^{[ws toggleDock:NO];}]];
    [panels addItem:NSMenuItem.separatorItem];
    [panels addItem:[ws item:BCTr(@"Boig Titler: rótulos y gráficos animados…") block:^{[BCTitleDesigner.shared showGallery];}]];
    [panels addItem:[ws item:BCTr(@"Recuperar grabaciones…") block:^{[BCRecordingRescue show];}]];
    { NSMenuItem *mk=[ws item:BCTr(@"Marcadores e informe de grabación") block:^{[BCRecordingJournal show];}]; [panels addItem:mk]; }
    { NSMenuItem *tp=[ws item:BCTr(@"Teleprompter…") block:^{[BCTeleprompter.shared showControls];}]; tp.keyEquivalent=@"t"; tp.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift; [panels addItem:tp]; }
    { NSMenuItem *cc=[ws item:BCTr(@"Subtítulos en directo…") block:^{[BCCaptions.shared showPanel];}]; cc.keyEquivalent=@"u"; cc.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift; [panels addItem:cc]; }
    { NSMenuItem *sb=[ws item:BCTr(@"DJ Caster (sonidos y música)…") block:^{[BCSoundboard.shared show];}]; sb.keyEquivalent=@"b"; sb.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagShift; [panels addItem:sb]; }
    [panels addItem:[ws item:BCTr(@"Tablet, móvil u otro ordenador…") block:^{[BCRemotePanel.shared show];}]];
    [panels addItem:[ws item:BCTr(@"Stream Deck y Companion…") block:^{[BCDeckAPI.shared showPanel];}]];
    [panels addItem:[ws item:BCTr(@"Kit de marca: colores, tipografías y logotipos…") block:^{[BCBrandKitWindow.shared show];}]];
    return panels;
}
- (void)panelsMenu:(MRButton *)anchor
{
    NSMenu *m=[self buildPanelsMenu]; BCThemeMenu(m);
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:anchor];
}

- (void)outputsMenu:(MRButton *)anchor
{
    NSMenu *menu=[NSMenu new];
    for (NSInteger i=0;i<3;i++) {
        MRStreamOutput *out=MREngine.shared.streams[i];
        NSString *name=[NSString stringWithFormat:@"STREAM %ld",(long)i+1];
        [menu addItem:[self item:[NSString stringWithFormat:@"%@ · %@",name,out.busy?BCTr(@"Detener"):BCTr(@"Iniciar")] block:^{[self toggleStreamAt:i];}]];
        [menu addItem:[self item:[BCTr(@"Configurar ") stringByAppendingString:name] block:^{[self editOutput:i];}]];
        [menu addItem:NSMenuItem.separatorItem];
    }
    [self addVirtualOutputs:menu];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:[self item:BCTr(@"Configurar grabación…") block:^{[self editOutput:3];}]];
    BCThemeMenu(menu);
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:anchor];
}

- (void)addVirtualOutputs:(NSMenu *)menu {
    if(!_virtualOut)_virtualOut=[BCVirtualOutput new];
    for(NSNumber *choice in @[@YES,@NO]){
        BOOL camera=choice.boolValue;
        NSString *active=camera?_virtualOut.cameraName:(_virtualOut.audioName ?: (_virtualOut.microphonePending?BCTr(@"Iniciando micrófono…"):nil));
        NSString *title=camera?BCTr(@"Cámara virtual · Programa"):BCTr(@"Salida de audio · Master");
        NSMenuItem *entry=[[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        NSMenu *sub=[[NSMenu alloc] initWithTitle:title];entry.submenu=sub;[menu addItem:entry];
        if(active){
            [sub addItem:[self item:[BCTr(@"Detener · ") stringByAppendingString:active] block:^{
                if(camera){[_virtualOut stopCamera];[NSUserDefaults.standardUserDefaults removeObjectForKey:@"BCVirtualCamera"];}else [_virtualOut stopAudio];
                if(!_virtualOut.cameraName && !_virtualOut.audioName)_virtualStart=0;
            }]];
        }else{
            if(!camera){
                if(@available(macOS 14.2,*)){
                    [sub addItem:[self item:BCTr(@"Crear micrófono «Boig Caster Pro Master»") block:^{
                        [_virtualOut startMicrophoneWithCompletion:^(NSString *why){
                            if(why)[self alert:BCTr(@"Micrófono Master") info:why];
                            else if(!_virtualStart)_virtualStart=NSProcessInfo.processInfo.systemUptime;
                        }];
                    }]];
                    [sub addItem:NSMenuItem.separatorItem];
                }
            }
            NSArray *devices=camera?BCVirtualOutput.cameras:BCVirtualOutput.audioDestinations;
            if(camera){
                // Cámara propia «Boig Caster Pro» primero; las de OBS no se ofrecen.
                NSString *own=BCCameraExtension.deviceName;
                NSMutableArray *list=[NSMutableArray new];
                for(NSDictionary *d in devices){
                    if([d[@"name"] rangeOfString:@"OBS" options:NSCaseInsensitiveSearch].location!=NSNotFound)continue;
                    if([d[@"name"] isEqualToString:own])[list insertObject:d atIndex:0];else [list addObject:d];
                }
                devices=list;
                if(BCCameraExtension.needsRestart){
                    [sub addItem:[self item:[NSString stringWithFormat:BCTr(@"Reinicia el Mac para terminar de instalar «%@»…"),own] block:^{[self alertCameraRestart];}]];
                    [sub addItem:NSMenuItem.separatorItem];
                }else if(!BCCameraExtension.installed){
                    [sub addItem:[self item:[NSString stringWithFormat:BCTr(@"Instalar la cámara «%@»…"),own] block:^{[self installOwnCamera];}]];
                    [sub addItem:NSMenuItem.separatorItem];
                }
            }
            for(NSDictionary *device in devices){
                [sub addItem:[self item:device[@"name"] block:^{
                    NSString *why=nil;
                    BOOL started=camera?[_virtualOut startCamera:device error:&why]:[_virtualOut startAudio:device error:&why];
                    if(!started)[self alert:title info:why ?: BCTr(@"No se pudo iniciar esta salida.")];
                    else{
                        if(!_virtualStart)_virtualStart=NSProcessInfo.processInfo.systemUptime;
                        if(camera)[NSUserDefaults.standardUserDefaults setObject:device[@"name"] forKey:@"BCVirtualCamera"];
                    }
                }]];
            }
            if(!devices.count && !camera)[sub addItemWithTitle:BCTr(@"No hay dispositivos de salida") action:nil keyEquivalent:@""];
        }
    }
    [self addNDIOutput:menu];
}
- (void)restoreVirtualCamera:(NSString *)name {
    if(!_virtualOut)_virtualOut=[BCVirtualOutput new];
    if(_virtualOut.cameraName)return;
    for(NSDictionary *d in BCVirtualOutput.cameras){
        if(![d[@"name"] isEqualToString:name])continue;
        NSString *why=nil;
        if([_virtualOut startCamera:d error:&why]){ if(!_virtualStart)_virtualStart=NSProcessInfo.processInfo.systemUptime; NSLog(@"[camara] Programa → %@", name); }
        else NSLog(@"[camara] no se pudo reactivar %@: %@", name, why);
        return;
    }
    NSLog(@"[camara] %@ no está disponible ahora", name);
}
- (void)installOwnCamera {
    [BCCameraExtension installWithCompletion:^(NSString *why, BOOL needsApproval){
        if(why){[self alert:BCTr(@"Cámara «Boig Caster Pro»") info:why];return;}
        if(needsApproval){
            NSAlert *a=[NSAlert new];a.messageText=BCTr(@"Permite la cámara «Boig Caster Pro»");
            a.informativeText=BCTr(@"macOS pide tu permiso una sola vez. En Ajustes del Sistema › General › Elementos de inicio y extensiones › Extensiones de cámara, activa «Boig Caster Pro».\n\nDespués vuelve aquí y elígela en «Cámara virtual · Programa».");
            [a addButtonWithTitle:BCTr(@"Abrir Ajustes del Sistema")];[a addButtonWithTitle:BCTr(@"Más tarde")];
            if([a runModal]==NSAlertFirstButtonReturn)
                [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.LoginItems-Settings.extension"]];
            return;
        }
        // macOS tarda un momento en publicarla; si no aparece, la anterior sigue ocupando su sitio hasta reiniciar.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            if(BCCameraExtension.installed)
                [self alert:BCTr(@"Cámara «Boig Caster Pro» lista") info:BCTr(@"Elígela en «Cámara virtual · Programa». En Zoom, Meet o Teams aparecerá como «Boig Caster Pro».")];
            else [self alertCameraRestart];
        });
    }];
}
- (void)alertCameraRestart {
    [self alert:BCTr(@"Reinicia el Mac una vez") info:BCTr(@"La cámara «Boig Caster Pro» ya está instalada, pero macOS no la pone en marcha hasta que reinicias el Mac.\n\nDespués del reinicio, ábrela en «Cámara virtual · Programa» y en Zoom, Meet o Teams aparecerá como «Boig Caster Pro». Solo hace falta esta vez.")];
}
// Programa como fuente NDI en la red (con el audio Master). Se recuerda y se vuelve a activar al abrir.
- (void)addNDIOutput:(NSMenu *)menu {
    BCNDI *ndi=BCNDI.shared; NSString *name=ndi.outputName;
    NSMenuItem *entry=[[NSMenuItem alloc] initWithTitle:name?[NSString stringWithFormat:BCTr(@"NDI · Programa (%ld conectados)"),(long)ndi.outputConnections]:BCTr(@"NDI · Programa") action:nil keyEquivalent:@""];
    NSMenu *sub=[[NSMenu alloc] initWithTitle:@"NDI"]; entry.submenu=sub; [menu addItem:entry];
    if(!BCNDIAvailable()){ [sub addItemWithTitle:BCNDIMissingHint() action:nil keyEquivalent:@""]; return; }
    if(name){
        [sub addItem:[self item:[NSString stringWithFormat:BCTr(@"Detener · %@"),name] block:^{ [ndi stopOutput]; [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BCNDIOutput"]; }]];
        return;
    }
    [sub addItem:[self item:BCTr(@"Emitir Programa por NDI como «Boig Caster Pro»") block:^{ [self startNDIOutput:@"Boig Caster Pro" remember:YES]; }]];
    [sub addItem:[self item:BCTr(@"Con otro nombre…") block:^{
        NSAlert *a=[NSAlert new]; a.messageText=BCTr(@"Nombre de la fuente NDI"); a.informativeText=BCTr(@"Así aparecerá en la red: NOMBRE-DEL-MAC (este nombre).");
        NSTextField *f=[[NSTextField alloc] initWithFrame:NSMakeRect(0,0,280,24)]; f.stringValue=@"Boig Caster Pro"; a.accessoryView=f;
        [a addButtonWithTitle:BCTr(@"Emitir")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
        if([a runModal]==NSAlertFirstButtonReturn && f.stringValue.length) [self startNDIOutput:f.stringValue remember:YES];
    }]];
}
- (void)startNDIOutput:(NSString *)name remember:(BOOL)remember {
    NSString *why=nil;
    if(![BCNDI.shared startOutputNamed:name error:&why]){ [self alert:BCTr(@"Salida NDI") info:why ?: BCTr(@"No se pudo iniciar.")]; return; }
    if(remember) [NSUserDefaults.standardUserDefaults setObject:name forKey:@"BCNDIOutput"];
}

- (void)externalMenu:(MRButton *)anchor
{
    NSMenu *menu=[NSMenu new];
    [self addVirtualOutputs:menu];
    [menu addItem:NSMenuItem.separatorItem];
    if (_external) [menu addItem:[self item:BCTr(@"Cerrar monitor externo") block:^{[_external close];}]];
    // Espejo: solo cambia lo que se ve en esta pantalla (para verse como en un espejo); grabación y emisión no se tocan.
    BOOL espejo=[NSUserDefaults.standardUserDefaults boolForKey:@"BCExternalMirror"];
    NSMenuItem *mi=[self item:BCTr(@"Ver el Program en espejo (solo esta pantalla)") block:^{
        [NSUserDefaults.standardUserDefaults setBool:!espejo forKey:@"BCExternalMirror"]; [self applyExternalMirror]; }];
    mi.state=espejo?NSControlStateValueOn:NSControlStateValueOff; [menu addItem:mi];
    [menu addItem:[self item:BCTr(@"Abrir salida EXT en una ventana") block:^{[self startExternalOn:nil];}]];
    for (NSScreen *screen in NSScreen.screens) {
        NSString *name=[BCTr(@"Salida EXT a pantalla completa · ") stringByAppendingString:screen.localizedName];
        [menu addItem:[self item:name block:^{[self startExternalOn:screen];}]];
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,0) inView:anchor];
}
- (void)startExternalOn:(NSScreen *)screen
{
    if (_external) [_external close];
    NSRect frame=screen ? screen.frame : NSMakeRect(120,120,800,450);
    NSWindowStyleMask style=screen ? NSWindowStyleMaskBorderless : NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable;
    _external=[[MRExternalWindow alloc] initWithContentRect:frame styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _external.releasedWhenClosed=NO;
    [self configureExternal];
    if (screen) { [_external setFrame:screen.frame display:NO]; _external.level=NSStatusWindowLevel; }
    _externalStart=NSProcessInfo.processInfo.systemUptime;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(externalClosed:) name:NSWindowWillCloseNotification object:_external];
    if (screen) [_external makeKeyAndOrderFront:nil]; else [_external orderFront:nil];
}
- (void)configureExternal {
    _externalMode=MREngine.generalSettings[@"external"]; NSRect frame=_external.contentView.bounds;
    _external.title=[@"EXT · " stringByAppendingString:_externalMode];
    if([_externalMode hasPrefix:@"Multiview"]) {
        _externalGrid=[[BCMultiview alloc] initWithFrame:frame columns:[_externalMode hasSuffix:@"9"]?3:2];
        [_externalGrid refresh:MREngine.shared]; _external.contentView=_externalGrid;
        _externalView=_externalGrid.views.firstObject;
    } else {
        _externalGrid=nil; _externalView=[[MRVideoView alloc] initWithFrame:frame];
        _externalView.mode=[_externalMode isEqual:@"Preview"]?MRVideoViewPreview:MRVideoViewProgram;
        _externalView.measurePresentation=YES; _external.contentView=_externalView;
    }
    [self applyExternalMirror];
}
- (void)applyExternalMirror {
    BOOL espejo=[NSUserDefaults.standardUserDefaults boolForKey:@"BCExternalMirror"];
    if(_externalGrid) for(MRVideoView *v in _externalGrid.views) v.mirrorH=NO;   // el multivista no se voltea (los rótulos se leerían al revés)
    else _externalView.mirrorH=espejo;
    if(_external) _external.title=[NSString stringWithFormat:@"EXT · %@%@",_externalMode,(espejo&&!_externalGrid)?BCTr(@" · espejo"):@""];
    [_externalView setNeedsDisplay:YES];
}
- (void)externalClosed:(NSNotification *)n
{
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:n.object];
    _external.contentView=nil; _externalGrid=nil; _externalView=nil; _external=nil; _externalStart=0;
}

- (void)refreshOutputs
{
    MREngine *e=MREngine.shared;
    for (NSInteger i=0;i<5;i++) {
        MRStreamOutput *out=i<3 ? e.streams[i] : nil;
        MRStreamPhase phase=out ? out.phase : ((i==3 ? (_external!=nil || _virtualOut.cameraName || _virtualOut.audioName) : e.recording) ? MRLive : MRIdle);
        if (i==4 && e.recordFailed) phase=MRFailed;
        NSString *name=i<3 ? [NSString stringWithFormat:@"STREAM %ld",(long)i+1] : (i==3?@"EXT":@"REC");
        NSString *state=@[BCTr(@"Apagado"),BCTr(@"Conectando"),BCTr(@"Activo"),BCTr(@"Reconectando"),BCTr(@"Deteniendo"),@"Error"][phase];
        MRButton *b=_outputButtons[i];
        NSString *title=[NSString stringWithFormat:@"%@ · %@",name,state];
        if (![title isEqual:b.title]) {
            b.title=title; b.on=phase!=MRIdle;
            b.onColour=phase==MRLive ? (i==4?mrRed:mrGreen) : (phase==MRFailed?mrRed:mrOrange);
            b.needsDisplay=YES;
        }
        NSTimeInterval start=i==3?(_externalStart ?: _virtualStart):e.recordStart;
        NSInteger elapsed=out?out.elapsed:(start?(NSInteger)(NSProcessInfo.processInfo.systemUptime-start):0);
        NSInteger lost=out?out.dropped:(i==3?_externalView.presentationDrops:e.recordDrops);
        if(out && out.busy) _outputDetails[i].toolTip=out.activeEncoder;
        else if(out) _outputDetails[i].toolTip=nil;
        BCUpdateReadout(_outputDetails[i],[NSString stringWithFormat:BCTr(@"%02ld:%02ld:%02ld · %ld perd."),(long)(elapsed/3600),(long)(elapsed/60%60),(long)(elapsed%60),(long)lost]);
    }
}

#pragma mark Refresco

- (void)tick
{
    MREngine *e = [MREngine shared];
    if (!e.started) return;
    if (_tbarWasActive && !e.tbarActive) _tbar.needsDisplay = YES;
    _tbarWasActive=e.tbarActive;
    [e refreshRecordingState];
    [BCPodcast tick:NSProcessInfo.processInfo.systemUptime];
    for (MRTile *t in _tiles) [t refresh];
    for (MRStrip *s in _strips) if(!s.isHiddenOrHasHiddenAncestor && !NSIsEmptyRect(s.visibleRect))[s refresh];
    for (MRBusRow *r in _busRows) if(!r.isHiddenOrHasHiddenAncestor && !NSIsEmptyRect(r.visibleRect))[r refresh];
    BCUpdateReadout(_pvwLabel,e.previewInput ? [NSString stringWithFormat:@"PREVIEW    /    %02ld    %@", (long)e.previewInput.number, e.previewInput.title] : @"Preview");
    BCUpdateReadout(_pgmLabel,e.programInput ? [NSString stringWithFormat:BCPodcast.automatic?BCTr(@"PODCAST AUTO    /    %02ld    %@"):BCTr(@"PROGRAMA    /    %02ld    %@"), (long)e.programInput.number, e.programInput.title] : BCTr(@"Programa"));
    if(_pvwOverlayButtons.lastObject.hidden!=e.compactOverlays){
        [self layoutAll];for(MRTile *tile in _tiles)[tile layoutTile];
    }
    for(int i=0;i<8;i++)tallyOverlay(_pvwOverlayButtons[i],[e overlayInput:i+1]!=nil,[e previewOverlay:i+1]!=nil);
    _ftbBtn.on = e.ftbActive;
    _recBtn.on = e.recording;
    _mcBtn.on = e.multicorderActive;
    _streamBtn.on = e.streaming;
    [self refreshOutputs];
    [_pvwTimes showTime:[e mediaTimeForInput:e.previewInput]];
    [_pgmTimes showTime:[e mediaTimeForInput:e.programInput]];
    _pvwTimes.tint = previewTint; _pgmTimes.tint = programTint;
    BOOL onAir = NO;
    for (MRStreamOutput *out in e.streams) if (out.phase==MRLive || out.phase==MRReconnecting) onAir = YES;
    _masterVU.live = onAir; _masterVU.recording = e.recording || e.multicorderActive;
    [_masterVU update:e.masterPeakL right:e.masterPeakR];
    BOOL active = e.recording || e.multicorderActive;
    for (MRStreamOutput *out in e.streams)
        if (out.phase==MRLive || out.phase==MRReconnecting) active=YES;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!active) _productionStart = 0;
    else if (!_productionStart) _productionStart = now;
    NSInteger seconds = active ? (NSInteger)(now - _productionStart) : 0;
    NSString *production = [NSString stringWithFormat:@"%02ld:%02ld:%02ld", (long)(seconds / 3600),
                            (long)(seconds / 60 % 60), (long)(seconds % 60)];
    NSString *wall=[_wallTime stringFromDate:[NSDate date]];
    NSString *clockText=[NSString stringWithFormat:BCTr(@"Producción\n%@\n%@"),production,wall];
    if(![_clock.stringValue isEqual:clockText])_clock.stringValue=clockText;
    _clock.textColor = active ? RGB(255, 114, 100) : mrOrange;
    _masterVU.production = production; _masterVU.wallClock = wall;
    NSString *presetText=[NSString stringWithFormat:@"%@   ·   %@",_presetPath.lastPathComponent ?: BCTr(@"Sesión"),_recovery.status ?: @""];
    if(![_presetLabel.stringValue isEqual:presetText]){
        _presetLabel.stringValue=presetText;_presetLabel.toolTip=presetText;
    }
    _presetLabel.textColor=_recovery.failed?mrRed:mrDim;
    BCEncoderWatch *encoding=[e encodingWatch];
    static int n = 0;
    if (++n % 8 == 0) {
        NSDictionary *options=MREngine.generalSettings;
        if(_layoutSettings!=options) {
            [self updateRecoveryTimer];[BCWebRemote.shared configure:options];[self checkVideoRestart:options];
            _layoutSettings=options; previewTint=tallyColour(options[@"previewColor"]); programTint=tallyColour(options[@"programColor"]);
            for(MRTile *tile in _tiles)[tile layoutTile];
            _pvwHeader.subviews.firstObject.layer.backgroundColor=previewTint.CGColor;_pgmHeader.subviews.firstObject.layer.backgroundColor=programTint.CGColor;
            styleMonitorGlow(_pvwGlow,previewTint);styleMonitorGlow(_pgmGlow,programTint);
            _pvwLabel.textColor=previewTint;_pgmLabel.textColor=programTint; [self layoutAll];
        }
        if(_audioMatrix.window.visible) [_audioMatrix refresh];
        if(_listsSelected || _listWindow)[_playlist refresh];
        [_midi configure:options];
        if([options[@"midiEnabled"] boolValue]) {
            NSMutableDictionary *states=[@{@"Record":@(e.recording),@"MultiCorder":@(e.multicorderActive),@"FTB":@(e.ftbActive)} mutableCopy];
            for(int ch=1;ch<=8;ch++) states[[NSString stringWithFormat:@"Overlay %d",ch]]=@([e overlayInput:ch]!=nil);
            [_midi sendFeedback:states];
        }
        if(_external && ![_externalMode isEqual:options[@"external"]]) [self configureExternal];
        [_externalGrid refresh:e];
        NSInteger minGB=[options[@"diskAlert"] integerValue];
        if(![_spacePath isEqual:e.recordDir]){_spacePath=e.recordDir;_freeBytes=nil;_nextDiskCheck=0;}
        if(!_checkingDisk && now>=_nextDiskCheck) {
            _checkingDisk=YES; _nextDiskCheck=now+5; NSString *path=e.recordDir;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
                NSFileManager *fm=NSFileManager.defaultManager;
                NSNumber *free=[fm isWritableFileAtPath:path] ? BCFreeBytes(path) : nil;
                dispatch_async(dispatch_get_main_queue(),^{ if([self->_spacePath isEqual:path])self->_freeBytes=free; self->_checkingDisk=NO; });
            });
        }
        NSMutableArray *messages=[NSMutableArray array];
        BCSystemStats *st=BCSystemStats.shared; st.volumePath=e.recordDir; [st sampleIfNeeded];
        double freeGB=_freeBytes?_freeBytes.doubleValue/1e9:-1;
        NSDictionary *plan=BCStoragePlan(e);
        NSString *line=BCStorageText(plan,freeGB,minGB);
        NSArray *counts=e.recordByteCounts;
        [_usage sample:counts generation:e.recordingGeneration time:now];
        double activeRate=(e.multicorderActive?[plan[@"iso"] doubleValue]:0)+(e.recording?[plan[e.multiOwnsProgram?@"pgm":@"rec"] doubleValue]:0);
        if(counts.count)line=[_usage display:freeGB reserve:minGB expected:activeRate];
        NSString *tip=line;
        NSInteger minutes=[e.recordSettings[@"segmentMinutes"] integerValue];
        if(counts.count && minutes>0 && freeGB>=0 && !_usage.stalled)
            tip=[line stringByAppendingFormat:BCTr(@" · %ld min ≈ %.2f GB en total"),(long)minutes,(_usage.gbHour ?: activeRate)*minutes/60.];
        if(!counts.count && minutes>0 && freeGB>=0 && ![plan[@"invalid"] boolValue]){
            double total=[plan[@"iso"] doubleValue]+[plan[@"pgm"] doubleValue];
            tip=[line stringByAppendingFormat:BCTr(@" · %ld min · REC ≈ %.2f GB"),(long)minutes,[plan[@"rec"] doubleValue]*minutes/60.];
            if([plan[@"files"] intValue])tip=[tip stringByAppendingFormat:@" · MultiCorder ≈ %.2f GB",total*minutes/60.];
        }
        if(![_spaceLabel.toolTip isEqual:tip]){_spaceLabel.toolTip=tip;_recBtn.toolTip=tip;_mcBtn.toolTip=tip;}
        if(![_spaceLabel.stringValue isEqual:line]){
            _spaceLabel.stringValue=line;
            _spaceLabel.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
            if([line sizeWithAttributes:@{NSFontAttributeName:_spaceLabel.font}].width>_spaceLabel.frame.size.width)
                _spaceLabel.font=[NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightMedium];
        }
        _spaceLabel.textColor=freeGB<=minGB || _usage.stalled?mrOrange:mrText;

        BOOL check=_recovery.failed || e.recordFailed || st.warning || messages.count>0 || e.ftbActive;
        for(MRStreamOutput *stream in e.streams) check|=stream.phase==MRFailed || stream.phase==MRReconnecting;
        uint32_t frames=obs_get_total_frames(), late=obs_get_lagged_frames();
        if(frames-_lastRenderFrames>=60){
            if(_lastRenderFrames && late>=_lastRenderLate && (late-_lastRenderLate)*100.0>(frames-_lastRenderFrames))
                _renderAlertUntil=now+5;
            _lastRenderFrames=frames;_lastRenderLate=late;
        }
        NSString *why=[BCStudioCheck sourceWarning:e];
        check|=why.length>0 || e.recordDrops>0;
        BCLoadAlerts *alerts=BCLoadAlerts.shared;
        BOOL render=[options[@"renderAlert"] boolValue] && (now<_renderAlertUntil ||
            (obs_get_frame_interval_ns() && obs_get_average_frame_time_ns()>obs_get_frame_interval_ns()));
        [alerts update:(BCLoadSample){.now=now,.cpu=st.cpuSystem,.appCPU=st.cpuApp,.gpu=st.gpuPercent,
            .freeGB=freeGB,.reserve=minGB,.failed=e.recordFailed,.stalled=_usage.stalled,
            .hot=st.thermal>=2,.memory=st.memoryPressure,.render=render,.multi=e.multicorderActive,
            .active=e.recording||e.multicorderActive,.drops=e.recordDrops,.encoder=encoding.level,
            .generation=e.recordingGeneration} encoder:encoding.message advice:encoding.advice];
        if(e.closingRecording)[messages addObject:BCTr(@"Guardando los archivos de grabación…")];
        else if(alerts.first)[messages addObject:alerts.first];
        BOOL danger=alerts.critical;
        check|=danger || freeGB<0 || alerts.first.length>0;
        NSColor *light=danger?mrRed:check?mrOrange:mrGreen;
        if(_checkBtn.onColour!=light){_checkBtn.onColour=light;_checkBtn.needsDisplay=YES;}
        _checkBtn.toolTip=why ?: (danger?BCTr(@"Riesgo de interrupción · abre Estudio"):check?BCTr(@"Revisa la carga y las alertas en Estudio"):BCTr(@"Carga estable · abre Estudio para ver la capacidad del Mac"));
        if(alerts.details)_checkBtn.toolTip=[NSString stringWithFormat:@"%@\n%@",alerts.details,_checkBtn.toolTip];
        _checkBtn.on=YES;
        NSString *label=check?BCTr(@"⚠ Estudio"):BCTr(@"Estudio");
        if(![_checkBtn.title isEqual:label]) _checkBtn.title=label;
        [e refreshLayerBorders];   // los marcos siguen a la imagen si una fuente cambia de tamaño
        _perf.stringValue=st.summary; _perf.textColor=st.warning?mrOrange:mrDim;
        // Registro de ensayo: con alguna salida activa, una línea por minuto en el log de la sesión.
        static NSTimeInterval nextPerfLog=0;
        if((e.recording||e.streaming||e.multicorderActive) && now>=nextPerfLog) {
            nextPerfLog=now+60;
            MRLog(@"[ensayo] %@%@%@ · %@ · %@",e.recording?@"REC ":@"",e.multicorderActive?@"ISO ":@"",e.streaming?@"STREAM ":@"",e.statusLine,st.summary);
        } else if(!(e.recording||e.streaming||e.multicorderActive)) nextPerfLog=0;
        _status.textColor=danger?mrRed:messages.count?mrOrange:mrDim;
        _status.toolTip=alerts.details?_checkBtn.toolTip:nil;
        if(!messages.count && BCRecordingJournal.status.length)[messages addObject:BCRecordingJournal.status];
        if(!messages.count && !e.streaming && !e.recording && !e.multicorderActive && BCRecordingRescue.notice)[messages addObject:BCRecordingRescue.notice];
        _status.stringValue=messages.count?[NSString stringWithFormat:@"%@   ·   %@",[messages componentsJoinedByString:@"   ·   "],e.statusLine]:e.statusLine;
    }
}

#pragma mark Menú y cierre

- (void)buildMenu
{
    NSMenu *main = [NSMenu new];
    NSMenuItem *appItem = [main addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *app = [NSMenu new];
    [app addItemWithTitle:BCTr(@"Acerca de Boig Caster Pro") action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:[self item:BCTr(@"Mi licencia…") block:^{ [BCLicense.shared showLicenseInfo]; }]];
    NSMenuItem *upd=[self item:BCTr(@"Buscar actualizaciones…") block:^{ [BCUpdater.shared checkNow]; }];
    [app addItem:upd]; BCUpdater.shared.menuItem=upd;
    [app addItem:[NSMenuItem separatorItem]];
    __weak MRMainWindowController *settingsOwner=self;
    NSMenuItem *preferences=[self item:BCTr(@"Configuración general…") block:^{ [settingsOwner openSettings:nil page:@"Producción"]; }];
    preferences.keyEquivalent=@","; [app addItem:preferences];
    [app addItem:[self item:BCTr(@"Atajos de teclado…") block:^{[settingsOwner openSettings:nil page:@"Atajos"];}]];
    [app addItem:[self item:BCTr(@"Control remoto web…") block:^{[settingsOwner openSettings:nil page:@"Control remoto web"];}]];
    [app addItem:[self item:BCTr(@"Conectar con Claude (IA)…") block:^{ [BCMCPServer showConnectDialog]; }]];
    [app addItem:[self item:BCTr(@"Conectar con ChatGPT (IA)…") block:^{ [BCMCPRelay showConnectDialog]; }]];
    [app addItemWithTitle:BCTr(@"Salir") action:@selector(terminate:) keyEquivalent:@"q"];
    [app insertItem:BCLanguageMenu() atIndex:1];
    appItem.submenu = app;
    NSMenuItem *fileItem = [main addItemWithTitle:BCTr(@"Archivo") action:nil keyEquivalent:@""];
    NSMenu *file = [[NSMenu alloc] initWithTitle:BCTr(@"Archivo")];
    __weak MRMainWindowController *ws = self;
    NSMenuItem *o = [self item:BCTr(@"Abrir preset…") block:^{ [ws openPreset]; }];
    o.keyEquivalent = @"o";
    [file addItem:o];
    NSMenuItem *s = [self item:BCTr(@"Guardar preset") block:^{ [ws savePreset:NO]; }];
    s.keyEquivalent = @"s";
    [file addItem:s];
    [file addItem:[self item:BCTr(@"Guardar preset como…") block:^{ [ws savePreset:YES]; }]];
    [file addItem:[self item:BCTr(@"Exportar producción con medios…") block:^{ [ws exportProduction]; }]];
    fileItem.submenu = file;
    NSMenuItem *editItem = [main addItemWithTitle:BCTr(@"Edición") action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:BCTr(@"Edición")];
    // Deshacer nativo de Mac: Comando+Z deshace el último cambio de la sesión; Mayús+Comando+Z lo rehace.
    [edit addItemWithTitle:BCTr(@"Deshacer") action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:BCTr(@"Rehacer") action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:BCTr(@"Cortar") action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:BCTr(@"Copiar") action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:BCTr(@"Pegar") action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:BCTr(@"Seleccionar todo") action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = edit;
    NSMenuItem *panelsItem=[main addItemWithTitle:BCTr(@"Paneles") action:nil keyEquivalent:@""];
    NSMenu *panels=[self buildPanelsMenu];
    panelsItem.submenu=panels;
    NSMenuItem *aiItem=[main addItemWithTitle:BCTr(@"Asistente") action:nil keyEquivalent:@""];
    NSMenu *ai=[[NSMenu alloc] initWithTitle:BCTr(@"Asistente")];
    NSMenuItem *openAI=[self item:BCTr(@"Abrir el Asistente Boig") block:^{[BCAssistantPanel.shared show];}]; openAI.keyEquivalent=@"j"; [ai addItem:openAI];
    NSMenuItem *talk=[self item:BCTr(@"Hablar con el asistente") block:^{[BCAssistantPanel.shared toggleVoice];}]; talk.keyEquivalent=@"v";
    talk.keyEquivalentModifierMask=NSEventModifierFlagCommand|NSEventModifierFlagOption; [ai addItem:talk];
    [ai addItem:[self item:BCTr(@"Revisar configuración") block:^{[BCAssistantPanel.shared review];}]];
    [ai addItem:NSMenuItem.separatorItem];
    [ai addItem:[self item:BCTr(@"IA local: descargar o gestionar modelos…") block:^{[BCAIModels.shared showWindow];}]];
    aiItem.submenu=ai;
    [BCAIModels prepareIfPinned];
    NSMenuItem *helpItem = [main addItemWithTitle:BCTr(@"Ayuda") action:nil keyEquivalent:@""];
    NSMenu *help = [[NSMenu alloc] initWithTitle:BCTr(@"Ayuda")];
    [help addItem:[self item:BCTr(@"Atajos de teclado") block:^{
        [ws openSettings:nil page:@"Atajos"];
    }]];
    helpItem.submenu = help;
    [NSApp setMainMenu:main];
}

- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window { return BCUndoManagerForWindow(window); }
// Confirmación al cerrar (botón rojo o ⌘Q): un clic por error no puede tumbar una realización.
// «Cancelar» es el botón por defecto (Intro/Esc no cierran).
- (BOOL)confirmQuit
{
    if (MREngine.shared.closingRecording){[self alert:BCTr(@"Guardando los archivos de grabación…") info:BCTr(@"Espera a que termine el guardado antes de salir.")];return NO;}
    if (BCQuitConfirmed) return YES;
    MREngine *e = [MREngine shared];
    BOOL live = e.recording || e.streaming || e.multicorderActive;
    NSAlert *a = [NSAlert new];
    a.alertStyle = live ? NSAlertStyleCritical : NSAlertStyleWarning;
    a.messageText = live ? BCTr(@"Hay una grabación o emisión en curso") : BCTr(@"¿Seguro que quieres cerrar Boig Caster Pro?");
    a.informativeText = live ? BCTr(@"Si cierras, se detendrán (los archivos se cierran correctamente).") : BCTr(@"Se guardará tu sesión tal como está.");
    NSButton *cancel = [a addButtonWithTitle:BCTr(@"Cancelar")];
    NSButton *quit = [a addButtonWithTitle:live ? BCTr(@"Cerrar igualmente") : BCTr(@"Salir")];
    cancel.keyEquivalent = @"\r"; quit.keyEquivalent = @"";
    if (@available(macOS 11.0, *)) quit.hasDestructiveAction = YES;
    [a.window makeFirstResponder:cancel];
    if ([a runModal] != NSAlertSecondButtonReturn) return NO;
    BCQuitConfirmed = YES;
    return YES;
}

- (BOOL)windowShouldClose:(NSWindow *)w
{
    if(w==_mixWindow || w==_listWindow){[self toggleDock:w==_mixWindow];return NO;}
    // Con DJ Caster abierto, cerrar la mesa de vídeo solo la quita de la vista: la mezcla sigue sonando y DJ Caster
    // sigue abierto. La mesa vuelve con un clic en el icono del Dock. Con grabación o emisión en marcha, se pregunta como siempre.
    MREngine *en = [MREngine shared];
    NSWindow *dj = BCSoundboard.shared.window;
    if (dj.isVisible && [BCSoundboard isDJCasterWindow:dj] && !(en.recording || en.streaming || en.multicorderActive)) {
        [_outputEditor close]; [_external close];
        for (NSWindow *x in NSApp.windows) if (x.isVisible && x != dj && ![BCSoundboard isDJCasterWindow:x]) [x orderOut:nil];
        [dj makeKeyAndOrderFront:nil];
        return NO;
    }
    if (![self confirmQuit]) return NO;
    [_outputEditor close];
    [_external close];
    [self prepareToTerminate];
    _mixWindow.delegate=nil;_listWindow.delegate=nil;[_mixWindow close];[_listWindow close];
    // Cerrar la mesa es salir de la app: si no, el teleprompter a pantalla completa
    // (u otra ventana suelta) mantiene la app viva en segundo plano.
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    return YES;
}
@end

#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
// Offscreen NSViews do not have a backing display. Count invalidation requests directly.
@interface BCMeterProbe : MRMeter
@property NSUInteger requests;
@end
@implementation BCMeterProbe
- (void)setNeedsDisplay:(BOOL)flag { if(flag)_requests++;[super setNeedsDisplay:flag]; }
@end
BOOL BCCheckMeterRefresh(void){
    BCMeterProbe *meter=[[BCMeterProbe alloc] initWithFrame:NSMakeRect(0,0,18,110)];
    meter.l=meter.r=-96;meter.requests=0;
    for(int i=0;i<500;i++){meter.l=-80;meter.r=-96;}
    if(meter.requests || meter.l!=-80)return NO;
    meter.r=-14;if(meter.requests!=1)return NO;
    meter.r=-14;if(meter.requests!=1)return NO;
    meter.l=-1;return meter.requests==2;
}
#endif
