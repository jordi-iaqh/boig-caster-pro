#import "RecordingPlan.h"
#import "Portrait.h"
#import "BCLanguage.h"
#import "ColorWell.h"
#import "Theme.h"
#import "Compositions.h"
#import "AudioFX.h"
#import "StudioSettings.h"
#import "TitleDesigner.h"
#import "BusOutputs.h"
#import "ProductionProfile.h"
#import "StreamOutput.h"
#import <AVFoundation/AVFoundation.h>
// Categoría que aporta el módulo mac-avcapture incluido en la app (clave interna de cada formato).
@interface AVCaptureDeviceFormat (MesaCaptureFormat)
@property (nonatomic, readonly) NSString *obsPropertyListInternalRepresentation;
@end
#import "ControlSurface.h"
#import "Shortcuts.h"
#import "WebRemote.h"
#import "Grade.h"
#import "Engine.h"
#import "LayerDesigner.h"

@interface BCForm : NSView
@end
@implementation BCForm
- (BOOL)isFlipped { return YES; }
@end


static NSString *string(const char *s) { return s ? [NSString stringWithUTF8String:s] : @""; }

// Formatos de cámara: resolución, formato de píxel y fotogramas, para elegirlos a mano.
static NSString *camSize(AVCaptureDeviceFormat *f){ CMVideoDimensions d=CMVideoFormatDescriptionGetDimensions(f.formatDescription); return [NSString stringWithFormat:@"%d × %d",d.width,d.height]; }
static NSString *camPixel(AVCaptureDeviceFormat *f){
    FourCharCode c=CMFormatDescriptionGetMediaSubType(f.formatDescription);
    NSString *cc=[NSString stringWithFormat:@"%c%c%c%c",(int)(c>>24)&255,(int)(c>>16)&255,(int)(c>>8)&255,(int)c&255];
    NSDictionary *names=@{@"yuvs":BCTr(@"YUY2 · 4:2:2 sin comprimir"),@"2vuy":BCTr(@"UYVY · 4:2:2 sin comprimir"),@"420v":BCTr(@"NV12 · 4:2:0 (rango vídeo)"),@"420f":BCTr(@"NV12 · 4:2:0 (rango completo)"),
        @"x420":BCTr(@"P010 · 10 bits (rango vídeo)"),@"xf20":BCTr(@"P010 · 10 bits (rango completo)"),@"dmb1":BCTr(@"MJPEG · comprimido"),@"jpeg":BCTr(@"MJPEG · comprimido"),
        @"avc1":BCTr(@"H.264 · comprimido"),@"hvc1":BCTr(@"HEVC · comprimido"),@"BGRA":BCTr(@"BGRA · 32 bits"),@"ARGB":BCTr(@"ARGB · 32 bits")};
    return names[cc] ? [NSString stringWithFormat:@"%@  (%@)",names[cc],cc] : cc;
}
static NSString *camRanges(AVCaptureDeviceFormat *f){
    NSMutableArray *parts=[NSMutableArray array];
    for(AVFrameRateRange *r in f.videoSupportedFrameRateRanges){
        NSString *s=fabs(r.minFrameRate-r.maxFrameRate)<.01?[NSString stringWithFormat:@"%.4g",r.maxFrameRate]:[NSString stringWithFormat:@"%.4g–%.4g",r.minFrameRate,r.maxFrameRate];
        if(![parts containsObject:s]) [parts addObject:s];
    }
    return [[parts componentsJoinedByString:@", "] stringByAppendingString:@" fps"];
}
static NSArray<AVCaptureDeviceFormat *> *camFormats(AVCaptureDevice *d){
    NSMutableArray *out=[NSMutableArray array];
    for(AVCaptureDeviceFormat *f in d.formats)
        if(f.videoSupportedFrameRateRanges.count && [f respondsToSelector:@selector(obsPropertyListInternalRepresentation)] && f.obsPropertyListInternalRepresentation.length) [out addObject:f];
    return [out sortedArrayUsingComparator:^NSComparisonResult(AVCaptureDeviceFormat *a, AVCaptureDeviceFormat *b){
        CMVideoDimensions x=CMVideoFormatDescriptionGetDimensions(a.formatDescription), y=CMVideoFormatDescriptionGetDimensions(b.formatDescription);
        long ax=(long)x.width*x.height, ay=(long)y.width*y.height; return ax>ay?NSOrderedAscending:ax<ay?NSOrderedDescending:NSOrderedSame; }];
}
static NSArray *numbers(NSUInteger n) {
    NSMutableArray *a=[NSMutableArray array]; for(NSUInteger i=0;i<n;i++) [a addObject:@(i)]; return a;
}
static NSArray *filterIDs(void) {
    return @[@"color_filter",@"chroma_key_filter",@"color_key_filter",@"luma_key_filter",@"clut_filter",
             @"sharpness_filter",@"mask_filter",@"scroll_filter",@"gpu_delay",@"gain_filter",@"compressor_filter",
             @"limiter_filter",@"noise_gate_filter",@"expander_filter",@"noise_suppress_filter",@"basic_eq_filter",@"upward_compressor_filter",@"invert_polarity_filter"];
}

// ── Estilo de las ventanas de ajustes
static const CGFloat kFormW=684, kLabelX=28, kLabelW=252, kCtlX=290, kCtlW=362;
static NSColor *setAccent(void){ return BCLitYellow(); }   // amarillo Boig, como DJ Caster
@interface BCSettingsBackground : NSView @end
@implementation BCSettingsBackground
- (void)drawRect:(NSRect)r {
    [BCThemeBg() setFill]; NSRectFill(self.bounds);
    [BCThemePanel() setFill]; NSRectFill(NSMakeRect(0,0,232,self.bounds.size.height));
    [[NSColor colorWithWhite:1 alpha:.07] setFill]; NSRectFill(NSMakeRect(232,0,1,self.bounds.size.height));
    NSRectFill(NSMakeRect(233,56,self.bounds.size.width-233,1));
}
@end
@interface BCNavRow : NSButton
@property (nonatomic) BOOL selected;
@property (nonatomic, copy) NSString *symbol;
@end
@implementation BCNavRow
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r {
    NSRect b=NSInsetRect(self.bounds,4,1);
    // Página elegida: tecla amarilla encendida (como DJ Caster), rótulo oscuro.
    if(_selected) BCLitKeyDraw(NSInsetRect(self.bounds,4,0),BCLitYellow(),1,NO,YES);
    else if(self.isHighlighted){ [[NSColor colorWithWhite:1 alpha:.08] setFill]; [[NSBezierPath bezierPathWithRoundedRect:b xRadius:7 yRadius:7] fill]; }
    NSColor *fg=_selected?[NSColor colorWithSRGBRed:.04 green:.045 blue:.05 alpha:.92]:[NSColor colorWithWhite:1 alpha:.78];
    NSImage *img=[NSImage imageWithSystemSymbolName:_symbol ?: @"circle" accessibilityDescription:nil];
    if(img){
        NSImageSymbolConfiguration *cfg=[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
        img=[img imageWithSymbolConfiguration:cfg];
        NSImage *tinted=[NSImage imageWithSize:img.size flipped:NO drawingHandler:^BOOL(NSRect dst){ [img drawInRect:dst]; [fg set]; NSRectFillUsingOperation(dst,NSCompositingOperationSourceAtop); return YES; }];
        NSSize is=img.size; [tinted drawInRect:NSMakeRect(16+(18-is.width)/2,(self.bounds.size.height-is.height)/2,is.width,is.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    [self.title drawAtPoint:NSMakePoint(44,(self.bounds.size.height-17)/2) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13 weight:_selected?NSFontWeightSemibold:NSFontWeightRegular],NSForegroundColorAttributeName:fg}];
}
@end
static NSString *pageSymbol(NSString *p){
    return @{@"Fuente":@"video",@"Recorte":@"scissors",@"Color / LUT":@"camera.filters",@"Posición":@"arrow.up.left.and.arrow.down.right",
             @"Capas":@"square.3.layers.3d",@"Composición":@"rectangle.split.3x3",@"Color y efectos":@"wand.and.stars",@"Audio":@"speaker.wave.2",@"Ecualizador":@"slider.vertical.3",
             @"Grabación":@"record.circle",@"Automatización":@"bolt",@"Copiar ajustes":@"doc.on.doc",@"Producción":@"display",
             @"Rendimiento":@"speedometer",@"Overlays":@"square.on.square",@"Salidas":@"dot.radiowaves.left.and.right",@"MultiCorder":@"rectangle.split.3x1",
             @"Salidas de audio":@"hifispeaker",@"Atajos":@"keyboard",@"Control remoto web":@"globe",@"Control MIDI":@"pianokeys",
             @"Alertas":@"exclamationmark.triangle",@"Perfil portable":@"person.crop.square"}[p] ?: @"circle";
}
static NSString *pageDescription(NSString *p, BOOL input){
    if(input) return @{@"Fuente":@"De dónde viene la imagen y el sonido de esta entrada: dispositivo, archivo, web o invitado.",
        @"Recorte":@"Marca la entrada y la salida del clip para reproducir solo un fragmento.",
        @"Color / LUT":@"LUTs (Sombra y Retoque siempre disponibles) y ruedas de color lift, gamma y gain.",
        @"Posición":@"Tamaño, encuadre y recorte de la imagen dentro del lienzo.",
        @"Composición":@"Quién va en cada hueco (A–F), estilo del fondo y croma, para todas las tomas a la vez.",
        @"Capas":@"Superpone otras entradas encima de esta, como en un picture-in-picture.",
        @"Color y efectos":@"Filtros de imagen y sonido: croma, nitidez, máscaras, puerta de ruido…",
        @"Audio":@"Fader, buses, auriculares y el procesador de audio de la entrada.",
        @"Grabación":@"Graba esta entrada por separado (ISO) en el MultiCorder.",
        @"Automatización":@"Qué hace la entrada al entrar o salir del Programa.",
        @"Copiar ajustes":@"Copia el aspecto o la configuración desde otra entrada."}[p] ?: @"";
    return @{@"Producción":@"Formato de realización (720p, 1080p o 4K), fotogramas por segundo, escalado y transiciones.",
        @"Atajos":@"Asigna una tecla a cualquier acción: audio de cada entrada, cortes, reproducción, streams…",
        @"Salidas":@"Streams, salida externa y grabación de Programa.",@"Grabación":@"Formato, calidad, resolución y carpeta de las grabaciones.",
        @"MultiCorder":@"Grabación por separado de cada entrada (ISO).",@"Salidas de audio":@"Buses de audio hacia dispositivos y retornos.",
        @"Rendimiento":@"Decodificación por hardware, refresco de la interfaz y búfer de audio.",@"Overlays":@"Canales de overlay y sus transiciones.",
        @"Control remoto web":@"Controla la mesa desde el navegador de otro equipo de la red.",@"Control MIDI":@"Controladores MIDI y notas asignadas.",
        @"Alertas":@"Avisos de disco, render y señal.",@"Perfil portable":@"Exporta o importa la configuración para llevarla a otro Mac."}[p] ?: @"";
}

@interface MRStudioSettings () <NSWindowDelegate>
@end
@implementation MRStudioSettings {
    MRInput *_input;
    BOOL _rangeBusy, _acceptRange;
    NSString *_nextPage;
    NSString *_page, *_effect;
    NSScrollView *_scroll;
    BCForm *_form;
    NSTextField *_message, *_webStatus;
    NSMutableDictionary<NSNumber *,NSDictionary *> *_pendingCrops;
    NSMutableDictionary<NSString *, NSControl *> *_fields;
    NSMutableDictionary *_initial, *_ranges;
    NSArray<NSButton *> *_nav;
    CGFloat _y, _cardStart;
    NSTextField *_headTitle, *_headSub;
    NSInteger _layerSlot, _layerTool;
    NSMutableArray<NSDictionary *> *_layerUndo, *_layerRedo, *_posUndo, *_posRedo;
    NSDictionary *_posDragBefore;
    NSDictionary *_layerDragBefore;
    NSString *_camMode;
    id _keyCapture;
    NSTextView *_listEditor;
}
- (instancetype)initWithInput:(MRInput *)input page:(NSString *)page {
    CGFloat height=MAX(560,MIN(720,NSScreen.mainScreen.visibleFrame.size.height-80)), W=960;
    NSWindow *w=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,W,height)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    if (!(self=[super initWithWindow:w])) return nil;
    _input=input; _page=page; _layerSlot=1; _effect=@"color_filter"; _cardStart=-1;
    w.title=input ? [NSString stringWithFormat:BCTr(@"Entrada %ld · %@"),(long)input.number,input.title] : BCTr(@"Configuración general · Boig Caster Pro");
    w.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.releasedWhenClosed=NO;
    BCSettingsBackground *bg=[[BCSettingsBackground alloc] initWithFrame:NSMakeRect(0,0,W,height)]; bg.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable; w.contentView=bg;

    // Cabecera: imagen en vivo de la entrada y su estado.
    CGFloat textX=252;
    if(input){
        NSView *frame=[[NSView alloc] initWithFrame:NSMakeRect(250,height-76,118,67)]; frame.wantsLayer=YES; frame.layer.cornerRadius=6; frame.layer.masksToBounds=YES;
        frame.layer.backgroundColor=NSColor.blackColor.CGColor; frame.layer.borderWidth=1; frame.layer.borderColor=[NSColor colorWithWhite:1 alpha:.15].CGColor; [bg addSubview:frame];
        if(input.kind!=MRInputKindAudio){ MRVideoView *v=[[MRVideoView alloc] initWithFrame:NSMakeRect(0,0,118,67)]; v.mode=MRVideoViewInput; v.input=input; [frame addSubview:v]; }
        else { NSImageView *iv=[NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"waveform" accessibilityDescription:nil]]; iv.frame=NSMakeRect(39,14,40,40); iv.contentTintColor=setAccent(); [frame addSubview:iv]; }
        textX=382;
    }
    _headTitle=[NSTextField labelWithString:input?[NSString stringWithFormat:@"%ld  ·  %@",(long)input.number,input.title]:BCTr(@"Configuración general")];
    _headTitle.font=BCLitFont(22); _headTitle.textColor=NSColor.whiteColor;
    _headTitle.frame=NSMakeRect(textX,height-44,W-textX-20,26); _headTitle.lineBreakMode=NSLineBreakByTruncatingTail; [bg addSubview:_headTitle];
    _headSub=[NSTextField labelWithString:@""]; _headSub.font=[NSFont systemFontOfSize:12]; _headSub.textColor=[NSColor colorWithWhite:1 alpha:.55];
    _headSub.frame=NSMakeRect(textX,height-66,W-textX-20,18); [bg addSubview:_headSub];
    if(input){
        MREngine *e=MREngine.shared; NSMutableArray *bits=[NSMutableArray arrayWithObject:(input.groupName.length ? input.categoryName : BCTr(input.categoryName))];
        if(e.programInput==input) [bits addObject:BCTr(@"● En Programa")]; else if(e.previewInput==input) [bits addObject:BCTr(@"● En Preview")];
        if(input.volmeter) [bits addObject:[e isMuted:input]?BCTr(@"Audio apagado"):BCTr(@"Audio encendido")];
        _headSub.stringValue=[bits componentsJoinedByString:@"   ·   "];
    } else _headSub.stringValue=BCTr(@"Boig Caster Pro · ajustes de la mesa para todas las sesiones");

    // Barra lateral agrupada.
    NSArray *groups=input ? @[@[@"IMAGEN",@[@"Fuente",@"Color / LUT",@"Posición",@"Capas",@"Color y efectos"]],@[@"SONIDO",@[@"Audio",@"Ecualizador"]],@[@"FLUJO",@[@"Grabación",@"Automatización",@"Copiar ajustes"]]] :
        @[@[@"PRODUCCIÓN",@[@"Producción",@"Rendimiento",@"Overlays"]],@[@"SALIDAS",@[@"Salidas",@"Grabación",@"MultiCorder",@"Salidas de audio"]],@[@"CONTROL",@[@"Atajos",@"Control remoto web",@"Control MIDI"]],@[@"SISTEMA",@[@"Alertas",@"Perfil portable"]]];
    NSMutableArray *nav=[NSMutableArray array];
    NSScrollView *side=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,12,232,height-24)];side.drawsBackground=NO;side.hasVerticalScroller=YES;side.autohidesScrollers=YES;
    BCForm *navBody=[[BCForm alloc] initWithFrame:NSMakeRect(0,0,224,height-24)]; side.documentView=navBody; [bg addSubview:side];
    CGFloat ny=8;
    NSTextField *brand=[NSTextField labelWithString:@"BOIG CASTER PRO"]; brand.font=BCLitFont(13); brand.textColor=setAccent();
    brand.frame=NSMakeRect(18,ny,200,16); [navBody addSubview:brand]; ny+=28;
    for(NSArray *g in groups){
        NSMutableArray *names=[g[1] mutableCopy];
        if(input.kind==MRInputKindVideoFile && !input.listFiles.count && [g[0] isEqual:@"IMAGEN"]) [names insertObject:@"Recorte" atIndex:1];
        if(input.kind==MRInputKindAudio) [names removeObject:@"Color / LUT"];
        if(input && BCCompositionInfo(input) && [g[0] isEqual:@"IMAGEN"]) [names insertObject:@"Composición" atIndex:0];
        if(input && !input.volmeter) [names removeObject:@"Ecualizador"];
        if(!names.count) continue;
        NSTextField *h=[NSTextField labelWithString:BCTr(g[0])]; h.font=[NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold]; h.textColor=[NSColor colorWithWhite:1 alpha:.38];
        h.frame=NSMakeRect(18,ny,200,15); [navBody addSubview:h]; ny+=19;
        for(NSString *name in names){
            BCNavRow *b=[BCNavRow buttonWithTitle:[self titleForPage:name] target:self action:@selector(navigate:)];
            b.bordered=NO; b.symbol=pageSymbol(name); b.identifier=name; b.frame=NSMakeRect(4,ny,216,30); b.focusRingType=NSFocusRingTypeNone;
            [navBody addSubview:b]; [nav addObject:b]; ny+=31;
        }
        ny+=10;
    }
    navBody.frame=NSMakeRect(0,0,224,MAX(height-24,ny+8));
    _nav=nav;
    _scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(240,64,W-248,height-64-86)];
    _scroll.hasVerticalScroller=YES; _scroll.drawsBackground=NO; _scroll.autohidesScrollers=NO;
    _form=[[BCForm alloc] initWithFrame:NSMakeRect(0,0,kFormW,426)]; _scroll.documentView=_form;
    [bg addSubview:_scroll];
    _message=[NSTextField wrappingLabelWithString:@""]; _message.frame=NSMakeRect(252,8,440,44);
    _message.textColor=[NSColor colorWithWhite:1 alpha:.6]; [bg addSubview:_message];
    NSButton *apply=[NSButton buttonWithTitle:BCTr(@"Aplicar") target:self action:@selector(applyAndReload)];
    apply.frame=NSMakeRect(W-290,14,110,30); [bg addSubview:apply];
    NSButton *done=[NSButton buttonWithTitle:BCTr(@"Guardar y cerrar") target:self action:@selector(done)];
    done.frame=NSMakeRect(W-172,14,156,30); done.keyEquivalent=@"\r"; [bg addSubview:done];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshWeb:) name:@"BCWebRemoteChanged" object:nil];
    [self reload]; return self;
}
// Ventana flotante y no modal: se puede llevar a cualquier sitio y la mesa sigue viéndose y respondiendo.
static NSPoint gSettingsOrigin; static BOOL gSettingsHasOrigin;
- (void)presentFor:(NSWindow *)window {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateRestored:) name:@"BCStateRestored" object:nil];
    NSPanel *w=(NSPanel *)self.window; w.delegate=self; w.level=NSFloatingWindowLevel; w.hidesOnDeactivate=YES;
    NSRect f=w.frame, screen=(window.screen ?: NSScreen.mainScreen).visibleFrame;
    if(gSettingsHasOrigin) f.origin=gSettingsOrigin;
    else f.origin=NSMakePoint(NSMidX(window.frame)-f.size.width/2, NSMidY(window.frame)-f.size.height/2);
    f.origin.x=MAX(NSMinX(screen),MIN(f.origin.x,NSMaxX(screen)-f.size.width));
    f.origin.y=MAX(NSMinY(screen),MIN(f.origin.y,NSMaxY(screen)-f.size.height));
    [w setFrame:f display:NO]; [w makeKeyAndOrderFront:nil];
}
- (MRInput *)input { return _input; }
- (void)showPage:(NSString *)page { if(!page || [page isEqual:_page]) { [self.window makeKeyAndOrderFront:nil]; return; } _nextPage=page; if([self applyPage]) { _page=page; [self reload]; } if(!_rangeBusy) _nextPage=nil; [self.window makeKeyAndOrderFront:nil]; }
- (void)windowDidMove:(NSNotification *)n { gSettingsOrigin=self.window.frame.origin; gSettingsHasOrigin=YES; }
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window { return BCUndoManagerForWindow(window); }
// Tras Deshacer o Rehacer: si la entrada ya no existe se cierra; si sigue, la página muestra sus valores de ahora.
- (void)stateRestored:(NSNotification *)n {
    if(!self.window.isVisible) return;
    if(_input && ![MREngine.shared.inputs containsObject:_input]) { [self.window close]; return; }
    [self reload];
}
- (void)windowWillClose:(NSNotification *)n { [self stopKeyCapture]; void (^cb)(void)=self.onClose; self.onClose=nil; if(cb) cb(); }
- (void)windowDidBecomeKey:(NSNotification *)n { if(_input && ![MREngine.shared.inputs containsObject:_input]) [self.window close]; }
- (void)done {
    _acceptRange=YES;
    if ([self applyPage]) [self.window close];
    if (!_rangeBusy) _acceptRange=NO;
}
- (void)applyAndReload { if ([self applyPage]) { [self reload]; _message.stringValue=BCTr(@"Ajustes aplicados."); } }
- (NSString *)titleForPage:(NSString *)page {
    if(!_input && [page isEqual:@"Producción"])return BCTr(@"Pantalla y vídeo");
    if([page isEqual:@"Atajos"])return BCTr(@"Atajos de teclado");return BCTr(page);
}
- (void)navigate:(NSButton *)button {
    if([button.identifier isEqual:@"Ecualizador"]){ [BCAudioFXWindow showForInput:_input]; return; }
    _nextPage=button.identifier ?: button.title;
    if ([self applyPage]) { _page=_nextPage;[self reload]; }
    if (!_rangeBusy) _nextPage=nil;
}
- (void)closeCard {
    if(_cardStart<0) return;
    if(_y>_cardStart+20){
        NSView *card=[[NSView alloc] initWithFrame:NSMakeRect(12,_cardStart-10,kFormW-28,_y-_cardStart+8)];
        BCThemeStyleCard(card);
        [_form addSubview:card positioned:NSWindowBelow relativeTo:nil]; _y+=18;
    } else _y=MAX(_y,_cardStart-10);
    _cardStart=-1;
}
- (void)openCard { [self closeCard]; _y+=10; _cardStart=_y; }
// Un título corto abre una sección (tarjeta); un texto largo es una explicación dentro de la sección.
- (void)caption:(NSString *)s {
    if(s.length>52 || [s hasSuffix:@"."]) { [self note:s]; return; }
    [self closeCard]; _y+=10; _cardStart=_y;
    NSTextField *f=[NSTextField labelWithString:s]; f.font=BCLitFont(14); f.textColor=setAccent();
    f.frame=NSMakeRect(kLabelX,_y,kFormW-70,20); [_form addSubview:f]; _y+=30;
}
- (void)note:(NSString *)s {
    NSTextField *f=[NSTextField wrappingLabelWithString:s]; f.font=[NSFont systemFontOfSize:12]; f.textColor=NSColor.secondaryLabelColor;
    f.textColor=[NSColor colorWithWhite:1 alpha:.55];
    f.preferredMaxLayoutWidth=kFormW-70; NSSize size=f.fittingSize;
    f.frame=NSMakeRect(kLabelX,_y,kFormW-70,ceil(size.height)); [_form addSubview:f]; _y+=ceil(size.height)+10;
}
- (void)row:(NSControl *)control key:(NSString *)key label:(NSString *)label value:(id)value {
    NSTextField *f=[NSTextField labelWithString:BCTr(label)]; f.lineBreakMode=NSLineBreakByTruncatingTail; f.toolTip=BCTr(label);
    f.textColor=[NSColor colorWithWhite:1 alpha:.82]; f.frame=NSMakeRect(kLabelX,_y+4,kLabelW,20); [_form addSubview:f];
    control.frame=NSMakeRect(kCtlX,_y,kCtlW,25); control.identifier=key; [_form addSubview:control];
    _fields[key]=control; _initial[key]=value ?: @""; _y+=33;
}
- (void)text:(NSString *)key label:(NSString *)label value:(id)v {
    [self row:[NSTextField textFieldWithString:[v description] ?: @""] key:key label:label value:v];
}
- (void)number:(NSString *)key label:(NSString *)label value:(NSNumber *)v min:(double)lo max:(double)hi {
    [self text:key label:label value:v]; _ranges[key]=@[@(lo),@(hi)];
}
- (void)check:(NSString *)key label:(NSString *)label value:(BOOL)v {
    NSSwitch *b=[NSSwitch new]; b.state=v?NSControlStateValueOn:NSControlStateValueOff; b.controlSize=NSControlSizeSmall;
    [self row:b key:key label:label value:@(v)];
    NSRect f=b.frame; f.size=NSMakeSize(38,22); f.origin.y+=1; b.frame=f;
}
- (NSPopUpButton *)menu:(NSString *)key label:(NSString *)label names:(NSArray *)names values:(NSArray *)values value:(id)value {
    NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSUInteger i=0;i<names.count;i++) {
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:([@[@"pipPreset",@"input",@"from",@"cameraAudio"] containsObject:key] || [key hasPrefix:@"comp.slot."] || [key hasPrefix:@"out."] || [key containsString:@"evice"] || [key hasPrefix:@"slot"] ? [names[i] description] : BCTr([names[i] description])) action:nil keyEquivalent:@""];
        item.representedObject=values[i]; [p.menu addItem:item];
    }
    NSInteger idx=[values indexOfObject:value ?: NSNull.null];
    if (idx!=NSNotFound) [p selectItemAtIndex:idx]; else [p selectItem:nil];
    [self row:p key:key label:label value:value]; return p;
}
- (id)value:(NSString *)key {
    NSControl *c=_fields[key];
    if ([c isKindOfClass:NSPopUpButton.class]) return [(NSPopUpButton *)c selectedItem].representedObject ?: _initial[key];
    if ([c isKindOfClass:NSColorWell.class]) {
        NSColor *color=[[(NSColorWell *)c color] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        uint32_t v=lround(color.redComponent*255)|(lround(color.greenComponent*255)<<8)|(lround(color.blueComponent*255)<<16)|((uint32_t)lround(color.alphaComponent*255)<<24);
        return @(v);
    }
    if ([c isKindOfClass:NSButton.class]) return @([(NSButton *)c state]!=0);
    if ([c isKindOfClass:NSSwitch.class]) return @([(NSSwitch *)c state]==NSControlStateValueOn);
    if (_ranges[key]) {
        double n; NSScanner *s=[NSScanner scannerWithString:[c.stringValue stringByReplacingOccurrencesOfString:@"," withString:@"."]];
        if (![s scanDouble:&n] || !s.isAtEnd || !isfinite(n) || n<[_ranges[key][0] doubleValue] || n>[_ranges[key][1] doubleValue]) return nil;
        return @(n);
    }
    return c.stringValue;
}
- (void)action:(NSString *)title selector:(SEL)action tag:(NSInteger)tag {
    NSButton *b=[NSButton buttonWithTitle:title target:self action:action]; b.tag=tag; [b sizeToFit];
    b.frame=NSMakeRect(kLabelX-4,_y,MIN(kFormW-60,MAX(240,b.frame.size.width+28)),28); [_form addSubview:b]; _y+=35;
}
- (NSString *)isoKey:(NSString *)key input:(MRInput *)i {
    return [NSString stringWithFormat:@"iso.%ld.%@",(long)i.number,key];
}
- (void)refreshIso:(NSControl *)sender {
    MRInput *i=nil;
    for(MRInput *candidate in MREngine.shared.inputs) if(candidate.number==sender.tag)i=candidate;
    if(!i)return;
    NSString *fmt=[self value:_input?@"format":[@"fmt" stringByAppendingString:@(i.number).stringValue]];
    NSString *mode=[self value:[self isoKey:@"mode" input:i]];
    NSPopUpButton *plan=(id)_fields[[self isoKey:@"plan" input:i]];
    if(sender==plan && plan.indexOfSelectedItem>0){
        NSInteger n=plan.indexOfSelectedItem;
        fmt=BCPlanFormat(n);
        [(NSPopUpButton *)_fields[_input?@"format":[@"fmt" stringByAppendingString:@(i.number).stringValue]] selectItemAtIndex:[MREngine.isoFormats indexOfObject:fmt]];
        if(n!=5){
            [(NSPopUpButton *)_fields[[self isoKey:@"profile" input:i]] selectItemAtIndex:[BCProfiles() indexOfObject:BCPlanProfile(n)]];
            for(NSString *k in @[@"rate",@"verticalRate"])
                [(NSPopUpButton *)_fields[[self isoKey:k input:i]] selectItemAtIndex:[BCRates() indexOfObject:BCPlanRates([k isEqual:@"verticalRate"])[n]]];
        }
    }else if(sender!=plan){
        [plan selectItemAtIndex:BCPlanIndex(fmt,[self value:[self isoKey:@"rate" input:i]],[self value:[self isoKey:@"profile" input:i]],[self value:[self isoKey:@"verticalRate" input:i]])];
    }
    BOOL mp4=[fmt hasSuffix:@"/ MP4"];
    _fields[[self isoKey:@"rate" input:i]].enabled=mp4 && ![mode isEqual:@"portrait"];
    _fields[[self isoKey:@"profile" input:i]].enabled=[fmt isEqual:@"H.264 / MP4"];
    _fields[[self isoKey:@"mode" input:i]].enabled=![fmt hasPrefix:@"WAV"];
    _fields[[self isoKey:@"verticalRate" input:i]].enabled=mp4 && ![mode isEqual:@"wide"];
}
- (void)isoFields:(MRInput *)i {
    NSDictionary *o=BCIsoOptions(i.isoOptions);
    NSPopUpButton *fmt=(id)_fields[_input?@"format":[@"fmt" stringByAppendingString:@(i.number).stringValue]];
    NSPopUpButton *plan=[self menu:[self isoKey:@"plan" input:i] label:BCTr(@"Ajuste rápido") names:BCPlanNames() values:@[@0,@1,@2,@3,@4,@5] value:@(BCPlanIndex(i.isoFormat,o[@"rate"],o[@"profile"],BCVerticalInput(i)?o[@"verticalRate"]:nil))];
    plan.target=self;plan.action=@selector(refreshIso:);plan.tag=i.number;
    fmt.target=self;fmt.action=@selector(refreshIso:);fmt.tag=i.number;
    if(BCVerticalInput(i)){
        NSPopUpButton *m=[self menu:[self isoKey:@"mode" input:i] label:BCTr(@"Orientación ISO") names:@[BCTr(@"Horizontal 16:9"),BCTr(@"Ambas · 16:9 + 9:16"),BCTr(@"Vertical 9:16")] values:BCModes() value:o[@"mode"]];
        m.target=self;m.action=@selector(refreshIso:);m.tag=i.number;
    }
    [self menu:[self isoKey:@"profile" input:i] label:BCTr(@"Perfil H.264") names:BCProfileNames() values:BCProfiles() value:o[@"profile"]];
    [self menu:[self isoKey:@"rate" input:i] label:BCTr(@"Bitrate MP4 · 16:9") names:BCRateNames() values:BCRates() value:o[@"rate"]];
    if(BCVerticalInput(i)){
        [self menu:[self isoKey:@"verticalRate" input:i] label:BCTr(@"Bitrate MP4 · 9:16") names:BCRateNames() values:BCRates() value:o[@"verticalRate"]];
        [self action:BCTr(@"Encuadre y vista previa · 9:16") selector:@selector(editPortrait:) tag:i.number];
    }
    for(NSString *k in @[@"rate",@"verticalRate",@"profile"]){
        NSControl *c=_fields[[self isoKey:k input:i]];c.target=self;c.action=@selector(refreshIso:);c.tag=i.number;
    }
    [self refreshIso:fmt];
}
- (void)editPortrait:(NSButton *)sender {
    for(MRInput *i in MREngine.shared.inputs) if(i.number==sender.tag){
        NSDictionary *crop=BCEditPortrait(i,_pendingCrops[@(i.number)] ?: i.isoOptions);
        if(crop)_pendingCrops[@(i.number)]=crop;
        return;
    }
}
- (void)saveIso:(MRInput *)i {
    NSMutableDictionary *o=[BCIsoOptions(_pendingCrops[@(i.number)] ?: i.isoOptions) mutableCopy];
    for(NSString *k in @[@"mode",@"profile",@"rate",@"verticalRate"]){
        NSString *key=[self isoKey:k input:i];
        if(_fields[key])o[k]=[self value:key];
    }
    i.isoOptions=BCIsoOptions(o);
}
- (void)matrixButton:(id)sender {
    if (![self applyPage]) return;
    [self.window close];
    if(self.openMatrix) self.openMatrix();
}
- (void)openOutputButton:(NSButton *)button { if (![self applyPage]) return; [self.window close]; if(self.openOutput) self.openOutput(button.tag); }
- (void)reload {
    [self stopKeyCapture];
    for(NSView *v in _form.subviews.copy) [v removeFromSuperview];
    _pendingCrops=[NSMutableDictionary dictionary]; _fields=[NSMutableDictionary dictionary]; _initial=[NSMutableDictionary dictionary]; _ranges=[NSMutableDictionary dictionary];
    _listEditor=nil; _y=8; _cardStart=-1; _message.stringValue=@"";
    for(BCNavRow *b in _nav) { b.selected=[b.identifier isEqual:_page]; b.needsDisplay=YES; }
    NSTextField *t=[NSTextField labelWithString:[self titleForPage:_page]]; t.font=BCLitFont(26); t.textColor=NSColor.whiteColor;
    t.frame=NSMakeRect(16,_y,kFormW-40,28); [_form addSubview:t]; _y+=32;
    NSString *d=pageDescription(_page,_input!=nil);
    if(d.length){ NSTextField *n=[NSTextField wrappingLabelWithString:BCTr(d)]; n.font=[NSFont systemFontOfSize:12.5]; n.textColor=[NSColor colorWithWhite:1 alpha:.55];
        n.preferredMaxLayoutWidth=kFormW-40; NSSize sz=n.fittingSize; n.frame=NSMakeRect(16,_y,kFormW-40,ceil(sz.height)); [_form addSubview:n]; _y+=ceil(sz.height)+8; }
    [self openCard];
    if (_input) [self inputPage]; else [self generalPage];
    [self closeCard];
    _form.frame=NSMakeRect(0,0,kFormW,MAX(_scroll.contentView.bounds.size.height,_y+12));
    [_form scrollPoint:NSZeroPoint];
}
- (void)numericSettings:(NSDictionary *)settings rows:(NSArray *)rows {
    for (NSArray *r in rows) [self number:r[0] label:r[1] value:settings[r[0]] min:[r[2] doubleValue] max:[r[3] doubleValue]];
}
- (void)inputPage {
    MREngine *e=MREngine.shared;
    if ([_page isEqual:@"Recorte"]) {
        [self number:@"clipIn" label:BCTr(@"Entrada (segundos)") value:@(_input.markIn/1000.0) min:0 max:604800];
        [self number:@"clipOut" label:BCTr(@"Salida (0 = fin del archivo)") value:@(_input.markOut/1000.0) min:0 max:604800];
        [self action:BCTr(@"Marcar entrada en la posición actual") selector:@selector(markClip:) tag:1];
        [self action:BCTr(@"Marcar salida en la posición actual") selector:@selector(markClip:) tag:2];
        [self action:BCTr(@"Restablecer entrada y salida") selector:@selector(markClip:) tag:0];
    } else if ([_page isEqual:@"Fuente"]) {
        if (self.changeSource && !BCCompositionInfo(_input)) {
            NSString *what = _input.kind==MRInputKindCamera ? BCTr(@"Cambiar… (otra cámara, resolución, fps, audio)") :
                [_input.settingsSnapshot[@"mesaVideoCall"] boolValue] ? BCTr(@"Cambiar… (calidad 720/1080, sala, retorno del invitado)") : BCTr(@"Cambiar… (otra fuente, archivo o dispositivo)");
            [self action:what selector:@selector(changeSourceClicked:) tag:0];
        }
        [self text:@"title" label:BCTr(@"Nombre de la entrada") value:_input.title];
        [self text:@"group" label:BCTr(@"Categoría") value:_input.groupName ?: @""];
        [(NSTextField *)_fields[@"group"] setPlaceholderString:_input.groupName.length ? _input.groupName : BCTr(_input.categoryName)];
        if (_input.kind==MRInputKindTitle && [_input.settingsSnapshot[@"bcMotion"] length])
            [self action:BCTr(@"Abrir en el diseñador de rótulos…") selector:@selector(openTitleDesigner:) tag:0];
        if (_input.kind==MRInputKindCamera) {
            [self action:BCTr(@"Color de cámara · LUT y ruedas…") selector:@selector(openCameraGrade:) tag:0];
            NSDictionary *snapshot=_input.settingsSnapshot;
            NSString *choice=snapshot[@"mesaAudioDevice"];
            if(!choice.length) choice=[snapshot[@"enable_audio"] isEqual:@NO]?@"silencio":@"integrado";
            NSMutableArray *names=[@[BCTr(@"Audio de la cámara"),BCTr(@"Sin audio")] mutableCopy], *ids=[@[@"integrado",@"silencio"] mutableCopy];
            for(NSDictionary *d in [e availableDevicesForKind:MRInputKindAudio]) { [names addObject:d[@"name"]]; [ids addObject:d[@"id"]]; }
            if(![ids containsObject:choice]) { [names addObject:BCTr(@"Dispositivo desconectado")]; [ids addObject:choice]; }
            [self menu:@"cameraAudio" label:BCTr(@"Origen del audio") names:names values:ids value:choice];
        }
        if (_input.kind == MRInputKindVideoFile) {
            NSDictionary *media=_input.settingsSnapshot;
            [self caption:BCTr(@"Reproducción en Programa y overlays")];
            [self check:@"bcPlayOnTake" label:BCTr(@"Reproducir al activar") value:[media[@"bcPlayOnTake"] boolValue]];
            [self check:@"bcRestartOnTake" label:BCTr(@"Reiniciar al activar") value:[media[@"bcRestartOnTake"] boolValue]];
            [self check:@"holdFinal" label:BCTr(@"Mantener fotograma al final") value:![media[@"clear_on_media_end"] ?: @YES boolValue]];
            [self menu:@"pauseAfterTransition" label:BCTr(@"Pausa tras la transición") names:@[@"Usar ajuste general", @"Sí", @"No"]
                values:@[@(-1), @YES, @NO] value:_input.pauseOverride ?: @(-1)];
        }
        if(_input.listFiles.count) {
            [self caption:BCTr(@"Archivos en orden de reproducción · una ruta por línea")];
            NSScrollView *list=[[NSScrollView alloc] initWithFrame:NSMakeRect(kLabelX,_y,kFormW-70,90)];
            list.hasVerticalScroller=YES; _listEditor=[[NSTextView alloc] initWithFrame:list.contentView.bounds];
            _listEditor.richText=NO; _listEditor.automaticQuoteSubstitutionEnabled=NO;
            _listEditor.string=[_input.listFiles componentsJoinedByString:@"\n"]; list.documentView=_listEditor;
            [_form addSubview:list]; _y+=96;
            [self action:BCTr(@"Añadir archivos a la lista…") selector:@selector(addFiles:) tag:0];
            [self check:@"repeat" label:BCTr(@"Repetir la lista") value:[e isLoop:_input]];
        }
        {
            [self sourceProperties:_input.source];
            if(_input.kind==MRInputKindCamera) [self cameraFormatSection];
            NSDictionary *o=_input.settingsSnapshot;
            if([o[@"mesaVideoCall"] boolValue]) {
                [self caption:BCTr(@"Boig Call · retorno al invitado")];
                [self check:@"p.mesaReturnFeed" label:BCTr(@"Enviar retorno (Master menos su voz)") value:[o[@"mesaReturnFeed"] ?: @YES boolValue]];
                [self check:@"p.mesaReturnVideo" label:BCTr(@"Incluir la imagen del Programa") value:[o[@"mesaReturnVideo"] ?: @YES boolValue]];
            }
        }
    } else if ([_page isEqual:@"Color / LUT"]) {
        BCGradePanel *grade=[[BCGradePanel alloc] initWithInput:_input];
        NSRect gf=grade.frame; gf.origin=NSMakePoint(kLabelX,_y); grade.frame=gf; [_form addSubview:grade];_y=NSMaxY(grade.frame)+6;
    } else if ([_page isEqual:@"Composición"]) {
        NSDictionary *info=BCCompositionInfo(_input), *t=BCCompositionTemplate(info[@"template"]);
        NSArray *members=BCCompositionMembers(_input);
        // Aspecto primero: es lo que más se toca. Todo se aplica al momento en todas las tomas.
        [self caption:[NSString stringWithFormat:BCTr(@"Aspecto · %@ (%lu tomas)"),t[@"name"],(unsigned long)members.count]];
        NSDictionary *look=BCCompositionLook(info);
        NSColorWell *(^well)(NSString *, NSString *, uint32_t)=^NSColorWell *(NSString *key, NSString *label, uint32_t c){
            NSColorWell *w=[BCColorWell new]; w.color=[NSColor colorWithSRGBRed:(c&255)/255.0 green:((c>>8)&255)/255.0 blue:((c>>16)&255)/255.0 alpha:1];
            [self row:w key:key label:label value:@(c|0xFF000000u)]; return w; };
        well(@"comp.borderColor",BCTr(@"Color del borde y del filo"),look[@"borderColor"]?[look[@"borderColor"] unsignedIntValue]:0xFFFFFFFFu);
        [self number:@"comp.borderWidth" label:BCTr(@"Grosor del borde (px) · 0 solo el filo") value:look[@"borderWidth"] min:0 max:60];
        [self check:@"comp.rounded" label:BCTr(@"Esquinas redondeadas") value:[look[@"rounded"] boolValue]];
        [self number:@"comp.radius" label:BCTr(@"Radio de las esquinas (px)") value:look[@"radius"] min:0 max:300];
        [self check:@"comp.cards" label:BCTr(@"Tarjetas bajo las cámaras") value:[look[@"cards"] boolValue]];
        [self menu:@"comp.style" label:BCTr(@"Fondo") names:BCCompositionStyles() values:BCCompositionStyles() value:look[@"style"]];
        well(@"comp.bgColor",BCTr(@"Color del fondo (liso o degradado)"),[look[@"bgColor"] unsignedIntValue]);
        well(@"comp.bgColor2",BCTr(@"Segundo color del degradado"),[look[@"bgColor2"] unsignedIntValue]);
        [self text:@"comp.bgImage" label:BCTr(@"Imagen de fondo") value:look[@"bgImage"]];
        [self action:BCTr(@"Elegir imagen de fondo…") selector:@selector(chooseCompositionImage:) tag:0];
        for(NSString *k in @[@"comp.style",@"comp.bgColor",@"comp.bgColor2",@"comp.bgImage",@"comp.cards",@"comp.radius",@"comp.rounded",@"comp.borderWidth",@"comp.borderColor"])
            { _fields[k].target=self; _fields[k].action=@selector(compositionLive:); }
        [self note:BCTr(@"El color pinta el filo de las tarjetas y el borde de las cámaras. Con grosor 0 solo se ve el filo; súbelo para un marco de color alrededor de cada cámara.")];
        [self caption:BCTr(@"Quién va en cada hueco")];
        [self note:[NSString stringWithFormat:BCTr(@"%@ Lo que hayas movido con el editor de capas se conserva."),t[@"about"]]];
        NSMutableArray *names=[@[BCTr(@"Sin asignar")] mutableCopy], *nums=[@[@0] mutableCopy];
        for(MRInput *i in e.inputs) if(i.kind!=MRInputKindAudio && !BCCompositionInfo(i)){ [names addObject:[NSString stringWithFormat:@"%ld · %@",(long)i.number,i.title]]; [nums addObject:@(i.number)]; }
        for(NSDictionary *c in BCCompositionScreenChoices()){ [names addObject:c[@"name"]]; [nums addObject:c[@"value"]]; }
        NSUInteger n=[t[@"slots"] unsignedIntegerValue];
        for(NSString *L in [BCCompositionLetters() subarrayWithRange:NSMakeRange(0,n)]) {
            NSNumber *cur=info[@"slots"][L] ?: @0; if(![nums containsObject:cur]) cur=@0;
            [self menu:[@"comp.slot." stringByAppendingString:L] label:[BCTr(@"Hueco ") stringByAppendingString:L] names:names values:nums value:cur];
            [self check:[@"comp.chroma." stringByAppendingString:L] label:[NSString stringWithFormat:BCTr(@"Croma en %@ (sin tarjeta ni esquinas)"),L] value:[info[@"chroma"] containsObject:L]];
        }
        [self caption:BCTr(@"Tomas")];
        for(MRInput *m in members) [self note:[NSString stringWithFormat:@"%ld · %@",(long)m.number,m.title]];
        [self action:BCTr(@"Recolocar esta toma como la plantilla") selector:@selector(resetCompositionShot:) tag:0];
    } else if ([_page isEqual:@"Posición"]) {
        [self caption:BCTr(@"Editor visual")];
        [self positionDesigner];
        [self caption:BCTr(@"Valores exactos")];
        NSDictionary *s=_input.position;
        NSArray *names=@[BCTr(@"Tamaño original"),BCTr(@"Estirar"),BCTr(@"Encajar"),BCTr(@"Rellenar"),BCTr(@"Ajustar ancho"),BCTr(@"Ajustar alto"),BCTr(@"Solo reducir")];
        [self menu:@"aspect" label:BCTr(@"Aspecto") names:names values:numbers(names.count) value:s[@"aspect"]];
        [self numericSettings:s rows:@[@[@"x",BCTr(@"Posición X (px)"),@-16384,@16384],@[@"y",BCTr(@"Posición Y (px)"),@-16384,@16384],
          @[@"width",BCTr(@"Ancho del marco (px)"),@0,@16384],@[@"height",BCTr(@"Alto del marco (px)"),@0,@16384],
          @[@"scaleX",BCTr(@"Escala X · negativo en espejo"),@-16,@16],@[@"scaleY",BCTr(@"Escala Y · negativo en espejo"),@-16,@16],
          @[@"rotation",BCTr(@"Rotación (°)"),@-360,@360],@[@"left",BCTr(@"Recorte izquierdo (px)"),@0,@16384],
          @[@"top",BCTr(@"Recorte superior (px)"),@0,@16384],@[@"right",BCTr(@"Recorte derecho (px)"),@0,@16384],
          @[@"bottom",BCTr(@"Recorte inferior (px)"),@0,@16384]]];
        NSArray *modes=@[@"Desactivado",@"Descartar",@"Retro",BCTr(@"Mezclar"),BCTr(@"Mezclar ×2"),BCTr(@"Lineal"),BCTr(@"Lineal ×2"),@"Yadif",@"Yadif ×2"];
        [self menu:@"deinterlace" label:BCTr(@"Desentrelazado") names:modes values:numbers(modes.count) value:@(obs_source_get_deinterlace_mode(_input.source))];
    } else if ([_page isEqual:@"Capas"]) {
        NSMutableArray *names=[@[BCTr(@"Ninguna")] mutableCopy], *nums=[@[@0] mutableCopy];
        for(MRInput *other in e.inputs) if(other!=_input && other.kind!=MRInputKindAudio) { [names addObject:other.title]; [nums addObject:@(other.number)]; }
        NSArray *slots=[numbers(11) subarrayWithRange:NSMakeRange(1,10)];
        NSPopUpButton *slot=[self menu:@"slot" label:BCTr(@"Capa") names:slots values:slots value:@(_layerSlot)];
        slot.target=self; slot.action=@selector(layerChanged:);
        NSDictionary *s=[_input layerAtSlot:_layerSlot];
        [self menu:@"input" label:BCTr(@"Entrada superpuesta") names:names values:nums value:s[@"input"]];
        [self check:@"visible" label:@"Visible" value:[s[@"visible"] boolValue]];
        [self caption:BCTr(@"Marco y esquinas")];
        [self check:@"border" label:BCTr(@"Marco exterior") value:[s[@"border"] boolValue]];
        [self number:@"borderWidth" label:BCTr(@"Grosor del marco (px)") value:s[@"borderWidth"] ?: @6 min:0 max:200];
        uint32_t bc=s[@"borderColor"]?[s[@"borderColor"] unsignedIntValue]:0xFF00F0F6u; NSColorWell *well=[BCColorWell new];
        well.color=[NSColor colorWithSRGBRed:(bc&255)/255.0 green:((bc>>8)&255)/255.0 blue:((bc>>16)&255)/255.0 alpha:1];
        [self row:well key:@"borderColor" label:BCTr(@"Color del marco") value:@(bc|0xFF000000u)];
        [self number:@"radius" label:BCTr(@"Esquinas redondeadas (px)") value:s[@"radius"] ?: @0 min:0 max:540];
        for(NSString *k in @[@"border",@"borderWidth",@"borderColor",@"radius"]) { _fields[k].target=self; _fields[k].action=@selector(borderLive:); }
        [self caption:BCTr(@"Editor")];
        [self layerDesigner];
        [self caption:BCTr(@"Varios invitados")];
        [self buttonRow:@[@[BCTr(@"Duplicar en otra capa"),NSStringFromSelector(@selector(duplicateLayer:))],@[BCTr(@"Copiar tamaño, recorte y marco a todas"),NSStringFromSelector(@selector(copyLayerStyle:))]]];
        [self note:BCTr(@"Duplicar crea otra capa igual al lado, con la siguiente entrada libre. Copiar a todas iguala tamaño, giro, recorte, marco y esquinas en el resto de capas, sin moverlas.")];
        NSArray *presetNames=[[MRReadOutputSettings(@"pip.presets") ?: @{} allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        [self caption:BCTr(@"Presets de PiP")];
        if(presetNames.count) [self menu:@"pipPreset" label:@"Preset" names:presetNames values:presetNames value:presetNames.firstObject];
        else [self note:BCTr(@"Todavía no hay presets. Monta las capas y pulsa Guardar como preset.")];
        [self buttonRow:presetNames.count ? @[@[BCTr(@"Aplicar preset"),NSStringFromSelector(@selector(applyPipPreset:))],@[BCTr(@"Guardar como preset…"),NSStringFromSelector(@selector(savePipPreset:))],@[BCTr(@"Borrar preset"),NSStringFromSelector(@selector(deletePipPreset:))]] :
            @[@[BCTr(@"Guardar como preset…"),NSStringFromSelector(@selector(savePipPreset:))]]];
        [self caption:BCTr(@"Valores exactos")];
        [self numericSettings:s rows:@[@[@"x",BCTr(@"Posición X (px)"),@-16384,@16384],@[@"y",BCTr(@"Posición Y (px)"),@-16384,@16384],
           @[@"width",@"Ancho (px)",@1,@16384],@[@"height",@"Alto (px)",@1,@16384],@[@"rotation",BCTr(@"Rotación (°)"),@-360,@360]]];
        for(NSString *edge in @[@"left",@"top",@"right",@"bottom"]) {
            NSString *label=@{@"left":BCTr(@"Recorte izquierdo"),@"top":BCTr(@"Recorte superior"),@"right":BCTr(@"Recorte derecho"),@"bottom":BCTr(@"Recorte inferior")}[edge];
            [self number:edge label:label value:s[edge] ?: @0 min:0 max:16384];
        }
        [self action:BCTr(@"Ajustar al lienzo · 1920 × 1080") selector:@selector(fitLayer:) tag:0];
        [self action:BCTr(@"Intercambiar con la capa superior") selector:@selector(swapLayer:) tag:1];
        [self action:BCTr(@"Intercambiar con la capa inferior") selector:@selector(swapLayer:) tag:-1];
    } else if ([_page isEqual:@"Automatización"]) {
        NSArray *actions=@[@"Ninguna",@"Reproducir",@"Pausar",@"Reiniciar",@"Stop",@"Activar audio",@"Silenciar"];
        for (NSString *key in @[@"in",@"out"])
            [self menu:key label:[key isEqual:@"in"]?BCTr(@"Al entrar en programa"):BCTr(@"Al salir de programa") names:actions values:actions value:_input.triggers[key] ?: @"Ninguna"];
    } else if ([_page isEqual:@"Copiar ajustes"]) {
        NSMutableArray *names=[NSMutableArray array],*ids=[NSMutableArray array];
        for(MRInput *other in e.inputs) if(other!=_input) { [names addObject:other.title]; [ids addObject:@(other.number)]; }
        [self menu:@"from" label:BCTr(@"Copiar desde") names:names values:ids value:ids.firstObject];
        [self action:BCTr(@"Copiar posición, recorte y filtros visuales") selector:@selector(copyFrom:) tag:0];
    } else if ([_page isEqual:@"Audio"]) {
        if (!_input.volmeter) { [self caption:BCTr(@"La entrada no aporta audio.")]; return; }
        [self action:BCTr(@"Ecualizador 16 bandas, compresor multibanda y autoganancia…") selector:@selector(audioFXButton:) tag:0];
        [self action:BCTr(@"Abrir gestor de buses y canales…") selector:@selector(matrixButton:) tag:0];
        float gain=[e volumeOf:_input];
        [self number:@"db" label:@"Fader (dB)" value:@(gain>0?20*log10(gain):-96) min:-96 max:0];
        [self number:@"bal" label:BCTr(@"Balance (0 izq. · 1 der.)") value:@(obs_source_get_balance_value(_input.audioSource)) min:0 max:1];
        [self number:@"delay" label:BCTr(@"Retardo (ms)") value:@(obs_source_get_sync_offset(_input.audioSource)/1e6) min:-2000 max:2000];
        [self check:@"mute" label:BCTr(@"Silenciar en mezcla") value:[e isMuted:_input]];
        [self check:@"mono" label:BCTr(@"Mezclar canales a mono") value:(obs_source_get_flags(_input.audioSource)&OBS_SOURCE_FLAG_FORCE_MONO)!=0];
        [self caption:BCTr(@"Envíos a buses")];
        for(NSUInteger bus=0;bus<BCBusCount;bus++)
            [self check:[@"bus." stringByAppendingString:BCBusOutputs.busLetters[bus]] label:bus?[@"Bus " stringByAppendingString:BCBusOutputs.busNames[bus]]:BCTr(@"Master (programa)") value:[_input onBus:bus]];
        [self caption:BCTr(@"Auriculares")];
        [self check:@"monitor" label:BCTr(@"Escuchar en auriculares") value:_input.monitorWhenIdle];
        [self number:@"hpdb" label:BCTr(@"Volumen en auriculares (dB)") value:@(_input.headphonesVolume>0?round(20*log10(_input.headphonesVolume)*10)/10:-96) min:-96 max:12];
        [self check:@"pfl" label:BCTr(@"Solo PFL · escuchar antes del fader") value:_input.soloPFL];
        [self note:BCTr(@"Sin Solo, los auriculares reciben las entradas marcadas con su fader y este volumen propio. Con Solo activo solo se oyen las entradas en Solo.")];
    } else if ([_page isEqual:@"Grabación"]) {
        [self check:@"armed" label:BCTr(@"Grabar esta entrada (ISO)") value:[e.multicorderInputs containsObject:@(_input.number)]];
        [self menu:@"format" label:BCTr(@"Formato ISO") names:MREngine.isoFormats values:MREngine.isoFormats value:_input.isoFormat];
        [self isoFields:_input];
    } else [self effectsPage];
}
- (void)markClip:(NSButton *)button {
    if(!button.tag){_fields[@"clipIn"].doubleValue=0;_fields[@"clipOut"].doubleValue=0;return;}
    MRMediaTime t=[MREngine.shared mediaTimeForInput:_input];
    _fields[button.tag==1?@"clipIn":@"clipOut"].doubleValue=(_input.markIn+t.elapsedMs)/1000.0;
}
- (void)audioFXButton:(id)sender { [BCAudioFXWindow showForInput:_input]; }
- (void)openTitleDesigner:(id)sender { [BCTitleDesigner.shared editInput:_input]; }
- (void)changeSourceClicked:(id)sender {
    if (![self applyPage]) return;
    void (^cb)(MRInput *)=self.changeSource; MRInput *inp=_input;
    [self.window close];
    if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(inp); });
}
- (void)openCameraGrade:(id)sender {if([self applyPage]){_page=@"Color / LUT";[self reload];}}
// Diseñador de capas: vista en directo de la entrada con todas sus capas encima.
- (void)layerDesigner {
    MREngine *e=MREngine.shared;
    NSSegmentedControl *tools=[NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Mover"),BCTr(@"Recortar")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(layerToolChanged:)];
    tools.selectedSegment=_layerTool; tools.frame=NSMakeRect(kLabelX,_y,170,26); [_form addSubview:tools];
    CGFloat bx=kLabelX+180;
    for(NSArray *b in @[@[BCTr(@"Girar 90°"),NSStringFromSelector(@selector(rotateLayer90:))],@[BCTr(@"Quitar recorte"),NSStringFromSelector(@selector(uncropLayer:))],
                        @[BCTr(@"Deshacer"),NSStringFromSelector(@selector(undoLayer:))],@[BCTr(@"Rehacer"),NSStringFromSelector(@selector(redoLayer:))]]) {
        NSButton *btn=[NSButton buttonWithTitle:b[0] target:self action:NSSelectorFromString(b[1])]; btn.bezelStyle=NSBezelStyleRounded; btn.controlSize=NSControlSizeSmall;
        [btn sizeToFit]; btn.frame=NSMakeRect(bx,_y+1,btn.frame.size.width+6,24); bx+=btn.frame.size.width+4; [_form addSubview:btn];
        if([b[0] isEqual:@"Deshacer"]) btn.enabled=_layerUndo.count>0;
        if([b[0] isEqual:@"Rehacer"]) btn.enabled=_layerRedo.count>0;
    }
    _y+=34;
    NSRect frame=NSMakeRect(kLabelX,_y,576,324);
    MRVideoView *video=[[MRVideoView alloc] initWithFrame:frame]; video.mode=MRVideoViewInput; video.input=_input; [_form addSubview:video];
    BCLayerDesigner *d=[[BCLayerDesigner alloc] initWithFrame:frame];
    NSMutableArray *layers=[NSMutableArray array];
    for(NSInteger n=1;n<=10;n++){ NSDictionary *l=[_input layerAtSlot:n]; if([l[@"input"] integerValue])
        [layers addObject:@{@"slot":@(n),@"settings":l,@"size":[NSValue valueWithSize:[e layerSourceSize:n onInput:_input]]}]; }
    d.layers=layers; d.selectedSlot=_layerSlot; d.tool=_layerTool;
    __weak MRStudioSettings *weakSelf=self;
    d.onChange=^(NSInteger slot, NSDictionary *settings, BOOL final){ [weakSelf designerChanged:slot settings:settings final:final]; };
    d.onSelect=^(NSInteger slot){ MRStudioSettings *me=weakSelf; if(!me || slot==me->_layerSlot) return; me->_layerSlot=slot; [me reload]; };
    [_form addSubview:d]; _y+=330;
    [self note:_layerTool==BCLayerToolMove?
        BCTr(@"Arrastra para mover. Esquinas: tamaño (Mayúsculas, desde el centro). Círculo superior: girar (Mayúsculas, de 15 en 15°). Las guías verdes imantan a bordes, centro y otras capas; ⌘ mientras arrastras las ignora."):
        BCTr(@"Tira de los lados o las esquinas para recortar. Mayúsculas recorta los dos lados opuestos a la vez. Alt y arrastrar dentro mueve el recorte sin mover la capa.")];
}
// Editor visual de la imagen propia de la entrada: la misma herramienta que las capas, con una sola caja.
- (void)positionDesigner {
    NSDictionary *v=_input.visualPosition; NSSize z=_input.sourceSize;
    if(!v || z.width<=0 || z.height<=0) { [self note:BCTr(@"La imagen está en espejo o no tiene tamaño todavía: usa los valores exactos de abajo.")]; return; }
    NSSegmentedControl *tools=[NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"Mover"),BCTr(@"Recortar")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(layerToolChanged:)];
    tools.selectedSegment=_layerTool; tools.frame=NSMakeRect(kLabelX,_y,170,26); [_form addSubview:tools];
    CGFloat bx=kLabelX+180;
    for(NSArray *b in @[@[BCTr(@"Pantalla completa"),NSStringFromSelector(@selector(positionFit:))],@[BCTr(@"Girar 90°"),NSStringFromSelector(@selector(positionRotate:))],
                        @[BCTr(@"Quitar recorte"),NSStringFromSelector(@selector(positionUncrop:))],
                        @[BCTr(@"Deshacer"),NSStringFromSelector(@selector(positionUndo:))],@[BCTr(@"Rehacer"),NSStringFromSelector(@selector(positionRedo:))]]) {
        NSButton *btn=[NSButton buttonWithTitle:b[0] target:self action:NSSelectorFromString(b[1])]; btn.bezelStyle=NSBezelStyleRounded; btn.controlSize=NSControlSizeSmall;
        [btn sizeToFit]; btn.frame=NSMakeRect(bx,_y+1,btn.frame.size.width+6,24); bx+=btn.frame.size.width+4; [_form addSubview:btn];
        if([b[0] isEqual:@"Deshacer"]) btn.enabled=_posUndo.count>0;
        if([b[0] isEqual:@"Rehacer"]) btn.enabled=_posRedo.count>0;
    }
    _y+=34;
    NSRect frame=NSMakeRect(kLabelX,_y,576,324);
    MRVideoView *video=[[MRVideoView alloc] initWithFrame:frame]; video.mode=MRVideoViewInput; video.input=_input; [_form addSubview:video];
    BCLayerDesigner *d=[[BCLayerDesigner alloc] initWithFrame:frame];
    d.layers=@[@{@"slot":@0,@"settings":v,@"size":[NSValue valueWithSize:z]}]; d.selectedSlot=0; d.tool=_layerTool;
    __weak MRStudioSettings *weakSelf=self;
    d.onChange=^(NSInteger slot, NSDictionary *settings, BOOL final){ [weakSelf positionChanged:settings final:final]; };
    d.onSelect=^(NSInteger slot){};
    [_form addSubview:d]; _y+=330;
    [self note:_layerTool==BCLayerToolMove?
        BCTr(@"Arrastra la imagen para moverla. Esquinas: tamaño (Mayúsculas, desde el centro). Círculo superior: girar (Mayúsculas, de 15 en 15°). Las guías verdes imantan a bordes y centro; ⌘ mientras arrastras las ignora. Se aplica al momento."):
        BCTr(@"Tira de los lados o las esquinas para recortar. Mayúsculas recorta los dos lados opuestos a la vez. Alt y arrastrar dentro mueve el recorte sin mover la imagen.")];
}
- (void)compositionLive:(id)sender { if([self applyPage]) _message.stringValue=@""; }
- (void)chooseCompositionImage:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel]; _Pragma("clang diagnostic push") _Pragma("clang diagnostic ignored \"-Wdeprecated-declarations\"")
    panel.allowedFileTypes=@[@"png",@"jpg",@"jpeg",@"heic",@"tif",@"tiff",@"webp",@"bmp"];
    _Pragma("clang diagnostic pop") panel.allowsMultipleSelection=NO;
    if([panel runModal]!=NSModalResponseOK || !panel.URL) return;
    _fields[@"comp.bgImage"].stringValue=panel.URL.path;
    NSPopUpButton *style=(NSPopUpButton *)_fields[@"comp.style"]; [style selectItemWithTitle:BCTr(@"Imagen")];
    [self compositionLive:nil];
}
- (void)resetCompositionShot:(id)sender { BCCompositionResetShot(_input); [self reload]; _message.stringValue=BCTr(@"Toma recolocada como en la plantilla."); }
- (void)positionChanged:(NSDictionary *)settings final:(BOOL)final {
    if(!_posDragBefore) _posDragBefore=_input.position;
    [_input applyVisualPosition:settings];
    if(!final) return;
    [self pushPositionUndo:_posDragBefore]; _posDragBefore=nil; [self reload];
}
- (void)pushPositionUndo:(NSDictionary *)p {
    if(!_posUndo) _posUndo=[NSMutableArray array]; if(!_posRedo) _posRedo=[NSMutableArray array];
    [_posUndo addObject:p]; if(_posUndo.count>50) [_posUndo removeObjectAtIndex:0]; [_posRedo removeAllObjects];
}
- (void)positionTransform:(NSDictionary *(^)(NSDictionary *s, NSSize z))f {
    NSDictionary *v=_input.visualPosition; NSSize z=_input.sourceSize; if(!v || z.width<=0) return;
    NSDictionary *before=_input.position; [_input applyVisualPosition:f(v,z)]; [self pushPositionUndo:before]; [self reload];
}
- (void)positionFit:(id)sender {
    [self positionTransform:^NSDictionary *(NSDictionary *s, NSSize z){
        NSMutableDictionary *m=[s mutableCopy]; [m addEntriesFromDictionary:@{@"x":@0,@"y":@0,@"width":@1920,@"height":@1080,@"rotation":@0}];
        return [BCLayerDesigner tightLayout:m size:z]; }];
}
- (void)positionRotate:(id)sender { [self positionTransform:^NSDictionary *(NSDictionary *s, NSSize z){ return [BCLayerDesigner rotate:s by:90 size:z]; }]; }
- (void)positionUncrop:(id)sender { [self positionTransform:^NSDictionary *(NSDictionary *s, NSSize z){ return [BCLayerDesigner uncrop:s size:z]; }]; }
- (void)positionUndo:(id)sender {
    NSDictionary *p=_posUndo.lastObject; if(!p) return; [_posUndo removeLastObject];
    if(!_posRedo) _posRedo=[NSMutableArray array]; [_posRedo addObject:_input.position]; [_input applyPosition:p]; [self reload];
}
- (void)positionRedo:(id)sender {
    NSDictionary *p=_posRedo.lastObject; if(!p) return; [_posRedo removeLastObject];
    [_posUndo addObject:_input.position]; [_input applyPosition:p]; [self reload];
}
// El marco se aplica al momento, sin pulsar Aplicar.
- (void)borderLive:(id)sender {
    NSMutableDictionary *s=[[_input layerAtSlot:_layerSlot] mutableCopy];
    for(NSString *k in @[@"border",@"borderWidth",@"borderColor",@"radius"]) { id v=[self value:k]; if(!v) return; s[k]=v; }
    if(sender==_fields[@"borderWidth"] || sender==_fields[@"borderColor"]) s[@"border"]=@YES;
    if(![MREngine.shared configureLayer:_layerSlot onInput:_input settings:s]) return;
    for(NSString *k in @[@"border",@"borderWidth",@"borderColor",@"radius"]) _initial[k]=s[k];
    if([s[@"border"] boolValue] && [_fields[@"border"] isKindOfClass:NSSwitch.class]) ((NSSwitch *)_fields[@"border"]).state=NSControlStateValueOn;
}
- (AVCaptureDevice *)cameraDevice { NSString *uid=_input.settingsSnapshot[@"device"]; return uid.length?[AVCaptureDevice deviceWithUniqueID:uid]:nil; }
- (void)cameraFormatSection {
    NSDictionary *o=_input.settingsSnapshot; AVCaptureDevice *dev=[self cameraDevice];
    NSString *stored=[o[@"use_preset"] ?: @YES boolValue]?@"preset":@"manual", *mode=_camMode ?: stored;
    [self caption:BCTr(@"Formato de la cámara")];
    NSPopUpButton *m=[self menu:@"cam.mode" label:BCTr(@"Configuración") names:@[@"Manual · resolución, formato y fps",@"Preajuste automático"] values:@[@"manual",@"preset"] value:mode];
    _initial[@"cam.mode"]=stored; m.target=self; m.action=@selector(cameraModeChanged:);
    if(!dev){ [self note:BCTr(@"La cámara no está conectada. Conéctala para ver sus formatos.")]; return; }
    if([mode isEqual:@"preset"]) {
        NSArray *all=@[@[AVCaptureSessionPreset3840x2160,@"3840 × 2160"],@[AVCaptureSessionPreset1920x1080,@"1920 × 1080"],@[AVCaptureSessionPreset1280x720,@"1280 × 720"],
                       @[AVCaptureSessionPreset960x540,@"960 × 540"],@[AVCaptureSessionPreset640x480,@"640 × 480"],@[AVCaptureSessionPresetHigh,BCTr(@"Alta (la cámara decide)")],@[AVCaptureSessionPresetMedium,BCTr(@"Media")],@[AVCaptureSessionPresetLow,BCTr(@"Baja")]];
        NSMutableArray *names=[NSMutableArray array], *ids=[NSMutableArray array];
        for(NSArray *p in all) if([dev supportsAVCaptureSessionPreset:p[0]]) { [names addObject:p[1]]; [ids addObject:p[0]]; }
        NSString *cur=o[@"preset"] ?: AVCaptureSessionPresetHigh; if(![ids containsObject:cur]) cur=ids.firstObject;
        [self menu:@"cam.preset" label:BCTr(@"Preajuste") names:names values:ids value:cur]; _initial[@"cam.preset"]=o[@"preset"] ?: @"";
        [self note:BCTr(@"Con preajuste, macOS elige el formato y los fotogramas. Para fijar MJPEG, YUY2 o NV12 y los fps exactos, usa el modo Manual.")];
        return;
    }
    NSArray *formats=camFormats(dev); NSString *curKey=o[@"supported_format"];
    AVCaptureDeviceFormat *cur=nil; for(AVCaptureDeviceFormat *f in formats) if([f.obsPropertyListInternalRepresentation isEqual:curKey]) cur=f;
    NSMutableArray *sizes=[NSMutableArray array]; for(AVCaptureDeviceFormat *f in formats) if(![sizes containsObject:camSize(f)]) [sizes addObject:camSize(f)];
    NSString *size=cur?camSize(cur):([sizes containsObject:@"1920 × 1080"]?@"1920 × 1080":sizes.firstObject);
    NSPopUpButton *res=[self menu:@"cam.res" label:BCTr(@"Resolución") names:sizes values:sizes value:size]; res.target=self; res.action=@selector(cameraResolutionChanged:);
    _initial[@"cam.res"]=cur?camSize(cur):@"";
    NSPopUpButton *fmt=[self menu:@"cam.format" label:BCTr(@"Formato de vídeo") names:@[] values:@[] value:nil]; fmt.target=self; fmt.action=@selector(cameraPixelChanged:);
    _initial[@"cam.format"]=curKey ?: @"";
    [self menu:@"cam.fps" label:BCTr(@"Fotogramas por segundo") names:@[] values:@[] value:nil];
    _initial[@"cam.fps"]=o[@"frame_rate"] ?: @{};
    [self fillCameraFormats:curKey fps:o[@"frame_rate"]];
    [self note:BCTr(@"La lista muestra lo que macOS publica de esta cámara. Si la cámara envía MJPEG, macOS lo descomprime y lo ofrece como YUY2, UYVY o NV12, con los fps que admita cada resolución. Los cambios se aplican al pulsar Aplicar.")];
}
- (void)fillCameraFormats:(NSString *)key fps:(NSDictionary *)rate {
    NSPopUpButton *res=(NSPopUpButton *)_fields[@"cam.res"], *fmt=(NSPopUpButton *)_fields[@"cam.format"];
    [fmt removeAllItems];
    for(AVCaptureDeviceFormat *f in camFormats([self cameraDevice])) {
        if(![camSize(f) isEqual:res.titleOfSelectedItem]) continue;
        NSString *k=f.obsPropertyListInternalRepresentation;
        if([fmt.itemArray indexOfObjectPassingTest:^BOOL(NSMenuItem *i,NSUInteger n,BOOL *s){ return [i.representedObject isEqual:k]; }]!=NSNotFound) continue;
        NSMenuItem *item=[[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@   ·   %@",camPixel(f),camRanges(f)] action:nil keyEquivalent:@""];
        item.representedObject=k; [fmt.menu addItem:item];
    }
    NSInteger i=[fmt indexOfItemWithRepresentedObject:key]; [fmt selectItemAtIndex:MAX(0,i)];
    [self fillCameraRates:rate];
}
- (void)fillCameraRates:(NSDictionary *)rate {
    NSPopUpButton *fmt=(NSPopUpButton *)_fields[@"cam.format"], *fps=(NSPopUpButton *)_fields[@"cam.fps"];
    [fps removeAllItems]; AVCaptureDeviceFormat *format=nil;
    for(AVCaptureDeviceFormat *f in camFormats([self cameraDevice])) if([f.obsPropertyListInternalRepresentation isEqual:fmt.selectedItem.representedObject]) format=f;
    NSMutableArray *times=[NSMutableArray array];
    for(AVFrameRateRange *r in format.videoSupportedFrameRateRanges) {
        [times addObject:[NSValue valueWithCMTime:r.minFrameDuration]]; [times addObject:[NSValue valueWithCMTime:r.maxFrameDuration]];
        for(NSArray *n in @[@[@24000,@1001],@[@24,@1],@[@25,@1],@[@30000,@1001],@[@30,@1],@[@50,@1],@[@60000,@1001],@[@60,@1],@[@120,@1]]) {
            CMTime c=CMTimeMake([n[1] intValue],[n[0] intValue]);
            if(CMTimeCompare(c,r.minFrameDuration)>=0 && CMTimeCompare(c,r.maxFrameDuration)<=0) [times addObject:[NSValue valueWithCMTime:c]];
        }
    }
    [times sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b){ return CMTimeCompare(a.CMTimeValue,b.CMTimeValue); }];
    for(NSValue *v in times) {
        CMTime c=v.CMTimeValue; if(c.value<=0 || c.timescale<=0) continue;
        double hz=1.0/CMTimeGetSeconds(c); NSString *title=fabs(hz-round(hz))<.005?[NSString stringWithFormat:@"%.0f fps",hz]:[NSString stringWithFormat:@"%.2f fps",hz];
        if([fps itemWithTitle:title]) continue;
        [fps addItemWithTitle:title]; fps.lastItem.representedObject=@{@"numerator":@(c.timescale),@"denominator":@(c.value)};
    }
    NSInteger pick=-1; double want=rate[@"denominator"]?[rate[@"numerator"] doubleValue]/MAX(1,[rate[@"denominator"] doubleValue]):0;
    for(NSInteger i=0;i<fps.numberOfItems;i++){ NSDictionary *r=[fps itemAtIndex:i].representedObject; double hz=[r[@"numerator"] doubleValue]/[r[@"denominator"] doubleValue];
        if(want>0 ? fabs(hz-want)<.01 : (fabs(hz-30)<.01 || fabs(hz-29.97)<.01)) pick=i; }
    [fps selectItemAtIndex:pick>=0?pick:MAX(0,fps.numberOfItems-1)];
}
- (void)cameraModeChanged:(NSPopUpButton *)p { _camMode=p.selectedItem.representedObject; [self reload]; }
- (void)cameraResolutionChanged:(id)sender { [self fillCameraFormats:nil fps:[self value:@"cam.fps"]]; }
- (void)cameraPixelChanged:(id)sender { [self fillCameraRates:[self value:@"cam.fps"]]; }
- (void)buttonRow:(NSArray<NSArray *> *)items {
    CGFloat x=kLabelX-4;
    for(NSArray *b in items) {
        NSButton *btn=[NSButton buttonWithTitle:b[0] target:self action:NSSelectorFromString(b[1])]; [btn sizeToFit];
        btn.frame=NSMakeRect(x,_y,btn.frame.size.width+24,28); x+=btn.frame.size.width+6; [_form addSubview:btn];
    }
    _y+=35;
}
// Aplica una disposición de capa; si el recorte no cabe en la nueva entrada, la aplica sin recorte.
- (BOOL)setLayer:(NSInteger)slot settings:(NSDictionary *)d group:(NSMutableArray *)group {
    MREngine *e=MREngine.shared; NSDictionary *before=[_input layerAtSlot:slot];
    if(![e configureLayer:slot onInput:_input settings:d]) {
        NSMutableDictionary *m=[d mutableCopy]; for(NSString *k in @[@"left",@"top",@"right",@"bottom"]) m[k]=@0;
        if(![e configureLayer:slot onInput:_input settings:m]) return NO;
    }
    [group addObject:@{@"slot":@(slot),@"settings":before}]; return YES;
}
- (void)duplicateLayer:(id)sender {
    if(![self applyPage]) return;
    MREngine *e=MREngine.shared; NSDictionary *src=[_input layerAtSlot:_layerSlot];
    if(![src[@"input"] integerValue]) { _message.stringValue=BCTr(@"Elige primero una entrada para esta capa."); return; }
    NSInteger target=0; NSMutableSet *used=[NSMutableSet setWithObject:@(_input.number)];
    for(NSInteger n=1;n<=10;n++) { NSInteger used1=[[_input layerAtSlot:n][@"input"] integerValue]; if(used1) [used addObject:@(used1)]; }
    for(NSInteger n=1;n<10 && !target;n++) { NSInteger m=(_layerSlot-1+n)%10+1; if(![[_input layerAtSlot:m][@"input"] integerValue]) target=m; }
    if(!target) { _message.stringValue=BCTr(@"Las 10 capas están ocupadas."); return; }
    NSNumber *number=src[@"input"]; NSString *title=nil;
    for(MRInput *i in e.inputs) if(i.kind!=MRInputKindAudio && ![used containsObject:@(i.number)]) { number=@(i.number); title=i.title; break; }
    NSMutableDictionary *d=[src mutableCopy]; d[@"input"]=number; d[@"visible"]=@YES;
    double x=[src[@"x"] doubleValue], y=[src[@"y"] doubleValue], w=[src[@"width"] doubleValue], h=[src[@"height"] doubleValue], gap=20;
    if(x+2*w+gap<=1920) d[@"x"]=@(x+w+gap); else if(x-w-gap>=0) d[@"x"]=@(x-w-gap);
    else if(y+2*h+gap<=1080) d[@"y"]=@(y+h+gap); else d[@"y"]=@(MAX(0,y-h-gap));
    NSMutableArray *group=[NSMutableArray array];
    if(![self setLayer:target settings:d group:group]) { _message.stringValue=BCTr(@"No se pudo duplicar la capa."); return; }
    [self pushLayerUndo:group.firstObject]; _layerSlot=target; [self reload];
    _message.stringValue=title ? [NSString stringWithFormat:BCTr(@"Capa %ld creada con «%@». Cambia la entrada si hace falta."),(long)target,title]
                               : [NSString stringWithFormat:BCTr(@"Capa %ld creada con la misma entrada; elige otra arriba."),(long)target];
}
- (void)copyLayerStyle:(id)sender {
    if(![self applyPage]) return;
    NSDictionary *src=[_input layerAtSlot:_layerSlot];
    if(![src[@"input"] integerValue]) { _message.stringValue=BCTr(@"Elige primero una entrada para esta capa."); return; }
    NSMutableArray *group=[NSMutableArray array];
    for(NSInteger n=1;n<=10;n++) {
        NSDictionary *l=[_input layerAtSlot:n]; if(n==_layerSlot || ![l[@"input"] integerValue]) continue;
        NSMutableDictionary *d=[l mutableCopy];
        for(NSString *k in @[@"width",@"height",@"rotation",@"left",@"top",@"right",@"bottom",@"border",@"borderWidth",@"borderColor",@"radius"]) if(src[k]) d[k]=src[k];
        [self setLayer:n settings:d group:group];
    }
    if(!group.count) { _message.stringValue=BCTr(@"No hay otras capas con entrada."); return; }
    [self pushLayerUndo:@{@"group":group}]; [self reload];
    _message.stringValue=[NSString stringWithFormat:BCTr(@"Copiado a %lu capa(s). Deshacer lo revierte."),(unsigned long)group.count];
}
- (void)savePipPreset:(id)sender {
    if(![self applyPage]) return;
    NSMutableArray *slots=[NSMutableArray array];
    for(NSInteger n=1;n<=10;n++) { NSDictionary *l=[_input layerAtSlot:n]; if([l[@"input"] integerValue]) [slots addObject:@{@"slot":@(n),@"settings":l}]; }
    if(!slots.count) { _message.stringValue=BCTr(@"No hay capas que guardar."); return; }
    NSAlert *a=[NSAlert new]; a.messageText=BCTr(@"Guardar preset de PiP"); a.informativeText=[NSString stringWithFormat:BCTr(@"Guarda las %lu capas de esta entrada: posición, tamaño, giro, recorte, marco y esquinas."),(unsigned long)slots.count];
    [a addButtonWithTitle:BCTr(@"Guardar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    NSTextField *name=[NSTextField textFieldWithString:[NSString stringWithFormat:BCTr(@"%lu invitados"),(unsigned long)slots.count]]; name.frame=NSMakeRect(0,0,260,24); a.accessoryView=name;
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){
        NSString *n=[name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(r!=NSAlertFirstButtonReturn || !n.length) return;
        NSMutableDictionary *all=[MRReadOutputSettings(@"pip.presets") ?: @{} mutableCopy]; all[n]=slots;
        if(!MRWriteOutputSettings(@"pip.presets",all)) { self->_message.stringValue=BCTr(@"No se pudo guardar el preset."); return; }
        [self reload]; [(NSPopUpButton *)self->_fields[@"pipPreset"] selectItemWithTitle:n];
        self->_message.stringValue=[NSString stringWithFormat:BCTr(@"Preset «%@» guardado."),n];
    }];
    [a.window makeFirstResponder:name];
}
- (void)applyPipPreset:(id)sender {
    NSString *n=[self value:@"pipPreset"]; NSArray *slots=(MRReadOutputSettings(@"pip.presets") ?: @{})[n];
    if(!slots.count || ![self applyPage]) return;
    MREngine *e=MREngine.shared; NSMutableArray *group=[NSMutableArray array]; NSInteger skipped=0;
    for(NSDictionary *entry in slots) {
        NSInteger slot=[entry[@"slot"] integerValue]; NSMutableDictionary *d=[entry[@"settings"] mutableCopy];
        NSInteger current=[[_input layerAtSlot:slot][@"input"] integerValue], wanted=[d[@"input"] integerValue];
        BOOL exists=NO; for(MRInput *i in e.inputs) if(i.number==wanted && i!=_input) exists=YES;
        d[@"input"]=@(current ?: (exists ? wanted : 0));
        if(![d[@"input"] integerValue] || ![self setLayer:slot settings:d group:group]) skipped++;
    }
    if(group.count) [self pushLayerUndo:@{@"group":group}];
    [self reload]; [(NSPopUpButton *)_fields[@"pipPreset"] selectItemWithTitle:n];
    _message.stringValue=skipped ? [NSString stringWithFormat:BCTr(@"Preset aplicado; %ld capa(s) sin entrada disponible."),(long)skipped] : [NSString stringWithFormat:BCTr(@"Preset «%@» aplicado."),n];
}
- (void)deletePipPreset:(id)sender {
    NSString *n=[self value:@"pipPreset"]; if(!n.length) return;
    NSAlert *a=[NSAlert new]; a.messageText=[NSString stringWithFormat:BCTr(@"¿Borrar el preset «%@»?"),n]; a.informativeText=BCTr(@"Las capas actuales no cambian.");
    [a addButtonWithTitle:BCTr(@"Borrar")]; [a addButtonWithTitle:BCTr(@"Cancelar")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){
        if(r!=NSAlertFirstButtonReturn) return;
        NSMutableDictionary *all=[MRReadOutputSettings(@"pip.presets") ?: @{} mutableCopy]; [all removeObjectForKey:n];
        MRWriteOutputSettings(@"pip.presets",all); [self reload]; self->_message.stringValue=[NSString stringWithFormat:BCTr(@"Preset «%@» borrado."),n];
    }];
}
- (void)layerToolChanged:(NSSegmentedControl *)c { _layerTool=c.selectedSegment; [self reload]; }
- (void)designerChanged:(NSInteger)slot settings:(NSDictionary *)settings final:(BOOL)final {
    MREngine *e=MREngine.shared;
    if(!_layerDragBefore) _layerDragBefore=@{@"slot":@(slot),@"settings":[_input layerAtSlot:slot]};
    if(![e configureLayer:slot onInput:_input settings:settings]) { if(final){ _layerDragBefore=nil; [self reload]; } return; }
    if(slot==_layerSlot) for(NSString *k in @[@"x",@"y",@"width",@"height",@"rotation",@"left",@"top",@"right",@"bottom"])
        if(_fields[k] && settings[k]) { _fields[k].stringValue=[settings[k] description]; _initial[k]=settings[k]; }
    if(!final) return;
    [self pushLayerUndo:_layerDragBefore]; _layerDragBefore=nil;
    _layerSlot=slot; [self reload];
}
- (void)pushLayerUndo:(NSDictionary *)entry {
    if(!_layerUndo) _layerUndo=[NSMutableArray array];
    [_layerUndo addObject:entry]; if(_layerUndo.count>50) [_layerUndo removeObjectAtIndex:0];
    [_layerRedo removeAllObjects];
}
- (void)restoreLayer:(NSMutableArray *)from to:(NSMutableArray *)to {
    NSDictionary *entry=from.lastObject; if(!entry) return; [from removeLastObject];
    NSArray *items=entry[@"group"] ?: @[entry]; NSMutableArray *back=[NSMutableArray array];
    for(NSDictionary *it in items) {
        NSInteger slot=[it[@"slot"] integerValue];
        [back addObject:@{@"slot":@(slot),@"settings":[_input layerAtSlot:slot]}];
        [MREngine.shared configureLayer:slot onInput:_input settings:it[@"settings"]];
    }
    [to addObject:entry[@"group"] ? @{@"group":back} : back.firstObject];
    if(items.count) _layerSlot=[items.firstObject[@"slot"] integerValue]; [self reload];
}
- (void)undoLayer:(id)sender { if(!_layerRedo) _layerRedo=[NSMutableArray array]; [self restoreLayer:_layerUndo to:_layerRedo]; }
- (void)redoLayer:(id)sender { if(!_layerUndo) _layerUndo=[NSMutableArray array]; [self restoreLayer:_layerRedo to:_layerUndo]; }
- (void)applyLayerTransform:(NSDictionary *(^)(NSDictionary *s, NSSize size))transform {
    if(![self applyPage]) return;
    MREngine *e=MREngine.shared; NSDictionary *before=[_input layerAtSlot:_layerSlot];
    if(![before[@"input"] integerValue]) { _message.stringValue=BCTr(@"Elige primero una entrada para esta capa."); return; }
    NSDictionary *after=transform(before,[e layerSourceSize:_layerSlot onInput:_input]);
    if([e configureLayer:_layerSlot onInput:_input settings:after]) [self pushLayerUndo:@{@"slot":@(_layerSlot),@"settings":before}];
    [self reload];
}
- (void)rotateLayer90:(id)sender { [self applyLayerTransform:^NSDictionary *(NSDictionary *s, NSSize z){ return [BCLayerDesigner rotate:s by:90 size:z]; }]; }
- (void)uncropLayer:(id)sender { [self applyLayerTransform:^NSDictionary *(NSDictionary *s, NSSize z){ return [BCLayerDesigner uncrop:s size:z]; }]; }
- (void)fitLayer:(id)sender {
    NSDictionary *layout=@{@"input":[self value:@"input"],@"visible":[self value:@"visible"],@"x":@0,@"y":@0,
        @"width":@1920,@"height":@1080,@"rotation":@0,@"left":@0,@"top":@0,@"right":@0,@"bottom":@0};
    if([MREngine.shared configureLayer:_layerSlot onInput:_input settings:layout])[self reload];
}
- (void)swapLayer:(NSButton *)button {
    NSInteger next=_layerSlot+button.tag; if(next<1 || next>10 || ![self applyPage]) return;
    NSDictionary *a=[_input layerAtSlot:_layerSlot],*b=[_input layerAtSlot:next]; MREngine *e=MREngine.shared;
    [e configureLayer:_layerSlot onInput:_input settings:b]; [e configureLayer:next onInput:_input settings:a];
    _layerSlot=next; [self reload];
}
- (void)copyFrom:(id)sender {
    for(MRInput *i in MREngine.shared.inputs) if(i.number==[[self value:@"from"] integerValue]) {
        [MREngine.shared copyAppearance:i to:_input]; _message.stringValue=BCTr(@"Ajustes visuales copiados."); return;
    }
}
- (void)addFiles:(id)sender {
    NSOpenPanel *p=NSOpenPanel.openPanel; p.allowsMultipleSelection=YES;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result){
        if(result!=NSModalResponseOK) return;
        NSMutableArray *paths=[NSMutableArray array]; if(self->_listEditor.string.length) [paths addObject:self->_listEditor.string];
        for(NSURL *url in p.URLs) [paths addObject:url.path];
        self->_listEditor.string=[paths componentsJoinedByString:@"\n"];
    }];
}
- (void)layerChanged:(NSPopUpButton *)menu {
    NSInteger slot=[menu.selectedItem.representedObject integerValue];
    if(![self applyPage]) { [menu selectItemAtIndex:_layerSlot-1]; return; }
    _layerSlot=slot; [self reload];
}
- (void)effectChanged:(NSPopUpButton *)menu {
    NSString *next=menu.selectedItem.representedObject;
    if (![self applyPage]) { [menu selectItemAtIndex:[menu indexOfItemWithRepresentedObject:_effect]]; return; }
    _effect=next; [self reload];
}
- (obs_source_t *)filterParent {
    const char *id=obs_get_latest_input_type_id(_effect.UTF8String);
    return id && (obs_get_source_output_flags(id)&OBS_SOURCE_AUDIO) ? _input.audioSource : _input.source;
}
- (NSString *)filterName { return [@"BC " stringByAppendingString:_effect]; }
- (void)effectsPage {
    NSMutableArray *names=[NSMutableArray array],*ids=[NSMutableArray array];
    for(NSString *type in filterIDs()) {
        const char *id=obs_get_latest_input_type_id(type.UTF8String); if (!id) continue;
        if ((obs_get_source_output_flags(id)&OBS_SOURCE_AUDIO) && !_input.volmeter) continue;
        [ids addObject:type]; [names addObject:string(obs_source_get_display_name(id))];
    }
    if(!ids.count) return;
    if(![ids containsObject:_effect]) _effect=ids.firstObject;
    NSPopUpButton *effects=[self menu:@"effect" label:BCTr(@"Filtro") names:names values:ids value:_effect];
    effects.target=self; effects.action=@selector(effectChanged:);
    obs_source_t *f=obs_source_get_filter_by_name([self filterParent],self.filterName.UTF8String);
    [self check:@"enabled" label:BCTr(@"Activado") value:f && obs_source_enabled(f)];
    if(f) {
        [self action:BCTr(@"Adelantar filtro en la cadena") selector:@selector(moveFilter:) tag:OBS_ORDER_MOVE_UP];
        [self action:BCTr(@"Retrasar filtro en la cadena") selector:@selector(moveFilter:) tag:OBS_ORDER_MOVE_DOWN];
        [self sourceProperties:f]; obs_source_release(f); }
    else {
        const char *id=obs_get_latest_input_type_id(_effect.UTF8String);
        obs_properties_t *props=obs_get_source_properties(id); obs_data_t *s=obs_get_source_defaults(id);
        if (s && props) { obs_properties_apply_settings(props,s); [self properties:props data:s]; }
        obs_properties_destroy(props); obs_data_release(s);
    }
}
- (void)moveFilter:(NSButton *)button {
    if(![self applyPage]) return;
    obs_source_t *parent=[self filterParent], *f=obs_source_get_filter_by_name(parent,self.filterName.UTF8String);
    if(f) { obs_source_filter_set_order(parent,f,(enum obs_order_movement)button.tag); obs_source_release(f); }
}
- (void)sourceProperties:(obs_source_t *)source {
    obs_properties_t *p=obs_source_properties(source); obs_data_t *s=obs_source_get_settings(source);
    if(p) { obs_properties_apply_settings(p,s); [self properties:p data:s]; }
    obs_properties_destroy(p); obs_data_release(s);
}
- (void)choosePath:(NSButton *)button {
    NSOpenPanel *p=NSOpenPanel.openPanel; p.canChooseDirectories=button.tag==OBS_PATH_DIRECTORY; p.canChooseFiles=!p.canChooseDirectories;
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result){
        if(result==NSModalResponseOK) self->_fields[button.identifier].stringValue=p.URL.path;
    }];
}
- (void)properties:(obs_properties_t *)props data:(obs_data_t *)s {
    for(obs_property_t *p=obs_properties_first(props);p;obs_property_next(&p)) {
        if (!obs_property_visible(p)) continue;
        const char *name=obs_property_name(p); NSString *key=[@"p." stringByAppendingString:string(name)];
        NSString *label=string(obs_property_description(p));
        if([_page isEqual:@"Fuente"] && [_input.settingsSnapshot[@"mesaVideoCall"] boolValue]) {
            if([key isEqual:@"p.url"]) label=BCTr(@"Enlace de recepción del invitado");
            if([@[@"p.is_local_file",@"p.local_file",@"p.shutdown"] containsObject:key]) continue;
        }
        if(_input.kind==MRInputKindVideoFile && [_page isEqual:@"Fuente"] && [@[@"p.restart_on_activate",@"p.close_when_inactive",@"p.clear_on_media_end"] containsObject:key])continue;
        if ([key isEqual:@"p.reroute_audio"] || [key isEqual:@"p.restart_when_active"]) continue;
        if([_page isEqual:@"Fuente"] && ((_input.kind==MRInputKindCamera && [@[@"p.enable_audio",@"p.use_preset",@"p.preset",@"p.supported_format",@"p.frame_rate"] containsObject:key]) ||
           (_input.listFiles.count && ( [key isEqual:@"p.local_file"] || [key isEqual:@"p.looping"])))) continue;
        enum obs_property_type t=obs_property_get_type(p);
        if(t==OBS_PROPERTY_GROUP) {
            if(obs_property_group_type(p)==OBS_GROUP_CHECKABLE) [self check:key label:label value:obs_data_get_bool(s,name)];
            else [self caption:label];
            [self properties:obs_property_group_content(p) data:s]; continue;
        }
        if(t==OBS_PROPERTY_BOOL) [self check:key label:label value:obs_data_get_bool(s,name)];
        else if(t==OBS_PROPERTY_INT) [self number:key label:label value:@(obs_data_get_int(s,name)) min:obs_property_int_min(p) max:obs_property_int_max(p)];
        else if(t==OBS_PROPERTY_FLOAT) [self number:key label:label value:@(obs_data_get_double(s,name)) min:obs_property_float_min(p) max:obs_property_float_max(p)];
        else if(t==OBS_PROPERTY_TEXT || t==OBS_PROPERTY_PATH) {
            NSString *v=string(obs_data_get_string(s,name));
            if ([key isEqual:@"p.local_file"] && [_page isEqual:@"Fuente"] && _input.kind==MRInputKindVideoFile)
                v=_input.settingsSnapshot[@"local_file"] ?: v;
            if(t==OBS_PROPERTY_TEXT && obs_property_text_type(p)==OBS_TEXT_INFO) continue;
            if(t==OBS_PROPERTY_TEXT && obs_property_text_type(p)==OBS_TEXT_PASSWORD) {
                NSSecureTextField *field=[NSSecureTextField new]; field.stringValue=v;
                [self row:field key:key label:label value:v];
            } else [self text:key label:label value:v];
            if(t==OBS_PROPERTY_PATH) {
                _fields[key].frame=NSMakeRect(kCtlX,_y-33,kCtlW-45,25);
                NSButton *b=[NSButton buttonWithTitle:@"…" target:self action:@selector(choosePath:)];
                b.identifier=key; b.tag=obs_property_path_type(p); b.frame=NSMakeRect(kCtlX+kCtlW-40,_y-34,40,26);
                [_form addSubview:b];
            }
        } else if(t==OBS_PROPERTY_COLOR || t==OBS_PROPERTY_COLOR_ALPHA) {
            uint32_t v=(uint32_t)obs_data_get_int(s,name); if(t==OBS_PROPERTY_COLOR) v|=0xff000000;
            NSColorWell *well=[BCColorWell new]; well.color=[NSColor colorWithSRGBRed:(v&255)/255.0 green:((v>>8)&255)/255.0 blue:((v>>16)&255)/255.0 alpha:(v>>24)/255.0];
            [self row:well key:key label:label value:@(v)];
        } else if(t==OBS_PROPERTY_LIST) {
            NSMutableArray *names=[NSMutableArray array],*values=[NSMutableArray array];
            enum obs_combo_format fmt=obs_property_list_format(p);
            id current=fmt==OBS_COMBO_FORMAT_STRING ? string(obs_data_get_string(s,name)) :
                       fmt==OBS_COMBO_FORMAT_FLOAT ? @(obs_data_get_double(s,name)) :
                       fmt==OBS_COMBO_FORMAT_BOOL ? @(obs_data_get_bool(s,name)) : @(obs_data_get_int(s,name));
            if(obs_property_list_type(p)==OBS_COMBO_TYPE_EDITABLE && fmt==OBS_COMBO_FORMAT_STRING) { [self text:key label:label value:current]; continue; }
            for(size_t i=0;i<obs_property_list_item_count(p);i++) {
                if(obs_property_list_item_disabled(p,i)) continue;
                [names addObject:string(obs_property_list_item_name(p,i))];
                id val=fmt==OBS_COMBO_FORMAT_STRING ? string(obs_property_list_item_string(p,i)) :
                       fmt==OBS_COMBO_FORMAT_FLOAT ? @(obs_property_list_item_float(p,i)) :
                       fmt==OBS_COMBO_FORMAT_BOOL ? @(obs_property_list_item_bool(p,i)) : @(obs_property_list_item_int(p,i));
                [values addObject:val];
            }
            [self menu:key label:label names:names values:values value:current];
        } else if(t==OBS_PROPERTY_FRAME_RATE) {
            NSMutableArray *names=[NSMutableArray array], *values=[NSMutableArray array];
            for(size_t n=0;n<obs_property_frame_rate_options_count(p);n++) {
                [names addObject:string(obs_property_frame_rate_option_description(p,n))];
                [values addObject:@{@"option":string(obs_property_frame_rate_option_name(p,n))}];
            }
            for(size_t n=0;n<obs_property_frame_rate_fps_ranges_count(p);n++) {
                struct media_frames_per_second lo=obs_property_frame_rate_fps_range_min(p,n),hi=obs_property_frame_rate_fps_range_max(p,n);
                if(!lo.denominator || !hi.denominator) continue;
                struct media_frames_per_second candidates[]={lo,{24000,1001},{24,1},{25,1},{30000,1001},{30,1},{50,1},{60000,1001},{60,1},{120,1},hi};
                for(size_t j=0;j<sizeof(candidates)/sizeof(candidates[0]);j++) {
                    struct media_frames_per_second r=candidates[j]; double rate=(double)r.numerator/r.denominator;
                    NSDictionary *v=@{@"numerator":@(r.numerator),@"denominator":@(r.denominator)};
                    if(rate<(double)lo.numerator/lo.denominator || rate>(double)hi.numerator/hi.denominator || [values containsObject:v]) continue;
                    [names addObject:[NSString stringWithFormat:@"%.3g fps (%u/%u)",rate,r.numerator,r.denominator]]; [values addObject:v];
                }
            }
            obs_data_t *actual=obs_data_get_obj(s,name); NSString *option=string(obs_data_get_string(actual,"option"));
            NSDictionary *current=option.length?@{@"option":option}:@{@"numerator":@(obs_data_get_int(actual,"numerator")),@"denominator":@(obs_data_get_int(actual,"denominator"))};
            obs_data_release(actual); [self menu:key label:label names:names values:values value:current];
        } else if(t==OBS_PROPERTY_FONT) {
            obs_data_t *font=obs_data_get_obj(s,name);
            [self text:[key stringByAppendingString:@".face"] label:BCTr(@"Tipografía") value:string(obs_data_get_string(font,"face"))];
            [self number:[key stringByAppendingString:@".size"] label:BCTr(@"Tamaño de letra") value:@(MAX(1,obs_data_get_int(font,"size"))) min:1 max:4096];
            obs_data_release(font);
        }
        _fields[key].enabled=obs_property_enabled(p);
    }
}
static bool monitorDevice(void *data,const char *name,const char *id) {
    [(__bridge NSMutableArray *)data addObject:@[string(name),string(id)]]; return true;
}
- (void)chooseInterfaceLanguage:(NSButton *)sender {
    NSMenuItem *root = BCLanguageMenu();
    [root.submenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSHeight(sender.bounds)) inView:sender];
}
- (void)generalPage {
    MREngine *e=MREngine.shared; NSDictionary *s=MREngine.generalSettings;
    if ([_page isEqual:@"Producción"]) {
        [self action:BCTr(@"Idioma / Language…") selector:@selector(chooseInterfaceLanguage:) tag:0];
        [self menu:@"height" label:BCTr(@"Formato de salida") names:@[@"HD · 1280 × 720",@"Full HD · 1920 × 1080",@"4K UHD · 3840 × 2160"] values:@[@720,@1080,@2160] value:s[@"height"]];
        NSArray *rates=@[@"23,98",@"24",@"25",@"29,97",@"30",@"50",@"59,94",@"60"];
        [self menu:@"fps" label:BCTr(@"Fotogramas por segundo") names:rates values:rates value:s[@"fps"]];
        NSArray *filters=@[@"Bilineal",@"Bicúbico",@"Lanczos",@"Área"];
        [self menu:@"scaling" label:BCTr(@"Filtro de reescalado") names:filters values:filters value:s[@"scaling"]];
        [self menu:@"videoRange" label:BCTr(@"Rango de vídeo Rec. 709") names:@[@"Limitado · 16–235",@"Completo · 0–255"] values:@[@"Limitado",@"Completo"] value:s[@"videoRange"]];
        [self caption:BCTr(@"Al cambiar la salida de vídeo, la mesa se reinicia para aplicarla (te lo pregunta antes y guarda la sesión).")];
        [self caption:BCTr(@"4K UHD: el Programa, las capas, los sets y las ISO se realizan a 3840 × 2160 (las posiciones se siguen indicando en 1920 × 1080). Los streams se escalan a su resolución. Pide más GPU y disco: vigila la barra de rendimiento.")];
        [self caption:BCTr(@"Transiciones de vídeo")];
        [self check:@"pauseAfterTransition" label:BCTr(@"Pausa tras la transición") value:[s[@"pauseAfterTransition"] boolValue]];
        [self menu:@"tileSize" label:BCTr(@"Miniaturas de entradas") names:@[@"Pequeñas",@"Medianas",@"Grandes"] values:@[@148,@196,@244] value:s[@"tileSize"]];
        [self menu:@"monitorSize" label:BCTr(@"Altura de los monitores") names:@[@"Compactos",(BCUsesEnglish()?@"Medium":@"Medios"),@"Grandes"] values:@[@42,@52,@62] value:s[@"monitorSize"]];
        for(NSString *key in @[@"previewColor",@"programColor"]) {
            uint32_t v=[s[key] unsignedIntValue]; NSColorWell *well=[BCColorWell new];
            well.color=[NSColor colorWithSRGBRed:(v&255)/255.0 green:((v>>8)&255)/255.0 blue:((v>>16)&255)/255.0 alpha:1];
            [self row:well key:key label:[key isEqual:@"previewColor"]?BCTr(@"Cabecera de Preview"):BCTr(@"Cabecera de Programa") value:@(v)];
        }
    } else if([_page isEqual:@"Rendimiento"]) {
        [self check:@"decoder" label:BCTr(@"Decodificar con hardware") value:[s[@"decoder"] boolValue]];
        [self menu:@"uiHz" label:BCTr(@"Refresco de indicadores") names:@[@"10 Hz",@"15 Hz",@"30 Hz"] values:@[@10,@15,@30] value:s[@"uiHz"]];
        [self menu:@"autosave" label:BCTr(@"Autoguardado del preset") names:@[@"5 segundos",@"15 segundos",@"30 segundos",@"1 minuto",@"2 minutos"] values:@[@5,@15,@30,@60,@120] value:s[@"autosave"]];
        [self menu:@"audioTiming" label:BCTr(@"Búfer de la mezcla") names:@[@"Fijo",@"Adaptativo"] values:@[@"Fijo",@"Adaptativo"] value:s[@"audioTiming"]];
        [self menu:@"audioBuffer" label:BCTr(@"Duración máxima") names:@[@"Predeterminada",@"50 ms",@"100 ms",@"250 ms",@"500 ms",@"1.000 ms"] values:@[@0,@50,@100,@250,@500,@1000] value:s[@"audioBuffer"]];
        [self caption:BCTr(@"El búfer fijo predeterminado solicita 100 ms. El intervalo de autoguardado se aplica al momento. El refresco y el búfer cambian al volver a abrir. El decodificador se usa en los archivos nuevos.")];
    } else if([_page isEqual:@"Salidas de audio"]) {
        [self action:BCTr(@"Abrir gestor de buses y canales…") selector:@selector(matrixButton:) tag:0];
        NSArray *devices=BCBusOutputs.devices;
        NSUInteger maxChannels=2; for(NSDictionary *d in devices) maxChannels=MAX(maxChannels,[d[@"channels"] unsignedIntegerValue]);
        NSMutableArray *pairNames=[NSMutableArray array],*pairs=[NSMutableArray array];
        for(NSUInteger k=0;k<MIN(16,maxChannels/2);k++){[pairNames addObject:[NSString stringWithFormat:BCTr(@"Canales %lu + %lu"),(unsigned long)k*2+1,(unsigned long)k*2+2]];[pairs addObject:@(k)];}
        [self caption:BCTr(@"Auriculares")];
        NSMutableArray *hpNames=[@[BCTr(@"Salida predeterminada del Mac")] mutableCopy],*hpIds=[@[@"default"] mutableCopy];
        for(NSDictionary *d in devices){[hpNames addObject:d[@"name"]];[hpIds addObject:d[@"uid"]];}
        NSString *hp=s[@"monitorDevice"] ?: @"default";
        if(![hpIds containsObject:hp]){[hpIds addObject:hp];[hpNames addObject:[NSString stringWithFormat:BCTr(@"%@ (desconectado)"),s[@"monitorName"] ?: hp]];}
        [self menu:@"monitorDevice" label:BCTr(@"Dispositivo de auriculares") names:hpNames values:hpIds value:hp];
        float hv=MREngine.shared.headphonesVolume;
        [self number:@"headphonesDb" label:BCTr(@"Volumen de auriculares (dB)") value:@(hv>0?round(20*log10(hv)*10)/10:-96) min:-96 max:3];
        NSDictionary *outs=[s[@"busOutputs"] isKindOfClass:NSDictionary.class]?s[@"busOutputs"]:@{};
        for(NSUInteger bus=0;bus<BCBusCount;bus++) {
            NSString *b=BCBusOutputs.busNames[bus]; NSDictionary *o=outs[b] ?: @{};
            [self caption:bus?[@"Bus " stringByAppendingString:b]:@"Master"];
            NSMutableArray *names=[@[BCTr(@"Sin salida física")] mutableCopy],*ids=[@[@""] mutableCopy];
            for(NSDictionary *d in devices){[names addObject:[NSString stringWithFormat:BCTr(@"%@ · %@ canales"),d[@"name"],d[@"channels"]]];[ids addObject:d[@"uid"]];}
            NSString *uid=o[@"uid"] ?: @"";
            if(uid.length && ![ids containsObject:uid]){[ids addObject:uid];[names addObject:[NSString stringWithFormat:BCTr(@"%@ (desconectado)"),o[@"name"] ?: uid]];}
            [self menu:[@"out." stringByAppendingString:b] label:BCTr(@"Dispositivo") names:names values:ids value:uid];
            [self menu:[@"pair." stringByAppendingString:b] label:BCTr(@"Canales de salida") names:pairNames values:pairs value:o[@"pair"] ?: @0];
            [self number:[@"db." stringByAppendingString:b] label:BCTr(@"Nivel de salida (dB)") value:o[@"db"] ?: @0 min:-60 max:12];
            NSString *state=[BCBusOutputs.shared errorForBus:bus] ?: [BCBusOutputs.shared deviceNameForBus:bus];
            if(state) [self note:[BCTr(@"Estado: ") stringByAppendingString:state]];
        }
        [self caption:BCTr(@"Buses para entradas nuevas")];
        uint32_t def=[s[@"defaultBuses"] unsignedIntValue];
        for(NSUInteger bus=0;bus<BCBusCount;bus++)
            [self check:[@"def." stringByAppendingString:BCBusOutputs.busLetters[bus]] label:bus?[@"Bus " stringByAppendingString:BCBusOutputs.busNames[bus]]:@"Master" value:(def>>bus)&1];
        [self check:@"defaultHeadphones" label:BCTr(@"Auriculares") value:[s[@"defaultHeadphones"] boolValue]];
        [self note:BCTr(@"El nivel de salida solo cambia lo que suena por el dispositivo. Programa, emisión e ISO graban el bus sin ese ajuste. La mezcla es estéreo a 48 kHz.")];
    } else if ([_page isEqual:@"MultiCorder"]) {
        [self action:BCTr(@"Programa · bitrate, perfil y duración de los bloques…") selector:@selector(openOutputButton:) tag:3];
        [self note:BCTr(@"El MP4 de Programa usa el bitrate y el perfil de REC. Cada orientación crea un archivo. El vertical usa la fuente original sin las capas de la mesa. Las estimaciones incluyen AAC y se suman por archivo.")];
        NSArray *pgm=[MREngine.fileFormats arrayByAddingObject:@"Desactivado"];
        [self menu:@"pgmFormat" label:BCTr(@"Programa · formato") names:pgm values:pgm value:s[@"pgmFormat"]];
        for(NSString *bus in BCBusOutputs.busNames) {
            NSString *key=[@"wave" stringByAppendingString:bus];
            [self check:key label:[NSString stringWithFormat:BCTr(@"WAV separado · %@"),bus] value:[s[key] boolValue]];
        }
        for(MRInput *i in e.inputs) {
            NSString *n=[NSString stringWithFormat:@"%ld",(long)i.number];
            [self caption:[NSString stringWithFormat:@"%@ · %@",n,i.title]];
            [self check:[@"arm" stringByAppendingString:n] label:BCTr(@"Grabar ISO") value:[e.multicorderInputs containsObject:@(i.number)]];
            [self menu:[@"fmt" stringByAppendingString:n] label:BCTr(@"Formato de archivo") names:MREngine.isoFormats values:MREngine.isoFormats value:i.isoFormat];
            [self isoFields:i];
        }
    } else if([_page isEqual:@"Salidas"]) {
        NSArray *modes=@[@"Programa",@"Preview",@"Multiview 4",@"Multiview 9"];
        [self menu:@"external" label:BCTr(@"Fuente del monitor EXT") names:modes values:modes value:s[@"external"]];
        for(int i=0;i<4;i++) [self action:i==3?BCTr(@"Grabación de programa · carpeta, formato y calidad"):[NSString stringWithFormat:BCTr(@"Configurar STREAM %d"),i+1] selector:@selector(openOutputButton:) tag:i];
    } else if([_page isEqual:@"Overlays"]) {
        [self menu:@"overlayCount" label:BCTr(@"Canales visibles") names:@[BCTr(@"Compacto · 4"),BCTr(@"Completo · 8")] values:@[@4,@8] value:s[@"overlayCount"]];
        [self check:@"followOverlays" label:BCTr(@"Transferir con CUT y FADE") value:[s[@"followOverlays"] boolValue]];
        [self note:BCTr(@"Clic derecho para preparar o retirar en Previo. El clic izquierdo controla Programa. La transferencia solo afecta a los canales preparados. Si usas los canales 5 a 8 se muestran todos.")];
        NSArray *effects=@[@"Cut",@"Fade",@"Swipe",@"Slide"];
        for(NSInteger i=1;i<=8;i++) {
            NSString *key=[NSString stringWithFormat:@"overlay%ld",(long)i]; NSDictionary *o=s[key];
            [self menu:[key stringByAppendingString:@"Effect"] label:[NSString stringWithFormat:BCTr(@"Overlay %ld · efecto"),(long)i] names:effects values:effects value:o[@"effect"] ?: @"Fade"];
            [self number:[key stringByAppendingString:@"Ms"] label:BCTr(@"Duración (ms)") value:o[@"duration"] ?: @300 min:1 max:10000];
        }
    } else if([_page isEqual:@"Grabación"]) {
        [self caption:BCTr(@"Graba la salida de Programa con la mezcla Master.")];
        [self action:BCTr(@"Configurar carpeta, formato y secuencia…") selector:@selector(openOutputButton:) tag:3];
    } else if([_page isEqual:@"Control remoto web"]) {
        [self check:@"webEnabled" label:BCTr(@"Activar servidor web") value:[s[@"webEnabled"] boolValue]];
        NSArray *devices=BCWebRemote.interfaces;NSMutableArray *names=[[devices valueForKey:@"name"] mutableCopy],*ids=[[devices valueForKey:@"id"] mutableCopy];
        if(![ids containsObject:s[@"webInterface"]]){[ids addObject:s[@"webInterface"]];[names addObject:BCTr(@"Interfaz desconectada")];}
        [self menu:@"webInterface" label:BCTr(@"Escuchar en") names:names values:ids value:s[@"webInterface"]];
        [self number:@"webPort" label:BCTr(@"Puerto TCP") value:s[@"webPort"] min:1024 max:65535];
        [self check:@"webRecording" label:BCTr(@"Permitir REC y MultiCorder") value:[s[@"webRecording"] boolValue]];
        [self caption:BCTr(@"Para usar un móvil, elige la red local del Mac, pulsa Aplicar y abre el enlace desde la misma red de confianza.")];
        _webStatus=[NSTextField labelWithString:@""];_webStatus.frame=NSMakeRect(kLabelX,_y,kFormW-70,23);[_form addSubview:_webStatus];_y+=29;
        [self refreshWeb:nil];
        [self action:BCTr(@"Copiar enlace de acceso") selector:@selector(webCopy:) tag:0];
        [self action:BCTr(@"Renovar enlace e invalidar el anterior") selector:@selector(webRotate:) tag:0];
        [self action:BCTr(@"Reintentar conexión") selector:@selector(webRetry:) tag:0];
    } else if([_page isEqual:@"Control MIDI"]) {
        [self check:@"midiEnabled" label:BCTr(@"Activar control y tally MIDI") value:[s[@"midiEnabled"] boolValue]];
        [self number:@"midiChannel" label:BCTr(@"Canal MIDI") value:s[@"midiChannel"] min:1 max:16];
        NSMutableArray *names=[@[BCTr(@"Sólo puerto virtual")] mutableCopy],*ids=[@[@0] mutableCopy];
        for(NSDictionary *d in BCControlSurface.sources) { [names addObject:d[@"name"]]; [ids addObject:d[@"id"]]; }
        if(![ids containsObject:s[@"midiDevice"]]) { [names addObject:BCTr(@"Dispositivo desconectado")]; [ids addObject:s[@"midiDevice"]]; }
        [self menu:@"midiDevice" label:BCTr(@"Dispositivo de entrada") names:names values:ids value:s[@"midiDevice"]];
        [self caption:BCTr(@"El puerto Control recibe notas. Tally devuelve velocidad 127 al activar y 0 al desactivar REC, MultiCorder, FTB y overlays.")];
        for(NSString *action in BCControlSurface.actions) [self number:[@"note." stringByAppendingString:action] label:BCActionTitle(action) value:s[@"midiNotes"][action] ?: @-1 min:-1 max:127];
    } else if([_page isEqual:@"Alertas"]) {
        [self menu:@"diskAlert" label:BCTr(@"Aviso de espacio disponible") names:@[@"Desactivado",@"1 GB",@"5 GB",@"10 GB",@"25 GB"] values:@[@0,@1,@5,@10,@25] value:s[@"diskAlert"]];
        [self check:@"renderAlert" label:BCTr(@"Avisar si el render tarda un fotograma") value:[s[@"renderAlert"] boolValue]];
        [self caption:BCTr(@"Los avisos aparecen en la barra inferior de la mesa.")];
    } else if([_page isEqual:@"Perfil portable"]) {
        [self caption:BCTr(@"Configuración de producción, MultiCorder, overlays, avisos, atajos y formatos de REC y STREAM.")];
        [self action:BCTr(@"Exportar perfil…") selector:@selector(exportProfile:) tag:0];
        [self action:BCTr(@"Importar perfil…") selector:@selector(importProfile:) tag:0];
        [self action:BCTr(@"Restablecer ajustes de producción…") selector:@selector(defaultProfile:) tag:0];
        [self caption:BCTr(@"La carpeta de grabación, el dispositivo de escucha y las credenciales se eligen en cada Mac. Las entradas y sus ajustes se guardan en el preset.")];
    } else {
        NSDictionary *keys=s[@"shortcuts"] ?: @{};
        [self caption:BCTr(@"Pulsa Asignar junto a una acción y después la tecla que quieres usar.")];
        [self caption:BCTr(@"Escribe una tecla o combinación (p. ej. shift+r, alt+1, F5). Borra el campo para liberar la tecla.")];
        [self action:BCTr(@"Recuperar los atajos predeterminados") selector:@selector(defaultKeys:) tag:0];
        for(NSString *action in BCKeyboardActions()) {
            [self text:action label:BCActionTitle(action) value:BCShortcutLabel(keys[action] ?: @"")];
            NSControl *field=_fields[action];NSRect rect=field.frame;rect.size.width=kCtlW-132;field.frame=rect;
            NSButton *capture=[NSButton buttonWithTitle:BCTr(@"Asignar tecla…") target:self action:@selector(captureKey:)];
            capture.identifier=action;capture.frame=NSMakeRect(kCtlX+kCtlW-124,rect.origin.y-1,124,27);[_form addSubview:capture];
        }

    }
}
- (BOOL)applyPage {
    MREngine *e=MREngine.shared;
    NSMutableDictionary *changes=[NSMutableDictionary dictionary];
    for(NSString *key in _fields) {
        if(!_fields[key].enabled || [@[@"effect",@"slot",@"from",@"pipPreset"] containsObject:key]) continue;
        if(_ranges[key] && [_fields[key].stringValue isEqual:[_initial[key] description]]) continue;
        id value=[self value:key];
        if(!value) { _message.stringValue=[NSString stringWithFormat:BCTr(@"Revisa el valor de %@."),key]; return NO; }
        if(![value isEqual:_initial[key]]) changes[key]=value;
    }
    if(_listEditor) {
        NSMutableArray *paths=[NSMutableArray array];
        for(NSString *line in [_listEditor.string componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
            if(line.length) [paths addObject:line];
        if(![paths isEqual:_input.listFiles]) {
            if(!paths.count) { _message.stringValue=BCTr(@"Incluye al menos un archivo."); return NO; }
            for(NSString *path in paths) if(![NSFileManager.defaultManager isReadableFileAtPath:path]) { _message.stringValue=BCTr(@"La lista contiene un archivo inaccesible."); return NO; }
            changes[@"files"]=paths;
        }
    }
    if(_pendingCrops.count)changes[@"portraitCrop"]=@YES;
    if(!changes.count) return YES;
    if((_input && ![e.inputs containsObject:_input]) || (([_page isEqual:@"MultiCorder"] || [_page isEqual:@"Grabación"]) && e.multicorderActive)) {
        _message.stringValue=BCTr(@"La selección de grabación se cambia entre tomas."); return NO;
    }
    if(_input) {
        if ([_page isEqual:@"Recorte"]) {
            int64_t a=llround([[self value:@"clipIn"] doubleValue]*1000),b=llround([[self value:@"clipOut"] doubleValue]*1000);
            if(b && b<=a){_message.stringValue=BCTr(@"La salida debe ser posterior a la entrada.");return NO;}
            if (_rangeBusy) return NO;
            _rangeBusy=YES;_message.stringValue=BCTr(@"Preparando el tramo…");
            [e setRangeFor:_input start:a end:b completion:^(NSString *error){
                self->_rangeBusy=NO;
                if(error){self->_message.stringValue=error;}
                else if(self->_acceptRange){[self.window close];}
                else {if(self->_nextPage) self->_page=self->_nextPage;[self reload];self->_message.stringValue=BCTr(@"Puntos aplicados.");}
                self->_acceptRange=NO;self->_nextPage=nil;
            }];
            return NO;
        } else if ([_page isEqual:@"Fuente"] || [_page isEqual:@"Color y efectos"]) {
            NSString *title=changes[@"title"];
            if(title && ![title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) { _message.stringValue=BCTr(@"Introduce un nombre."); return NO; }
            if(changes[@"p.url"] && [_input.settingsSnapshot[@"mesaVideoCall"] boolValue]) {
                NSString *receiver=MRGuestReceiverFromInvite(changes[@"p.url"]) ?: changes[@"p.url"];
                if(!MRIsGuestReceiverURL(receiver)) { _message.stringValue=BCTr(@"Pega el enlace del invitado (push) o el de recepción (view)."); return NO; }
                changes[@"p.url"]=receiver;
            }
            if(changes[@"cameraAudio"] && ![e setCameraAudio:changes[@"cameraAudio"] input:_input]) {
                _message.stringValue=BCTr(@"El audio de cámara requiere un dispositivo disponible y MultiCorder detenido."); return NO;
            }
            if(changes[@"files"] || changes[@"repeat"]) [e changeList:changes[@"files"] ?: _input.listFiles repeat:[[self value:@"repeat"] boolValue] input:_input];
            if (changes[@"pauseAfterTransition"]) {
                NSNumber *value = changes[@"pauseAfterTransition"];
                _input.pauseOverride = value.intValue < 0 ? nil : value;
            }
            if (title) _input.title=title;
            if(changes[@"group"]) _input.groupName=[changes[@"group"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            NSMutableDictionary *values=[NSMutableDictionary dictionary];
            for(NSString *key in @[@"bcPlayOnTake",@"bcRestartOnTake"]) if(changes[key]) values[key]=changes[key];
            if(changes[@"holdFinal"]) values[@"clear_on_media_end"]=@(![changes[@"holdFinal"] boolValue]);
            for(NSString *k in changes) if([k hasPrefix:@"p."]) {
                NSString *name=[k substringFromIndex:2];
                if([name hasSuffix:@".face"] || [name hasSuffix:@".size"]) {
                    NSString *fontKey=name.stringByDeletingPathExtension;
                    obs_data_t *sourceData=obs_source_get_settings(_input.source);
                    obs_data_t *fontData=obs_data_get_obj(sourceData,fontKey.UTF8String);
                    const char *encoded=fontData?obs_data_get_json(fontData):NULL;
                    NSDictionary *prev=encoded?[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:encoded length:strlen(encoded)] options:0 error:nil]:nil;
                    obs_data_release(fontData); obs_data_release(sourceData);
                    NSMutableDictionary *font=[prev mutableCopy] ?: [NSMutableDictionary dictionary];
                    font[@"face"]=[self value:[NSString stringWithFormat:@"p.%@.face",fontKey]];
                    font[@"size"]=[self value:[NSString stringWithFormat:@"p.%@.size",fontKey]];
                    values[fontKey]=font;
                } else values[name]=changes[k];
            }
            if([_page isEqual:@"Fuente"] && _input.kind==MRInputKindCamera && _fields[@"cam.mode"] &&
               (changes[@"cam.mode"] || changes[@"cam.preset"] || changes[@"cam.res"] || changes[@"cam.format"] || changes[@"cam.fps"])) {
                if([[self value:@"cam.mode"] isEqual:@"preset"]) { values[@"use_preset"]=@YES; NSString *p=[self value:@"cam.preset"]; if(p.length) values[@"preset"]=p; }
                else {
                    NSString *f=[self value:@"cam.format"]; NSDictionary *r=[self value:@"cam.fps"];
                    if(!f.length || ![r isKindOfClass:NSDictionary.class] || !r[@"numerator"]) { _message.stringValue=BCTr(@"Elige formato y fotogramas de la cámara."); return NO; }
                    values[@"use_preset"]=@NO; values[@"supported_format"]=f; values[@"frame_rate"]=r;
                }
                _camMode=nil;
            }
            if([_page isEqual:@"Fuente"]) {
                if(values.count) [e updateInput:_input settings:values];
                if(values[@"bcGraphic"] || values[@"csv"] || values[@"csvHeader"]) // cambian los botones de la miniatura
                    [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
            } else {
                obs_source_t *parent=[self filterParent];
                obs_source_t *f=obs_source_get_filter_by_name(parent,self.filterName.UTF8String);
                obs_data_t *settings=obs_data_create_from_json([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:values options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
                if(!f) {
                    const char *id=obs_get_latest_input_type_id(_effect.UTF8String);
                    f=obs_source_create_private(id,self.filterName.UTF8String,settings);
                    if(f) obs_source_filter_add(parent,f);
                } else if(values.count) obs_source_update(f,settings);
                obs_data_release(settings);
                if(!f) { _message.stringValue=BCTr(@"El motor no pudo cargar el filtro."); return NO; }
                obs_source_set_enabled(f,[[self value:@"enabled"] boolValue]); obs_source_release(f);
            }
        } else if([_page isEqual:@"Composición"]) {
            NSDictionary *info=BCCompositionInfo(_input), *t=BCCompositionTemplate(info[@"template"]);
            NSMutableDictionary *slots=[NSMutableDictionary dictionary]; NSMutableArray *chroma=[NSMutableArray array];
            for(NSString *L in [BCCompositionLetters() subarrayWithRange:NSMakeRange(0,[t[@"slots"] unsignedIntegerValue])]) {
                NSInteger num=BCCompositionResolveSlot([[self value:[@"comp.slot." stringByAppendingString:L]] integerValue]); if(num) slots[L]=@(num);
                if([[self value:[@"comp.chroma." stringByAppendingString:L]] boolValue]) [chroma addObject:L];
            }
            NSMutableDictionary *ch=[@{@"slots":slots,@"chroma":chroma} mutableCopy];
            for(NSArray *k in @[@[@"comp.style",@"style"],@[@"comp.bgColor",@"bgColor"],@[@"comp.bgColor2",@"bgColor2"],@[@"comp.bgImage",@"bgImage"],
                                @[@"comp.cards",@"cards"],@[@"comp.radius",@"radius"],@[@"comp.rounded",@"rounded"],@[@"comp.borderWidth",@"borderWidth"]]) { id v=[self value:k[0]]; if(v) ch[k[1]]=v; }
            if(changes[@"comp.borderColor"]) ch[@"borderColor"]=changes[@"comp.borderColor"];
            if([ch[@"style"] isEqual:@"Imagen"] && ![NSFileManager.defaultManager isReadableFileAtPath:ch[@"bgImage"] ?: @""]) { _message.stringValue=BCTr(@"Elige una imagen de fondo que se pueda leer."); return NO; }
            if(!BCCompositionApply(_input,ch)) { _message.stringValue=BCTr(@"No se pudo actualizar la composición."); return NO; }
        } else if([_page isEqual:@"Posición"]) {
            NSMutableDictionary *p=[_input.position mutableCopy]; [p addEntriesFromDictionary:changes];
            int sw=(int)obs_source_get_width(_input.source),sh=(int)obs_source_get_height(_input.source);
            if ((sw>0 && [p[@"left"] intValue]+[p[@"right"] intValue]>=sw) ||
                (sh>0 && [p[@"top"] intValue]+[p[@"bottom"] intValue]>=sh) ||
                ![p[@"scaleX"] doubleValue] || ![p[@"scaleY"] doubleValue]) { _message.stringValue=BCTr(@"El recorte o la escala ocultan toda la imagen."); return NO; }
            [_input applyPosition:p];
            if(changes[@"deinterlace"]) obs_source_set_deinterlace_mode(_input.source,[changes[@"deinterlace"] intValue]);
        } else if([_page isEqual:@"Capas"]) {
            NSMutableDictionary *s=[[_input layerAtSlot:_layerSlot] mutableCopy]; [s addEntriesFromDictionary:changes];
            if(![e configureLayer:_layerSlot onInput:_input settings:s]) { _message.stringValue=BCTr(@"Revisa la entrada y el tamaño de la capa."); return NO; }
        } else if([_page isEqual:@"Automatización"]) {
            NSMutableDictionary *triggers=[_input.triggers mutableCopy]; [triggers addEntriesFromDictionary:changes]; _input.triggers=triggers;
        } else if([_page isEqual:@"Audio"]) {
            if(changes[@"db"]) [e setVolume:[changes[@"db"] doubleValue]<=-96?0:pow(10,[changes[@"db"] doubleValue]/20) input:_input];
            if(changes[@"mute"]) [e setMuted:[changes[@"mute"] boolValue] input:_input];
            uint32_t before=_input.buses, mask=0;
            for(NSUInteger bus=0;bus<BCBusCount;bus++) if([[self value:[@"bus." stringByAppendingString:BCBusOutputs.busLetters[bus]]] boolValue]) mask|=1u<<bus;
            _input.buses=mask; [e updateMixersFor:_input];
            if((before^mask)>>3) [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
            if(changes[@"hpdb"]) _input.headphonesVolume=[changes[@"hpdb"] doubleValue]<=-96?0:pow(10,[changes[@"hpdb"] doubleValue]/20);
            if(changes[@"mono"]) {
                uint32_t flags=obs_source_get_flags(_input.audioSource);
                obs_source_set_flags(_input.audioSource,[changes[@"mono"] boolValue]?(flags|OBS_SOURCE_FLAG_FORCE_MONO):(flags&~OBS_SOURCE_FLAG_FORCE_MONO));
            }
            if(changes[@"bal"]) obs_source_set_balance_value(_input.audioSource,[changes[@"bal"] floatValue]);
            if(changes[@"delay"]) obs_source_set_sync_offset(_input.audioSource,llround([changes[@"delay"] doubleValue]*1e6));
            if(changes[@"pfl"]) _input.soloPFL=[changes[@"pfl"] boolValue];
            if(changes[@"monitor"]) _input.monitorWhenIdle=[changes[@"monitor"] boolValue];
            [e refreshMonitoring];
        } else {
            _input.isoFormat=[self value:@"format"]; [self saveIso:_input]; NSNumber *n=@(_input.number);
            if([[self value:@"armed"] boolValue]) [e.multicorderInputs addObject:n]; else [e.multicorderInputs removeObject:n];
        }
    } else {
        NSMutableDictionary *s=[MREngine.generalSettings mutableCopy];
        if([_page isEqual:@"MultiCorder"]) {
            s[@"pgmFormat"]=[self value:@"pgmFormat"];
            for(NSString *bus in BCBusOutputs.busNames) { NSString *key=[@"wave" stringByAppendingString:bus]; s[key]=[self value:key]; }
            if(![MREngine saveGeneralSettings:s]) return [self writeError];
            for(MRInput *i in e.inputs) {
                NSString *n=[@(i.number) stringValue]; i.isoFormat=[self value:[@"fmt" stringByAppendingString:n]]; [self saveIso:i];
                if([[self value:[@"arm" stringByAppendingString:n]] boolValue]) [e.multicorderInputs addObject:@(i.number)];
                else [e.multicorderInputs removeObject:@(i.number)];
            }
        } else if([_page isEqual:@"Salidas de audio"]) {
            NSMutableDictionary *outs=[NSMutableDictionary dictionary]; uint32_t def=0;
            NSDictionary *devices=[NSDictionary dictionaryWithObjects:BCBusOutputs.devices forKeys:[BCBusOutputs.devices valueForKey:@"uid"]];
            for(NSUInteger bus=0;bus<BCBusCount;bus++) {
                NSString *b=BCBusOutputs.busNames[bus], *uid=[self value:[@"out." stringByAppendingString:b]] ?: @"";
                NSNumber *pair=[self value:[@"pair." stringByAppendingString:b]] ?: @0, *db=[self value:[@"db." stringByAppendingString:b]];
                if(!db){_message.stringValue=[NSString stringWithFormat:BCTr(@"Revisa el nivel de salida de %@ (−60 a 12 dB)."),b];return NO;}
                NSDictionary *d=devices[uid];
                if(d && (pair.unsignedIntegerValue+1)*2>[d[@"channels"] unsignedIntegerValue]){_message.stringValue=[NSString stringWithFormat:BCTr(@"«%@» solo tiene %@ canales. Elige otro par para %@."),d[@"name"],d[@"channels"],b];return NO;}
                NSMutableDictionary *o=[@{@"uid":uid,@"pair":pair,@"db":db} mutableCopy];
                NSString *old=[s[@"busOutputs"][b][@"name"] isKindOfClass:NSString.class]?s[@"busOutputs"][b][@"name"]:nil;
                if(d[@"name"] ?: old) o[@"name"]=d[@"name"] ?: old;
                outs[b]=o;
                if([[self value:[@"def." stringByAppendingString:BCBusOutputs.busLetters[bus]]] boolValue]) def|=1u<<bus;
            }
            NSNumber *hdb=[self value:@"headphonesDb"]; if(!hdb){_message.stringValue=BCTr(@"Revisa el volumen de auriculares (−96 a 3 dB).");return NO;}
            s[@"busOutputs"]=outs; s[@"defaultBuses"]=@(def); s[@"defaultHeadphones"]=[self value:@"defaultHeadphones"];
            s[@"headphonesVolume"]=@(hdb.doubleValue<=-96?0:pow(10,hdb.doubleValue/20));
            if(changes[@"monitorDevice"]) {
                NSPopUpButton *p=(id)_fields[@"monitorDevice"];
                NSString *name=[changes[@"monitorDevice"] isEqual:@"default"]?BCTr(@"Salida predeterminada del Mac"):(devices[changes[@"monitorDevice"]][@"name"] ?: p.titleOfSelectedItem);
                if(!obs_set_audio_monitoring_device(name.UTF8String,[changes[@"monitorDevice"] UTF8String])) { _message.stringValue=BCTr(@"No se pudo abrir la salida de auriculares."); return NO; }
                s[@"monitorDevice"]=changes[@"monitorDevice"]; s[@"monitorName"]=name;
            }
            if(![MREngine saveGeneralSettings:s]) return [self writeError];
            e.headphonesVolume=[s[@"headphonesVolume"] floatValue];
            [e applyAudioOutputs];
            [NSNotificationCenter.defaultCenter postNotificationName:@"BCAudioBusesChanged" object:nil];
        } else {
            if([_page isEqual:@"Control MIDI"]) {
                NSMutableDictionary *notes=[NSMutableDictionary dictionary]; NSMutableSet *used=[NSMutableSet set];
                for(NSString *action in BCControlSurface.actions) {
                    NSNumber *n=[self value:[@"note." stringByAppendingString:action]];
                    if(n.doubleValue!=n.integerValue || (n.intValue>=0 && [used containsObject:n])) { _message.stringValue=BCTr(@"Asigna notas enteras distintas. Usa −1 para desactivar una acción."); return NO; }
                    notes[action]=n; [used addObject:n];
                }
                NSNumber *ch=[self value:@"midiChannel"]; if(ch.doubleValue!=ch.integerValue) { _message.stringValue=BCTr(@"El canal debe ser entero."); return NO; }
                s[@"midiNotes"]=notes; for(NSString *k in @[@"midiChannel",@"midiDevice",@"midiEnabled"]) s[k]=[self value:k];
            } else if([_page isEqual:@"Overlays"]) {
                s[@"overlayCount"]=[self value:@"overlayCount"];
                s[@"followOverlays"]=[self value:@"followOverlays"];
                for(NSInteger i=1;i<=8;i++) {
                    NSString *k=[NSString stringWithFormat:@"overlay%ld",(long)i];
                    s[k]=@{@"effect":[self value:[k stringByAppendingString:@"Effect"]],@"duration":[self value:[k stringByAppendingString:@"Ms"]]};
                }
            } else if([_page isEqual:@"Atajos"]) {
                NSMutableDictionary *keys=[NSMutableDictionary dictionary]; NSMutableSet *used=[NSMutableSet set];
                for(NSString *action in _fields) {
                    NSString *k=[[self value:action] lowercaseString]; if(!k.length){keys[action]=@"";continue;}
                    k=BCShortcut(k); if(!k || [used containsObject:k]) {
                        _message.stringValue=BCTr(@"Atajo no válido o repetido. Usa letras, flechas, F1–F19 o combinaciones con ctrl, alt y shift."); return NO;
                    }
                    keys[action]=k; [used addObject:k];
                }
                s[@"shortcuts"]=keys;
            } else {
                if(changes[@"webPort"] && [changes[@"webPort"] doubleValue]!=[changes[@"webPort"] integerValue]){_message.stringValue=BCTr(@"El puerto debe ser entero.");return NO;}
                [s addEntriesFromDictionary:changes];
            }
            if(changes[@"monitorDevice"]) {
                NSPopUpButton *p=(id)_fields[@"monitorDevice"];
                if(!obs_set_audio_monitoring_device(p.titleOfSelectedItem.UTF8String,[changes[@"monitorDevice"] UTF8String])) {
                    _message.stringValue=BCTr(@"No se pudo abrir la salida de audio."); return NO;
                }
                s[@"monitorName"]=p.titleOfSelectedItem;
            }
            if(![MREngine saveGeneralSettings:s]) return [self writeError];
        }
    }
    return YES;
}
- (void)stopKeyCapture {if(_keyCapture){[NSEvent removeMonitor:_keyCapture];_keyCapture=nil;}}
- (void)dealloc {[self stopKeyCapture];}
- (void)captureAction:(NSString *)action {
    for(NSView *v in _form.subviews) if([v isKindOfClass:NSButton.class] && [v.identifier isEqual:action]){
        [v scrollRectToVisible:v.bounds];[self captureKey:(NSButton *)v];break;
    }
}
- (void)captureKey:(NSButton *)button {
    [self stopKeyCapture];[self.window makeFirstResponder:button];NSString *action=button.identifier;
    _message.stringValue=[NSString stringWithFormat:BCTr(@"%@ · Pulsa la combinación. Esc cancela y Borrar libera la tecla."),BCActionTitle(action)];
    __weak MRStudioSettings *weakSelf=self;
    _keyCapture=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event){
        MRStudioSettings *me=weakSelf;if(!me || event.window!=me.window || !me.window.isVisible)return event;
        if(event.keyCode==53){[me stopKeyCapture];me->_message.stringValue=BCTr(@"Captura cancelada.");return nil;}
        NSString *key=event.keyCode==51 || event.keyCode==117?@"":BCEventShortcut(event);
        if(!key){me->_message.stringValue=BCTr(@"Esa tecla está reservada. Prueba otra combinación o pulsa Esc.");return nil;}
        NSString *old=nil;
        if(key.length) for(NSString *other in me->_fields){
            if(![other isEqual:action] && [key isEqual:BCShortcut(me->_fields[other].stringValue)]){
                me->_fields[other].stringValue=@"";old=other;
            }
        }
        me->_fields[action].stringValue=BCShortcutLabel(key);
        me->_message.stringValue=old?[NSString stringWithFormat:BCTr(@"Tecla trasladada de %@ a %@. Pulsa Aplicar."),BCActionTitle(old),BCActionTitle(action)]:BCTr(@"Pulsa Aplicar para guardar el atajo.");
        [me stopKeyCapture];return nil;
    }];
}
- (void)defaultKeys:(id)sender {NSDictionary *d=BCDefaultKeys();for(NSString *key in _fields)_fields[key].stringValue=BCShortcutLabel(d[key] ?: @"");}
- (void)refreshWeb:(id)sender {BCWebRemote *r=BCWebRemote.shared;_webStatus.stringValue=[NSString stringWithFormat:@"%@   %@",r.status,r.address];}
- (void)webCopy:(id)sender {NSString *link=BCWebRemote.shared.invitation;if(!link){_message.stringValue=BCTr(@"Activa el servidor y pulsa Aplicar.");return;}[NSPasteboard.generalPasteboard clearContents];[NSPasteboard.generalPasteboard setString:link forType:NSPasteboardTypeString];_message.stringValue=BCTr(@"Enlace de acceso copiado."); }
- (void)webRotate:(id)sender {if(BCWebRemote.shared.invitation){[BCWebRemote.shared rotateKey];_message.stringValue=BCTr(@"Enlace anterior revocado. Copia el enlace nuevo.");}}
- (void)webRetry:(id)sender {if([self applyPage]){[BCWebRemote.shared configure:MREngine.generalSettings];[self refreshWeb:nil];}}
- (void)useProfile:(NSDictionary *)profile {
    NSString *error=nil;
    if([BCProductionProfile apply:profile engine:MREngine.shared error:&error]) { [self reload]; _message.stringValue=BCTr(@"Perfil aplicado. El formato de vídeo se activa al volver a abrir."); }
    else _message.stringValue=error;
}
- (void)importProfile:(id)sender {
    NSOpenPanel *p=NSOpenPanel.openPanel; p.allowedFileTypes=@[@"boigprofile"];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){
        if(r==NSModalResponseOK) [self useProfile:[NSDictionary dictionaryWithContentsOfURL:p.URL]];
    }];
}
- (void)exportProfile:(id)sender {
    NSSavePanel *p=NSSavePanel.savePanel; p.allowedFileTypes=@[@"boigprofile"]; p.nameFieldStringValue=BCTr(@"Producción.boigprofile");
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){
        if(r==NSModalResponseOK) self->_message.stringValue=[[BCProductionProfile snapshot:MREngine.shared] writeToURL:p.URL atomically:YES]?BCTr(@"Perfil exportado."):BCTr(@"No se pudo guardar el archivo.");
    }];
}
- (void)defaultProfile:(id)sender {
    NSAlert *a=[NSAlert new]; a.messageText=BCTr(@"¿Restablecer el perfil de producción?");
    a.informativeText=BCTr(@"Se reemplazarán los ajustes generales y los formatos de salida.");
    [a addButtonWithTitle:BCTr(@"Cancelar")]; [a addButtonWithTitle:BCTr(@"Restablecer")];
    [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){if(r==NSAlertSecondButtonReturn) [self useProfile:BCProductionProfile.defaults];}];
}
- (BOOL)writeError { _message.stringValue=BCTr(@"No se pudieron guardar los ajustes."); return NO; }
@end
