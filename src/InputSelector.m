#import "BCLanguage.h"
#import "ColorWell.h"
#import "Compositions.h"
#import "InputSelector.h"
#import "TitleDesigner.h"
#import "Graphics.h"
#import "GuestInput.h"
#import "Slides.h"
#import "NDI.h"
#import <AVFoundation/AVFoundation.h>

// This category is supplied by the bundled mac-avcapture module.
@interface AVCaptureDeviceFormat (MesaCaptureFormat)
@property (nonatomic, readonly) NSString *obsPropertyListInternalRepresentation;
@end

typedef NS_ENUM(NSInteger, InputPage) {
    Video, List, Camera, Desktop, Stream, Replay, Image, Colour, AudioFile, AudioDevice, Title, Browser, Call, Composition, BoigTitler, Slides
};
@interface InputSurface : NSView
@end
@implementation InputSurface
- (BOOL)isFlipped { return YES; }
@end

static NSColor *shade(CGFloat w) { return [NSColor colorWithWhite:w alpha:1]; }
static InputSurface *surface(NSView *parent, NSRect r, NSColor *c) {
    InputSurface *v = [[InputSurface alloc] initWithFrame:r];
    v.wantsLayer = YES;
    v.layer.backgroundColor = c.CGColor;
    [parent addSubview:v];
    return v;
}
static NSTextField *label(NSView *parent, NSString *value, NSRect r, CGFloat size, BOOL bold) {
    NSTextField *v = [NSTextField labelWithString:value];
    v.frame = r;
    v.font = [NSFont systemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
    v.textColor = bold ? NSColor.whiteColor : [NSColor colorWithWhite:.8 alpha:1];
    [parent addSubview:v];
    return v;
}
static NSTextField *field(NSView *parent, NSString *value, NSRect r) {
    NSTextField *v = [NSTextField textFieldWithString:value];
    v.frame = r;
    [parent addSubview:v];
    return v;
}
static NSButton *button(NSView *parent, NSString *title, NSRect r, id target, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:title target:target action:action];
    b.frame = r;
    [parent addSubview:b];
    return b;
}
static NSString *permission(AVMediaType type) {
    switch ([AVCaptureDevice authorizationStatusForMediaType:type]) {
        case AVAuthorizationStatusAuthorized: return BCTr(@"Permitido");
        case AVAuthorizationStatusNotDetermined: return BCTr(@"Sin solicitar");
        case AVAuthorizationStatusRestricted: return BCTr(@"Restringido");
        default: return BCTr(@"Denegado");
    }
}
static NSURL *webURL(NSString *s) {
    NSURL *url = [NSURL URLWithString:s];
    return url.host.length && [@[@"http",@"https"] containsObject:url.scheme.lowercaseString] ? url : nil;
}

@implementation MRInputSelector {
    MREngine *_engine;
    void (^_added)(MRInput *);
    NSArray<NSString *> *_names, *_symbols;
    NSMutableArray<NSButton *> *_tabs;
    NSMutableDictionary<NSNumber *, NSDictionary *> *_drafts;
    InputSurface *_root, *_form;
    NSTextField *_number, *_name, *_error;
    NSButton *_ok;
    NSMutableDictionary *_controls;
    NSMutableArray<NSString *> *_files;
    InputPage _page;
    CGFloat _y;
}
- (instancetype)initWithEngine:(MREngine *)engine added:(void (^)(MRInput *))added {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,842,621)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:panel])) return nil;
    _engine = engine;
    _added = [added copy];
    _names = @[@"Vídeo",@"Lista",@"Cámara",@"NDI / OMT / Escritorio",@"Stream / SRT",@"Instant Replay",@"Imagen",@"Color",@"Archivo de audio",@"Entrada de audio",@"Título",@"Web Browser",@"Boig Call",@"Composición",@"Boig Titler",@"Diapositivas"];
    _symbols = @[@"play.rectangle",@"list.bullet.rectangle",@"video",@"display.2",@"dot.radiowaves.left.and.right",@"gobackward",@"photo",@"paintpalette",@"music.note",@"waveform",@"textformat",@"globe",@"person.2",@"rectangle.split.3x3",@"sparkles.tv",@"rectangle.on.rectangle.angled"];
    _tabs = [NSMutableArray array];
    _drafts = [NSMutableDictionary dictionary];
    panel.title = @"Input Select";
    panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    panel.releasedWhenClosed = NO;
    _root = [[InputSurface alloc] initWithFrame:panel.contentView.bounds];
    panel.contentView = _root;
    InputSurface *side = surface(_root,NSMakeRect(0,0,216,562),shade(.105));
    label(side,BCTr(@"TIPO DE ENTRADA"),NSMakeRect(16,14,180,18),10,YES);
    for (NSInteger i=0; i<(NSInteger)_names.count; i++) {
        NSButton *b = button(side,BCTr(_names[i]),NSMakeRect(6,43+32*i,204,30),self,@selector(choose:));
        b.bordered = NO;
        b.alignment = NSTextAlignmentLeft;
        b.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        b.image = [NSImage imageWithSystemSymbolName:_symbols[i] accessibilityDescription:nil];
        b.imagePosition = NSImageLeading; b.imageHugsTitle = YES;
        b.wantsLayer = YES; b.layer.cornerRadius = 3;
        b.tag = i; [_tabs addObject:b];
    }
    InputSurface *footer = surface(_root,NSMakeRect(0,562,842,59),shade(.13));
    label(footer,BCTr(@"Número"),NSMakeRect(16,21,62,20),13,YES);
    _number = field(footer,@"",NSMakeRect(83,17,68,25));
    button(footer,BCTr(@"Cancelar"),NSMakeRect(615,14,105,32),self,@selector(cancel:)).keyEquivalent = @"\e";
    _ok = button(footer,@"OK",NSMakeRect(723,14,101,32),self,@selector(accept:));
    _ok.keyEquivalent = @"\r";
    _page = -1;
    return self;
}
- (void)presentFor:(NSWindow *)parent {
    if (self.window.isVisible) { [self.window makeKeyAndOrderFront:nil]; return; }
    _number.integerValue = self.replacing ? self.replacing.number : _engine.availableInputNumber;
    _number.enabled = !self.replacing;
    self.window.title = self.replacing ? [NSString stringWithFormat:BCTr(@"Cambiar entrada %ld · %@"),(long)self.replacing.number,self.replacing.title] : @"Input Select";
    _ok.title = self.replacing ? BCTr(@"Cambiar") : @"OK";
    if (self.replacing) { [self selectPage:[self pageForInput:self.replacing]]; [self prefill:self.replacing]; }
    else [self selectPage:Video];
    NSPanel *w = (NSPanel *)self.window; w.level = NSFloatingWindowLevel;
    NSRect f = w.frame; f.origin = NSMakePoint(NSMidX(parent.frame)-f.size.width/2, NSMidY(parent.frame)-f.size.height/2);
    [w setFrame:f display:NO]; [w makeKeyAndOrderFront:nil];
}
- (void)cancel:(id)sender { [self.window close]; }
- (void)choose:(NSButton *)sender {
    // Boig Titler no es un formulario: abre directamente el diseñador de rótulos y gráficos animados.
    if (sender.tag == BoigTitler) { [self cancel:nil]; [BCTitleDesigner.shared showGallery]; return; }
    [self selectPage:sender.tag];
}
- (void)row:(NSString *)title {
    label(_form,title,NSMakeRect(25,_y+4,145,22),13,NO);
}
- (NSTextField *)text:(NSString *)key title:(NSString *)title value:(NSString *)value {
    [self row:title];
    NSTextField *f = field(_form,value,NSMakeRect(171,_y,424,25));
    _controls[key] = f; _y += 36; return f;
}
- (NSPopUpButton *)menu:(NSString *)key title:(NSString *)title items:(NSArray *)items action:(SEL)action {
    [self row:title];
    NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(168,_y-1,432,27) pullsDown:NO];
    [p addItemsWithTitles:items]; if ([key isEqual:@"comp.style"]) BCLocalizeOptions(p); p.target = self; p.action = action;
    [_form addSubview:p]; _controls[key] = p; _y += 36; return p;
}
- (void)devices:(NSString *)key title:(NSString *)title kind:(MRInputKind)kind action:(SEL)action {
    NSPopUpButton *p = [self menu:key title:title items:@[] action:action];
    for (NSDictionary *device in [_engine availableDevicesForKind:kind]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:device[@"name"] action:nil keyEquivalent:@""];
        item.representedObject = device; [p.menu addItem:item];
    }
    if (!p.numberOfItems) { [p addItemWithTitle:BCTr(@"Ningún dispositivo disponible")]; p.enabled = NO; }
    [p selectItemAtIndex:0];
}
- (void)check:(NSString *)key title:(NSString *)title on:(BOOL)on {
    NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
    b.frame = NSMakeRect(171,_y,424,24); b.state = on; [_form addSubview:b]; _controls[key] = b; _y += 34;
}
- (void)note:(NSString *)text {
    NSTextField *f = [NSTextField wrappingLabelWithString:text];
    f.font = [NSFont systemFontOfSize:12]; f.textColor = NSColor.secondaryLabelColor;
    f.frame = NSMakeRect(25,_y,570,48); [_form addSubview:f]; _y += 49;
}
- (void)selectPage:(InputPage)page {
    if (_form) [_form removeFromSuperview];
    _page = page;
    for (NSButton *b in _tabs) {
        b.layer.backgroundColor = b.tag == page ? [NSColor colorWithRed:.055 green:.39 blue:.21 alpha:1].CGColor : NSColor.clearColor.CGColor;
        b.contentTintColor = b.tag == page ? NSColor.whiteColor : [NSColor colorWithWhite:.87 alpha:1];
    }
    _ok.enabled = page != Replay;
    NSDictionary *draft = _drafts[@(page)];
    if (draft) {
        _form = draft[@"form"]; _controls = draft[@"controls"]; _files = draft[@"files"];
        _name = _controls[@"name"]; _error = _controls[@"error"]; _error.stringValue = @"";
        [_root addSubview:_form]; if (page == Camera) [self permissionLabels]; return;
    }
    _form = surface(_root,NSMakeRect(216,0,626,562),shade(.155));
    _files = [NSMutableArray array]; _controls = [NSMutableDictionary dictionary];
    _drafts[@(page)] = @{@"form":_form,@"controls":_controls,@"files":_files};
    label(_form,page == Call ? BCTr(@"Boig Call · Invitados") : BCTr(_names[page]),NSMakeRect(24,16,576,31),23,YES);
    surface(_form,NSMakeRect(24,57,574,1),shade(.26));
    _y = 75;
    _name = [self text:@"name" title:BCTr(@"Nombre en la mesa") value:@""];
    _name.placeholderString = BCTr(@"Automático");
    switch (page) {
        case BoigTitler: break;   // no tiene formulario: choose: abre el diseñador
        case Composition: {
            NSArray *templates=BCCompositionTemplates();
            NSPopUpButton *tp=[self menu:@"comp.template" title:BCTr(@"Plantilla") items:@[] action:@selector(compositionChanged:)];
            for(NSDictionary *t in templates){ [tp addItemWithTitle:[NSString stringWithFormat:BCTr(@"%@ · %@ personas"),t[@"name"],t[@"slots"]]]; tp.lastItem.representedObject=t[@"id"]; }
            [self menu:@"comp.style" title:BCTr(@"Estilo del fondo") items:[BCCompositionStyles() subarrayWithRange:NSMakeRange(0,5)] action:@selector(compositionChanged:)];
            // Borde y esquinas: color del filo/borde, grosor (0 = solo el filo de la tarjeta) y radio.
            [self row:BCTr(@"Borde y esquinas")];
            NSColorWell *bw=[[BCColorWell alloc] initWithFrame:NSMakeRect(171,_y,48,25)]; bw.color=NSColor.whiteColor; [_form addSubview:bw]; _controls[@"comp.borderColor"]=bw;
            NSTextField *gw=field(_form,@"0",NSMakeRect(228,_y,40,25)); _controls[@"comp.borderWidth"]=gw; gw.toolTip=BCTr(@"Grosor del borde en px (0 = solo el filo)");
            label(_form,@"px",NSMakeRect(271,_y+4,24,20),12,NO);
            NSButton *rd=[NSButton checkboxWithTitle:BCTr(@"Esquinas redondeadas") target:nil action:nil]; rd.frame=NSMakeRect(304,_y+1,172,22); rd.state=NSControlStateValueOn;
            [_form addSubview:rd]; _controls[@"comp.rounded"]=rd;
            NSTextField *rw=field(_form,@"18",NSMakeRect(478,_y,40,25)); _controls[@"comp.radius"]=rw; rw.toolTip=BCTr(@"Radio de las esquinas en px");
            label(_form,@"px",NSMakeRect(521,_y+4,24,20),12,NO);
            _y+=36;
            NSTextField *about=[NSTextField labelWithString:@""]; about.frame=NSMakeRect(171,_y-6,424,18); about.font=[NSFont systemFontOfSize:11.5];
            about.textColor=NSColor.secondaryLabelColor; [_form addSubview:about]; _controls[@"comp.about"]=about; _y+=16;
            for(int k=0;k<4;k++){
                NSImageView *iv=[[NSImageView alloc] initWithFrame:NSMakeRect(25+k*144,_y,136,76)]; iv.imageScaling=NSImageScaleProportionallyUpOrDown;
                iv.wantsLayer=YES; iv.layer.cornerRadius=4; iv.layer.masksToBounds=YES; [_form addSubview:iv]; _controls[[NSString stringWithFormat:@"comp.thumb%d",k]]=iv;
                NSTextField *l=[NSTextField labelWithString:@""]; l.frame=NSMakeRect(25+k*144,_y+78,136,16); l.font=[NSFont systemFontOfSize:10.5];
                l.textColor=NSColor.secondaryLabelColor; l.alignment=NSTextAlignmentCenter; l.lineBreakMode=NSLineBreakByTruncatingTail;
                [_form addSubview:l]; _controls[[NSString stringWithFormat:@"comp.shot%d",k]]=l;
            }
            _y+=102;
            NSMutableArray *names=[@[BCTr(@"Sin asignar")] mutableCopy], *nums=[@[@0] mutableCopy];
            for(MRInput *i in _engine.inputs) if(i.kind!=MRInputKindAudio && !BCCompositionInfo(i)){ [names addObject:[NSString stringWithFormat:@"%ld · %@",(long)i.number,i.title]]; [nums addObject:@(i.number)]; }
            for(NSDictionary *c in BCCompositionScreenChoices()){ [names addObject:c[@"name"]]; [nums addObject:c[@"value"]]; }
            NSArray *letters=BCCompositionLetters();
            for(NSUInteger k=0;k<letters.count;k++){
                NSString *L=letters[k];
                NSTextField *lab=label(_form,[NSString stringWithFormat:BCTr(@"Hueco %@"),L],NSMakeRect(25,_y+4,140,20),13,NO); _controls[[@"comp.label" stringByAppendingString:L]]=lab;
                NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(168,_y-1,320,27) pullsDown:NO];
                for(NSUInteger j=0;j<names.count;j++){ [p addItemWithTitle:names[j]]; p.lastItem.representedObject=nums[j]; }
                if(k+1<nums.count && [nums[k+1] integerValue]>0) [p selectItemAtIndex:k+1];
                [_form addSubview:p]; _controls[[@"comp.slot" stringByAppendingString:L]]=p;
                NSButton *ck=[NSButton checkboxWithTitle:BCTr(@"Croma") target:nil action:nil]; ck.frame=NSMakeRect(500,_y+1,96,22);
                ck.toolTip=BCTr(@"Quita el fondo verde de esta entrada y la deja sin tarjeta ni esquinas.");
                [_form addSubview:ck]; _controls[[@"comp.chroma" stringByAppendingString:L]]=ck;
                _y+=31;
            }
            [self compositionChanged:nil];
            NSTextField *n=[NSTextField wrappingLabelWithString:BCTr(@"Crea una entrada por toma, agrupadas. Usa Merge entre tomas para que cada cámara se deslice a su sitio. Puedes cambiar A–F, el estilo y el croma después, en los ajustes de cualquier toma.")];
            n.font=[NSFont systemFontOfSize:11.5]; n.textColor=NSColor.secondaryLabelColor; n.frame=NSMakeRect(25,_y+2,570,34); [_form addSubview:n];
            break;
        }
        case Video: case List: case Image: case AudioFile: case Slides: {
            [self row:BCTr(@"Archivos")];
            button(_form,BCTr(@"Elegir archivos…"),NSMakeRect(165,_y-4,164,31),self,@selector(browse:));
            button(_form,BCTr(@"Quitar selección"),NSMakeRect(436,_y-4,164,31),self,@selector(removeFile:)); _y += 36;
            NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(25,_y,573,152)];
            NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.bounds];
            NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"file"]; col.width = 550;
            [table addTableColumn:col]; table.headerView = nil; table.rowHeight = 24;
            table.dataSource = (id)self; table.delegate = (id)self;
            scroll.documentView = table; scroll.hasVerticalScroller = YES; scroll.borderType = NSBezelBorder;
            [_form addSubview:scroll]; _controls[@"table"] = table; _y += 162;
            if (page == List || page == Slides) {
                button(_form,BCTr(@"Subir"),NSMakeRect(22,_y,76,28),self,@selector(moveFile:)).tag = -1;
                button(_form,BCTr(@"Bajar"),NSMakeRect(99,_y,76,28),self,@selector(moveFile:)).tag = 1; _y += 33;
            }
            if (page == Slides) {
                [self note:BCTr(@"PDF, PowerPoint o Keynote (se convierten con Keynote), imágenes PNG/JPG/HEIC o una carpeta con la secuencia. Todo queda en una sola entrada: pasa de diapositiva con ◀ ▶ en la caja, Av Pág / Re Pág (o el mando de presentaciones) y desde la IA.")];
                break;
            }
            if (page != Image) [self check:@"loop" title:page == List ? BCTr(@"Repetir la lista completa") : BCTr(@"Reproducir en bucle") on:NO];
            [self note:page == List ? BCTr(@"Los archivos se reproducen en orden dentro de una sola entrada.") : BCTr(@"Cada archivo seleccionado crea una entrada propia en la mesa.")];
            break;
        }
        case Camera:
            [self devices:@"device" title:BCTr(@"Dispositivo de vídeo") kind:MRInputKindCamera action:@selector(cameraChanged:)];
            [self menu:@"port" title:BCTr(@"Entrada de vídeo") items:@[BCTr(@"Puerto publicado por el dispositivo")] action:NULL].enabled = NO;
            [self menu:@"resolution" title:BCTr(@"Resolución") items:@[] action:@selector(resolutionChanged:)];
            [self menu:@"format" title:BCTr(@"Formato de vídeo") items:@[] action:@selector(formatChanged:)];
            [self menu:@"fps" title:BCTr(@"Fotogramas/s") items:@[] action:NULL];
            [self menu:@"audioMode" title:BCTr(@"Entrada de audio") items:@[BCTr(@"Audio de la cámara"),BCTr(@"Dispositivo independiente"),BCTr(@"Sin audio")] action:@selector(audioChanged:)];
            [self devices:@"audio" title:BCTr(@"Dispositivo de audio") kind:MRInputKindAudio action:NULL];
            [self cameraChanged:nil]; [self audioChanged:nil];
            _controls[@"permissions"] = label(_form,@"",NSMakeRect(25,_y+4,570,22),12,NO); [self permissionLabels]; break;
        case Desktop:
            [self menu:@"method" title:BCTr(@"Método") items:@[BCTr(@"Captura local de pantalla"),BCTr(@"Fuente NDI de la red")] action:@selector(methodChanged:)];
            [self devices:@"display" title:BCTr(@"Pantalla") kind:MRInputKindScreen action:NULL];
            [self check:@"cursor" title:BCTr(@"Incluir el puntero") on:YES];
            {   // NDI: lista de fuentes vistas en la red (se puede escribir el nombre a mano)
                [self row:BCTr(@"Fuente NDI")];
                NSComboBox *cb = [[NSComboBox alloc] initWithFrame:NSMakeRect(171,_y,330,26)]; cb.completes = YES; cb.numberOfVisibleItems = 12;
                [_form addSubview:cb]; _controls[@"ndi"] = cb;
                button(_form,BCTr(@"Buscar"),NSMakeRect(505,_y-2,95,31),self,@selector(refreshNDI:)); _y += 36;
                [self check:@"ndiLow" title:BCTr(@"Calidad reducida (para wifi o redes lentas)") on:NO];
            }
            [self note:BCNDIAvailable() ? BCTr(@"NDI recibe vídeo y audio de otros equipos de tu red (cámaras PTZ, otro ordenador, móvil con NDI HX). El audio entra en el mezclador como cualquier entrada.")
                                        : [BCTr(@"NDI no está instalado en este Mac. ") stringByAppendingString:BCNDIMissingHint()]];
            [BCNDI.shared startDiscovery]; [self refreshNDI:nil]; [self methodChanged:nil];
            break;
        case Stream:
            [self text:@"url" title:BCTr(@"URL de entrada") value:@""].placeholderString = BCTr(@"srt://host:puerto o rtsp://host/ruta");
            [self note:BCTr(@"Para SRT puedes indicar mode=caller o mode=listener y la latencia en la URL de recepción.")]; break;
        case Replay:
            [self note:BCTr(@"La repetición instantánea requiere el módulo de captura continua y el editor de jugadas previstos para el bloque 5.")]; break;
        case Colour: {
            [self row:BCTr(@"Color de fondo")]; NSColorWell *well = [[BCColorWell alloc] initWithFrame:NSMakeRect(171,_y,112,30)];
            well.color = [NSColor colorWithRed:.13 green:.37 blue:.55 alpha:1]; [_form addSubview:well]; _controls[@"colour"] = well; break;
        }
        case AudioDevice:
            [self devices:@"audio" title:BCTr(@"Micrófono o interfaz") kind:MRInputKindAudio action:NULL];
            [self note:[BCTr(@"Permiso de micrófono · ") stringByAppendingString:permission(AVMediaTypeAudio)]]; break;
        case Title: {
            [self text:@"text" title:BCTr(@"Texto") value:@""];
            [self menu:@"size" title:BCTr(@"Tamaño de letra") items:@[@"48",@"64",@"72",@"96",@"120",@"144"] action:NULL]; [_controls[@"size"] selectItemWithTitle:@"96"];
            [self note:BCTr(@"Texto fijo, sin animación. Para inferiores, tickers, cuentas atrás y gráficos animados usa Boig Titler.")];
            button(_form,BCTr(@"Abrir Boig Titler…"),NSMakeRect(168,_y,190,31),self,@selector(openTitler:)); _y += 40;
            break;
        }
        case Browser:
            [self text:@"url" title:BCTr(@"Dirección web") value:@""].placeholderString = @"https://";
            [self text:@"width" title:BCTr(@"Ancho (px)") value:@"1920"]; [self text:@"height" title:BCTr(@"Alto (px)") value:@"1080"];
            {
                NSButton *b = [NSButton checkboxWithTitle:BCTr(@"Navegador completo (motor Safari): pestañas, atrás/adelante y sesiones guardadas") target:nil action:nil];
                b.frame = NSMakeRect(165, _y, 440, 24); b.state = NSControlStateValueOn; [_form addSubview:b]; _controls[@"safari"] = b; _y += 32;
                [self note:BCTr(@"Con el motor Safari el sonido de la web sale por los altavoces, no por el mezclador. Para rótulos web o páginas con audio en el directo, desmárcalo.")];
            }
            break;
        case Call:
        {
            [self menu:@"callMode" title:BCTr(@"Conexión") items:@[BCTr(@"Crear invitación"),BCTr(@"Usar enlace del invitado o de recepción")] action:@selector(callChanged:)];
            [self text:@"url" title:BCTr(@"Enlace existente") value:@""].placeholderString = BCTr(@"https://invitados.iahoraquehago.com/?room=…&push=…  o  …&view=…");
            [self row:BCTr(@"Sala")];
            NSPopUpButton *rm = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(168,_y-1,212,27) pullsDown:NO];
            [rm addItemsWithTitles:@[BCTr(@"Nueva para este invitado"),BCTr(@"Sala fija de la mesa")]]; rm.target = self; rm.action = @selector(callChanged:);
            [_form addSubview:rm]; _controls[@"roomMode"] = rm;
            NSString *fixed = [NSUserDefaults.standardUserDefaults stringForKey:@"BoigCallRoom"];
            if (!fixed.length) fixed = [@"bc" stringByAppendingString:[[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] substringToIndex:20].lowercaseString];
            NSTextField *rf = field(_form,fixed,NSMakeRect(386,_y,209,25)); rf.toolTip = BCTr(@"Nombre de la sala fija (letras, números y _; máx. 30)"); _controls[@"room"] = rf;
            _y += 36;
            NSTextField *pw = [self text:@"password" title:BCTr(@"Contraseña de sala") value:[NSUserDefaults.standardUserDefaults stringForKey:@"BoigCallPassword"] ?: @""];
            pw.placeholderString = BCTr(@"Opcional · cifra la sala");
            [self row:BCTr(@"Calidad del invitado")];
            NSPopUpButton *q = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(168,_y-1,212,27) pullsDown:NO];
            [q addItemsWithTitles:@[BCTr(@"1080p · alta"),BCTr(@"720p · equilibrada"),BCTr(@"360p · ligera")]]; [q selectItemAtIndex:1];
            [_form addSubview:q]; _controls[@"quality"] = q;
            NSTextField *br = field(_form,@"",NSMakeRect(386,_y,209,25)); br.placeholderString = BCTr(@"Bitrate kbps (auto)"); _controls[@"bitrate"] = br;
            _y += 36;
            NSArray *checks = @[@[@"record",BCTr(@"Grabación local del invitado"),@YES],@[@"screenshare",BCTr(@"Botón compartir pantalla"),@YES],
                                @[@"returnVideo",BCTr(@"Retorno con imagen del Programa"),@YES],@[@"proaudio",BCTr(@"Audio de estudio (con auriculares)"),@NO]];
            for (NSUInteger k = 0; k < checks.count; k++) {
                NSButton *b = [NSButton checkboxWithTitle:checks[k][1] target:nil action:nil];
                b.frame = NSMakeRect(k % 2 ? 386 : 171, _y + (k / 2) * 28, 215, 24); b.state = [checks[k][2] boolValue]; [_form addSubview:b]; _controls[checks[k][0]] = b;
            }
            [_controls[@"proaudio"] setToolTip:BCTr(@"Desactiva cancelación de eco y supresión de ruido: solo si el invitado usa auriculares.")];
            _y += 60;
            [self text:@"extra" title:BCTr(@"Parámetros avanzados") value:@""].placeholderString = BCTr(@"Extra para el invitado: &denoise=0&mirror …");
            [self callChanged:nil];
            [self note:BCTr(@"Se copia la invitación al portapapeles. En la caja de la entrada tendrás Invitación, Dirección (control de la sala) y Abrir sala.")]; break;
        }
    }
    _error = label(_form,@"",NSMakeRect(25,451,578,36),12,NO);
    _error.textColor = NSColor.systemOrangeColor; _error.maximumNumberOfLines = 2; _error.lineBreakMode = NSLineBreakByWordWrapping;
    _controls[@"error"] = _error;
}
- (void)methodChanged:(id)sender {
    BOOL ndi = [_controls[@"method"] indexOfSelectedItem] == 1;
    for (NSString *k in @[@"display", @"cursor"]) [_controls[k] setEnabled:!ndi];
    for (NSString *k in @[@"ndi", @"ndiLow"]) [_controls[k] setEnabled:ndi];
}
- (void)refreshNDI:(id)sender {
    NSComboBox *cb = _controls[@"ndi"]; if (!cb) return;
    NSArray *names = BCNDI.shared.sources;
    [cb removeAllItems]; [cb addItemsWithObjectValues:names];
    if (!cb.stringValue.length && names.count) cb.stringValue = names.firstObject;
    if (sender) cb.placeholderString = names.count ? [NSString stringWithFormat:BCTr(@"%lu fuentes en la red"), (unsigned long)names.count] : BCTr(@"Buscando… vuelve a pulsar en unos segundos");
    else if (!names.count) { cb.placeholderString = BCTr(@"Buscando fuentes NDI…"); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (self->_controls[@"ndi"] == cb && !cb.stringValue.length) [self refreshNDI:@YES]; }); }
}
- (NSDictionary *)selected:(NSString *)key { return [_controls[key] selectedItem].representedObject; }
- (void)openTitler:(id)sender { [self cancel:nil]; [BCTitleDesigner.shared showGallery]; }
- (NSString *)value:(NSString *)key {
    return [[_controls[key] stringValue] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
- (void)permissionLabels {
    [_controls[@"permissions"] setStringValue:[NSString stringWithFormat:BCTr(@"Permisos de macOS     Cámara · %@      Micrófono · %@"),permission(AVMediaTypeVideo),permission(AVMediaTypeAudio)]];
}
- (void)compositionChanged:(id)sender {
    NSString *tid=[_controls[@"comp.template"] selectedItem].representedObject; NSDictionary *t=BCCompositionTemplate(tid); if(!t) return;
    NSString *style=[[_controls[@"comp.style"] selectedItem] representedObject] ?: @"Noche";
    ((NSTextField *)_controls[@"comp.about"]).stringValue=t[@"about"];
    NSArray *shots=t[@"shots"];
    for(NSUInteger k=0;k<4;k++){
        NSImageView *iv=_controls[[NSString stringWithFormat:@"comp.thumb%lu",(unsigned long)k]]; NSTextField *l=_controls[[NSString stringWithFormat:@"comp.shot%lu",(unsigned long)k]];
        iv.hidden=l.hidden=k>=shots.count; if(k>=shots.count) continue;
        iv.image=BCCompositionThumbnail(tid,k,style,NSMakeSize(136,76)); l.stringValue=shots[k][@"name"];
    }
    NSUInteger n=[t[@"slots"] unsignedIntegerValue], k=0;
    for(NSString *L in BCCompositionLetters()){
        BOOL hide=k++>=n;
        for(NSString *pre in @[@"comp.label",@"comp.slot",@"comp.chroma"]) ((NSView *)_controls[[pre stringByAppendingString:L]]).hidden=hide;
    }
}
- (void)audioChanged:(id)sender {
    NSPopUpButton *devices = _controls[@"audio"];
    NSInteger mode = [_controls[@"audioMode"] indexOfSelectedItem];
    NSMenuItem *placeholder = [devices.menu itemWithTag:-1];
    if (placeholder) [devices.menu removeItem:placeholder];
    if (mode == 1) {
        NSDictionary *previous = _controls[@"externalChoice"];
        if (previous) [devices selectItemAtIndex:[devices indexOfItemWithRepresentedObject:previous]];
        if (devices.indexOfSelectedItem < 0) [devices selectItemAtIndex:0];
        devices.enabled = [self selected:@"audio"] != nil;
        return;
    }
    if ([self selected:@"audio"]) _controls[@"externalChoice"] = [self selected:@"audio"];
    NSString *title = mode == 0 ? BCTr(@"Integrado en la señal de vídeo") : BCTr(@"Desactivado");
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.tag = -1; [devices.menu addItem:item]; [devices selectItem:item]; devices.enabled = NO;
}
- (void)callChanged:(id)sender {
    BOOL create = [_controls[@"callMode"] indexOfSelectedItem] == 0;
    [_controls[@"url"] setEnabled:!create];
    for (NSString *k in @[@"roomMode",@"password",@"quality",@"bitrate",@"record",@"screenshare",@"proaudio",@"extra"]) [_controls[k] setEnabled:create];
    [_controls[@"room"] setEnabled:create && [_controls[@"roomMode"] indexOfSelectedItem] == 1];
}
- (AVCaptureDevice *)camera {
    NSString *uid = [self selected:@"device"][@"id"];
    return uid ? [AVCaptureDevice deviceWithUniqueID:uid] : nil;
}
static NSString *dimensions(AVCaptureDeviceFormat *f) {
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(f.formatDescription);
    return [NSString stringWithFormat:@"%d × %d",size.width,size.height];
}
- (void)cameraChanged:(id)sender {
    NSPopUpButton *res = _controls[@"resolution"]; [res removeAllItems];
    [res addItemWithTitle:BCTr(@"Automática")];
    for (AVCaptureDeviceFormat *f in self.camera.formats) {
        if (![f respondsToSelector:@selector(obsPropertyListInternalRepresentation)] || !f.videoSupportedFrameRateRanges.count) continue;
        NSString *size = dimensions(f); if (![res itemWithTitle:size]) [res addItemWithTitle:size];
    }
    res.enabled = res.numberOfItems > 1; [self resolutionChanged:nil];
}
- (void)resolutionChanged:(id)sender {
    NSPopUpButton *res = _controls[@"resolution"], *format = _controls[@"format"]; [format removeAllItems];
    for (AVCaptureDeviceFormat *f in self.camera.formats) {
        if (![res.titleOfSelectedItem isEqual:dimensions(f)] || !f.videoSupportedFrameRateRanges.count || ![f respondsToSelector:@selector(obsPropertyListInternalRepresentation)]) continue;
        NSString *key = f.obsPropertyListInternalRepresentation;
        if (!key.length || [format.itemArray indexOfObjectPassingTest:^BOOL(NSMenuItem *i, NSUInteger n, BOOL *stop) {
            return [i.representedObject[@"key"] isEqual:key];
        }] != NSNotFound) continue;
        FourCharCode c = CMFormatDescriptionGetMediaSubType(f.formatDescription);
        AVFrameRateRange *range = f.videoSupportedFrameRateRanges.firstObject;
        NSString *name = [NSString stringWithFormat:@"%c%c%c%c   ·   %.2f – %.2f fps",(int)(c>>24),(int)(c>>16)&255,(int)(c>>8)&255,(int)c&255,range.minFrameRate,range.maxFrameRate];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:name action:nil keyEquivalent:@""];
        item.representedObject = @{@"key":key,@"format":f}; [format.menu addItem:item];
    }
    if (!format.numberOfItems) [format addItemWithTitle:BCTr(@"Automático")];
    [format selectItemAtIndex:0]; format.enabled = [self selected:@"format"] != nil; [self formatChanged:nil];
}
- (void)formatChanged:(id)sender {
    NSPopUpButton *fps = _controls[@"fps"]; [fps removeAllItems];
    AVCaptureDeviceFormat *format = [self selected:@"format"][@"format"];
    for (AVFrameRateRange *range in format.videoSupportedFrameRateRanges) {
        NSMutableArray *times = [NSMutableArray arrayWithObjects:[NSValue valueWithCMTime:range.maxFrameDuration], [NSValue valueWithCMTime:range.minFrameDuration], nil];
        for (NSNumber *n in @[@24,@25,@30,@50,@60,@120,@240,@24000,@30000,@60000]) {
            CMTime t = CMTimeMake(n.intValue >= 1000 ? 1001 : 1,n.intValue);
            if (CMTimeCompare(t,range.minFrameDuration)>=0 && CMTimeCompare(t,range.maxFrameDuration)<=0) [times addObject:[NSValue valueWithCMTime:t]];
        }
        for (NSValue *v in times) {
            CMTime t = v.CMTimeValue; if (t.value <= 0 || t.timescale <= 0) continue;
            NSString *title = [NSString stringWithFormat:@"%.2f",1.0/CMTimeGetSeconds(t)];
            if (![fps itemWithTitle:title]) { [fps addItemWithTitle:title]; fps.lastItem.representedObject = @{@"numerator":@(t.timescale),@"denominator":@(t.value)}; }
        }
    }
    if (!fps.numberOfItems) [fps addItemWithTitle:BCTr(@"Automáticos")];
    if ([fps itemWithTitle:@"29.97"]) [fps selectItemWithTitle:@"29.97"];
    else if ([fps itemWithTitle:@"30.00"]) [fps selectItemWithTitle:@"30.00"];
    fps.enabled = [self selected:@"fps"] != nil;
}
- (NSArray *)filesForTable:(NSTableView *)t {
    for (NSDictionary *d in _drafts.allValues) if (d[@"controls"][@"table"] == t) return d[@"files"];
    return @[];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return [self filesForTable:t].count; }
- (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    return [NSString stringWithFormat:@"%02ld    %@",(long)row+1, [[self filesForTable:t][row] lastPathComponent]];
}
- (void)browse:(id)sender {
    NSOpenPanel *p = [NSOpenPanel openPanel]; p.allowsMultipleSelection = YES; p.canChooseDirectories = NO;
    if (_page == Slides) { p.allowedFileTypes = BCSlideFileTypes(); p.canChooseDirectories = YES; }
    else if (_page == Image) p.allowedFileTypes = @[@"public.image"];
    else if (_page == AudioFile) p.allowedFileTypes = @[@"public.audio",@"flac",@"ogg",@"opus"];
    else p.allowedFileTypes = @[@"public.movie",@"public.audio",@"mkv",@"webm",@"mxf",@"ts",@"flv",@"avi",@"ogg",@"flac"];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result){
        if (result != NSModalResponseOK) return;
        for (NSURL *u in p.URLs) [self->_files addObject:u.path];
        [self->_controls[@"table"] reloadData];
    }];
}
- (void)removeFile:(id)sender {
    NSTableView *table = _controls[@"table"]; NSInteger i = table.selectedRow;
    if (i>=0 && i < (NSInteger)_files.count) { [_files removeObjectAtIndex:i]; [table reloadData]; }
}
- (void)moveFile:(NSButton *)sender {
    NSTableView *table = _controls[@"table"]; NSInteger from = table.selectedRow, to = from+sender.tag;
    if (from<0 || to<0 || to >= (NSInteger)_files.count) return;
    [_files exchangeObjectAtIndex:from withObjectAtIndex:to]; [table reloadData];
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:to] byExtendingSelection:NO];
}
- (BOOL)allowMedia:(AVMediaType)type {
    AVAuthorizationStatus s = [AVCaptureDevice authorizationStatusForMediaType:type];
    if (s == AVAuthorizationStatusAuthorized) return YES;
    NSString *device = [type isEqual:AVMediaTypeVideo] ? BCTr(@"cámara") : BCTr(@"micrófono");
    if (s == AVAuthorizationStatusNotDetermined) {
        _error.stringValue = BCTr(@"Responde al permiso de macOS y vuelve a pulsar OK.");
        [AVCaptureDevice requestAccessForMediaType:type completionHandler:^(BOOL granted){
            dispatch_async(dispatch_get_main_queue(),^{ if (self->_page == Camera) [self permissionLabels]; });
        }];
    } else _error.stringValue = [NSString stringWithFormat:BCTr(@"Activa el permiso de %@ en Privacidad y seguridad de macOS."),device];
    return NO;
}
static NSInteger positive(NSString *value) {
    NSScanner *s = [NSScanner scannerWithString:value]; NSInteger n = 0;
    return [s scanInteger:&n] && s.isAtEnd && n > 0 && n < NSIntegerMax ? n : 0;
}
static NSURL *ninja(NSArray<NSURLQueryItem *> *items) {
    return MRGuestURL(items);
}
#pragma mark «Cambiar…»: abrir con lo que la entrada ya tiene
static BOOL pickDevice(NSPopUpButton *p, NSString *uid) {
    if (![uid isKindOfClass:NSString.class] || !uid.length) return NO;
    for (NSMenuItem *it in p.itemArray)
        if ([it.representedObject isKindOfClass:NSDictionary.class] && [it.representedObject[@"id"] isEqual:uid]) { [p selectItem:it]; return YES; }
    return NO;
}
- (InputPage)pageForInput:(MRInput *)i {
    NSDictionary *s = i.settingsSnapshot;
    switch (i.kind) {
        case MRInputKindCamera: return Camera;
        case MRInputKindVideoFile: return i.listFiles.count || [s[@"mesaList"] count] ? List : Video;
        case MRInputKindImage: return BCIsSlidesInput(s) ? Slides : Image;
        case MRInputKindColour: return Colour;
        case MRInputKindScreen: return Desktop;
        case MRInputKindBrowser: return [s[@"mesaVideoCall"] boolValue] ? Call : Browser;
        case MRInputKindAudio: return AudioDevice;
        case MRInputKindTitle: return Title;
        case MRInputKindSRT: return Stream;
        default: return Video;
    }
}
- (void)prefill:(MRInput *)inp {
    NSDictionary *s = inp.settingsSnapshot ?: @{};
    _name.stringValue = inp.title ?: @"";
    switch (_page) {
        case Camera: {
            if (pickDevice(_controls[@"device"], s[@"device"])) [self cameraChanged:nil];
            else if ([s[@"device"] length]) _error.stringValue = [NSString stringWithFormat:BCTr(@"La cámara de ahora (%@) no está conectada: elige otra."), s[@"device_name"] ?: BCTr(@"sin nombre")];
            NSString *fmt = s[@"supported_format"];
            if (![s[@"use_preset"] ?: @YES boolValue] && [fmt isKindOfClass:NSString.class] && fmt.length) {
                NSString *dims = nil;
                for (AVCaptureDeviceFormat *f in self.camera.formats)
                    if ([f respondsToSelector:@selector(obsPropertyListInternalRepresentation)] && [f.obsPropertyListInternalRepresentation isEqual:fmt]) { dims = dimensions(f); break; }
                NSPopUpButton *res = _controls[@"resolution"], *format = _controls[@"format"], *fps = _controls[@"fps"];
                if (dims && [res itemWithTitle:dims]) {
                    [res selectItemWithTitle:dims]; [self resolutionChanged:nil];
                    for (NSMenuItem *it in format.itemArray) if ([it.representedObject[@"key"] isEqual:fmt]) { [format selectItem:it]; [self formatChanged:nil]; break; }
                    NSDictionary *fr = s[@"frame_rate"];
                    if ([fr isKindOfClass:NSDictionary.class] && [fr[@"denominator"] doubleValue] > 0) {
                        double want = [fr[@"numerator"] doubleValue] / [fr[@"denominator"] doubleValue];
                        for (NSMenuItem *it in fps.itemArray) {
                            NSDictionary *r = it.representedObject;
                            if ([r[@"denominator"] doubleValue] > 0 && fabs([r[@"numerator"] doubleValue] / [r[@"denominator"] doubleValue] - want) < 0.01) { [fps selectItem:it]; break; }
                        }
                    }
                }
            }
            NSPopUpButton *am = _controls[@"audioMode"]; NSString *ad = s[@"mesaAudioDevice"];
            if ([ad isKindOfClass:NSString.class] && ad.length) { [am selectItemAtIndex:1]; [self audioChanged:nil]; pickDevice(_controls[@"audio"], ad); }
            else { [am selectItemAtIndex:[s[@"enable_audio"] isEqual:@NO] ? 2 : 0]; [self audioChanged:nil]; }
            break;
        }
        case Slides: {
            [_files addObjectsFromArray:BCSlideSources(s)];
            [_controls[@"table"] reloadData];
            break;
        }
        case Video: case Image: case AudioFile: {
            NSString *f = s[@"local_file"] ?: s[@"file"];
            if ([f isKindOfClass:NSString.class] && f.length) { [_files addObject:f]; [_controls[@"table"] reloadData]; }
            if (_controls[@"loop"]) [_controls[@"loop"] setState:[s[@"looping"] boolValue]];
            break;
        }
        case List: {
            NSArray *l = inp.listFiles.count ? inp.listFiles : s[@"mesaList"];
            if ([l isKindOfClass:NSArray.class]) [_files addObjectsFromArray:l];
            [_controls[@"table"] reloadData]; [_controls[@"loop"] setState:[_engine isLoop:inp]];
            break;
        }
        case Desktop:
            if ([s[@"bcNDI"] length]) { [_controls[@"method"] selectItemAtIndex:1]; [_controls[@"ndi"] setStringValue:s[@"bcNDI"]]; [_controls[@"ndiLow"] setState:[s[@"bcNDILow"] boolValue]]; [self methodChanged:nil]; break; }
            pickDevice(_controls[@"display"], s[@"display_uuid"]); [_controls[@"cursor"] setState:[s[@"show_cursor"] ?: @YES boolValue]]; break;
        case Stream: [_controls[@"url"] setStringValue:[s[@"input"] description] ?: @""]; break;
        case Title:
            [_controls[@"text"] setStringValue:[s[@"text"] description] ?: @""];
            if (s[@"size"]) [_controls[@"size"] selectItemWithTitle:[s[@"size"] description]];
            break;
        case Colour: if (s[@"color"]) {
            uint32_t c = (uint32_t)[s[@"color"] unsignedLongLongValue];
            [_controls[@"colour"] setColor:[NSColor colorWithSRGBRed:(c & 255) / 255.0 green:((c >> 8) & 255) / 255.0 blue:((c >> 16) & 255) / 255.0 alpha:1]];
        } break;
        case Browser:
            [_controls[@"url"] setStringValue:[s[@"url"] description] ?: @""];
            if (s[@"width"]) [_controls[@"width"] setStringValue:[s[@"width"] description]];
            if (s[@"height"]) [_controls[@"height"] setStringValue:[s[@"height"] description]];
            [_controls[@"safari"] setState:[s[@"mesaWebKit"] boolValue]];
            break;
        case AudioDevice: pickDevice(_controls[@"audio"], s[@"device_id"]); break;
        case Call: [self prefillCall:s]; break;
        default: break;
    }
}
- (void)prefillCall:(NSDictionary *)s {
    [_controls[@"returnVideo"] setState:[s[@"mesaReturnVideo"] ?: @YES boolValue]];
    NSURLComponents *inv = [NSURLComponents componentsWithString:[s[@"mesaInvite"] description] ?: @""];
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *i in inv.queryItems) q[i.name.lowercaseString] = i.value ?: @"";
    NSString *room = q[@"room"], *guest = q[@"push"];
    if (!room.length || !guest.length) {   // enlace pegado: se puede cambiar el enlace
        [_controls[@"callMode"] selectItemAtIndex:1]; [_controls[@"url"] setStringValue:[s[@"url"] description] ?: @""]; [self callChanged:nil]; return;
    }
    NSPopUpButton *rm = _controls[@"roomMode"];
    [rm addItemWithTitle:BCTr(@"La de ahora (el invitado sigue en su sala)")]; [rm selectItem:rm.lastItem];
    rm.lastItem.toolTip = room;
    _controls[@"keepRoom"] = room; _controls[@"keepGuest"] = guest;
    [_controls[@"password"] setStringValue:q[@"password"] ?: @""];
    [_controls[@"quality"] selectItemAtIndex:MAX(0, MIN(2, q[@"quality"] ? [q[@"quality"] integerValue] : 1))];
    [_controls[@"record"] setState:q[@"record"] != nil];
    [_controls[@"screenshare"] setState:q[@"screensharebutton"] != nil];
    [_controls[@"proaudio"] setState:q[@"proaudio"] != nil];
    for (NSURLQueryItem *i in [NSURLComponents componentsWithString:[s[@"url"] description] ?: @""].queryItems)
        if ([i.name isEqual:@"videobitrate"]) [_controls[@"bitrate"] setStringValue:i.value ?: @""];
    NSSet *known = [NSSet setWithArray:@[@"room",@"password",@"push",@"view",@"label",@"quality",@"screensharebutton",@"screensharetype",@"screenshareid",@"screensharequality",@"record",@"proaudio"]];
    NSMutableArray *extra = [NSMutableArray array];
    for (NSURLQueryItem *i in inv.queryItems) if (![known containsObject:i.name.lowercaseString])
        [extra addObject:i.value ? [NSString stringWithFormat:@"%@=%@", i.name, i.value] : i.name];
    if (extra.count) [_controls[@"extra"] setStringValue:[@"&" stringByAppendingString:[extra componentsJoinedByString:@"&"]]];
    [_controls[@"callMode"] selectItemAtIndex:0]; [self callChanged:nil];
    _error.stringValue = BCTr(@"Si cambias la calidad, al pulsar «Cambiar» se copia la invitación nueva: envíasela al invitado (misma sala).");
}
- (void)acceptSlides:(NSString *)name number:(NSInteger)number {
    if (!_files.count) { _error.stringValue = BCTr(@"Elige un PDF, una presentación, imágenes o una carpeta."); return; }
    NSArray *sources = [_files copy];
    NSString *title = name.length ? name : [sources.firstObject lastPathComponent].stringByDeletingPathExtension;
    _ok.enabled = NO; _error.textColor = NSColor.secondaryLabelColor; _error.stringValue = BCTr(@"Preparando las diapositivas…");
    __weak MRInputSelector *ws = self; MRInput *replacing = self.replacing;
    BCSlidesImport(sources, title, ^(NSString *m) { MRInputSelector *me = ws; if (me) me->_error.stringValue = m; },
                   ^(NSArray<NSString *> *slides, NSString *error) {
        MRInputSelector *me = ws; MREngine *e = MREngine.shared;
        if (me) { me->_ok.enabled = YES; me->_error.textColor = NSColor.systemOrangeColor; }
        if (!slides) { if (me) me->_error.stringValue = error ?: BCTr(@"No se pudieron preparar las diapositivas."); return; }
        NSDictionary *settings = @{@"file":slides.firstObject, @"mesaSlides":slides, @"mesaSlideIndex":@0, @"mesaSlideDir":[slides.firstObject stringByDeletingLastPathComponent], @"mesaSlideSourcesText":[sources componentsJoinedByString:@"\n"]};
        MRInput *input = nil;
        if (replacing && [e.inputs containsObject:replacing] && replacing.kind == MRInputKindImage) {
            [e updateInput:replacing settings:settings]; replacing.title = title; input = replacing;
            [NSNotificationCenter.defaultCenter postNotificationName:@"BCSlideChanged" object:replacing];
        } else if (replacing) input = [e replaceInput:replacing kind:MRInputKindImage title:title settings:settings];
        else input = [e addInputKind:MRInputKindImage title:title settings:settings number:[[e.inputs valueForKey:@"number"] containsObject:@(number)] ? e.availableInputNumber : number];
        if (!input) { if (me) me->_error.stringValue = BCTr(@"El motor no pudo abrir la entrada de diapositivas."); return; }
        MRLog(@"Entrada %ld: diapositivas «%@» (%lu)", (long)input.number, title, (unsigned long)slides.count);
        if (me) { me->_added(input); [me cancel:nil]; }
    });
}
- (void)accept:(id)sender {
    NSInteger number = positive(_number.stringValue); NSString *name = [self value:@"name"];
    if (self.replacing) number = self.replacing.number;
    else if (!number || [[_engine.inputs valueForKey:@"number"] containsObject:@(number)]) {
        _error.stringValue = BCTr(@"Introduce un número positivo que esté libre en la mesa."); return;
    }
    if (_page == Composition) {
        if (self.replacing) { _error.stringValue = BCTr(@"Una composición crea varias entradas: añádela como nueva."); return; }
        NSString *tid=[_controls[@"comp.template"] selectedItem].representedObject; NSDictionary *t=BCCompositionTemplate(tid);
        NSMutableDictionary *slots=[NSMutableDictionary dictionary]; NSMutableArray *chroma=[NSMutableArray array];
        NSUInteger n=[t[@"slots"] unsignedIntegerValue];
        for(NSString *L in [BCCompositionLetters() subarrayWithRange:NSMakeRange(0,n)]){
            NSNumber *num=[_controls[[@"comp.slot" stringByAppendingString:L]] selectedItem].representedObject;
            NSInteger real=BCCompositionResolveSlot(num.integerValue); if(real) slots[L]=@(real);
            if([_controls[[@"comp.chroma" stringByAppendingString:L]] state]==NSControlStateValueOn) [chroma addObject:L];
        }
        NSArray *made=BCCompositionCreate(tid,[[_controls[@"comp.style"] selectedItem] representedObject] ?: @"Noche",slots,chroma,name);
        if(!made.count){ _error.stringValue=BCTr(@"No se pudo crear la composición."); return; }
        NSColor *bc=[[_controls[@"comp.borderColor"] color] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        uint32_t abgr=(uint32_t)lround(bc.redComponent*255)|((uint32_t)lround(bc.greenComponent*255)<<8)|((uint32_t)lround(bc.blueComponent*255)<<16)|0xFF000000u;
        NSMutableDictionary *look=[@{@"borderWidth":@(MAX(0,MIN(60,[_controls[@"comp.borderWidth"] doubleValue]))),
            @"rounded":@([_controls[@"comp.rounded"] state]==NSControlStateValueOn),@"radius":@(MAX(0,MIN(300,[_controls[@"comp.radius"] doubleValue])))} mutableCopy];
        // Solo se fija el color si se cambió el blanco por defecto (si no, el filo conserva el tono del estilo).
        if(abgr!=0xFFFFFFFFu || [look[@"borderWidth"] doubleValue]>0) look[@"borderColor"]=@(abgr);
        // Estilo «Marca» sin tocar borde: se quedan el acento, el grosor y las esquinas del kit de marca.
        BOOL brand=[[[_controls[@"comp.style"] selectedItem] representedObject] isEqual:@"Marca"];
        if(!(brand && !look[@"borderColor"])) BCCompositionApply(made.firstObject,look);
        _added(made.firstObject); [self cancel:nil]; return;
    }
    if (_page == Slides) { [self acceptSlides:name number:number]; return; }
    NSString *automatic = BCTr(_names[_page]); MRInputKind kind;
    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
    NSURL *invite = nil;
    BOOL files = _page == Video || _page == Image || _page == AudioFile || _page == List;
    if (files) {
        if (!_files.count) { _error.stringValue = BCTr(@"Selecciona al menos un archivo."); return; }
        for (NSString *path in _files) if (![NSFileManager.defaultManager isReadableFileAtPath:path]) {
            _error.stringValue = [BCTr(@"Archivo inaccesible · ") stringByAppendingString:path.lastPathComponent]; return;
        }
    }
    switch (_page) {
        case BoigTitler: return;
        case Video: case AudioFile: case List:
            kind = MRInputKindVideoFile;
            if (_page == List) { settings[@"mesaList"] = [_files copy]; settings[@"mesaRepeat"] = @([_controls[@"loop"] state] == NSControlStateValueOn); }
            else settings[@"looping"] = @([_controls[@"loop"] state] == NSControlStateValueOn);
            break;
        case Image: kind = MRInputKindImage; break;
        case Camera: {
            kind = MRInputKindCamera; NSDictionary *device = [self selected:@"device"]; NSInteger mode = [_controls[@"audioMode"] indexOfSelectedItem];
            if (!self.camera) { _error.stringValue = BCTr(@"Conecta y selecciona una cámara."); return; }
            if (mode == 1 && ![self selected:@"audio"]) { _error.stringValue = BCTr(@"Selecciona el dispositivo de audio."); return; }
            if (![self allowMedia:AVMediaTypeVideo] || (mode != 2 && ![self allowMedia:AVMediaTypeAudio])) return;
            automatic = device[@"name"]; settings[@"device"] = device[@"id"]; settings[@"device_name"] = automatic;
            settings[@"enable_audio"] = @(mode == 0);
            if (mode == 1) settings[@"mesaAudioDevice"] = [self selected:@"audio"][@"id"];
            BOOL preset = [_controls[@"resolution"] indexOfSelectedItem] == 0; settings[@"use_preset"] = @(preset);
            if (preset) settings[@"preset"] = AVCaptureSessionPresetHigh;
            else { settings[@"supported_format"] = [self selected:@"format"][@"key"]; settings[@"frame_rate"] = [self selected:@"fps"]; }
            if (self.replacing && self.replacing.kind == MRInputKindCamera) {   // sin «replacing», kind vale 0 = cámara: no confundir alta con cambio
                // Misma entrada: se cambian cámara, resolución, fps y audio sin perder color, posición, capas ni mezcla.
                MRInput *inp = self.replacing;
                NSMutableDictionary *u = [@{@"device":device[@"id"],@"device_name":automatic,@"use_preset":preset ? @YES : @NO} mutableCopy];
                if (preset) u[@"preset"] = AVCaptureSessionPresetHigh;
                else { if (settings[@"supported_format"]) u[@"supported_format"] = settings[@"supported_format"]; if (settings[@"frame_rate"]) u[@"frame_rate"] = settings[@"frame_rate"]; }
                [_engine updateInput:inp settings:u];
                [_engine setCameraAudio:mode == 1 ? [self selected:@"audio"][@"id"] : mode == 0 ? @"integrado" : @"silencio" input:inp];
                if (name.length) inp.title = name;
                MRLog(@"Entrada %ld: cámara cambiada a '%@' (%@)", (long)inp.number, automatic, preset ? @"automática" : [_controls[@"resolution"] titleOfSelectedItem]);
                _added(inp); [self cancel:nil]; return;
            }
            break;
        }
        case AudioDevice: {
            kind = MRInputKindAudio; NSDictionary *device = [self selected:@"audio"];
            if (!device) { _error.stringValue = BCTr(@"Conecta una entrada de audio."); return; }
            if (![self allowMedia:AVMediaTypeAudio]) return;
            settings[@"device_id"] = device[@"id"]; automatic = device[@"name"]; break;
        }
        case Desktop: {
            kind = MRInputKindScreen;
            if ([_controls[@"method"] indexOfSelectedItem] == 1) {
                NSString *n = [[_controls[@"ndi"] stringValue] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (!BCNDIAvailable()) { _error.stringValue = BCNDIMissingHint(); return; }
                if (!n.length) { _error.stringValue = BCTr(@"Elige una fuente NDI de la lista o escribe su nombre (EQUIPO (Fuente))."); return; }
                settings[@"bcNDI"] = n; settings[@"bcNDILow"] = @([_controls[@"ndiLow"] state] == NSControlStateValueOn);
                NSRange p = [n rangeOfString:@"("]; automatic = p.location != NSNotFound && [n hasSuffix:@")"] ? [n substringWithRange:NSMakeRange(p.location + 1, n.length - p.location - 2)] : n;
                automatic = [@"NDI · " stringByAppendingString:automatic];
                break;
            }
            NSDictionary *device = [self selected:@"display"];
            if (!device) { _error.stringValue = BCTr(@"Selecciona una pantalla disponible."); return; }
            if (!CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess()) {
                _error.stringValue = BCTr(@"Autoriza la grabación de pantalla en macOS y vuelve a abrir la mesa."); return;
            }
            settings[@"display_uuid"] = device[@"id"]; settings[@"show_cursor"] = @([_controls[@"cursor"] state] == NSControlStateValueOn); automatic = device[@"name"]; break;
        }
        case Stream: {
            kind = MRInputKindSRT; NSString *s = [self value:@"url"]; NSURL *u = [NSURL URLWithString:s];
            if (![@[@"srt",@"rtsp",@"rtmp",@"rtmps",@"udp",@"http",@"https"] containsObject:u.scheme.lowercaseString] ||
                (!u.host.length && !u.port) || ([u.scheme.lowercaseString isEqual:@"srt"] && (!u.port || u.port.integerValue<1 || u.port.integerValue>65535))) {
                _error.stringValue = BCTr(@"Introduce una URL de recepción válida. SRT requiere un puerto."); return;
            }
            settings[@"input"] = s; break;
        }
        case Title: {
            kind = MRInputKindTitle;
            settings[@"text"] = [self value:@"text"];
            if (![settings[@"text"] length]) { _error.stringValue = BCTr(@"Escribe el texto del título."); return; }
            settings[@"size"] = @([[_controls[@"size"] titleOfSelectedItem] integerValue]); break;
        }
        case Colour: {
            kind = MRInputKindColour; NSColor *c = [[_controls[@"colour"] color] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            settings[@"color"] = @((uint32_t)(0xff000000u | ((uint32_t)lround(c.blueComponent*255)<<16) | ((uint32_t)lround(c.greenComponent*255)<<8) | (uint32_t)lround(c.redComponent*255))); break;
        }
        case Browser: {
            kind = MRInputKindBrowser; NSURL *url = webURL([self value:@"url"]);
            NSInteger w = positive([self value:@"width"]), h = positive([self value:@"height"]);
            if (!url || w<1 || h<1 || w>8192 || h>8192) { _error.stringValue = BCTr(@"Comprueba la URL y las dimensiones (1–8192 px)."); return; }
            settings[@"url"] = url.absoluteString; settings[@"width"] = @(w); settings[@"height"] = @(h);
            if ([_controls[@"safari"] state] == NSControlStateValueOn) settings[@"mesaWebKit"] = @YES;
            break;
        }
        case Call: {
            kind = MRInputKindBrowser; automatic = @"Boig Call"; settings[@"mesaVideoCall"] = @YES;
            settings[@"mesaReturnVideo"] = [_controls[@"returnVideo"] state] == NSControlStateValueOn ? @YES : @NO;
            if ([_controls[@"callMode"] indexOfSelectedItem] == 1) {
                NSURL *url = webURL([self value:@"url"]);
                NSString *receiver = url ? (MRGuestReceiverFromInvite(url.absoluteString) ?: url.absoluteString) : nil;
                if (!receiver || !MRIsGuestReceiverURL(receiver)) { _error.stringValue=BCTr(@"Pega el enlace del invitado (push) o el de recepción (view)."); return; }
                settings[@"url"] = receiver;
                if (MRGuestReceiverFromInvite(url.absoluteString)) settings[@"mesaInvite"] = url.absoluteString;
            } else {
                // IDs solo alfanuméricos: VDO.Ninja cambia los guiones y recorta la sala a 30 caracteres.
                NSString *(^token)(NSString *)=^NSString *(NSString *prefix){
                    NSString *u=[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""];
                    return [prefix stringByAppendingString:[u substringToIndex:20].lowercaseString];
                };
                NSString *room = token(@"bc"), *guest = token(@"g");
                NSString *password = [[self value:@"password"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if ([_controls[@"roomMode"] indexOfSelectedItem] == 1) {
                    room = [[self value:@"room"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                    if (!room.length || room.length > 30 || ![MRNinjaStreamID(room) isEqual:room]) { _error.stringValue = BCTr(@"Sala fija: usa solo letras, números o _ (máx. 30 caracteres)."); return; }
                    [NSUserDefaults.standardUserDefaults setObject:room forKey:@"BoigCallRoom"];
                } else if ([_controls[@"roomMode"] indexOfSelectedItem] == 2 && [_controls[@"keepRoom"] length]) {
                    room = _controls[@"keepRoom"]; guest = _controls[@"keepGuest"];   // mismo invitado, misma sala
                }
                if (password.length) [NSUserDefaults.standardUserDefaults setObject:password forKey:@"BoigCallPassword"];
                else [NSUserDefaults.standardUserDefaults removeObjectForKey:@"BoigCallPassword"];
                NSInteger bitrate = positive([self value:@"bitrate"]);
                if ([self value:@"bitrate"].length && !bitrate) { _error.stringValue = BCTr(@"El bitrate debe ser un número en kbps (o vacío para automático)."); return; }
                NSDictionary *links = BCCallMakeLinks(room, password, guest, name.length ? name : automatic, @{
                    @"quality": @([_controls[@"quality"] indexOfSelectedItem]),
                    @"record": @([_controls[@"record"] state] == NSControlStateValueOn),
                    @"screenshare": @([_controls[@"screenshare"] state] == NSControlStateValueOn),
                    @"proaudio": @([_controls[@"proaudio"] state] == NSControlStateValueOn),
                    @"bitrate": @(bitrate), @"extra": [self value:@"extra"] ?: @""});
                invite = [NSURL URLWithString:links[@"invite"]];
                settings[@"url"] = links[@"receiver"]; settings[@"mesaInvite"] = links[@"invite"]; settings[@"mesaDirector"] = links[@"director"];
            }
            if (self.replacing && [self.replacing.settingsSnapshot[@"mesaVideoCall"] boolValue]) {
                // Misma entrada de invitado: se actualiza en su sitio (color, posición, capas y mezcla intactos).
                MRInput *inp = self.replacing;
                NSMutableDictionary *u = [settings mutableCopy];
                if (!u[@"mesaInvite"]) u[@"mesaInvite"] = @""; if (!u[@"mesaDirector"]) u[@"mesaDirector"] = @"";
                [_engine updateInput:inp settings:u];
                if (name.length) inp.title = name;
                if (invite && ![invite.absoluteString isEqual:self.replacing.settingsSnapshot[@"mesaInvite"]]) {
                    [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:invite.absoluteString forType:NSPasteboardTypeString];
                }
                MRLog(@"Entrada %ld: invitado actualizado (calidad %@)", (long)inp.number, [_controls[@"quality"] titleOfSelectedItem]);
                _added(inp); [self cancel:nil]; return;
            }
            break;
        }
        case Replay: case Composition: case Slides: return;
    }
    NSMutableArray *created = [NSMutableArray array]; NSUInteger count = files && _page != List ? (self.replacing ? 1 : _files.count) : 1;
    for (NSUInteger i=0; i<count; i++) {
        NSString *title = name.length ? name : automatic;
        if (files && _page != List) {
            settings[_page == Image ? @"file" : @"local_file"] = _files[i];
            if (!name.length) title = _files[i].lastPathComponent.stringByDeletingPathExtension;
            else if (count>1) title = [NSString stringWithFormat:@"%@ %lu",name,i+1];
        }
        MRInput *input = self.replacing ? [_engine replaceInput:self.replacing kind:kind title:title settings:settings]
                                        : [_engine addInputKind:kind title:title settings:settings number:(i || number<1 || [[_engine.inputs valueForKey:@"number"] containsObject:@(number)]) ? _engine.availableInputNumber : number];   // número ocupado o vacío: el primero libre
        if (!input && self.replacing) { _error.stringValue = BCTr(@"No se pudo cambiar la fuente (¿entrada grabando en MultiCorder?). La entrada original sigue igual."); return; }
        if (!input) {
            for (MRInput *previous in created) [_engine removeInput:previous];
            _error.stringValue = BCTr(@"El motor no pudo abrir la entrada. Revisa la fuente y los canales disponibles."); return;
        }
        [created addObject:input];
    }
    if (invite) { [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:invite.absoluteString forType:NSPasteboardTypeString]; }
    _added(created.firstObject); [self cancel:nil];
}
@end
