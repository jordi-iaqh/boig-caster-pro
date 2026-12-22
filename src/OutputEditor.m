#import "LoadPlan.h"
#import "RecordingPlan.h"
#import "Portrait.h"
#import "BCLanguage.h"
#import "OutputEditor.h"
#import "Engine.h"
#import "RecordingSequence.h"
#import <Security/Security.h>

static NSDictionary *query(NSString *account)
{
    return @{(id)kSecClass:(id)kSecClassGenericPassword,(id)kSecAttrService:@"MesaRealizacion",(id)kSecAttrAccount:account};
}
static NSData *keychainData(NSString *account)
{
    NSMutableDictionary *q=[query(account) mutableCopy];
    q[(id)kSecReturnData]=@YES;
    CFTypeRef value=NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q,&value)!=errSecSuccess) return nil;
    return CFBridgingRelease(value);
}
static BOOL store(NSInteger index, NSString *provider, NSDictionary *value)
{
    NSString *account=[NSString stringWithFormat:@"destino.%ld.%@",(long)index+1,provider];
    NSMutableDictionary *q=[query(account) mutableCopy];
    NSData *d=[NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    NSDictionary *update=@{(id)kSecValueData:d};
    OSStatus status=SecItemUpdate((__bridge CFDictionaryRef)q,(__bridge CFDictionaryRef)update);
    if (status==errSecItemNotFound) {
        [q addEntriesFromDictionary:update];
        status=SecItemAdd((__bridge CFDictionaryRef)q,NULL);
    }
    return status==errSecSuccess;
}

@implementation MROutputEditor {
    NSInteger _index;
    NSTextField *_rate,*_folder,*_message,*_keyCaption;
    NSSecureTextField *_server,*_key;
    NSPopUpButton *_provider,*_resolution,*_encoder,*_quality,*_format,*_sequence,*_recBus,*_recSize,*_fileRate,*_avc,*_plan;
    NSView *_body;
    NSMutableDictionary<NSString *, NSPopUpButton *> *_advanced;
    NSButton *_noStreamID;
}

+ (NSDictionary *)credentialsFor:(NSInteger)index provider:(NSString *)provider
{
    NSString *account=[NSString stringWithFormat:@"destino.%ld.%@",(long)index+1,provider];
    NSData *data=keychainData(account);
    if (data) return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (index==0 && [provider isEqual:@"RTMP personalizado"]) {
        NSUserDefaults *ud=NSUserDefaults.standardUserDefaults;
        NSString *old=[ud stringForKey:@"streamServer"];
        if (old.length) {
            NSString *key=[[NSString alloc] initWithData:keychainData(@"streamKey") encoding:NSUTF8StringEncoding];
            NSDictionary *v=@{@"server":old,@"key":key ?: @""};
            if (key.length && store(index,provider,v)) [ud removeObjectForKey:@"streamServer"];
            return v;
        }
    }
    return @{};
}

- (NSTextField *)label:(NSString *)text x:(CGFloat)x y:(CGFloat)y w:(CGFloat)w
{
    NSTextField *f=[NSTextField labelWithString:BCTr(text)];
    f.frame=NSMakeRect(x,y,w,20); [_body addSubview:f];return f;
}
- (NSPopUpButton *)menu:(NSString *)name values:(NSArray *)values selection:(NSString *)selection y:(CGFloat)y
{
    [self label:name x:24 y:y+3 w:136];
    NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(160,y,322,27) pullsDown:NO];
    [p addItemsWithTitles:values];[p selectItemWithTitle:selection]; BCLocalizeOptions(p);[_body addSubview:p];return p;
}
- (NSSecureTextField *)secretAt:(CGFloat)y
{
    NSSecureTextField *f=[[NSSecureTextField alloc] initWithFrame:NSMakeRect(163,y,316,24)];
    f.placeholderString=BCTr(@"Vacío conserva el valor del Llavero");
    [_body addSubview:f]; return f;
}
- (instancetype)initWithIndex:(NSInteger)index
{
    BOOL rec=index==3;
    CGFloat h=rec ? 480 : 590;
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,506,h) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    panel.releasedWhenClosed=NO;
    // Ventana de herramienta: siempre delante de la mesa y del panel de la entrada (también flotante).
    panel.level=NSFloatingWindowLevel; panel.hidesOnDeactivate=YES; panel.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary;
    if (!(self=[super initWithWindow:panel])) return nil;
    _index=index; _body=panel.contentView;
    panel.title=rec ? BCTr(@"Configuración de grabación") : [NSString stringWithFormat:BCTr(@"Configuración de STREAM %ld"),(long)index+1];
    panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    NSTextField *header=[self label:rec?BCTr(@"Grabación de programa"):BCTr(@"Destino de emisión") x:24 y:h-41 w:440];
    header.font=[NSFont boldSystemFontOfSize:17];header.frameSize=NSMakeSize(440,24);
    MREngine *e=MREngine.shared;
    if (rec) {
        NSDictionary *s=e.recordSettings;
        NSString *format=s[@"format"];
        if([format isEqual:@"MOV"]) format=[s[@"quality"] isEqual:@"Alta"]?@"ProRes 422 HQ":@"ProRes 422";
        if([format isEqual:@"MP4"]) format=@"H.264 / MP4";
        video_t *program=e.programCanvas ? obs_canvas_get_video(e.programCanvas) : NULL;
        NSString *native=program ? [NSString stringWithFormat:BCTr(@"Programa · %u × %u"),video_output_get_width(program),video_output_get_height(program)] : BCTr(@"Programa");
        _plan=[self menu:BCTr(@"Ajuste rápido") values:BCPlanNames() selection:BCPlanNames()[0] y:419];
        _plan.target=self;_plan.action=@selector(applyPlan);
        _recSize=[self menu:@"Resolución" values:@[native,@"4K UHD · 3840 × 2160"] selection:[s[@"resolution"] intValue]==2160?@"4K UHD · 3840 × 2160":native y:384];
        _recSize.toolTip=BCTr(@"El reescalado a 4K aumenta el bitrate solo en modo automático.");
        _recBus=[self menu:BCTr(@"Audio grabado") values:@[@"Master",@"A",@"B",@"C",@"D",@"E"] selection:s[@"audioBus"] ?: @"Master" y:349];
        _format=[self menu:BCTr(@"Formato") values:MREngine.fileFormats selection:format y:314];
        _format.target=self;_format.action=@selector(changed);
        _quality=[self menu:BCTr(@"Calidad") values:@[@"Estándar",@"Alta"] selection:s[@"quality"] y:280];
        _quality.target=self;_quality.action=@selector(changed);
        NSArray *rates=BCRateNames(),*profiles=BCProfileNames();
        _fileRate=[self menu:BCTr(@"Bitrate MP4") values:rates selection:rates.firstObject y:245];
        _avc=[self menu:BCTr(@"Perfil H.264") values:profiles selection:profiles.firstObject y:210];
        if([BCRates() containsObject:s[@"fileKbps"]])[_fileRate selectItemAtIndex:[BCRates() indexOfObject:s[@"fileKbps"]]];
        if([BCProfiles() containsObject:s[@"avcProfile"]])[_avc selectItemAtIndex:[BCProfiles() indexOfObject:s[@"avcProfile"]]];
        _avc.target=self;_avc.action=@selector(changed);
        _fileRate.target=_recSize.target=self;_fileRate.action=_recSize.action=@selector(changed);
        NSArray *titles=@[BCTr(@"Archivo continuo"),BCTr(@"5 minutos"),BCTr(@"10 minutos"),BCTr(@"15 minutos"),BCTr(@"30 minutos"),BCTr(@"60 minutos")];
        _sequence=[self menu:BCTr(@"Secuencia") values:titles selection:titles[0] y:175];
        NSUInteger selected=[BCBlockMinutes() indexOfObject:s[@"segmentMinutes"]];
        if(selected!=NSNotFound) [_sequence selectItemAtIndex:selected];
        [self label:BCTr(@"Carpeta") x:24 y:142 w:130];
        _folder=[NSTextField textFieldWithString:s[@"folder"]];
        _folder.placeholderString=BCTr(@"Películas / Boig Caster Pro");
        _folder.frame=NSMakeRect(163,138,237,24);[_body addSubview:_folder];
        NSButton *choose=[NSButton buttonWithTitle:BCTr(@"Elegir…") target:self action:@selector(chooseFolder)];
        choose.frame=NSMakeRect(402,136,82,28);[_body addSubview:choose];
        [self label:BCTr(@"La secuencia se aplica a Programa, ISO y pistas WAV.") x:24 y:97 w:469];
    } else {
        NSDictionary *s=e.streams[index].settings;
        _provider=[self menu:BCTr(@"Servicio") values:@[@"YouTube",@"Facebook",@"RTMP personalizado",@"SRT"] selection:s[@"provider"] y:354];
        _provider.target=self;_provider.action=@selector(providerChanged);
        [self label:BCTr(@"Servidor") x:24 y:323 w:130];_server=[self secretAt:320];
        _keyCaption=[self label:BCTr(@"Clave de emisión") x:24 y:289 w:136];_key=[self secretAt:286];
        _noStreamID=[NSButton checkboxWithTitle:BCTr(@"Enviar sin Stream ID") target:self action:@selector(toggleID)];
        _noStreamID.frame=NSMakeRect(160,258,245,21);[_body addSubview:_noStreamID];
        _resolution=[self menu:@"Resolución" values:@[@"1920 × 1080",@"1280 × 720",@"854 × 480"] selection:@{@1080:@"1920 × 1080",@720:@"1280 × 720",@480:@"854 × 480"}[s[@"height"]] y:228];
        [self label:BCTr(@"Bitrate de vídeo") x:24 y:197 w:135];_rate=[NSTextField textFieldWithString:[s[@"bitrate"] stringValue]];
        _rate.frame=NSMakeRect(163,194,100,24);[_body addSubview:_rate];[self label:@"kb/s" x:271 y:196 w:70];
        _encoder=[self menu:BCTr(@"Codificador H.264") values:@[@"Apple VT",@"x264",@"auto"] selection:s[@"encoder"] y:158];
        [_encoder itemAtIndex:0].title=BCTr(@"Apple VT · Eficiencia");
        [_encoder itemAtIndex:1].title=BCTr(@"x264 · Priorizar directo");
        [_encoder itemAtIndex:2].title=BCTr(@"Automático · Según la carga");
        _encoder.target=self; _encoder.action=@selector(changed);
        _resolution.target=self; _resolution.action=@selector(changed);
        NSButton *diagnose=[NSButton buttonWithTitle:BCTr(@"Diagnóstico previo") target:self action:@selector(diagnose)];
        diagnose.frame=NSMakeRect(20,-132,244,30); [_body addSubview:diagnose];
        _quality=[self menu:BCTr(@"Calidad") values:@[@"Estándar",@"Alta"] selection:s[@"quality"] y:124];
        _quality.target=self;_quality.action=@selector(changed);
        for(NSView *v in _body.subviews) if(v!=header) [v setFrameOrigin:NSMakePoint(v.frame.origin.x,v.frame.origin.y+148)];
        _advanced=[NSMutableDictionary dictionary];
        NSArray *rows=@[@[@"audioBus",BCTr(@"Bus de audio"),@[@"Master",@"A",@"B",@"C",@"D",@"E"]],@[@"audioKbps",BCTr(@"Audio AAC (kb/s)"),@[@"96",@"128",@"160",@"192",@"256",@"320"]],
                        @[@"keyframe",BCTr(@"Fotograma clave (s)"),@[@"1",@"2",@"3",@"4"]],@[@"retries",BCTr(@"Reintentos"),@[@"0",@"3",@"5",@"10",@"20"]],
                        @[@"retrySeconds",BCTr(@"Entre reintentos (s)"),@[@"1",@"2",@"5",@"10"]]];
        NSInteger y=239;
        for(NSArray *row in rows) { _advanced[row[0]]=[self menu:row[1] values:row[2] selection:[s[row[0]] description] y:y]; y-=31; }
    }
    _message=[self label:@"" x:24 y:52 w:457];_message.frameSize=NSMakeSize(457,37);
    _message.lineBreakMode=NSLineBreakByWordWrapping;_message.maximumNumberOfLines=2;
    _message.textColor=NSColor.secondaryLabelColor;
    NSButton *cancel=[NSButton buttonWithTitle:BCTr(@"Cancelar") target:self action:@selector(close)];
    cancel.frame=NSMakeRect(282,16,96,30);[_body addSubview:cancel];
    NSButton *save=[NSButton buttonWithTitle:BCTr(@"Guardar") target:self action:@selector(save)];
    save.frame=NSMakeRect(385,16,99,30);[_body addSubview:save];save.keyEquivalent=@"\r";
    if(rec) [self changed]; else [self providerChanged];
    [panel center];return self;
}
- (void)providerChanged
{
    NSString *p=_provider.selectedItem.representedObject;
    _server.stringValue=@"";_key.stringValue=@"";
    _server.enabled=[p isEqual:@"RTMP personalizado"] || [p isEqual:@"SRT"];
    _server.placeholderString=_server.enabled?BCTr(@"Vacío conserva el destino del Llavero"):BCTr(@"Servidor oficial automático");
    _noStreamID.hidden=![p isEqual:@"SRT"];_noStreamID.state=NSControlStateValueOff;[self toggleID];
    _keyCaption.stringValue=[p isEqual:@"SRT"]?BCTr(@"Stream ID (opcional)"):BCTr(@"Clave de emisión");
    [self changed];
}
- (void)toggleID
{
    _key.enabled=_noStreamID.hidden || _noStreamID.state!=NSControlStateValueOn;
    if (!_key.enabled) _key.stringValue=@"";
}
- (void)applyPlan {
    NSInteger n=_plan.indexOfSelectedItem;
    if(!n)return;
    [_format selectItemAtIndex:[MREngine.fileFormats indexOfObject:BCPlanFormat(n)]];
    if(n!=5){
        [_avc selectItemAtIndex:[BCProfiles() indexOfObject:BCPlanProfile(n)]];
        [_fileRate selectItemAtIndex:[BCRates() indexOfObject:BCPlanRates(NO)[n]]];
    }
    [self changed];
}
- (void)changed
{
    BOOL high=[_quality.selectedItem.representedObject isEqual:@"Alta"];
    if (_index==3) {
        [_plan selectItemAtIndex:BCPlanIndex(_format.selectedItem.representedObject,BCRates()[_fileRate.indexOfSelectedItem],BCProfiles()[_avc.indexOfSelectedItem],nil)];
        BOOL compressed=[_format.selectedItem.representedObject hasSuffix:@"/ MP4"];
        _quality.enabled=compressed && !_fileRate.indexOfSelectedItem;
        NSString *multi=MREngine.generalSettings[@"pgmFormat"];
        _fileRate.enabled=compressed || [multi hasSuffix:@"/ MP4"];
        _avc.enabled=[_format.selectedItem.representedObject isEqual:@"H.264 / MP4"] || [multi isEqual:@"H.264 / MP4"];
        video_t *video=MREngine.shared.programCanvas?obs_canvas_get_video(MREngine.shared.programCanvas):NULL;
        BOOL upscale=_recSize.indexOfSelectedItem==1 && video && video_output_get_height(video)<2160;
        NSUInteger index=_fileRate.indexOfSelectedItem ?: [BCRates() indexOfObject:@(upscale?(high?80000:45000):(high?20000:10000))];
        double proGB=BCFileGB(_format.selectedItem.representedObject,0,upscale?2160:(video?video_output_get_height(video):1080),video?video_output_get_frame_rate(video):29.97);
        _message.stringValue=compressed?[BCRateNames()[index] stringByAppendingString:@" · AAC 192 kb/s"]:
            [NSString stringWithFormat:BCTr(@"%@ · MOV · PCM 24 bits · ≈ %.1f GB/h"),_format.selectedItem.representedObject,proGB];
    } else {
        NSString *label=high?BCTr(@"Perfil H.264 High"):BCTr(@"Perfil H.264 Main");
        _message.stringValue=[_encoder.selectedItem.representedObject isEqual:@"auto"] ?
            [label stringByAppendingString:BCTr(@" · Se decide al iniciar, sin cambios en directo.")] : label;
    }
}
- (void)diagnose {
    NSMutableDictionary *s=[MRStreamOutput.defaultSettings mutableCopy];
    s[@"height"]=@[@1080,@720,@480][_resolution.indexOfSelectedItem];
    BCLoadPlan *p=[BCLoadPlan forEngine:MREngine.shared target:BCLoadPreview stream:s];
    NSAlert *alert=[NSAlert new];
    alert.messageText=BCTr(@"Diagnóstico previo");
    alert.informativeText=[p.detail stringByAppendingString:BCTr(@"\nIncluye las ISO seleccionadas. El modo automático evalúa las salidas activas al empezar.")];
    [alert addButtonWithTitle:BCTr(@"Cerrar")];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)chooseFolder
{
    NSOpenPanel *p=[NSOpenPanel openPanel];p.canChooseDirectories=YES;p.canChooseFiles=NO;p.canCreateDirectories=YES;
    if ([p runModal]==NSModalResponseOK) _folder.stringValue=p.URL.path;
}
- (void)save
{
    MREngine *e=MREngine.shared;
    if(_index==3) {
        NSString *folder=_folder.stringValue.stringByExpandingTildeInPath;
        BOOL dir=NO;
        if(e.recording || e.multicorderActive) { _message.stringValue=BCTr(@"Detén la grabación antes de guardar."); return; }
        if(folder.length && (!folder.isAbsolutePath || ![NSFileManager.defaultManager fileExistsAtPath:folder isDirectory:&dir] || !dir || ![NSFileManager.defaultManager isWritableFileAtPath:folder])) {
            _message.stringValue=BCTr(@"Elige una carpeta existente con permiso de escritura.");return;
        }
        if (![e saveRecordSettings:@{@"format":_format.selectedItem.representedObject,@"quality":_quality.selectedItem.representedObject,@"folder":folder,@"segmentMinutes":BCBlockMinutes()[_sequence.indexOfSelectedItem],@"audioBus":_recBus.selectedItem.representedObject ?: @"Master",@"fileKbps":BCRates()[_fileRate.indexOfSelectedItem],@"avcProfile":BCProfiles()[_avc.indexOfSelectedItem],@"resolution":@(_recSize.indexOfSelectedItem==1?2160:1080)}]) { _message.stringValue=BCTr(@"No se pudo guardar la configuración.");return; }
    } else {
        MRStreamOutput *out=e.streams[_index];
        if(out.busy) { _message.stringValue=BCTr(@"Detén esta salida antes de guardar."); return; }
        NSInteger rate=0;NSScanner *scan=[NSScanner scannerWithString:_rate.stringValue];
        if(![scan scanInteger:&rate] || !scan.isAtEnd || rate<250 || rate>50000) { _message.stringValue=BCTr(@"Indica un bitrate entre 250 y 50.000 kb/s.");return; }
        NSString *p=_provider.selectedItem.representedObject;
        BOOL clearID=[p isEqual:@"SRT"] && _noStreamID.state==NSControlStateValueOn;
        if (_server.stringValue.length || _key.stringValue.length || clearID) {
            NSDictionary *old=[MROutputEditor credentialsFor:_index provider:p];
            NSString *server=_server.stringValue.length?_server.stringValue:(old[@"server"] ?: @"");
            if (_server.enabled) {
                NSURLComponents *u=[NSURLComponents componentsWithString:server];
                BOOL ok=[p isEqual:@"SRT"] ? [u.scheme isEqual:@"srt"] && u.port.integerValue>0 : [@[@"rtmp",@"rtmps"] containsObject:u.scheme];
                if (!u.host.length || !ok) { _message.stringValue=BCTr(@"El servidor no es válido para este protocolo.");return; }
            }
            if (!store(_index,p,@{@"server":server,@"key":clearID ? @"" : (_key.stringValue.length?_key.stringValue:(old[@"key"] ?: @""))})) {
                _message.stringValue=BCTr(@"El Llavero no ha guardado las credenciales.");return;
            }
        }
        NSMutableDictionary *values=[@{@"provider":p,@"height":@[@1080,@720,@480][_resolution.indexOfSelectedItem],@"bitrate":@(rate),@"encoder":_encoder.selectedItem.representedObject,@"quality":_quality.selectedItem.representedObject} mutableCopy];
        for(NSString *key in _advanced) values[key]=[key isEqual:@"audioBus"]?_advanced[key].selectedItem.representedObject:@([_advanced[key].selectedItem.representedObject integerValue]);
        if(![out saveSettings:values]) { _message.stringValue=BCTr(@"No se pudo guardar la configuración.");return; }
    }
    [self close];
}
@end
