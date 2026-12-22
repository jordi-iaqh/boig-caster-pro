#import "BCLanguage.h"
// Ventana del procesador de audio de una entrada.
#import "AudioFX.h"
#import "VoiceClean.h"

static NSColor *fxBg(void){ return [NSColor colorWithSRGBRed:.075 green:.085 blue:.115 alpha:1]; }
static NSColor *fxPanel(void){ return [NSColor colorWithSRGBRed:.11 green:.125 blue:.165 alpha:1]; }
static NSColor *fxAccent(void){ return [NSColor colorWithSRGBRed:.33 green:.72 blue:1 alpha:1]; }
static NSColor *fxBand(int b){ return [NSColor colorWithHue:fmod(.58+b/16.0*.85,1) saturation:.62 brightness:1 alpha:1]; }
static NSString *bkey(int b,const char *k){ return [NSString stringWithFormat:@"b%d_%s",b,k]; }
static NSString *fmtHz(double f){ return f>=1000?[NSString stringWithFormat:@"%.1f kHz",f/1000]:[NSString stringWithFormat:@"%.0f Hz",f]; }

#pragma mark Curva

@interface BCEQGraph : NSView
@property (nonatomic) obs_source_t *filter;    // no se retiene: la ventana lo mantiene vivo
@property (nonatomic) int selected;
@property (nonatomic, copy) void (^changed)(int band);
@end
@implementation BCEQGraph { int _drag; }
- (BOOL)isFlipped { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
static const double kMinF=20, kMaxF=20000, kRange=18;
- (double)xFor:(double)f { return log(f/kMinF)/log(kMaxF/kMinF)*self.bounds.size.width; }
- (double)fFor:(double)x { return kMinF*pow(kMaxF/kMinF,fmin(1,fmax(0,x/self.bounds.size.width))); }
- (double)yFor:(double)db { return (db/kRange*.5+.5)*self.bounds.size.height; }
- (double)dbFor:(double)y { return fmin(kRange,fmax(-kRange,(y/self.bounds.size.height-.5)*2*kRange)); }
- (NSPoint)nodeFor:(int)b settings:(obs_data_t *)s {
    BCEQType t=(BCEQType)obs_data_get_int(s,bkey(b,"type").UTF8String);
    double g=(t==BCEQPeak||t==BCEQLowShelf||t==BCEQHighShelf)?obs_data_get_double(s,bkey(b,"g").UTF8String):0;
    return NSMakePoint([self xFor:obs_data_get_double(s,bkey(b,"f").UTF8String)],[self yFor:g]);
}
- (void)drawRect:(NSRect)r {
    NSRect B=self.bounds;
    [fxPanel() setFill]; [[NSBezierPath bezierPathWithRoundedRect:B xRadius:8 yRadius:8] fill];
    NSDictionary *lab=@{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:9 weight:NSFontWeightRegular],NSForegroundColorAttributeName:[NSColor colorWithWhite:1 alpha:.38]};
    for(NSNumber *n in @[@20,@50,@100,@200,@500,@1000,@2000,@5000,@10000,@20000]){
        double x=[self xFor:n.doubleValue]; [[NSColor colorWithWhite:1 alpha:.07] setFill]; NSRectFill(NSMakeRect(x,0,1,B.size.height));
        NSString *t=n.intValue>=1000?[NSString stringWithFormat:@"%dk",n.intValue/1000]:n.stringValue;
        [t drawAtPoint:NSMakePoint(MIN(x+3,B.size.width-22),3) withAttributes:lab];
    }
    for(int db=-18;db<=18;db+=6){
        double y=[self yFor:db]; [[NSColor colorWithWhite:1 alpha:db?.06:.16] setFill]; NSRectFill(NSMakeRect(0,y,B.size.width,1));
        if(db>-18) [[NSString stringWithFormat:@"%+d",db] drawAtPoint:NSMakePoint(4,y+2) withAttributes:lab];
    }
    if(!_filter) return;
    obs_data_t *s=obs_source_get_settings(_filter);
    BOOL on=obs_data_get_bool(s,"eq_on");
    // Curva total
    NSBezierPath *curve=[NSBezierPath bezierPath], *fill=[NSBezierPath bezierPath];
    [fill moveToPoint:NSMakePoint(0,[self yFor:0])];
    for(int x=0;x<=(int)B.size.width;x+=2){
        double y=[self yFor:fmin(kRange,fmax(-kRange,BCEQResponse(s,[self fFor:x])))];
        if(!x)[curve moveToPoint:NSMakePoint(x,y)]; else [curve lineToPoint:NSMakePoint(x,y)];
        [fill lineToPoint:NSMakePoint(x,y)];
    }
    [fill lineToPoint:NSMakePoint(B.size.width,[self yFor:0])]; [fill closePath];
    [[fxAccent() colorWithAlphaComponent:on?.16:.05] setFill]; [fill fill];
    [[fxAccent() colorWithAlphaComponent:on?1:.35] setStroke]; curve.lineWidth=2.2; [curve stroke];
    // Nodos
    NSDictionary *num=@{NSFontAttributeName:[NSFont systemFontOfSize:9 weight:NSFontWeightBold],NSForegroundColorAttributeName:NSColor.blackColor};
    for(int b=0;b<BC_EQ_BANDS;b++){
        NSPoint p=[self nodeFor:b settings:s];
        BOOL bon=obs_data_get_bool(s,bkey(b,"on").UTF8String), sel=b==_selected;
        double rad=sel?10:8;
        NSBezierPath *o=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x-rad,p.y-rad,rad*2,rad*2)];
        [(bon?fxBand(b):[NSColor colorWithWhite:.45 alpha:1]) setFill]; [o fill];
        if(sel){ [NSColor.whiteColor setStroke]; o.lineWidth=2; [o stroke]; }
        NSString *t=@(b+1).stringValue; NSSize ts=[t sizeWithAttributes:num];
        [t drawAtPoint:NSMakePoint(p.x-ts.width/2,p.y-ts.height/2) withAttributes:num];
    }
    obs_data_release(s);
}
- (int)hit:(NSPoint)p {
    obs_data_t *s=obs_source_get_settings(_filter); int best=-1; double bd=14;
    for(int b=0;b<BC_EQ_BANDS;b++){ NSPoint n=[self nodeFor:b settings:s]; double d=hypot(n.x-p.x,n.y-p.y); if(d<bd){bd=d;best=b;} }
    obs_data_release(s); return best;
}
- (void)set:(NSDictionary *)values {
    obs_data_t *u=obs_data_create();
    for(NSString *k in values){ id v=values[k]; if([v isKindOfClass:NSNumber.class] && !strcmp([v objCType],"c")) obs_data_set_bool(u,k.UTF8String,[v boolValue]); else obs_data_set_double(u,k.UTF8String,[v doubleValue]); }
    obs_source_update(_filter,u); obs_data_release(u);
}
- (void)mouseDown:(NSEvent *)e {
    if(!_filter) return;
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil]; _drag=[self hit:p];
    if(_drag<0) return;
    _selected=_drag;
    if(e.clickCount==2){
        obs_data_t *s=obs_source_get_settings(_filter); BOOL on=obs_data_get_bool(s,bkey(_drag,"on").UTF8String); obs_data_release(s);
        [self set:@{bkey(_drag,"on"):@(!on)}]; _drag=-1;
    }
    self.needsDisplay=YES; if(self.changed) self.changed(_selected);
}
- (void)mouseDragged:(NSEvent *)e {
    if(_drag<0 || !_filter) return;
    NSPoint p=[self convertPoint:e.locationInWindow fromView:nil];
    obs_data_t *s=obs_source_get_settings(_filter); BCEQType t=(BCEQType)obs_data_get_int(s,bkey(_drag,"type").UTF8String); obs_data_release(s);
    NSMutableDictionary *v=[@{bkey(_drag,"f"):@(round([self fFor:p.x])),bkey(_drag,"on"):@YES} mutableCopy];
    if(t==BCEQPeak||t==BCEQLowShelf||t==BCEQHighShelf) v[bkey(_drag,"g")]=@(round([self dbFor:p.y]*10)/10);
    [self set:v]; self.needsDisplay=YES; if(self.changed) self.changed(_drag);
}
- (void)scrollWheel:(NSEvent *)e {
    if(!_filter || _selected<0) return;
    obs_data_t *s=obs_source_get_settings(_filter); double q=obs_data_get_double(s,bkey(_selected,"q").UTF8String); obs_data_release(s);
    q=fmin(18,fmax(0.1,q*pow(1.06,e.scrollingDeltaY>0?1:e.scrollingDeltaY<0?-1:0)));
    [self set:@{bkey(_selected,"q"):@(round(q*100)/100)}]; self.needsDisplay=YES; if(self.changed) self.changed(_selected);
}
@end

#pragma mark Medidor de reducción

@interface BCGRBar : NSView
@property (nonatomic) float value, max;   // dB
@property (nonatomic, strong) NSColor *color;
@property (nonatomic) BOOL bipolar;        // autoganancia: −max…+max
@end
@implementation BCGRBar
- (void)drawRect:(NSRect)r {
    NSRect B=self.bounds; [[NSColor colorWithWhite:0 alpha:.45] setFill]; [[NSBezierPath bezierPathWithRoundedRect:B xRadius:3 yRadius:3] fill];
    float m=_max>0?_max:12; [_color ?: NSColor.orangeColor setFill];
    if(_bipolar){ double mid=B.size.width/2, w=fmax(-1,fmin(1,_value/m))*mid; NSRectFill(NSMakeRect(w>=0?mid:mid+w,1,fabs(w),B.size.height-2)); [[NSColor colorWithWhite:1 alpha:.5] setFill]; NSRectFill(NSMakeRect(mid,0,1,B.size.height)); }
    else { double w=fmin(1,fmax(0,_value/m))*B.size.width; NSRectFill(NSMakeRect(B.size.width-w,1,w,B.size.height-2)); }
}
@end

#pragma mark Ventana

@implementation BCAudioFXWindow {
    MRInput *_input; obs_source_t *_filter; id _key;
    void (^_changed)(void); obs_source_t *(^_stats)(void);
    BCEQGraph *_graph; NSView *_content;
    NSMutableDictionary<NSString*,NSControl*> *_ctl; NSMutableDictionary<NSString*,NSTextField*> *_val;
    NSMutableArray<NSButton*> *_bandBtns;
    NSPopUpButton *_type; NSTextField *_bandTitle;
    BCGRBar *_gr[3], *_agcBar, *_limBar; NSTextField *_agcText, *_meterText;
    NSTimer *_timer;
    NSButton *_vcCheck; NSSlider *_vcSlider; NSTextField *_vcVal;
}
static NSMutableDictionary<id,BCAudioFXWindow*> *openWindows;
+ (void)showForInput:(MRInput *)input {
    if(!input.audioSource){ NSBeep(); return; }
    if(!openWindows) openWindows=[NSMutableDictionary dictionary];
    NSValue *k=[NSValue valueWithNonretainedObject:input];
    BCAudioFXWindow *w=openWindows[k];
    if(!w){ w=[[BCAudioFXWindow alloc] initWithInput:input]; if(!w){ NSBeep(); return; } openWindows[k]=w; }
    [w showWindow:nil]; [w.window makeKeyAndOrderFront:nil];
}
+ (void)showForFilter:(obs_source_t *)filter key:(NSString *)key title:(NSString *)title changed:(void (^)(void))changed stats:(obs_source_t *(^)(void))stats {
    if(!filter){ NSBeep(); return; }
    if(!openWindows) openWindows=[NSMutableDictionary dictionary];
    BCAudioFXWindow *w=openWindows[key];
    if(!w){ w=[[BCAudioFXWindow alloc] initWithFilter:obs_source_get_ref(filter) title:title key:key]; if(!w){ NSBeep(); return; }
        w->_changed=[changed copy]; w->_stats=[stats copy]; openWindows[key]=w; }
    [w showWindow:nil]; [w.window makeKeyAndOrderFront:nil];
}
- (instancetype)initWithInput:(MRInput *)input {
    obs_source_t *f=BCAudioFXFor(input,YES); if(!f) return nil;
    self=[self initWithFilter:f title:[NSString stringWithFormat:@"Audio · %ld  %@",(long)input.number,input.title] key:[NSValue valueWithNonretainedObject:input]];
    if(self){ _input=input; [self buildVoiceRow]; }
    return self;
}
- (instancetype)initWithFilter:(obs_source_t *)f title:(NSString *)title key:(id)key {
    if(!f) return nil;
    NSWindow *win=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,980,700) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    if(!(self=[super initWithWindow:win])){ obs_source_release(f); return nil; }
    _key=key; _filter=f; _ctl=[NSMutableDictionary dictionary]; _val=[NSMutableDictionary dictionary]; _bandBtns=[NSMutableArray array];
    win.title=title;
    win.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; win.backgroundColor=fxBg();
    win.releasedWhenClosed=NO; [win center];
    // Ventana de herramienta: siempre delante de la mesa y del panel de la entrada (también flotante).
    win.level=NSFloatingWindowLevel; win.hidesOnDeactivate=YES; win.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(closing:) name:NSWindowWillCloseNotification object:win];
    [self build];
    _timer=[NSTimer scheduledTimerWithTimeInterval:1/15.0 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    return self;
}
- (void)closing:(NSNotification *)n {
    [_timer invalidate]; _timer=nil;
    if(_key) [openWindows removeObjectForKey:_key];
    _graph.filter=NULL; obs_source_release(_filter); _filter=NULL;
}

#pragma mark Construcción
- (NSTextField *)label:(NSString *)t at:(NSRect)r size:(CGFloat)sz bold:(BOOL)b color:(NSColor *)c {
    NSTextField *l=[NSTextField labelWithString:t]; l.frame=r; l.font=b?[NSFont systemFontOfSize:sz weight:NSFontWeightSemibold]:[NSFont systemFontOfSize:sz];
    l.textColor=c ?: [NSColor colorWithWhite:1 alpha:.85]; [_content addSubview:l]; return l;
}
- (NSView *)card:(NSRect)r title:(NSString *)t {
    NSView *v=[[NSView alloc] initWithFrame:r]; v.wantsLayer=YES; v.layer.backgroundColor=fxPanel().CGColor; v.layer.cornerRadius=10;
    v.layer.borderWidth=1; v.layer.borderColor=[NSColor colorWithWhite:1 alpha:.08].CGColor; [_content addSubview:v positioned:NSWindowBelow relativeTo:nil];
    [self label:t at:NSMakeRect(r.origin.x+14,NSMaxY(r)-26,400,18) size:13 bold:YES color:NSColor.whiteColor];
    return v;
}
- (NSButton *)check:(NSString *)title key:(NSString *)k at:(NSPoint)p {
    NSButton *b=[NSButton checkboxWithTitle:title target:self action:@selector(checkChanged:)]; b.identifier=k; [b sizeToFit];
    b.frame=NSMakeRect(p.x,p.y,b.frame.size.width+4,20); [_content addSubview:b]; _ctl[k]=b; return b;
}
// Deslizador con etiqueta arriba y valor a la derecha.
- (NSSlider *)slider:(NSString *)title key:(NSString *)k min:(double)mn max:(double)mx at:(NSRect)r {
    [self label:title at:NSMakeRect(r.origin.x,r.origin.y+18,MAX(r.size.width-60,150),15) size:10.5 bold:NO color:[NSColor colorWithWhite:1 alpha:.6]];
    NSSlider *s=[NSSlider sliderWithValue:mn minValue:mn maxValue:mx target:self action:@selector(sliderChanged:)];
    s.identifier=k; s.frame=NSMakeRect(r.origin.x,r.origin.y,r.size.width-62,18); s.controlSize=NSControlSizeSmall; s.continuous=YES; [_content addSubview:s]; _ctl[k]=s;
    NSTextField *v=[self label:@"" at:NSMakeRect(NSMaxX(r)-58,r.origin.y+1,58,16) size:11 bold:NO color:NSColor.whiteColor];
    v.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium]; v.alignment=NSTextAlignmentRight; _val[k]=v;
    return s;
}
- (void)build {
    _content=self.window.contentView; CGFloat W=980;
    // ── Ecualizador
    [self card:NSMakeRect(14,346,W-28,340) title:BCTr(@"Ecualizador paramétrico · 16 bandas")];
    [self check:BCTr(@"Activo") key:@"eq_on" at:NSMakePoint(300,662)];
    NSPopUpButton *presets=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(W-330,657,170,26) pullsDown:YES];
    [presets addItemsWithTitles:@[BCTr(@"Presets de EQ"),BCTr(@"Plano"),BCTr(@"Voz · podcast"),BCTr(@"Voz cálida"),BCTr(@"Voz clara (presencia)"),BCTr(@"Quitar graves y ruido"),BCTr(@"Música de fondo bajo voz")]];
    presets.target=self; presets.action=@selector(preset:); presets.controlSize=NSControlSizeSmall; [_content addSubview:presets];
    NSButton *bypass=[NSButton buttonWithTitle:BCTr(@"Comparar (A/B)") target:self action:@selector(compare:)]; bypass.frame=NSMakeRect(W-155,657,130,26); bypass.controlSize=NSControlSizeSmall;
    bypass.toolTip=BCTr(@"Mantén pulsado para escuchar sin el procesador"); [bypass sendActionOn:NSEventMaskLeftMouseDown|NSEventMaskLeftMouseUp]; [_content addSubview:bypass];
    _graph=[[BCEQGraph alloc] initWithFrame:NSMakeRect(28,438,W-56,212)]; _graph.filter=_filter; _graph.selected=0;
    __weak BCAudioFXWindow *ws=self; _graph.changed=^(int b){ BCAudioFXWindow *me=ws; [me selectBand:b]; if(me && me->_changed) me->_changed(); };
    [_content addSubview:_graph];
    [self label:BCTr(@"Arrastra los puntos para mover frecuencia y ganancia · rueda del ratón: anchura (Q) · doble clic: activar/desactivar banda") at:NSMakeRect(28,420,W-56,15) size:10.5 bold:NO color:[NSColor colorWithWhite:1 alpha:.45]];
    for(int b=0;b<BC_EQ_BANDS;b++){
        NSButton *btn=[NSButton buttonWithTitle:@(b+1).stringValue target:self action:@selector(bandButton:)]; btn.tag=b;
        btn.frame=NSMakeRect(28+b*36,390,33,24); btn.bezelStyle=NSBezelStyleRecessed; btn.showsBorderOnlyWhileMouseInside=NO; btn.font=[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
        [btn setButtonType:NSButtonTypePushOnPushOff]; [_content addSubview:btn]; [_bandBtns addObject:btn];
    }
    _bandTitle=[self label:@"" at:NSMakeRect(620,393,330,18) size:12 bold:YES color:NSColor.whiteColor];
    [self check:BCTr(@"Banda activa") key:@"band_on" at:NSMakePoint(28,358)];
    _type=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(150,354,150,26) pullsDown:NO]; [_type addItemsWithTitles:BCEQTypeNames()];
    _type.target=self; _type.action=@selector(typeChanged:); _type.controlSize=NSControlSizeSmall; [_content addSubview:_type];
    [self slider:BCTr(@"Frecuencia") key:@"band_f" min:0 max:1 at:NSMakeRect(318,356,250,34)];
    [self slider:BCTr(@"Ganancia") key:@"band_g" min:-18 max:18 at:NSMakeRect(582,356,190,34)];
    [self slider:BCTr(@"Anchura (Q)") key:@"band_q" min:0 max:1 at:NSMakeRect(786,356,170,34)];

    // ── Compresor multibanda
    [self card:NSMakeRect(14,96,620,238) title:BCTr(@"Compresor multibanda · 3 bandas")];
    [self check:BCTr(@"Activo") key:@"mbc_on" at:NSMakePoint(260,310)];
    [self slider:BCTr(@"Cruce graves / medios") key:@"x1" min:60 max:600 at:NSMakeRect(28,270,280,34)];
    [self slider:BCTr(@"Cruce medios / agudos") key:@"x2" min:1000 max:10000 at:NSMakeRect(330,270,290,34)];
    NSArray *names=@[BCTr(@"Graves"),(BCUsesEnglish()?@"Mids":@"Medios"),BCTr(@"Agudos")];
    for(int b=0;b<3;b++){
        CGFloat x=28+b*202;
        [self label:names[b] at:NSMakeRect(x,244,90,16) size:11.5 bold:YES color:fxBand(b*6)];
        _gr[b]=[[BCGRBar alloc] initWithFrame:NSMakeRect(x+90,246,96,10)]; _gr[b].color=NSColor.orangeColor; _gr[b].max=12; _gr[b].toolTip=BCTr(@"Reducción de ganancia"); [_content addSubview:_gr[b]];
        NSString *c=[NSString stringWithFormat:@"c%d_",b];
        [self slider:BCTr(@"Umbral") key:[c stringByAppendingString:@"thr"] min:-60 max:0 at:NSMakeRect(x,206,186,34)];
        [self slider:BCTr(@"Relación") key:[c stringByAppendingString:@"ratio"] min:1 max:20 at:NSMakeRect(x,172,186,34)];
        [self slider:BCTr(@"Ataque / liberación") key:[c stringByAppendingString:@"att"] min:0.5 max:100 at:NSMakeRect(x,138,90,34)];
        [self slider:@"" key:[c stringByAppendingString:@"rel"] min:20 max:1000 at:NSMakeRect(x+96,138,90,34)];
        [self slider:BCTr(@"Ganancia") key:[c stringByAppendingString:@"gain"] min:-12 max:12 at:NSMakeRect(x,104,186,34)];
    }

    // ── Autoganancia y salida
    [self card:NSMakeRect(646,96,W-660,238) title:BCTr(@"Autoganancia y salida")];
    [self check:BCTr(@"Activa") key:@"agc_on" at:NSMakePoint(840,310)];
    [self slider:BCTr(@"Nivel objetivo (dBFS RMS)") key:@"agc_target" min:-30 max:-8 at:NSMakeRect(660,270,300,34)];
    [self slider:BCTr(@"Ganancia máxima ±dB") key:@"agc_max" min:3 max:24 at:NSMakeRect(660,236,145,34)];
    [self slider:BCTr(@"Velocidad (s)") key:@"agc_speed" min:0.5 max:10 at:NSMakeRect(815,236,145,34)];
    [self slider:BCTr(@"Puerta (no sube por debajo de)") key:@"agc_gate" min:-70 max:-30 at:NSMakeRect(660,202,300,34)];
    _agcBar=[[BCGRBar alloc] initWithFrame:NSMakeRect(660,184,220,10)]; _agcBar.bipolar=YES; _agcBar.color=[NSColor colorWithSRGBRed:.35 green:.85 blue:.5 alpha:1]; [_content addSubview:_agcBar];
    _agcText=[self label:@"" at:NSMakeRect(886,180,80,16) size:11 bold:NO color:NSColor.whiteColor]; _agcText.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    [self check:BCTr(@"Limitador −1 dBFS") key:@"lim_on" at:NSMakePoint(660,150)];
    _limBar=[[BCGRBar alloc] initWithFrame:NSMakeRect(810,155,150,8)]; _limBar.max=12; _limBar.color=NSColor.systemRedColor; _limBar.toolTip=BCTr(@"Reducción del limitador"); [_content addSubview:_limBar];
    [self slider:BCTr(@"Ganancia de salida") key:@"out_gain" min:-24 max:24 at:NSMakeRect(660,104,300,34)];

    // ── Pie: medidores y acciones
    _meterText=[self label:@"" at:NSMakeRect(28,68,640,18) size:11.5 bold:NO color:[NSColor colorWithWhite:1 alpha:.7]];
    _meterText.font=[NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    [self label:BCTr(@"Cadena: entrada → limpieza de voz IA → EQ → compresor multibanda → autoganancia → ganancia de salida → limitador → fader y buses. Se guarda con la sesión.") at:NSMakeRect(28,50,W-56,16) size:10.5 bold:NO color:[NSColor colorWithWhite:1 alpha:.45]];
    NSButton *reset=[NSButton buttonWithTitle:BCTr(@"Restablecer todo") target:self action:@selector(resetAll:)]; reset.frame=NSMakeRect(W-330,10,150,30); [_content addSubview:reset];
    NSButton *done=[NSButton buttonWithTitle:BCTr(@"Listo") target:self.window action:@selector(performClose:)]; done.frame=NSMakeRect(W-170,10,150,30); done.keyEquivalent=@"\r"; [_content addSubview:done];
    [self sync];
}

#pragma mark Limpieza de voz IA (filtro propio, el primero de la cadena)
- (void)buildVoiceRow {
    obs_source_t *a=_input.audioSource; if(!a) return;
    obs_source_t *f=BCVoiceCleanFor(a,NO);
    BOOL on=f && obs_source_enabled(f); double atten=100;
    if(f){ obs_data_t *s=obs_source_get_settings(f); atten=obs_data_get_double(s,"atten"); obs_data_release(s); obs_source_release(f); }
    _vcCheck=[NSButton checkboxWithTitle:BCTr(@"Limpieza de voz IA") target:self action:@selector(voiceToggle:)];
    _vcCheck.frame=NSMakeRect(28,15,170,20); _vcCheck.state=on; _vcCheck.font=[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _vcCheck.toolTip=BCTr(@"DeepFilterNet: quita ruido de fondo y eco de sala de la voz. Va antes del ecualizador. Solo para voz: no la actives en música.");
    [_content addSubview:_vcCheck];
    [self label:BCTr(@"Intensidad") at:NSMakeRect(200,17,70,16) size:11 bold:NO color:[NSColor colorWithWhite:1 alpha:.6]];
    _vcSlider=[NSSlider sliderWithValue:atten minValue:6 maxValue:100 target:self action:@selector(voiceAtten:)];
    _vcSlider.frame=NSMakeRect(268,16,220,18); _vcSlider.controlSize=NSControlSizeSmall; _vcSlider.continuous=YES; _vcSlider.enabled=on;
    [_content addSubview:_vcSlider];
    _vcVal=[self label:[NSString stringWithFormat:@"%.0f dB",atten] at:NSMakeRect(494,17,60,16) size:11 bold:NO color:NSColor.whiteColor];
    _vcVal.font=[NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
}
- (void)voiceToggle:(NSButton *)b {
    obs_source_t *f=BCVoiceCleanFor(_input.audioSource,YES); if(!f) return;
    obs_source_set_enabled(f,b.state==NSControlStateValueOn); obs_source_release(f);
    _vcSlider.enabled=b.state==NSControlStateValueOn;
}
- (void)voiceAtten:(NSSlider *)sl {
    obs_source_t *f=BCVoiceCleanFor(_input.audioSource,YES); if(!f) return;
    double v=round(sl.doubleValue); obs_data_t *u=obs_data_create(); obs_data_set_double(u,"atten",v);
    obs_source_update(f,u); obs_data_release(u); obs_source_release(f);
    _vcVal.stringValue=[NSString stringWithFormat:@"%.0f dB",v];
}

#pragma mark Valores
- (obs_data_t *)settings { return obs_source_get_settings(_filter); }
- (void)setValues:(NSDictionary *)values {
    obs_data_t *u=obs_data_create();
    for(NSString *k in values){ id v=values[k]; if(!strcmp([v objCType],"c")) obs_data_set_bool(u,k.UTF8String,[v boolValue]); else if(!strcmp([v objCType],"q")||!strcmp([v objCType],"i")) obs_data_set_int(u,k.UTF8String,[v longLongValue]); else obs_data_set_double(u,k.UTF8String,[v doubleValue]); }
    obs_source_update(_filter,u); obs_data_release(u);
    if(_changed) _changed();
}
static double logPos(double v,double mn,double mx){ return log(v/mn)/log(mx/mn); }
static double logVal(double p,double mn,double mx){ return mn*pow(mx/mn,p); }
- (NSString *)format:(NSString *)k value:(double)v {
    if([k hasSuffix:@"ratio"]) return [NSString stringWithFormat:@"%.1f:1",v];
    if([k hasSuffix:@"att"]||[k hasSuffix:@"rel"]) return [NSString stringWithFormat:@"%.0f ms",v];
    if([k isEqual:@"x1"]||[k isEqual:@"x2"]||[k isEqual:@"band_f"]) return fmtHz(v);
    if([k isEqual:@"band_q"]) return [NSString stringWithFormat:@"%.2f",v];
    if([k isEqual:@"agc_speed"]) return [NSString stringWithFormat:@"%.1f s",v];
    return [NSString stringWithFormat:@"%+.1f dB",v];
}
- (void)sync {
    obs_data_t *s=[self settings];
    for(NSString *k in _ctl){
        NSControl *c=_ctl[k];
        if([k hasPrefix:@"band_"]) continue;
        if([c isKindOfClass:NSButton.class]) ((NSButton*)c).state=obs_data_get_bool(s,k.UTF8String);
        else { double v=obs_data_get_double(s,k.UTF8String); c.doubleValue=v; _val[k].stringValue=[self format:k value:v]; }
    }
    obs_data_release(s);
    [self selectBand:_graph.selected];
}
- (void)selectBand:(int)b {
    _graph.selected=b; obs_data_t *s=[self settings];
    for(int i=0;i<BC_EQ_BANDS;i++){ NSButton *btn=_bandBtns[i]; btn.state=i==b; BOOL on=obs_data_get_bool(s,bkey(i,"on").UTF8String);
        btn.contentTintColor=on?fxBand(i):[NSColor colorWithWhite:.5 alpha:1]; }
    BCEQType t=(BCEQType)obs_data_get_int(s,bkey(b,"type").UTF8String);
    double f=obs_data_get_double(s,bkey(b,"f").UTF8String), g=obs_data_get_double(s,bkey(b,"g").UTF8String), q=obs_data_get_double(s,bkey(b,"q").UTF8String);
    ((NSButton*)_ctl[@"band_on"]).state=obs_data_get_bool(s,bkey(b,"on").UTF8String);
    [_type selectItemAtIndex:t];
    _ctl[@"band_f"].doubleValue=logPos(f,20,20000); _val[@"band_f"].stringValue=fmtHz(f);
    _ctl[@"band_g"].doubleValue=g; _val[@"band_g"].stringValue=[self format:@"band_g" value:g];
    _ctl[@"band_g"].enabled=(t==BCEQPeak||t==BCEQLowShelf||t==BCEQHighShelf);
    _ctl[@"band_q"].doubleValue=logPos(q,0.1,18); _val[@"band_q"].stringValue=[self format:@"band_q" value:q];
    _bandTitle.stringValue=[NSString stringWithFormat:BCTr(@"Banda %d · %@ · %@"),b+1,BCEQTypeNames()[t],fmtHz(f)];
    _bandTitle.textColor=fxBand(b);
    obs_data_release(s); _graph.needsDisplay=YES;
}
- (void)bandButton:(NSButton *)b { [self selectBand:(int)b.tag]; }
- (void)typeChanged:(NSPopUpButton *)p { int b=_graph.selected; [self setValues:@{bkey(b,"type"):@((long long)p.indexOfSelectedItem),bkey(b,"on"):@YES}]; [self selectBand:b]; }
- (void)checkChanged:(NSButton *)b {
    NSString *k=b.identifier; BOOL on=b.state==NSControlStateValueOn;
    if([k isEqual:@"band_on"]) [self setValues:@{bkey(_graph.selected,"on"):@(on)}];
    else [self setValues:@{k:@(on)}];
    [self selectBand:_graph.selected];
}
- (void)sliderChanged:(NSSlider *)s {
    NSString *k=s.identifier; int b=_graph.selected; double v=s.doubleValue;
    if([k isEqual:@"band_f"]){ v=round(logVal(v,20,20000)); [self setValues:@{bkey(b,"f"):@(v)}]; [self selectBand:b]; return; }
    if([k isEqual:@"band_g"]){ v=round(v*10)/10; [self setValues:@{bkey(b,"g"):@(v)}]; [self selectBand:b]; return; }
    if([k isEqual:@"band_q"]){ v=round(logVal(v,0.1,18)*100)/100; [self setValues:@{bkey(b,"q"):@(v)}]; [self selectBand:b]; return; }
    if([k hasSuffix:@"ratio"]||[k hasSuffix:@"thr"]||[k hasSuffix:@"gain"]||[k hasPrefix:@"agc"]) v=round(v*10)/10; else v=round(v);
    [self setValues:@{k:@(v)}]; _val[k].stringValue=[self format:k value:v];
}
- (void)compare:(NSButton *)b {
    BOOL down=NSApp.currentEvent.type==NSEventTypeLeftMouseDown;
    obs_source_set_enabled(_filter,!down);
    if(_changed) _changed();
}
- (void)preset:(NSPopUpButton *)p {
    NSInteger i=p.indexOfSelectedItem; if(i<1) return;
    NSMutableDictionary *v=[NSMutableDictionary dictionary]; v[@"eq_on"]=@YES;
    for(int b=0;b<BC_EQ_BANDS;b++){ v[bkey(b,"on")]=@YES; v[bkey(b,"type")]=@(0LL); v[bkey(b,"f")]=@(round(25*pow(16000.0/25,b/15.0))); v[bkey(b,"g")]=@0.0; v[bkey(b,"q")]=@1.4; }
    void (^band)(int,BCEQType,double,double,double)=^(int b,BCEQType t,double f,double g,double q){ v[bkey(b,"type")]=@((long long)t); v[bkey(b,"f")]=@(f); v[bkey(b,"g")]=@(g); v[bkey(b,"q")]=@(q); };
    switch(i){
        case 2: band(0,BCEQHighPass,80,0,.71); band(4,BCEQPeak,180,-1.5,1); band(6,BCEQPeak,350,-2,1.2); band(10,BCEQPeak,3000,2,1); band(14,BCEQHighShelf,10000,2,.7); break;
        case 3: band(0,BCEQHighPass,70,0,.71); band(4,BCEQPeak,150,2,.9); band(7,BCEQPeak,450,-2,1.2); band(10,BCEQPeak,3500,1.5,1); band(14,BCEQHighShelf,12000,1,.7); break;
        case 4: band(0,BCEQHighPass,90,0,.71); band(6,BCEQPeak,300,-2.5,1.4); band(11,BCEQPeak,4500,3,1.2); band(13,BCEQPeak,7000,-1.5,3); band(15,BCEQHighShelf,12000,1.5,.7); break;
        case 5: band(0,BCEQHighPass,120,0,.71); band(1,BCEQNotch,50,0,10); band(2,BCEQNotch,60,0,10); band(15,BCEQLowPass,15000,0,.71); break;
        case 6: band(0,BCEQHighPass,40,0,.71); band(10,BCEQPeak,2500,-4,.8); band(11,BCEQPeak,4000,-2,1); break;
    }
    [self setValues:v]; [self sync];
}
- (void)resetAll:(id)sender {
    obs_data_t *s=obs_source_get_settings(_filter); obs_data_clear(s); obs_data_release(s);
    obs_data_t *e=obs_data_create(); obs_source_update(_filter,e); obs_data_release(e);
    if(_changed) _changed();
    [self sync];
}
- (void)tick {
    obs_source_t *live=_stats?_stats():_filter; if(!live) live=_filter;
    BCAudioFXStats st; if(!BCAudioFXReadStats(live,&st)) return;
    for(int b=0;b<3;b++){ _gr[b].value=st.gr[b]; _gr[b].needsDisplay=YES; }
    obs_data_t *s=[self settings]; double mx=obs_data_get_double(s,"agc_max"); BOOL agc=obs_data_get_bool(s,"agc_on"); obs_data_release(s);
    _agcBar.max=mx; _agcBar.value=st.agcGain; _agcBar.needsDisplay=YES;
    _agcText.stringValue=agc?[NSString stringWithFormat:@"%+.1f dB",st.agcGain]:BCTr(@"apagada");
    _limBar.value=st.limiter; _limBar.needsDisplay=YES;
    _meterText.stringValue=[NSString stringWithFormat:BCTr(@"Pico entrada %6.1f dBFS    ·    Pico salida %6.1f dBFS    ·    Reducción  G %.1f  M %.1f  A %.1f dB"),
        fmax(-90,st.inDb),fmax(-90,st.outDb),st.gr[0],st.gr[1],st.gr[2]];
}
@end
