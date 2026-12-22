#import "BCLanguage.h"
#import "BrandKitWindow.h"
#import "CameraExtension.h"
#import "License.h"
#import "Updater.h"
#import "BrandKit.h"
#import "BrandDesigns.h"
#import <objc/message.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import "Whiteboard.h"
#import "WebKitSource.h"
#import <AVFoundation/AVFoundation.h>
#import "Grade.h"
#import "AudioFX.h"
#import "VoiceClean.h"
#import "GuestInput.h"
#import "Slides.h"
#import "Teleprompter.h"
#import "Captions.h"
#import "WebRemote.h"
#import "RemotePanel.h"
#import "StreamDeckAPI.h"
#import "NDI.h"
#import <Cocoa/Cocoa.h>
#import "Engine.h"
#import "Compositions.h"
#import "Motion.h"
#import "TitleDesigner.h"
#import "Soundboard.h"
#import "SoundCards.h"
#import "Theme.h"
#import "Assistant.h"
#import "AssistantPanel.h"
#import "Voice.h"
#import "AIModels.h"
#import "InputSelector.h"
#import "BusOutputs.h"
#import <CoreAudio/CoreAudio.h>
#import "Graphics.h"
#import "SystemStats.h"
#import "LayerDesigner.h"
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
#include "../tools/Stress.inc"
#endif

@interface MRMainWindowController : NSWindowController
- (BOOL)confirmQuit;
@end
extern BOOL BCQuitConfirmed;

// Autoprueba sin interfaz: programa + MultiCorder de 2 entradas durante N segundos.
static void run_selftest(int seconds)
{
    MREngine *e = [MREngine shared];
    NSString *err = nil;
    if (![e startWithError:&err]) {
        fprintf(stderr, "SELFTEST FAIL start: %s\n", err.UTF8String);
        exit(2);
    }
    MRInput *a = [e addInputKind:MRInputKindColour title:@"Color A" settings:@{@"color": @(0xFF3366CC)}];
    MRInput *b = [e addInputKind:MRInputKindTitle title:@"Título" settings:@{@"text": @"Boig Caster Pro"}];
    if (!a || !b) {
        fprintf(stderr, "SELFTEST FAIL inputs\n");
        exit(3);
    }
    [e setPreview:a];
    [e cut];
    [e toggleOverlay:1 input:b];
    [e.multicorderInputs addObject:@(a.number)];
    [e.multicorderInputs addObject:@(b.number)];
    if (![e startMultiCorder:&err]) {
        fprintf(stderr, "SELFTEST FAIL multicorder: %s\n", err.UTF8String);
        exit(4);
    }
    for (int i = 0; i < seconds; i++) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        fprintf(stderr, "STATUS %s\n", e.statusLine.UTF8String);
    }
    for (NSUInteger bus = 0; bus < BCBusCount; bus++) {
        NSString *dev = [BCBusOutputs.shared deviceNameForBus:bus], *err = [BCBusOutputs.shared errorForBus:bus];
        if (dev || err) fprintf(stderr, "SELFTEST BUS %s: %s\n", [BCBusOutputs.busNames[bus] UTF8String], (err ?: dev).UTF8String);
    }
    [e stopMultiCorder];
    fprintf(stderr, "SELFTEST REC %s\n", e.lastRecordingPath.UTF8String);
    fprintf(stderr, "SELFTEST DIR %s\n", e.recordDir.UTF8String);
    [e shutdown];
    fprintf(stderr, "SELFTEST OK\n");
}

// Igual, pero como en la app: cada cambio en su propia vuelta del bucle y anotado solo por el temporizador.
static void run_selftest_undo_events(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"UNDOEV FAIL start: %s\n",err.UTF8String);exit(2);}
    NSUndoManager *u=e.undoManager; __block int step=0; __block MRInput *a=nil;
    NSArray *log=@[];
    (void)log;
    [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *t){
        NSMutableArray *names=[NSMutableArray array]; for(MRInput *i in e.inputs) [names addObject:i.title];
        NSString *now=[names componentsJoinedByString:@","];
        switch(step++){
            case 0: a=[e addInputKind:MRInputKindColour title:@"A" settings:@{@"color":@(0xFF3366CC)}]; break;
            case 1: a.title=@"A2"; break;
            case 2: [e addInputKind:MRInputKindColour title:@"B" settings:@{@"color":@(0xFF22AA44)}]; break;
            case 3: fprintf(stderr,"UNDOEV antes: %s\n",now.UTF8String); [u undo]; break;
            case 4: { BOOL ok=[now isEqual:@"A2"]; fprintf(stderr,"UNDOEV %s deshacer 1 -> %s\n",ok?"ok  ":"FAIL",now.UTF8String); [u undo]; break; }
            case 5: { BOOL ok=[now isEqual:@"A"]; fprintf(stderr,"UNDOEV %s deshacer 2 -> %s\n",ok?"ok  ":"FAIL",now.UTF8String); [u redo]; [u redo]; break; }
            default: { BOOL ok=[now isEqual:@"A2,B"]; fprintf(stderr,"UNDOEV %s rehacer 2 -> %s\n",ok?"ok  ":"FAIL",now.UTF8String);
                [t invalidate]; [e shutdown]; exit(ok?0:5); }
        }
    }];
}
// Autoprueba del motor de rótulos: hoja con la entrada, el reposo y la salida (BC_MOTION_FILE, BC_MOTION_OUT, BC_MOTION_FIELDS).
static void run_selftest_motion(void)
{
    NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *err=nil;
    BCMotionTitle *t=[BCMotionTitle titleWithFile:env[@"BC_MOTION_FILE"] ?: @"" error:&err];
    if(!t){fprintf(stderr,"MOTION FAIL %s\n",err.UTF8String);exit(2);}
    NSDictionary *f=env[@"BC_MOTION_FIELDS"] ? [NSJSONSerialization JSONObjectWithData:[env[@"BC_MOTION_FIELDS"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    for(NSString *k in f) [t setValue:f[k] forField:k];
    fprintf(stderr,"MOTION tamaño=%.0fx%.0f entrada=%.2fs salida=%.2fs campos=%s\n",t.size.width,t.size.height,t.inDuration,t.outDuration,[t.fieldNames componentsJoinedByString:@", "].UTF8String);
    for(NSString *u in t.unsupported) fprintf(stderr,"MOTION sin soporte: %s\n",u.UTF8String);
    // 4 columnas × 3 filas: entrada (6), reposo (2: reloj 0 y 3 s), salida (4).
    NSMutableArray *frames=[NSMutableArray array];
    for(int i=0;i<6;i++) [frames addObject:@[@(BCMotionIn),@(t.inDuration*(i+1)/6.0*0.999),@(t.inDuration*(i+1)/6.0)]];
    [frames addObject:@[@(BCMotionShown),@0,@1]]; [frames addObject:@[@(BCMotionShown),@0,@4]];
    for(int i=0;i<4;i++) [frames addObject:@[@(BCMotionOut),@(t.outDuration*i/4.0),@6]];
    int W=480,H=(int)(480*t.size.height/t.size.width), cols=4;
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef sheet=CGBitmapContextCreate(NULL,W*cols,(H+4)*3,8,0,cs,kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
    CGContextSetRGBFillColor(sheet,.18,.2,.24,1); CGContextFillRect(sheet,CGRectMake(0,0,W*cols,(H+4)*3));
    double worst=0;
    for(NSUInteger i=0;i<frames.count;i++){
        NSArray *fr=frames[i]; double t0=CACurrentMediaTime();
        CGImageRef img=[t copyFrameAt:[fr[1] doubleValue] phase:(BCMotionPhase)[fr[0] integerValue] clock:[fr[2] doubleValue]];
        worst=MAX(worst,CACurrentMediaTime()-t0);
        int x=(int)(i%cols)*W, y=(int)(2-i/cols)*(H+4);
        // tablero gris para ver la transparencia
        CGContextSaveGState(sheet); CGContextClipToRect(sheet,CGRectMake(x,y,W,H));
        for(int yy=0;yy<H;yy+=24) for(int xx=0;xx<W;xx+=24){ CGContextSetRGBFillColor(sheet,((xx+yy)/24)%2?.32:.26,((xx+yy)/24)%2?.34:.28,((xx+yy)/24)%2?.38:.32,1); CGContextFillRect(sheet,CGRectMake(x+xx,y+yy,24,24)); }
        CGContextRestoreGState(sheet);
        if(img){ CGContextDrawImage(sheet,CGRectMake(x,y,W,H),img); CGImageRelease(img); }
    }
    CGImageRef out=CGBitmapContextCreateImage(sheet);
    NSString *dst=env[@"BC_MOTION_OUT"] ?: @"/tmp/motion.png";
    CGImageDestinationRef d=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:dst],CFSTR("public.png"),1,NULL);
    CGImageDestinationAddImage(d,out,NULL); CGImageDestinationFinalize(d); CFRelease(d); CGImageRelease(out); CGContextRelease(sheet); CGColorSpaceRelease(cs);
    if(env[@"BC_MOTION_REST"]){ CGImageRef r=[t copyFrameAt:0 phase:BCMotionShown clock:12];
        CGImageDestinationRef rd=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:env[@"BC_MOTION_REST"]],CFSTR("public.png"),1,NULL);
        CGImageDestinationAddImage(rd,r,NULL); CGImageDestinationFinalize(rd); CFRelease(rd); CGImageRelease(r); }
    // Régimen estable: 90 fotogramas en reposo (ticker, bucles y datos en marcha), ya dibujadas las capas.
    double sum=0, peak=0;
    for(int k=0;k<90;k++){ double t0=CACurrentMediaTime(); CGImageRef r=[t copyFrameAt:0 phase:BCMotionShown clock:20+k/30.0]; double dt=CACurrentMediaTime()-t0; if(r) CGImageRelease(r); sum+=dt; peak=MAX(peak,dt); }
    fprintf(stderr,"MOTION peor fotograma %.1f ms · estable media %.1f ms, máx %.1f ms\nMOTION OK %s\n",worst*1000,sum/90*1000,peak*1000,dst.UTF8String); exit(0);
}
// Autoprueba del deshacer (Comando+Z): crear, capa, renombrar y borrar; deshacer cada paso y rehacer.
static void run_selftest_undo(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"UNDO FAIL start: %s\n",err.UTF8String);exit(2);}
    NSUndoManager *u=e.undoManager;
    void (^settle)(void)=^{ [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]]; [e commitPendingUndo]; };
    settle();
    MRInput *a=[e addInputKind:MRInputKindColour title:@"Fondo" settings:@{@"color":@(0xFF3366CC)}]; settle();
    MRInput *b=[e addInputKind:MRInputKindColour title:@"Cámara" settings:@{@"color":@(0xFF22AA44)}]; settle();
    NSInteger an=a.number, bn=b.number;
    [e configureLayer:1 onInput:a settings:@{@"input":@(bn),@"x":@100,@"y":@100,@"width":@640,@"height":@360,@"visible":@YES}]; settle();
    fprintf(stderr,"UNDO capa creada: %s\n",[[a layerAtSlot:1][@"input"] description].UTF8String);
    a.title=@"Fondo renombrado"; [e updateInput:a settings:@{@"color":@(0xFFFF0000)}]; settle();
    [e removeInput:b]; settle();
    MRInput *(^find)(NSInteger)=^MRInput *(NSInteger n){ for(MRInput *i in e.inputs) if(i.number==n) return i; return nil; };
    int fails=0;
    #define CHECK(c,msg) do{ NSMutableArray *t_=[NSMutableArray array]; for(MRInput *i in e.inputs) [t_ addObject:[NSString stringWithFormat:@"%ld:%@:L%@",(long)i.number,i.title,[i layerAtSlot:1][@"input"]]]; fprintf(stderr,"      [%s] nivel=%ld\n",[t_ componentsJoinedByString:@", "].UTF8String,(long)u.groupingLevel); BOOL ok_=(c); fprintf(stderr,"UNDO %s %s\n",ok_?"ok  ":"FAIL",msg); if(!ok_) fails++; }while(0)
    CHECK(find(bn)==nil && e.inputs.count==2-1, "estado final: Cámara borrada");
    [u undo];
    MRInput *b2=find(bn); MRInput *a2=find(an);
    CHECK(b2 && [b2.title isEqual:@"Cámara"], "deshacer 1: vuelve la Cámara");
    CHECK([[a2 layerAtSlot:1][@"input"] integerValue]==bn && a2.layerInput==b2, "deshacer 1: la capa vuelve a apuntar a la Cámara");
    CHECK(a2==a, "deshacer 1: Fondo no se recrea");
    [u undo];
    CHECK([a.title isEqual:@"Fondo"] && [a.settingsSnapshot[@"color"] unsignedIntValue]==0xFF3366CC, "deshacer 2: nombre y color originales");
    [u undo];
    CHECK([[a layerAtSlot:1][@"input"] integerValue]==0, "deshacer 3: sin capa");
    [u undo];
    CHECK(find(bn)==nil && find(an)==a, "deshacer 4: sin Cámara");
    [u redo]; [u redo];
    CHECK(find(bn) && [[a layerAtSlot:1][@"input"] integerValue]==bn, "rehacer 2: Cámara y capa");
    [u redo];
    CHECK([a.title isEqual:@"Fondo renombrado"], "rehacer 3: renombrado");
    // Un cambio nuevo tras deshacer borra lo que quedaba por rehacer, como en cualquier app de Mac.
    a.title=@"Otro"; settle();
    CHECK(!u.canRedo && u.canUndo, "cambio nuevo: sin rehacer pendiente");
    [e shutdown]; fprintf(stderr,fails?"UNDO FAIL\n":"UNDO OK\n"); exit(fails?5:0);
}
// Autoprueba: un invitado nuevo entra fuera del Master y con auriculares.
static void run_selftest_guestbus(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"GUESTBUS FAIL start: %s\n",err.UTF8String);exit(2);}
    MRInput *col=[e addInputKind:MRInputKindColour title:@"Color" settings:@{@"color":@(0xFF3366CC)}];
    MRInput *g=[e addInputKind:MRInputKindBrowser title:@"Invitado" settings:@{@"url":@"about:blank",@"mesaVideoCall":@YES,@"width":@320,@"height":@180}];
    uint32_t mg=obs_source_get_audio_mixers(g.source), mc=obs_source_get_audio_mixers(col.source);
    fprintf(stderr,"GUESTBUS invitado buses=%u mixers=%u auriculares=%d | color buses=%u mixers=%u\n",g.buses,mg,g.monitorWhenIdle,col.buses,mc);
    BOOL ok=g && !g.busMaster && !(mg&1) && g.monitorWhenIdle;
    [e shutdown]; fprintf(stderr,ok?"GUESTBUS OK\n":"GUESTBUS FAIL\n"); exit(ok?0:5);
}
// Autoprueba: recibir de verdad a un invitado desde un enlace de recepción (dominio propio).
static void run_selftest_guestrecv(NSArray<NSString *> *args)
{
    NSUInteger i=[args indexOfObject:@"--selftest-guestrecv"];
    NSString *url=i+1<args.count?args[i+1]:@"";
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"GUESTRECV FAIL start: %s\n",err.UTF8String);exit(2);}
    MRInput *g=[e addInputKind:MRInputKindBrowser title:@"Invitado" settings:@{@"url":url,@"mesaVideoCall":@YES}];
    [e setPreview:g];
    fprintf(stderr,"GUESTRECV url %s\n",url.UTF8String);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:35]];
    fprintf(stderr,"GUESTRECV tamaño %ux%u\n",obs_source_get_width(g.source),obs_source_get_height(g.source));
    [e shutdown]; fprintf(stderr,"GUESTRECV FIN\n"); exit(0);
}
// Autoprueba: enlaces de Boig Call (invitación, dirección y recepción).
static void run_selftest_calllinks(void)
{
    NSDictionary *l=BCCallMakeLinks(@"bcsalaprueba",@"clave",@"gprueba123",@"Ana",@{@"quality":@0,@"record":@YES,@"screenshare":@YES,@"proaudio":@NO,@"bitrate":@2500,@"extra":@"&denoise=0&room=otra"});
    for(NSString *k in @[@"invite",@"director",@"receiver"]) fprintf(stderr,"CALLLINKS %s %s\n",k.UTF8String,[l[k] UTF8String]);
    NSDictionary *d=BCCallLinks(@{@"url":@"https://vdo.ninja/?room=079DA665&view=20452225_9C52&solo&cleanoutput"});
    for(NSString *k in @[@"invite",@"director",@"screen"]) fprintf(stderr,"CALLLINKS derivado %s %s\n",k.UTF8String,[d[k] UTF8String]);
    NSDictionary *nl=BCCallLinks(@{@"url":l[@"receiver"],@"mesaInvite":l[@"invite"]});
    fprintf(stderr,"CALLLINKS pantalla %s\n",[nl[@"screen"] UTF8String]);
    BOOL ok=[l[@"invite"] containsString:@"view=retgprueba123"] && [l[@"director"] isEqual:@"https://invitados.iahoraquehago.com/?director=bcsalaprueba&password=clave"] && [l[@"invite"] hasPrefix:@"https://invitados.iahoraquehago.com/"] && [d[@"invite"] hasPrefix:@"https://vdo.ninja/"] && [d[@"director"] hasPrefix:@"https://vdo.ninja/"] && [d[@"screen"] hasPrefix:@"https://vdo.ninja/"] && ![l[@"invite"] containsString:@"room=otra"] && [l[@"receiver"] containsString:@"videobitrate=2500"] && [d[@"invite"] containsString:@"push=20452225_9C52"] && [d[@"screen"] containsString:@"view=20452225_9C52:s,20452225_9C52ss"] && [nl[@"screen"] containsString:@"view=gprueba123ss"] && [l[@"invite"] containsString:@"screenshareid=gprueba123ss"];
    fprintf(stderr,ok?"CALLLINKS OK\n":"CALLLINKS FAIL\n"); exit(ok?0:5);
}
// Autoprueba: saltar dentro de un clip (reproduciendo y parado).
static void run_selftest_seek(NSString *file)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"SEEKTEST FAIL start\n");exit(2);}
    MRInput *v=[e addInputKind:MRInputKindVideoFile title:@"Clip" settings:@{@"local_file":file}];
    [e setPreview:v]; [e mediaRestart:v];
    void (^wait)(double)=^(double s){[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];};
    wait(1.0); [e seekInput:v fraction:.7]; wait(0.5);
    MRMediaTime a=[e mediaTimeForInput:v];
    [e mediaStop:v]; wait(0.5); [e seekInput:v fraction:.3]; wait(0.8);
    MRMediaTime b=[e mediaTimeForInput:v]; int st=(int)obs_source_media_get_state(v.source);
    fprintf(stderr,"SEEKTEST reproduciendo: %lld/%lld ms | parado->30%%: %lld ms estado=%d\n",a.elapsedMs,a.durationMs,b.elapsedMs,st);
    BOOL ok=a.durationMs>0 && llabs(a.elapsedMs-(int64_t)(.7*a.durationMs))<1200 && llabs(b.elapsedMs-(int64_t)(.3*b.durationMs))<600 && st==OBS_MEDIA_STATE_PAUSED;
    [e shutdown]; fprintf(stderr,ok?"SEEKTEST OK\n":"SEEKTEST FAIL\n"); exit(ok?0:5);
}
// Autoprueba: cambiar la fuente de una entrada en Programa y en un overlay.
static void run_selftest_audiofx(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"AUDIOFX FAIL start\n");exit(2);}
    BOOL ok=BCAudioFXSelfTest();
    ok&=BCVoiceCleanSelfTest();
    {   // Máster y buses: el silencio quita la pista sin perder el envío; AFL y AUR abren la escucha del bus.
        MRInput *t=[e addInputKind:MRInputKindAudio title:@"Bus prueba" settings:@{@"device_id":@"default"}];
        BOOL bok=NO;
        if(t){
            t.buses=1|2; [e updateMixersFor:t];
            uint32_t before=obs_source_get_audio_mixers(t.audioSource);
            [e setBus:1 muted:YES]; uint32_t muted=obs_source_get_audio_mixers(t.audioSource);
            [e setBus:1 muted:NO]; uint32_t after=obs_source_get_audio_mixers(t.audioSource);
            [e toggleBusHeadphones:0]; [e toggleBusSolo:1 additive:NO];
            BOOL solo=[e busSoloActive:1] && [e busInHeadphones:0];
            [e toggleBusSolo:1 additive:NO]; [e toggleBusHeadphones:0];
            bok=before==3 && muted==1 && after==3 && t.buses==3 && solo && ![e busSoloActive:1];
            fprintf(stderr,"BUSES mezclas %u → silencio A %u → %u · AFL/AUR %s\n",before,muted,after,solo?"sí":"no");
            [e removeInput:t];
        }
        fprintf(stderr,bok?"BUSES OK\n":"BUSES FAIL\n"); ok&=bok;
    }
    {   // Limpieza automática: activada en el primer micrófono físico, desactivada en uno virtual.
        AudioObjectPropertyAddress pa={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        UInt32 sz=0; AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&pa,0,NULL,&sz);
        AudioObjectID devs[128]; if(sz>sizeof devs) sz=sizeof devs; AudioObjectGetPropertyData(kAudioObjectSystemObject,&pa,0,NULL,&sz,devs);
        NSString *phys=nil,*virt=nil;
        for(UInt32 k=0;k<sz/4;k++){
            AudioObjectPropertyAddress ia={kAudioDevicePropertyStreams,kAudioObjectPropertyScopeInput,kAudioObjectPropertyElementMain}; UInt32 ss=0;
            if(AudioObjectGetPropertyDataSize(devs[k],&ia,0,NULL,&ss)||!ss) continue;
            UInt32 t=0,ts=4; AudioObjectPropertyAddress ta={kAudioDevicePropertyTransportType,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
            AudioObjectGetPropertyData(devs[k],&ta,0,NULL,&ts,&t);
            CFStringRef u=NULL; UInt32 us=sizeof u; AudioObjectPropertyAddress ua={kAudioDevicePropertyDeviceUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
            if(AudioObjectGetPropertyData(devs[k],&ua,0,NULL,&us,&u)||!u) continue;
            NSString *uid=CFBridgingRelease(u);
            if(t==kAudioDeviceTransportTypeVirtual||t==kAudioDeviceTransportTypeAggregate){ if(!virt) virt=uid; } else if(t&&!phys) phys=uid;
        }
        BOOL (^state)(NSString *,BOOL *)=^BOOL(NSString *uid,BOOL *on){
            MRInput *m=[e addInputKind:MRInputKindAudio title:@"Micro prueba" settings:@{@"device_id":uid}];
            obs_source_t *f=m?BCVoiceCleanFor(m.audioSource,NO):NULL; if(!f) return NO;
            *on=obs_source_enabled(f); obs_source_release(f); [e removeInput:m]; return YES; };
        BOOL on=NO, vok=YES, pok=YES;
        if(phys){ pok=state(phys,&on) && on; fprintf(stderr,"VOZIA micro físico %s: %s\n",phys.UTF8String,pok?"activada":"FAIL"); }
        if(virt){ vok=state(virt,&on) && !on; fprintf(stderr,"VOZIA micro virtual %s: %s\n",virt.UTF8String,vok?"desactivada":"FAIL"); }
        ok&=pok&&vok;
    }
    // Renumeración por posición y LUTs de la casa.
    MRInput *a=[e addInputKind:MRInputKindColour title:@"Uno" settings:@{@"color":@(0xFF3366CC)}];
    MRInput *b=[e addInputKind:MRInputKindColour title:@"Dos" settings:@{@"color":@(0xFF33CC66)}];
    MRInput *c=[e addInputKind:MRInputKindImage title:@"Tres" settings:@{}];
    [e configureLayer:1 onInput:a settings:@{@"input":@(c.number),@"x":@0,@"y":@0,@"width":@960,@"height":@540,@"visible":@YES}];
    [e.multicorderInputs addObject:@(c.number)];
    [e.inputs setArray:@[c,a,b]]; [e renumberInputsByPosition];
    BOOL nums=c.number==1 && a.number==2 && b.number==3 && [[a layerAtSlot:1][@"input"] integerValue]==1 && [e.multicorderInputs containsObject:@1] && ![e.multicorderInputs containsObject:@3];
    fprintf(stderr,"RENUMERAR %s (c=%ld a=%ld b=%ld capa=%ld)\n",nums?"OK":"FAIL",(long)c.number,(long)a.number,(long)b.number,(long)[[a layerAtSlot:1][@"input"] integerValue]);
    NSArray *luts=BCCubeNames(c);
    BOOL lut=[luts containsObject:@"BC LUT Sombra"] && [luts containsObject:@"BC LUT Retoque"];
    for(NSString *n in luts){ obs_source_t *f=obs_source_get_filter_by_name(c.source,n.UTF8String); if(obs_source_enabled(f)) lut=NO; obs_source_release(f); }
    fprintf(stderr,"LUTS %s %s\n",lut?"OK":"FAIL",[[luts componentsJoinedByString:@", "] UTF8String]);
    [e shutdown]; exit(ok&&nums&&lut?0:1);
}
static void run_selftest_replace(NSString *file)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"REPLACETEST FAIL start\n");exit(2);}
    MRInput *a=[e addInputKind:MRInputKindColour title:@"Uno" settings:@{@"color":@(0xFF3366CC)}];
    MRInput *b=[e addInputKind:MRInputKindColour title:@"Dos" settings:@{@"color":@(0xFF33CC66)}];
    MRInput *c=[e addInputKind:MRInputKindColour title:@"Tres" settings:@{@"color":@(0xFFCC3333)}];
    [e cutTo:a]; [e toggleOverlay:1 input:b]; [e setPreview:c];
    [e setVolume:.5 input:c];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    MRInput *a2=[e replaceInput:a kind:MRInputKindVideoFile title:nil settings:@{@"local_file":file}];
    MRInput *b2=[e replaceInput:b kind:MRInputKindColour title:@"Dos bis" settings:@{@"color":@(0xFFFFFFFF)}];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    NSArray *nums=[e.inputs valueForKey:@"number"];
    fprintf(stderr,"REPLACETEST orden=%s programa=%ld(%s) overlay1=%ld preview=%ld\n",[[nums componentsJoinedByString:@","] UTF8String],(long)e.programInput.number,e.programInput.title.UTF8String,(long)[e overlayInput:1].number,(long)e.previewInput.number);
    BOOL ok=a2 && b2 && [nums isEqual:@[@1,@2,@3]] && e.programInput==a2 && a2.kind==MRInputKindVideoFile && [e overlayInput:1]==b2 && e.previewInput==c && e.inputs[0]==a2;
    [e shutdown]; fprintf(stderr,ok?"REPLACETEST OK\n":"REPLACETEST FAIL\n"); exit(ok?0:5);
}
// Autoprueba de la T-bar: mezcla a medias, final y cancelación.
static void run_selftest_tbar(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"TBARTEST FAIL start\n");exit(2);}
    MRInput *a=[e addInputKind:MRInputKindColour title:@"A" settings:@{@"color":@(0xFF3366CC)}];
    MRInput *b=[e addInputKind:MRInputKindColour title:@"B" settings:@{@"color":@(0xFF22AA44)}];
    [e setPreview:a]; [e cut]; [e setPreview:b];
    void (^spin)(double)=^(double s){[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];};
    BOOL ok=e.programInput==a && e.previewInput==b;
    [e tbarSet:.5]; spin(.2);
    BOOL half=e.tbarActive && e.programInput==a;
    [e tbarRelease:.5]; spin(.1);
    BOOL stillHalf=e.tbarActive;
    [e tbarSet:1]; spin(.2);
    BOOL done=!e.tbarActive && e.programInput==b && e.previewInput==a;
    [e tbarSet:.4]; spin(.1); [e tbarSet:0]; [e tbarRelease:0]; spin(.2);
    BOOL cancelled=!e.tbarActive && e.programInput==b && e.previewInput==a;
    fprintf(stderr,"TBARTEST inicio=%d mitad=%d sueltaMitad=%d final=%d cancelada=%d\n",ok,half,stillHalf,done,cancelled);
    [e shutdown]; BOOL all=ok&&half&&stillHalf&&done&&cancelled;
    fprintf(stderr,all?"TBARTEST OK\n":"TBARTEST FAIL\n"); exit(all?0:5);
}
// Autoprueba de rótulos: dibuja cada plantilla a PNG y prueba las órdenes.
static BOOL snapshotSource(obs_source_t *src, NSString *path)
{
    __block BOOL ok=NO;
    obs_enter_graphics();
    gs_texrender_t *tr=gs_texrender_create(GS_BGRA,GS_ZS_NONE);
    if(gs_texrender_begin(tr,1920,1080)){
        struct vec4 bg; vec4_set(&bg,.16f,.2f,.26f,1.f);
        gs_clear(GS_CLEAR_COLOR,&bg,0,0); gs_ortho(0,1920,0,1080,-100,100);
        obs_source_video_render(src); gs_texrender_end(tr);
        gs_stagesurf_t *st=gs_stagesurface_create(1920,1080,GS_BGRA);
        gs_stage_texture(st,gs_texrender_get_texture(tr));
        uint8_t *data; uint32_t line;
        if(gs_stagesurface_map(st,&data,&line)){
            CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef c=CGBitmapContextCreate(data,1920,1080,8,line,cs,kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little);
            CGImageRef img=CGBitmapContextCreateImage(c);
            NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:img];
            ok=[[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
            CGImageRelease(img); CGContextRelease(c); CGColorSpaceRelease(cs);
            gs_stagesurface_unmap(st);
        }
        gs_stagesurface_destroy(st);
    }
    gs_texrender_destroy(tr);
    obs_leave_graphics();
    return ok;
}
static BOOL snapshotProgram(NSString *path)
{
    obs_canvas_t *pc=MREngine.shared.programCanvas; if(!pc) return NO;
    struct obs_video_info ovi={0}; if(!obs_canvas_get_video_info(pc,&ovi)) return NO;
    uint32_t W=ovi.base_width, H=ovi.base_height; BOOL ok=NO;
    obs_enter_graphics();
    gs_texrender_t *tr=gs_texrender_create(GS_BGRA,GS_ZS_NONE);
    if(gs_texrender_begin(tr,W,H)){
        struct vec4 bg; vec4_zero(&bg); gs_clear(GS_CLEAR_COLOR,&bg,0,0); gs_ortho(0,W,0,H,-100,100);
        obs_canvas_render(pc); gs_texrender_end(tr);
        gs_stagesurf_t *st=gs_stagesurface_create(W,H,GS_BGRA); gs_stage_texture(st,gs_texrender_get_texture(tr));
        uint8_t *data; uint32_t line;
        if(gs_stagesurface_map(st,&data,&line)){
            CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef c=CGBitmapContextCreate(data,W,H,8,line,cs,kCGImageAlphaNoneSkipFirst|kCGBitmapByteOrder32Little);
            CGImageRef img=CGBitmapContextCreateImage(c); NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:img];
            ok=[[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
            CGImageRelease(img); CGContextRelease(c); CGColorSpaceRelease(cs); gs_stagesurface_unmap(st);
        }
        gs_stagesurface_destroy(st);
    }
    gs_texrender_destroy(tr); obs_leave_graphics(); return ok;
}
static void run_selftest_graphic(NSString *dir)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"GFXTEST FAIL start\n");exit(2);}
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *csv=[dir stringByAppendingPathComponent:@"invitados.csv"];
    [@"nombre;cargo\nLaura Martín;Directora de informativos\n\"Pere Soler, Jr.\";Analista político\nAna Ruiz;Corresponsal en Bruselas\n" writeToFile:csv atomically:YES encoding:NSUTF8StringEncoding error:nil];
    void (^spin)(double)=^(double s){[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]];};
    MRInput *lower=[e addInputKind:MRInputKindTitle title:@"Rótulo" settings:@{@"bcGraphic":@"lower",@"line1":@"Jordi Boig",@"line2":@"Realizador · IA, ahora qué hago",@"accent":@(0xFF1CA8FF)}];
    MRInput *data=[e addInputKind:MRInputKindTitle title:@"Invitados" settings:@{@"bcGraphic":@"lower",@"csv":csv,@"csvHeader":@YES,@"row":@1,@"accent":@(0xFFDC881B)}];
    MRInput *count=[e addInputKind:MRInputKindTitle title:@"Cuenta" settings:@{@"bcGraphic":@"countdown",@"seconds":@95,@"label":@"Empezamos en"}];
    MRInput *clock=[e addInputKind:MRInputKindTitle title:@"Reloj" settings:@{@"bcGraphic":@"clock"}];
    MRInput *ticker=[e addInputKind:MRInputKindTitle title:@"Deslizante" settings:@{@"bcGraphic":@"ticker",@"label":@"Última hora",@"text":@"La mesa de realización ya tiene rótulos animados | Cuenta atrás, reloj y rótulos con datos CSV | Barrido de entrada al pasar a programa",@"speed":@160,@"accent":@(0xFF3A2CEC)}];
    BOOL made=lower && data && count && clock && ticker && BCIsGraphic(lower.source) && BCIsGraphic(ticker.source);
    if(!made){fprintf(stderr,"GFXTEST FAIL inputs\n");exit(3);}
    spin(.3);
    BOOL pics=YES;
    for(MRInput *i in @[lower,data,count,clock,ticker])
        pics&=snapshotSource(i.source,[dir stringByAppendingFormat:@"/%@.png",i.title]);
    // Fila siguiente del CSV
    BCGraphicCommand(data.source,@"next"); spin(.1);
    NSDictionary *st=BCGraphicState(data.source);
    BOOL rows=[st[@"rows"] integerValue]==3 && [st[@"row"] integerValue]==2;
    pics&=snapshotSource(data.source,[dir stringByAppendingPathComponent:@"Invitados-fila2.png"]);
    BCGraphicCommand(data.source,@"prev"); BCGraphicCommand(data.source,@"prev");
    BOOL wrap=[BCGraphicState(data.source)[@"row"] integerValue]==3;
    // Cuenta atrás: inicia, avanza, pausa y reinicia
    BCGraphicCommand(count.source,@"toggle"); spin(1.3);
    double left=[BCGraphicState(count.source)[@"remaining"] doubleValue];
    BCGraphicCommand(count.source,@"toggle"); BOOL paused=![BCGraphicState(count.source)[@"running"] boolValue];
    spin(.4); double still=[BCGraphicState(count.source)[@"remaining"] doubleValue];
    BCGraphicCommand(count.source,@"reset"); double reset=[BCGraphicState(count.source)[@"remaining"] doubleValue];
    BOOL counting=left<94 && left>92.5 && paused && fabs(still-left)<.01 && reset==95;
    // Animación de entrada a medias
    BCGraphicCommand(lower.source,@"replay"); spin(.18);
    pics&=snapshotSource(lower.source,[dir stringByAppendingPathComponent:@"Rotulo-entrando.png"]);
    // Se guarda en la sesión con la plantilla
    NSDictionary *preset=[e presetForPath:[dir stringByAppendingPathComponent:@"x.mesapreset"]];
    BOOL saved=NO; for(NSDictionary *i in preset[@"inputs"]) if([i[@"obs_settings"] containsString:@"\"bcGraphic\":\"ticker\""]) saved=YES;
    fprintf(stderr,"GFXTEST imagenes=%d filas=%d vuelta=%d cuenta=%.2f pausa=%d reinicio=%.0f guardado=%d\n",pics,rows,wrap,left,paused,reset,saved);
    [e shutdown]; BOOL all=pics&&rows&&wrap&&counting&&saved;
    fprintf(stderr,all?"GFXTEST OK\n":"GFXTEST FAIL\n"); exit(all?0:5);
}
// Autoprueba del medidor Master: un archivo con audio en programa.
static void run_selftest_meter(NSString *file)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]){fprintf(stderr,"METERTEST FAIL start\n");exit(2);}
    MRInput *v=[e addInputKind:MRInputKindVideoFile title:@"Voz" settings:@{@"local_file":file}];
    MRInput *c=[e addInputKind:MRInputKindColour title:@"Fondo" settings:@{@"color":@(0xFF3366CC)}];
    if(getenv("METER_TRIM")){
        __block BOOL done=NO; __block NSString *trimErr=nil;
        [e setRangeFor:v start:atoll(getenv("METER_TRIM")) end:atoll(getenv("METER_TRIM"))+60000 completion:^(NSString *m){trimErr=m;done=YES;}];
        for(int i=0;i<600 && !done;i++)[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        fprintf(stderr,"METERTEST recorte=%s\n",done?(trimErr?trimErr.UTF8String:"ok"):"sin terminar");
    }
    [e setPreview:v]; [e cut]; [e setPreview:c];
    float best=-96,bestIn=-96;
    for(int i=0;i<10;i++){
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.3]];
        best=MAX(best,MAX(e.masterPeakL,e.masterPeakR)); bestIn=MAX(bestIn,v.peakL);
        fprintf(stderr,"METERTEST t=%.1f master=%.1f/%.1f entrada=%.1f estado=%d\n",i*.3,e.masterPeakL,e.masterPeakR,v.peakL,(int)obs_source_media_get_state(v.source));
    }
    [e shutdown]; BOOL ok=best>-60 && bestIn>-60;
    fprintf(stderr,ok?"METERTEST OK\n":"METERTEST FAIL\n"); exit(ok?0:5);
}
// Capas: graba Programa con una capa con marco (recta, girada y recortada) y deja los MOV para revisar los píxeles.
static void layers_record(MREngine *e, NSString *tag)
{
    NSString *err=nil;
    if(![e startRecording:&err]) { fprintf(stderr, "SELFTEST FAIL rec %s\n", err.UTF8String); exit(4); }
    for(int i=0;i<3;i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    [e stopRecording];
    for(int i=0;i<2;i++) [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    fprintf(stderr, "CAPAS %s %s\n", tag.UTF8String, e.lastRecordingPath.UTF8String);
}
@interface AVCaptureDeviceFormat (MesaCaptureFormatTest)
@property (nonatomic, readonly) NSString *obsPropertyListInternalRepresentation;
@end
// Cámara en modo manual: aplica varios formatos (resolución + formato de píxel + fps) y comprueba el tamaño que entrega la fuente.
static void run_selftest_camformat(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    NSArray *cams=[e availableDevicesForKind:MRInputKindCamera];
    if(!cams.count) { fprintf(stderr, "CAMARA ninguna conectada\n"); [e shutdown]; return; }
    AVCaptureDevice *dev=[AVCaptureDevice deviceWithUniqueID:cams[0][@"id"]];
    MRInput *cam=[e addInputKind:MRInputKindCamera title:cams[0][@"name"] settings:@{@"device":cams[0][@"id"],@"device_name":cams[0][@"name"],@"enable_audio":@NO,@"use_preset":@YES,@"preset":AVCaptureSessionPreset1280x720}];
    fprintf(stderr, "CAMARA permiso %ld (3=concedido)\n", (long)[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]);
    [e setPreview:cam]; [e cut];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3]];
    fprintf(stderr, "CAMARA %s preset 720p -> %ux%u\n", [cams[0][@"name"] UTF8String], obs_source_get_width(cam.source), obs_source_get_height(cam.source));
    NSMutableSet *seen=[NSMutableSet set]; int ok=0, tried=0;
    for(AVCaptureDeviceFormat *f in dev.formats) {
        if(tried>=4 || !f.videoSupportedFrameRateRanges.count || ![f respondsToSelector:@selector(obsPropertyListInternalRepresentation)]) continue;
        CMVideoDimensions d=CMVideoFormatDescriptionGetDimensions(f.formatDescription); FourCharCode c=CMFormatDescriptionGetMediaSubType(f.formatDescription);
        NSString *tag=[NSString stringWithFormat:@"%u", (unsigned)c]; if([seen containsObject:tag] && d.height!=1080) continue; [seen addObject:tag];
        AVFrameRateRange *r=nil; for(AVFrameRateRange *x in f.videoSupportedFrameRateRanges) if(!r || x.maxFrameRate>r.maxFrameRate) r=x; CMTime t=r.minFrameDuration;
        [e updateInput:cam settings:@{@"use_preset":@NO,@"supported_format":f.obsPropertyListInternalRepresentation,@"frame_rate":@{@"numerator":@(t.timescale),@"denominator":@(t.value)}}];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3]]; tried++;
        uint32_t w=obs_source_get_width(cam.source), h=obs_source_get_height(cam.source); BOOL good=(w==(uint32_t)d.width && h==(uint32_t)d.height); ok+=good;
        fprintf(stderr, "CAMARA manual %dx%d %c%c%c%c %.2f fps -> %ux%u %s\n", d.width, d.height, (int)(c>>24)&255,(int)(c>>16)&255,(int)(c>>8)&255,(int)c&255, 1.0/CMTimeGetSeconds(t), w, h, good?"OK":"DISTINTO");
    }
    fprintf(stderr, "CAMARA %d/%d formatos aplicados\n", ok, tried);
    [e shutdown];
}
// Merge entre dos entradas que comparten la misma capa en sitios, tamaños y giros distintos (con esquinas y marco).
// Composición «Panel de seis»: seis entradas de color (A con imagen si hay BC_MERGE_IMAGE), toma 1 → Merge → toma 2.
static void run_selftest_composition(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    NSString *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
    NSArray *colors=@[@(0xFF3050E0u),@(0xFF30C060u),@(0xFFE08030u),@(0xFFC040C0u),@(0xFF20C0E0u),@(0xFF8080F0u)];
    NSMutableDictionary *slots=[NSMutableDictionary dictionary];
    for(NSUInteger k=0;k<6;k++){
        MRInput *i=(k==0 && img) ? [e addInputKind:MRInputKindImage title:@"Cam A" settings:@{@"file":img}]
                                 : [e addInputKind:MRInputKindColour title:[NSString stringWithFormat:@"Cam %@",BCCompositionLetters()[k]] settings:@{@"color":colors[k],@"width":@1280,@"height":@720}];
        slots[BCCompositionLetters()[k]]=@(i.number);
    }
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
    NSString *tid=NSProcessInfo.processInfo.environment[@"BC_COMP"] ?: @"panel6";
    NSArray *shots=BCCompositionCreate(tid,NSProcessInfo.processInfo.environment[@"BC_COMP_STYLE"] ?: @"Noche",slots,@[],nil);
    fprintf(stderr, "COMP tomas %lu\n", (unsigned long)shots.count);
    if(shots.count<2) { fprintf(stderr, "SELFTEST FAIL comp\n"); exit(3); }
    if(NSProcessInfo.processInfo.environment[@"BC_COMP_LOOK"])
        fprintf(stderr, "COMP aspecto %d\n", BCCompositionApply(shots[0],@{@"style":@"Degradado",@"bgColor":@(0xFF402010u),@"bgColor2":@(0xFF2060C0u),
            @"borderWidth":@6,@"borderColor":@(0xFF00E0FFu),@"radius":@40,@"cards":@NO}));
    for(int k=0;k<3;k++){ [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]]; [e refreshLayerBorders]; }
    [e setPreview:shots[0]]; [e cut];
    NSString *slot=nil; for(NSString *s in MREngine.transitionSlots) if([[MREngine effectsForSlot:s] containsObject:@"Merge"]) { slot=s; break; }
    NSMutableDictionary *o=[[e optionsForSlot:slot] mutableCopy]; o[@"effect"]=@"Merge"; o[@"duration"]=@1500; [e setOptions:o forSlot:slot];
    if(![e startRecording:&err]) { fprintf(stderr, "SELFTEST FAIL rec\n"); exit(4); }
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    NSUInteger to=MIN(shots.count-1,(NSUInteger)MAX(1,[NSProcessInfo.processInfo.environment[@"BC_COMP_TO"] integerValue]));
    [e setPreview:shots[to]]; fprintf(stderr, "COMP take %d\n", [e takeSlot:slot input:shots[to]]);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2.5]];
    [e stopRecording];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
    fprintf(stderr, "COMP %s\n", e.lastRecordingPath.UTF8String);
    [e shutdown];
    fprintf(stderr, "SELFTEST OK\n");
}
// --selftest-lut save|load RUTA: en «save» activa Sombra (intensidad 0,6) y una LUT propia en una imagen y guarda la sesión;
// en «load», en otro arranque, la abre y comprueba que las LUT siguen activas.
static void lutState(MRInput *i, NSString *name, BOOL *on, double *amount) {
    obs_source_t *f=obs_source_get_filter_by_name(i.source,name.UTF8String); *on=NO; *amount=-1;
    if(!f) return;
    obs_data_t *s=obs_source_get_settings(f); *on=obs_source_enabled(f); *amount=obs_data_get_double(s,"amount"); obs_data_release(s); obs_source_release(f);
}
static void run_selftest_lut(NSArray *args)
{
    NSUInteger k=[args indexOfObject:@"--selftest-lut"]; if(k+2>=args.count) { fprintf(stderr,"uso: --selftest-lut save|load RUTA\n"); exit(1); }
    NSString *mode=args[k+1], *path=args[k+2];
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    NSString *cube=[NSBundle.mainBundle pathForResource:@"Retoque" ofType:@"cube" inDirectory:@"LUTs"];
    if([mode isEqual:@"save"]){
        MRInput *i=[e addInputKind:MRInputKindImage title:@"Cámara de prueba" settings:@{@"file":NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"] ?: @""}];
        BCEnsureHouseLUTs(i);
        obs_source_t *f=obs_source_get_filter_by_name(i.source,"BC LUT Sombra");
        if(!f){ fprintf(stderr,"SELFTEST FAIL sin Sombra\n"); exit(3); }
        obs_source_set_enabled(f,true); obs_data_t *u=obs_data_create(); obs_data_set_double(u,"amount",.6); obs_source_update(f,u); obs_data_release(u); obs_source_release(f);
        NSString *custom=BCAppendCube(i,cube,&err);
        fprintf(stderr,"LUT propia %s\n",custom.UTF8String ?: "fallo");
        [e savePresetTo:path];
    } else {
        if(![e loadPresetFrom:path]){ fprintf(stderr,"SELFTEST FAIL carga\n"); exit(4); }
        MRInput *i=e.inputs.firstObject; BOOL on; double amount; BOOL ok=YES;
        lutState(i,@"BC LUT Sombra",&on,&amount); fprintf(stderr,"Sombra activa=%d intensidad=%.2f\n",on,amount); ok&=on && fabs(amount-.6)<.01;
        lutState(i,@"BC LUT Retoque",&on,&amount); fprintf(stderr,"Retoque activa=%d\n",on); ok&=!on;
        NSArray *names=BCCubeNames(i); fprintf(stderr,"LUTs: %s\n",[names componentsJoinedByString:@", "].UTF8String);
        NSUInteger customs=0; for(NSString *n in names) if(!BCHouseLUTName(n)) { lutState(i,n,&on,&amount); customs++; ok&=on; fprintf(stderr,"propia %s activa=%d\n",n.UTF8String,on); }
        ok&=customs==1 && names.count==3;
        fprintf(stderr, ok ? "SELFTEST OK\n" : "SELFTEST FAIL lut\n");
    }
    [e shutdown];
}
static void run_selftest_merge(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    MRInput *a=[e addInputKind:MRInputKindColour title:@"A" settings:@{@"color":@(0xFFFF0000u),@"width":@1920,@"height":@1080}];
    MRInput *b=[e addInputKind:MRInputKindColour title:@"B" settings:@{@"color":@(0xFF404040u),@"width":@1920,@"height":@1080}];
    // Con BC_MERGE_IMAGE (imagen de 640 × 360 con detalle) se ve si el fundido deja estela: en A la capa va recortada
    // a la zona central y en B entera salvo 80 px a la izquierda.
    NSString *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
    MRInput *pip=img ? [e addInputKind:MRInputKindImage title:@"PiP" settings:@{@"file":img}]
                     : [e addInputKind:MRInputKindColour title:@"PiP" settings:@{@"color":@(0xFF0000FFu),@"width":@640,@"height":@360}];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
    [e configureLayer:1 onInput:a settings:@{@"input":@(pip.number),@"visible":@YES,@"x":@100,@"y":@100,@"width":@480,@"height":@270,@"rotation":@0,@"border":@YES,@"borderWidth":@12,@"borderColor":@(0xFF00F0F6u),@"radius":@30,
        @"left":@(img?160:0),@"right":@(img?160:0),@"top":@(img?90:0),@"bottom":@(img?90:0)}];
    [e configureLayer:1 onInput:b settings:@{@"input":@(pip.number),@"visible":@YES,@"x":@80,@"y":@60,@"width":@1760,@"height":@990,@"rotation":@0,@"border":@YES,@"borderWidth":@24,@"borderColor":@(0xFF00F0F6u),@"radius":@30,@"left":@80}];
    [e refreshLayerBorders];
    [e setPreview:a]; [e cut];
    NSString *slot=nil; for(NSString *s in MREngine.transitionSlots) if([[MREngine effectsForSlot:s] containsObject:@"Merge"]) { slot=s; break; }
    if(!slot) { fprintf(stderr, "SELFTEST FAIL sin ranura Merge\n"); exit(6); }
    NSMutableDictionary *o=[[e optionsForSlot:slot] mutableCopy]; o[@"effect"]=@"Merge"; o[@"duration"]=@2000; [e setOptions:o forSlot:slot];
    if(![e startRecording:&err]) { fprintf(stderr, "SELFTEST FAIL rec\n"); exit(4); }
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    [e setPreview:b];
    fprintf(stderr, "MERGE ranura %s take %d\n", slot.UTF8String, [e takeSlot:slot input:b]);
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3]];
    [e stopRecording];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
    fprintf(stderr, "MERGE %s\n", e.lastRecordingPath.UTF8String);
    [e shutdown];
    fprintf(stderr, "SELFTEST OK\n");
}
static void run_selftest_layers(void)
{
    MREngine *e=[MREngine shared]; NSString *err=nil;
    if(![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    // Colores empaquetados ABGR: azul de fondo, capa roja de 640 × 360, marco verde.
    MRInput *base=[e addInputKind:MRInputKindColour title:@"Fondo" settings:@{@"color":@(0xFFFF0000u),@"width":@1920,@"height":@1080}];
    MRInput *pip=[e addInputKind:MRInputKindColour title:@"PiP" settings:@{@"color":@(0xFF0000FFu),@"width":@640,@"height":@360}];
    if(!base || !pip) { fprintf(stderr, "SELFTEST FAIL inputs\n"); exit(3); }
    // Caja más ancha que la imagen: la imagen queda centrada (80 px a cada lado) y el marco debe abrazarla.
    NSDictionary *l=@{@"input":@(pip.number),@"visible":@YES,@"x":@200,@"y":@150,@"width":@800,@"height":@360,@"rotation":@0,
                      @"border":@YES,@"borderWidth":@20,@"borderColor":@(0xFF00FF00u)};
    if(![e configureLayer:1 onInput:base settings:l]) { fprintf(stderr, "SELFTEST FAIL layer\n"); exit(5); }
    [e setPreview:base]; [e cut];
    for(int i=0;i<2;i++) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]]; [e refreshLayerBorders]; }
    NSSize z=[e layerSourceSize:1 onInput:base];
    NSDictionary *tight=[BCLayerDesigner tightLayout:[base layerAtSlot:1] size:z];
    fprintf(stderr, "CAPAS fuente %.0fx%.0f ajustada x=%.1f y=%.1f w=%.1f h=%.1f\n", z.width, z.height, [tight[@"x"] doubleValue], [tight[@"y"] doubleValue], [tight[@"width"] doubleValue], [tight[@"height"] doubleValue]);
    layers_record(e, @"recta");
    // Girada 90° alrededor de su centro (centro en 600, 330).
    [e configureLayer:1 onInput:base settings:[BCLayerDesigner rotate:[base layerAtSlot:1] by:90 size:z]];
    [e refreshLayerBorders];
    layers_record(e, @"girada");
    // Recorte de 160 px a la izquierda sin girar: la parte visible conserva escala y sitio.
    NSMutableDictionary *c=[[BCLayerDesigner tightLayout:l size:z] mutableCopy]; c[@"left"]=@160; c[@"x"]=@([c[@"x"] doubleValue]+160); c[@"width"]=@([c[@"width"] doubleValue]-160);
    [e configureLayer:1 onInput:base settings:c]; [e refreshLayerBorders];
    NSDictionary *u=[BCLayerDesigner uncrop:[base layerAtSlot:1] size:z];
    fprintf(stderr, "CAPAS sin recorte x=%.1f w=%.1f left=%.0f\n", [u[@"x"] doubleValue], [u[@"width"] doubleValue], [u[@"left"] doubleValue]);
    layers_record(e, @"recortada");
    // Esquinas redondeadas (radio 60) sin recorte: imagen de 640 × 360 en (280,150), marco de 20 con radio exterior 80.
    [e configureLayer:1 onInput:base settings:@{@"x":@280,@"y":@150,@"width":@640,@"height":@360,@"rotation":@0,@"left":@0,@"top":@0,@"right":@0,@"bottom":@0,@"radius":@60,@"border":@YES}];
    [e refreshLayerBorders];
    NSSize zr=[e layerSourceSize:1 onInput:base];
    fprintf(stderr, "CAPAS redondeada fuente %.0fx%.0f\n", zr.width, zr.height);
    layers_record(e, @"redondeada");
    // Gris medio a través del envoltorio: debe salir con el mismo valor (sin cambio de gamma).
    [e updateInput:pip settings:@{@"color":@(0xFF808080u)}];
    [e configureLayer:1 onInput:base settings:@{@"left":@100}];
    [e refreshLayerBorders];
    layers_record(e, @"gris");
    [e configureLayer:1 onInput:base settings:@{@"border":@NO}]; [e refreshLayerBorders];
    fprintf(stderr, "CAPAS marco quitado %s\n", [e layerSourceSize:1 onInput:base].width>0 ? "ok" : "sin fuente");
    [e shutdown];
    fprintf(stderr, "SELFTEST OK\n");
}
// Pruebas: --selftest-browser URL N  |  --selftest-screen N  |  --selftest-stream SERVER KEY N
static void run_selftest_input(NSArray *args)
{
    MREngine *e = [MREngine shared];
    NSString *err = nil;
    if (![e startWithError:&err]) { fprintf(stderr, "SELFTEST FAIL start\n"); exit(2); }
    NSUInteger i;
    int secs = 8;
    MRInput *inp = nil;
    BOOL stream = NO;
    if ((i = [args indexOfObject:@"--selftest-browser"]) != NSNotFound) {
        inp = [e addInputKind:MRInputKindBrowser title:@"Web" settings:@{@"url": args[i + 1]}];
        secs = [args[i + 2] intValue];
    } else if ((i = [args indexOfObject:@"--selftest-screen"]) != NSNotFound) {
        NSArray *sc = [e availableDevicesForKind:MRInputKindScreen];
        inp = [e addInputKind:MRInputKindScreen title:@"Pantalla" settings:sc.count ? @{@"display_uuid": sc[0][@"id"]} : @{}];
        secs = [args[i + 1] intValue];
    } else if ((i = [args indexOfObject:@"--selftest-stream"]) != NSNotFound) {
        inp = [e addInputKind:MRInputKindColour title:@"Color" settings:@{@"color": @(0xFF8A3A1E)}];
        MRInput *t = [e addInputKind:MRInputKindTitle title:@"T" settings:@{@"text": @"Prueba de emisión"}];
        [e toggleOverlay:1 input:t];
        stream = YES;
        secs = [args[i + 3] intValue];
        if (![e startStreamingServer:args[i + 1] key:args[i + 2] error:&err]) {
            fprintf(stderr, "SELFTEST FAIL stream %s\n", err.UTF8String); exit(5);
        }
    }
    if (!inp) { fprintf(stderr, "SELFTEST FAIL input\n"); exit(3); }
    [e cutTo:inp];
    if (!stream && ![e startRecording:&err]) { fprintf(stderr, "SELFTEST FAIL rec %s\n", err.UTF8String); exit(4); }
    for (int s = 0; s < secs; s++) {
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        fprintf(stderr, "STATUS %s%s\n", e.statusLine.UTF8String, stream ? (e.streaming ? " [EMITIENDO]" : " [SIN EMISION]") : "");
        [BCSystemStats.shared sampleIfNeeded];
        fprintf(stderr, "RENDIMIENTO %s · procesos %lu\n", BCSystemStats.shared.summary.UTF8String, (unsigned long)BCSystemStats.shared.appProcesses);
    }
    if (stream) [e stopStreaming]; else [e stopRecording];
    fprintf(stderr, "SELFTEST REC %s\n", e.lastRecordingPath.UTF8String);
    [e shutdown];
    fprintf(stderr, "SELFTEST OK\n");
}

// DJ Caster solo: sin la mesa, nadie escucha la mezcla Master. Si el usuario no le ha dado una salida en los ajustes,
// sale por la salida actual del Mac (no se guarda: los ajustes de la mesa no cambian).
static void BCSoloDJApplyOutputs(void) {
    NSDictionary *g = MREngine.generalSettings;
    NSDictionary *outs = [g[@"busOutputs"] isKindOfClass:NSDictionary.class] ? g[@"busOutputs"] : @{};
    if ([outs[@"Master"] isKindOfClass:NSDictionary.class] && [outs[@"Master"][@"uid"] length]) {
        [BCBusOutputs.shared apply:g];
        BCSoundboard.shared.soloMasterUID = outs[@"Master"][@"uid"]; [BCSoundboard.shared rerouteAll];
        return;
    }
    AudioDeviceID dev = 0; UInt32 sz = sizeof(dev);
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef uid = NULL; UInt32 usz = sizeof(uid);
    AudioObjectPropertyAddress u = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, &dev) || !dev || AudioObjectGetPropertyData(dev, &u, 0, NULL, &usz, &uid) || !uid) {
        NSLog(@"[solo-dj] no hay salida de audio en el Mac"); return;
    }
    NSString *uidS = CFBridgingRelease(uid), *name = uidS;
    for (NSDictionary *d in BCBusOutputs.devices) if ([d[@"uid"] isEqual:uidS]) name = d[@"name"];
    double db = NSProcessInfo.processInfo.environment[@"BC_SOLO_DJ_MUTE"] ? -60 : 0;   // pruebas: la ruta existe pero no suena
    NSMutableDictionary *m = outs.mutableCopy; m[@"Master"] = @{@"uid": uidS, @"name": name, @"pair": @0, @"db": @(db)};
    NSMutableDictionary *g2 = g.mutableCopy; g2[@"busOutputs"] = m;
    [BCBusOutputs.shared apply:g2];
    // Las listas que salen por el Master y además por una tarjeta directa a este mismo aparato sonarían dos veces.
    BCSoundboard.shared.soloMasterUID = uidS; [BCSoundboard.shared rerouteAll];
}
static _Atomic float soloDJPeak;
// Menú de DJ Caster Boig suelto: licencia, actualizaciones, Edición (para pegar la licencia con ⌘V) y salir.
static void BCSoloDJMenu(void)
{
    NSMenu *main = [NSMenu new];
    NSMenu *app = [NSMenu new];
    [app addItemWithTitle:@"Acerca de DJ Caster Boig" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItemWithTitle:@"Mi licencia…" action:@selector(showLicenseInfo) keyEquivalent:@""].target = BCLicense.shared;
    NSMenuItem *upd = [app addItemWithTitle:@"Buscar actualizaciones…" action:@selector(checkNow) keyEquivalent:@""];
    upd.target = BCUpdater.shared; BCUpdater.shared.menuItem = upd;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Ocultar DJ Caster Boig" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Salir de DJ Caster Boig" action:@selector(terminate:) keyEquivalent:@"q"];
    [main addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = app;
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edición"];
    [edit addItemWithTitle:@"Deshacer" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cortar" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copiar" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Pegar" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Seleccionar todo" action:@selector(selectAll:) keyEquivalent:@"a"];
    [main addItemWithTitle:@"Edición" action:nil keyEquivalent:@""].submenu = edit;
    NSApp.mainMenu = main;
}
static void soloDJMeter(void *param, size_t mix, struct audio_data *data) {
    if (!data->data[0]) return;
    const float *s = (const float *)data->data[0]; float pk = soloDJPeak;
    for (uint32_t i = 0; i < data->frames * 2; i++) { float v = fabsf(s[i]); if (v > pk) pk = v; }
    soloDJPeak = pk;
}

@interface MRAppDelegate : NSObject <NSApplicationDelegate>
@property (strong) MRMainWindowController *wc;
@end

#if defined(BC_PANEL_TEST) && !defined(BC_RELEASE)
#include "../i18n/panels.inc"
#endif
@implementation MRAppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    // DJ Caster Boig suelto: licencia y actualizaciones propias (servidor djcaster-licencias, claves DJ-…).
    BOOL soloDJ = [args containsObject:@"--solo-dj"] || NSProcessInfo.processInfo.environment[@"BC_SOLO_DJ"]
                  || [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BCSoloDJ"] boolValue];   // app suelta «DJ Caster Boig.app»
    if (soloDJ) [BCLicense useDJCasterProduct];
    // Depuración: abre ventanas concretas al arrancar (BC_DEBUG_OPEN=audiofx:N o settings:N).
    // Pruebas: BC_DEBUG_QUIT_AFTER=N cierra la app de forma normal (como ⌘Q) a los N segundos.
    double quitAfter=[NSProcessInfo.processInfo.environment[@"BC_DEBUG_QUIT_AFTER"] doubleValue];
    if (quitAfter>0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(quitAfter*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ NSLog(@"[prueba] cierre normal");
        // Mismo camino que ⌘Q: avisa de que se cierra (apaga el motor y los filtros) y sale.
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationWillTerminateNotification object:NSApp];
        if ([NSApp.delegate respondsToSelector:@selector(applicationWillTerminate:)]) [(id)NSApp.delegate applicationWillTerminate:[NSNotification notificationWithName:NSApplicationWillTerminateNotification object:NSApp]];
        NSLog(@"[prueba] motor apagado sin fallos"); exit(0); });
    NSString *dbg=NSProcessInfo.processInfo.environment[@"BC_DEBUG_OPEN"];
    if (dbg.length) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        NSArray *p=[dbg componentsSeparatedByString:@":"]; NSInteger num=p.count>1?[p[1] integerValue]:1;
        if([p[0] isEqual:@"landing2"]){
            // Capturas para la web con la sesión de fotos del usuario: cámaras y invitados en vídeo, rótulos y composiciones.
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *D=env[@"BC_DEMO_DIR"], *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MREngine *e=MREngine.shared; NSString *dir=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"];
            MRInput *(^vid)(NSString *,NSString *)=^MRInput *(NSString *t,NSString *f){ return [e addInputKind:MRInputKindVideoFile title:t settings:@{@"local_file":[D stringByAppendingPathComponent:f],@"looping":@YES}]; };
            MRInput *(^ttl)(NSString *,NSString *,NSDictionary *)=^MRInput *(NSString *t,NSString *tpl,NSDictionary *f){
                NSString *js=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:f options:0 error:nil] encoding:NSUTF8StringEncoding];
                return [e addInputKind:MRInputKindTitle title:t settings:@{@"bcMotion":[dir stringByAppendingPathComponent:[tpl stringByAppendingString:@".bctitle"]],@"bcMotionFields":js}]; };
            MRInput *c1=vid(@"CAM 1 · Jordi",@"cam1.mp4"), *c2=vid(@"CAM 2 · Lateral izq.",@"cam2.mp4"), *c3=vid(@"CAM 3 · Lateral der.",@"cam3.mp4"), *c4=vid(@"CAM 4 · General",@"cam4.mp4");
            MRInput *g1=vid(@"Boig Call · Marta Ríos",@"g1.mp4"), *g2=vid(@"Boig Call · Andrés Vidal",@"g2.mp4"), *g3=vid(@"Boig Call · Aisha (iPhone)",@"g3.mp4"), *g4=vid(@"Boig Call · Kenji Mori",@"g4.mp4");
            for(MRInput *v in @[c1,c2,c3,c4,g1,g2,g3,g4]){ obs_source_media_restart(v.source); [e.multicorderInputs addObject:@(v.number)]; }
            MRInput *lowJ=ttl(@"Rótulo · Jordi",@"Premium · Estudio",@{@"Etiqueta":@"En el estudio",@"Nombre":@"Jordi Boig",@"Cargo":@"Realizador · Boig Caster Pro",@"Directo":@"En directo"});
            MRInput *lowM=ttl(@"Rótulo · Marta",@"Premium · Aurora",@{@"Etiqueta":@"Invitada especial",@"Nombre":@"Marta Ríos",@"Cargo":@"Podcaster y divulgadora"});
            MRInput *tick=ttl(@"Ticker · Directo",@"Ticker · Premium",@{@"Directo":@"En directo",@"Noticias":@"Episodio 12: directos profesionales desde tu Mac | Pregunta en el chat y te respondemos en directo | Nuevo episodio cada jueves a las 19:00 | Hecho con Boig Caster Pro, con DJ Caster Boig incluido"});
            NSArray *lowers=@[
                @[@"Premium · Estudio",@{@"Etiqueta":@"En el estudio",@"Nombre":@"Jordi Boig",@"Cargo":@"Realizador · Boig Caster Pro",@"Directo":@"En directo"},c1],
                @[@"Premium · Aurora",@{@"Etiqueta":@"Invitada especial",@"Nombre":@"Marta Ríos",@"Cargo":@"Podcaster y divulgadora"},g1],
                @[@"Inferior · Neón",@{@"Nombre":@"Kenji Mori",@"Cargo":@"Productor musical"},g4],
                @[@"Inferior · Pastilla con iniciales",@{@"Iniciales":@"AV",@"Nombre":@"Andrés Vidal",@"Cargo":@"Consultor de marketing"},g2],
                @[@"Inferior · Ubicación",@{@"Lugar":@"Madrid, España"},g3],
                @[@"Premium · Pregunta del público",@{@"Etiqueta":@"Pregunta del público",@"Autor":@"@lucia_crea",@"Pregunta":@"¿Puedo hacer todo esto con un MacBook Air?"},c3],
                @[@"Inferior · Titular",@{@"Tema":@"ÚLTIMA HORA",@"Titular":@"Boig Caster Pro ahora incluye DJ Caster Boig",@"Subtítulo":@"La mesa de realización completa para Mac"},c4],
                @[@"Premium · Episodio",@{@"Etiqueta":@"Episodio 12 · Temporada 3",@"Nombre":@"Directos profesionales desde tu Mac",@"Cargo":@"Con Jordi Boig y sus invitados"},c2],
                @[@"Inferior · Redes sociales",@{@"Símbolo":@"@",@"Usuario":@"@iahoraquehago",@"Red":@"Síguenos en redes"},c1],
                @[@"Premium · Notificación",@{@"Etiqueta":@"Nuevo mensaje",@"Mensaje":@"¡Saludos desde Buenos Aires!",@"Autor":@"@martin.ok"},c3],
                @[@"Inferior · Cristal",@{@"Nombre":@"Aisha Diallo",@"Cargo":@"Reportera · en directo desde la calle"},g3],
                @[@"Inferior · Editorial",@{@"Nombre":@"Jordi Boig",@"Cargo":@"IA, ¿y ahora qué hago?"},c2],
                @[@"Premium · Empezamos pronto",@{@"Etiqueta":@"En breve",@"Título":@"Empezamos pronto",@"Pie":@"Directos profesionales desde tu Mac · Episodio 12",@"Canal texto":@"@iahoraquehago",@"Web texto":@"iahoraquehago.com",@"Preguntas texto":@"Pregunta en el chat"},c4],
                @[@"Premium · Volvemos enseguida",@{@"Etiqueta":@"Pausa",@"Título":@"Volvemos enseguida",@"Canal texto":@"@iahoraquehago",@"Web texto":@"iahoraquehago.com"},c4]];
            NSWindow *mw=self.wc.window;
            void (^shotWin)(NSWindow *, NSString *)=^(NSWindow *w, NSString *name){ if(!w) return;
                NSTask *t=[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)w.windowNumber],[out stringByAppendingPathComponent:name]] error:nil terminationHandler:nil]; [t waitUntilExit]; NSLog(@"[landing] %@",name); };
            void (^later)(double, dispatch_block_t)=^(double s, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(s*NSEC_PER_SEC)),dispatch_get_main_queue(),b); };
            void (^prog)(NSString *)=^(NSString *n){ snapshotProgram([out stringByAppendingPathComponent:n]); NSLog(@"[landing] %@",n); };
            __block NSMutableArray *steps=[NSMutableArray array];
            __block void (^run)(NSUInteger)=nil;
            run=^(NSUInteger k){
                if(k>=steps.count){ NSLog(@"[landing] listo"); return; }
                NSString *name=steps[k][0]; void (^open)(void)=steps[k][1]; double wait=[steps[k][2] doubleValue];
                NSSet *before=[NSSet setWithArray:[NSApp.windows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"visible == YES"]]];
                NSLog(@"[landing] paso %@",name);
                @try { open(); } @catch(NSException *x){ NSLog(@"[landing] fallo %@: %@",name,x); }
                later(wait,^{
                    NSInteger n=0;
                    if(mw.attachedSheet){ shotWin(mw,[name stringByAppendingString:@".png"]); NSWindow *sh=mw.attachedSheet; [mw endSheet:sh]; [sh orderOut:nil]; n++; }
                    for(NSWindow *w in [NSApp.windows copy]) if(w.isVisible && w!=mw && ![before containsObject:w] && w.frame.size.width>200){
                        shotWin(w,[NSString stringWithFormat:@"%@%@.png",name,n?[NSString stringWithFormat:@"-%ld",(long)n]:@""]); n++; [w orderOut:nil]; }
                    run(k+1);
                });
            };
            BCSlidesImport(@[[D stringByAppendingPathComponent:@"slides.pdf"]], @"Episodio 12", ^(NSString *m){}, ^(NSArray *slides, NSString *err){
                MRInput *sl=[e addInputKind:MRInputKindImage title:@"Diapositivas · Episodio 12" settings:@{@"file":slides.firstObject ?: @"",@"mesaSlides":[slides componentsJoinedByString:@"\n"],@"mesaSlideIndex":@0}];
                if(slides.count>1) [e slideStep:1 input:sl];
                NSArray *pod=BCCompositionCreate(@"podcast2",@"Noche",@{@"A":@(c3.number),@"B":@(g1.number)},@[],@"Podcast · Jordi y Marta");
                NSArray *mesa=BCCompositionCreate(@"mesa4",@"Grafito",@{@"A":@(c1.number),@"B":@(g1.number),@"C":@(g2.number),@"D":@(g4.number)},@[],@"Mesa de cuatro");
                NSArray *pres=BCCompositionCreate(@"diapos",@"Noche",@{@"A":@(c2.number),@"B":@(sl.number)},@[],@"Presentación");
                [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
                NSRect vf=mw.screen.visibleFrame; double W=MIN(vf.size.width, vf.size.height*1.62);
                [mw setFrame:NSMakeRect(vf.origin.x,vf.origin.y,W,vf.size.height) display:YES]; [mw makeKeyAndOrderFront:nil];
                MRInput *podShot=pod.count>1?pod[1]:pod.firstObject;
                // BC_LANDING_MAIN=mesa4: la captura de la mesa completa lleva la mesa de cuatro en Programa (sin el rótulo de Marta).
                BOOL main4=[env[@"BC_LANDING_MAIN"] isEqual:@"mesa4"] && mesa.count;
                if(main4){ podShot=mesa.firstObject; [e cutTo:podShot]; [e setPreview:pres.count>1?pres[1]:pres.firstObject]; }
                else { [e cutTo:podShot]; if(mesa.count) [e setPreview:mesa.firstObject]; }
                later(2,^{ if(!main4) [e toggleOverlay:1 input:lowM]; [e toggleOverlay:2 input:tick]; NSString *er=nil; if(![e startRecording:&er]) NSLog(@"[landing] rec %@",er); });
                if(main4) for(NSUInteger i=0;i<mesa.count;i++){ MRInput *sh=mesa[i]; NSString *nm=[NSString stringWithFormat:@"p-mesa4-%lu",(unsigned long)i];
                    [steps addObject:@[nm,^{ [e cutTo:sh]; later(1.5,^{ prog([nm stringByAppendingString:@".png"]); }); },@2.5]]; }
                BCCaptions *cc=BCCaptions.shared;
                [steps addObject:@[@"01-mesa",^{ if(main4) [e cutTo:podShot]; later(6,^{ shotWin(mw,@"01-mesa-full.png"); prog(@"p-podcast.png"); }); },@8]];
                [steps addObject:@[@"p-mesa4",^{ [e toggleOverlay:1 input:lowM]; [e cutTo:mesa.firstObject]; later(2.5,^{ prog(@"p-mesa4.png"); }); },@4]];
                [steps addObject:@[@"p-pres",^{ [e cutTo:pres.count>1?pres[1]:pres.firstObject]; [e toggleOverlay:1 input:lowJ]; later(2.5,^{ prog(@"p-pres.png"); }); },@4]];
                for(NSUInteger i=1;i<MIN(pres.count,4);i++){ MRInput *sh=pres[i]; NSString *nm=[NSString stringWithFormat:@"p-pres-%lu",(unsigned long)i];
                    [steps addObject:@[nm,^{ [e cutTo:sh]; later(1.5,^{ prog([nm stringByAppendingString:@".png"]); }); },@2.5]]; }
                for(NSUInteger i=0;i<pod.count;i++){ MRInput *sh=pod[i]; NSString *nm=[NSString stringWithFormat:@"p-pod-%lu",(unsigned long)i];
                    [steps addObject:@[nm,^{ [e cutTo:sh]; later(1.5,^{ prog([nm stringByAppendingString:@".png"]); }); },@2.5]]; }
                [steps addObject:@[@"p-subtitulos",^{ [e toggleOverlay:1 input:lowJ]; [e toggleOverlay:2 input:tick]; [e cutTo:c1]; [cc setValue:@YES forKey:@"_active"]; [cc showPanel];
                    ((void(*)(id,SEL,id,NSInteger))objc_msgSend)(cc,@selector(heard:task:),@"¿Sabéis qué es lo mejor? Que la inteligencia artificial se encarga de todo.",(NSInteger)7);
                    later(1.5,^{ prog(@"p-subs.png"); }); },@2.5]];
                [steps addObject:@[@"p-subs-off",^{ [cc setValue:@NO forKey:@"_active"]; [cc setValue:@[] forKey:@"_words"]; ((void(*)(id,SEL,id))objc_msgSend)(cc,@selector(show:),@[]); },@2]];
                for(NSUInteger i=0;i<lowers.count;i++){ NSArray *L=lowers[i]; NSString *nm=[NSString stringWithFormat:@"low-%02lu",(unsigned long)i];
                    __block MRInput *t=nil;
                    [steps addObject:@[nm,^{ t=ttl([@"Demo · " stringByAppendingString:L[0]],L[0],L[1]); [e cutTo:L[2]]; later(0.6,^{ [e toggleOverlay:1 input:t]; });
                        later(3.4,^{ prog([nm stringByAppendingString:@".png"]); [e toggleOverlay:1 input:t]; }); },@4.6]]; }
                [steps addObject:@[@"z-mesa-final",^{ [e cutTo:podShot]; if(!main4) [e toggleOverlay:1 input:lowM]; [e toggleOverlay:2 input:tick]; [e setPreview:c1];
                    later(2.5,^{ shotWin(mw,@"01-mesa-full-2.png"); }); },@4]];
                [steps addObject:@[@"z-stop",^{ [e stopRecording]; },@2]];
                [steps addObject:@[@"15-pizarra",^{ if([e overlayInput:1]) [e toggleOverlay:1 input:[e overlayInput:1]]; [e cutTo:pres.count>3?pres[3]:pres.lastObject]; [BCWhiteboard showForInput:sl near:nil];
                    later(1.5,^{
                        NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x;
                        id owner=w.windowController; NSSegmentedControl *mode=[owner valueForKey:@"_mode"]; mode.selectedSegment=1; [owner performSelector:@selector(modeChanged:) withObject:nil];
                        NSView *bv=nil; for(NSView *v in w.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv=v;
                        NSRect r=((NSRect(*)(id,SEL))objc_msgSend)(bv,NSSelectorFromString(@"content"));
                        NSPoint (^at)(double,double)=^NSPoint(double x,double y){ return [bv convertPoint:NSMakePoint(r.origin.x+x/1920*r.size.width, r.origin.y+y/1080*r.size.height) toView:nil]; };
                        NSEvent *(^m)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint q){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                        NSSegmentedControl *tl=[owner valueForKey:@"_tools"];
                        tl.selectedSegment=2; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:m(NSEventTypeLeftMouseDown,at(560,200))]; for(int k=1;k<=20;k++) [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(560+k*22,200+(k%2)))]; [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1000,200))];
                        tl.selectedSegment=1; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:m(NSEventTypeLeftMouseDown,at(1610,108))]; for(int k=1;k<=40;k++){ double a=k/38.0*2*M_PI; [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(1610+230*sin(a),225-118*cos(a)))]; } [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1625,112))];
                        tl.selectedSegment=4; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:m(NSEventTypeLeftMouseDown,at(1180,470))]; for(int k=1;k<=10;k++) [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(1180+k*36,470-k*4))]; [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1540,430))];
                        later(1.2,^{ prog(@"p-pizarra.png"); });
                    }); },@4.5]];
                [steps addObject:@[@"16-multicorder",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:nil userInfo:@{@"page":@"MultiCorder"}]; },@3]];
                [steps addObject:@[@"03-titler-galeria",^{ [BCTitleDesigner.shared showGallery]; },@3]];
                [steps addObject:@[@"04-titler-editor",^{ [BCTitleDesigner.shared editInput:lowM]; },@3]];
                [steps addObject:@[@"06-prompter",^{ BCTeleprompter *tp=BCTeleprompter.shared;
                    NSInteger k=[tp addScriptTitle:@"Episodio 12 · Apertura" text:@"Bienvenidos a un nuevo episodio de IA, ¿y ahora qué hago?\n\nHoy os enseño cómo producir un directo profesional completo desde un solo Mac: cámaras, invitados, rótulos y subtítulos.\n\nY lo mejor: la inteligencia artificial se encarga de todo lo demás.\n\nConmigo están Marta Ríos, desde su estudio, y Aisha Diallo, en directo desde la calle con su iPhone."];
                    [tp selectScript:k]; [tp showControls]; [tp showDisplay]; [tp togglePlay]; },@9]];
                [steps addObject:@[@"08-asistente",^{ BCAssistantPanel *a=BCAssistantPanel.shared; [a show];
                    void(*say)(id,SEL,id,id)=(void(*)(id,SEL,id,id))objc_msgSend; SEL s=@selector(say:who:);
                    say(a,s,@"Crea un podcast a dos con la CAM 3 y Marta Ríos",@"Tú");
                    say(a,s,@"Hecho. He creado «Podcast a dos» con la CAM 3 en el hueco A y Marta Ríos en el B: tienes todas las tomas listas en la mesa.",@"Asistente");
                    say(a,s,@"Ordena las entradas por tipo y pon nombres claros",@"Tú");
                    say(a,s,@"Listo: cámaras primero, después los invitados de Boig Call, las diapositivas y los rótulos. He renombrado tres entradas.",@"Asistente");
                    say(a,s,@"¿Por qué no se oye a Aisha?",@"Tú");
                    say(a,s,@"Su entrada no está enviada al Master. La envío al Master y al bus A para que también se oiga en la grabación.",@"Asistente"); },@2.5]];
                [steps addObject:@[@"09-audiofx",^{ [BCAudioFXWindow showForInput:c1]; },@2.5]];
                [steps addObject:@[@"11-color",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:c1 userInfo:@{@"page":@"Color / LUT"}]; },@3]];
                [steps addObject:@[@"10-composicion",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:pod.firstObject userInfo:@{@"page":@"Composición"}]; },@3]];
                NSString *only=env[@"BC_LANDING_ONLY"]; if(only.length){ NSArray *ok=[only componentsSeparatedByString:@","];
                    [steps filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *st, id _){ for(NSString *o in ok) if([st[0] hasPrefix:o]) return YES; return NO; }]]; }
                later(5,^{ run(0); });
            });
        } else
        if([p[0] isEqual:@"landing"]){
            // Capturas para la web: sesión de demostración sin personas reales y una ventana tras otra.
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *D=env[@"BC_DEMO_DIR"], *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MREngine *e=MREngine.shared; NSString *dir=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"];
            MRInput *c1=[e addInputKind:MRInputKindImage title:@"CAM 1 · Plano general" settings:@{@"file":[D stringByAppendingPathComponent:@"cam1.png"]}];
            MRInput *c2=[e addInputKind:MRInputKindImage title:@"CAM 2 · T-Bar" settings:@{@"file":[D stringByAppendingPathComponent:@"cam2.png"]}];
            [e addInputKind:MRInputKindImage title:@"CAM 3 · Botonera" settings:@{@"file":[D stringByAppendingPathComponent:@"cam3.png"]}];
            [e addInputKind:MRInputKindImage title:@"CAM 4 · Monitores" settings:@{@"file":[D stringByAppendingPathComponent:@"cam4.png"]}];
            MRInput *low=[e addInputKind:MRInputKindTitle title:@"Premium · Aurora" settings:@{@"bcMotion":[dir stringByAppendingPathComponent:@"Premium · Aurora.bctitle"],
                @"bcMotionFields":@"{\"Nombre\":\"Laura Martín\",\"Cargo\":\"Directora creativa\",\"Etiqueta\":\"Invitada\"}"}];
            MRInput *tick=[e addInputKind:MRInputKindTitle title:@"Ticker · Premium" settings:@{@"bcMotion":[dir stringByAppendingPathComponent:@"Ticker · Premium.bctitle"],
                @"bcMotionFields":@"{\"Noticias\":\"Nuevo episodio cada jueves a las 19:00 | Pregunta en el chat y responderemos en directo | Gracias por estar aquí\",\"Directo\":\"EN DIRECTO\"}"}];
            NSWindow *mw=self.wc.window;
            void (^shotWin)(NSWindow *, NSString *)=^(NSWindow *w, NSString *name){ if(!w){ NSLog(@"[landing] sin ventana para %@",name); return; }
                NSTask *t=[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)w.windowNumber],[out stringByAppendingPathComponent:name]] error:nil terminationHandler:nil]; [t waitUntilExit]; NSLog(@"[landing] %@",name); };
            __block NSMutableArray *steps=[NSMutableArray array];   // @[nombre, bloque que abre, segundos]
            __block void (^run)(NSUInteger)=nil;
            run=^(NSUInteger k){
                if(k>=steps.count){ NSLog(@"[landing] listo"); return; }
                NSString *name=steps[k][0]; void (^open)(void)=steps[k][1]; double wait=[steps[k][2] doubleValue];
                NSSet *before=[NSSet setWithArray:[NSApp.windows filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"visible == YES"]]];
                NSLog(@"[landing] paso %@",name);
                @try { open(); } @catch(NSException *x){ NSLog(@"[landing] fallo %@: %@",name,x); }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(wait*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSInteger n=0;
                    if(mw.attachedSheet){ shotWin(mw,[name stringByAppendingString:@".png"]); NSWindow *sh=mw.attachedSheet; [mw endSheet:sh]; [sh orderOut:nil]; n++; }
                    for(NSWindow *w in [NSApp.windows copy]) if(w.isVisible && w!=mw && ![before containsObject:w] && w.frame.size.width>200){
                        shotWin(w,[NSString stringWithFormat:@"%@%@.png",name,n?[NSString stringWithFormat:@"-%ld",(long)n]:@""]); n++; [w orderOut:nil]; }
                    if(!n) NSLog(@"[landing] %@: no se abrió ventana",name);
                    run(k+1);
                });
            };
            BCSlidesImport(@[[D stringByAppendingPathComponent:@"slides.pdf"]], @"Episodio 12", ^(NSString *m){}, ^(NSArray *slides, NSString *err){
                MRInput *sl=[e addInputKind:MRInputKindImage title:@"Diapositivas · Episodio 12" settings:@{@"file":slides.firstObject ?: @"",@"mesaSlides":[slides componentsJoinedByString:@"\n"],@"mesaSlideIndex":@0}];
                if(slides.count>1) [e slideStep:1 input:sl];
                NSArray *comp=BCCompositionCreate(@"diapos",@"Noche",@{@"A":@(c2.number),@"B":@(sl.number)},@[],@"Presentación");
                [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
                NSRect vf=mw.screen.visibleFrame; double W=MIN(vf.size.width, vf.size.height*1.62);
                [mw setFrame:NSMakeRect(vf.origin.x,vf.origin.y,W,vf.size.height) display:YES]; [mw makeKeyAndOrderFront:nil];
                [e cutTo:c1]; if(comp.count>1) [e setPreview:comp[1]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [e toggleOverlay:1 input:low]; [e toggleOverlay:2 input:tick]; });
                BCCaptions *cc=BCCaptions.shared;
                [steps addObject:@[@"01-mesa",^{
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ shotWin(mw,@"01-mesa-full.png"); snapshotProgram([out stringByAppendingPathComponent:@"01-programa.png"]); if(comp.count>1) snapshotSource(((MRInput *)comp[1]).sceneSource,[out stringByAppendingPathComponent:@"01-composicion.png"]); });
                },@6]];
                [steps addObject:@[@"02-subtitulos",^{ [e toggleOverlay:1 input:low]; [cc setValue:@YES forKey:@"_active"]; [cc showPanel];
                    ((void(*)(id,SEL,id,NSInteger))objc_msgSend)(cc,@selector(heard:task:),@"Hola a todos. ¿Estáis preparados para el directo de hoy?",(NSInteger)7);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ snapshotProgram([out stringByAppendingPathComponent:@"02-subtitulos-programa.png"]); });
                },@2]];
                [steps addObject:@[@"03-titler-galeria",^{ [cc setValue:@NO forKey:@"_active"]; [BCTitleDesigner.shared showGallery]; },@3]];
                [steps addObject:@[@"04-titler-editor",^{ [BCTitleDesigner.shared editInput:low]; },@3]];
                [steps addObject:@[@"05-pizarra",^{ [BCWhiteboard showForInput:sl near:nil];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x;
                        id owner=w.windowController; NSSegmentedControl *mode=[owner valueForKey:@"_mode"]; mode.selectedSegment=1; [owner performSelector:@selector(modeChanged:) withObject:nil];
                        NSView *bv=nil; for(NSView *v in w.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv=v;
                        NSRect r=((NSRect(*)(id,SEL))objc_msgSend)(bv,NSSelectorFromString(@"content"));
                        NSPoint (^at)(double,double)=^NSPoint(double x,double y){ return [bv convertPoint:NSMakePoint(r.origin.x+x/1920*r.size.width, r.origin.y+y/1080*r.size.height) toView:nil]; };
                        NSEvent *(^m)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint q){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                        NSSegmentedControl *tl=[owner valueForKey:@"_tools"];
                        tl.selectedSegment=1; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:m(NSEventTypeLeftMouseDown,at(1300,240))]; for(int k=1;k<=38;k++){ double a=k/36.0*2*M_PI; [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(1300+150*sin(a),300-62*cos(a)))]; } [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1310,245))];
                        tl.selectedSegment=4; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:m(NSEventTypeLeftMouseDown,at(1720,120))]; for(int k=1;k<=8;k++) [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(1720-k*30,120+k*17))]; [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1480,256))];
                    });
                },@3.5]];
                [steps addObject:@[@"06-prompter",^{ BCTeleprompter *tp=BCTeleprompter.shared;
                    NSInteger k=[tp addScriptTitle:@"Episodio 12 · Apertura" text:@"Bienvenidos a un nuevo episodio. Hoy vamos a hablar de cómo producir un directo profesional completo desde un solo Mac.\n\nPrimero, los números de este año. La audiencia en directo se ha multiplicado por tres.\n\nY estas son las tres claves que lo han hecho posible: invitados desde cualquier lugar, grabación de cada cámara por separado y emisión a tres destinos a la vez."];
                    [tp selectScript:k]; [tp showControls]; [tp showDisplay]; },@3]];
                [steps addObject:@[@"08-asistente",^{ [BCAssistantPanel.shared show]; },@2.5]];
                [steps addObject:@[@"09-audiofx",^{ [BCAudioFXWindow showForInput:c1]; },@2.5]];
                [steps addObject:@[@"10-composicion",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:comp[0] userInfo:@{@"page":@"Composición"}]; },@3]];
                [steps addObject:@[@"11-color",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:c1 userInfo:@{@"page":@"Color / LUT"}]; },@3]];
                [steps addObject:@[@"12-anadir",^{ static MRInputSelector *sel; sel=[[MRInputSelector alloc] initWithEngine:e added:^(MRInput *i){}]; [sel presentFor:mw]; },@2.5]];
                [steps addObject:@[@"13-general",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:nil userInfo:@{@"page":@"Producción"}]; },@3]];
                [steps addObject:@[@"14-deck",^{ [BCDeckAPI.shared showPanel]; },@2.5]];
                // Tema (0.5.75): el resto de paneles y los menús.
                id wc=self.wc;
                [steps addObject:@[@"15-matriz-audio",^{ [wc performSelector:@selector(openAudioMatrix)]; },@2.5]];
                [steps addObject:@[@"16-dj-caster",^{ [BCSoundboard.shared show]; },@3]];
                [steps addObject:@[@"17-marca",^{ [BCBrandKitWindow.shared show]; },@3]];
                [steps addObject:@[@"18-salida-stream",^{ ((void(*)(id,SEL,NSInteger))objc_msgSend)(wc,NSSelectorFromString(@"editOutput:"),0); },@3]];
                [steps addObject:@[@"19-ajustes-fuente",^{ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:c1 userInfo:@{@"page":@"Fuente"}]; },@3]];
                // Menús: se abren de verdad y se fotografía su ventana (nivel de menú) antes de cerrarlos.
                void (^menuShot)(NSString *, NSMenu *(^)(void), void (^)(void))=^(NSString *name, NSMenu *(^getMenu)(void), void (^openIt)(void)){
                    NSTimer *t=[NSTimer timerWithTimeInterval:1.2 repeats:NO block:^(NSTimer *x){
                        CFArrayRef list=CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,kCGNullWindowID); NSInteger n=0;
                        for(NSDictionary *d in (__bridge NSArray *)list){
                            if([d[(id)kCGWindowOwnerPID] intValue]!=getpid() || [d[(id)kCGWindowLayer] intValue]!=kCGPopUpMenuWindowLevel) continue;
                            NSString *file=[NSString stringWithFormat:@"%@%@.png",name,n?[NSString stringWithFormat:@"-%ld",(long)n]:@""]; n++;
                            NSTask *tk=[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%@",d[(id)kCGWindowNumber]],[out stringByAppendingPathComponent:file]] error:nil terminationHandler:nil]; [tk waitUntilExit]; NSLog(@"[landing] %@",file);
                        }
                        if(list) CFRelease(list);
                        NSMenu *m=getMenu(); [m cancelTracking]; for(NSMenuItem *it in m.itemArray) [it.submenu cancelTracking];
                    }];
                    [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
                    openIt();
                };
                __block NSMenu *openMenu=nil;
                [NSNotificationCenter.defaultCenter addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n){ if(!openMenu) openMenu=n.object; }];
                [steps addObject:@[@"20-menu-paneles",^{ openMenu=[wc performSelector:NSSelectorFromString(@"buildPanelsMenu")]; BCThemeMenu(openMenu);
                    menuShot(@"20-menu-paneles",^NSMenu *{ return openMenu; },^{ [openMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(400,300) inView:mw.contentView]; }); },@1]];
                [steps addObject:@[@"21-menu-salidas",^{
                    openMenu=nil; menuShot(@"21-menu-salidas",^NSMenu *{ return openMenu; },^{ ((void(*)(id,SEL,id))objc_msgSend)(wc,NSSelectorFromString(@"outputsMenu:"),mw.contentView); }); },@1]];
                [steps addObject:@[@"22-menu-archivo",^{ openMenu=NSApp.mainMenu.itemArray.count>1?NSApp.mainMenu.itemArray[1].submenu:nil;
                    menuShot(@"22-menu-archivo",^NSMenu *{ return openMenu; },^{ [openMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(400,300) inView:mw.contentView]; }); },@1]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ run(0); });
            });
        } else
        if([p[0] isEqual:@"restartask"]){
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSMutableDictionary *g=[MREngine.generalSettings mutableCopy]; g[@"height"]=[g[@"height"] integerValue]==2160?@1080:@2160; [MREngine saveGeneralSettings:g];
                NSLog(@"[restart] guardado %@", g[@"height"]);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    for(NSWindow *w in NSApp.windows) if(w.attachedSheet) NSLog(@"[restart] hoja en ventana %ld", (long)w.windowNumber);
                    NSLog(@"[restart] listo");
                });
            });
        } else
        if([p[0] isEqual:@"cropscale"]){
            MREngine *e=MREngine.shared;
            MRInput *cam=[e addInputKind:MRInputKindColour title:@"Cámara simulada" settings:@{@"color":@(0xFF3366CC),@"width":@1920,@"height":@1080}];
            MRInput *base=[e addInputKind:MRInputKindColour title:@"Fondo" settings:@{@"color":@(0xFF202020)}];
            MRInput *base2=[e addInputKind:MRInputKindColour title:@"Fondo antiguo" settings:@{@"color":@(0xFF202020)}];
            // Caja vertical 600x900 con «rellenar» (composición nueva)
            [e configureLayer:1 onInput:base settings:@{@"input":@(cam.number),@"x":@1200,@"y":@90,@"width":@600,@"height":@900,@"rotation":@0,@"visible":@YES,@"left":@0,@"top":@0,@"right":@0,@"bottom":@0,@"fill":@YES}];
            // Capa de una sesión anterior: recorte en píxeles de 1080p, sin referencia ni autoFill
            [e configureLayer:1 onInput:base2 settings:@{@"input":@(cam.number),@"x":@1200,@"y":@90,@"width":@600,@"height":@900,@"rotation":@0,@"visible":@YES,@"left":@600,@"top":@0,@"right":@600,@"bottom":@0}];
            NSDictionary *(^L)(MRInput *)=^NSDictionary *(MRInput *b){ NSDictionary *l=[b layerAtSlot:1]; return @{@"L":l[@"left"]?:@0,@"R":l[@"right"]?:@0,@"ref":[NSString stringWithFormat:@"%@x%@",l[@"cropRefW"],l[@"cropRefH"]],@"auto":l[@"autoFill"]?:@0}; };
            NSLog(@"[crop] 1080 nueva %@ · antigua %@", L(base), L(base2));
            [e updateInput:cam settings:@{@"width":@3840,@"height":@2160}];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                [e refreshLayerBorders];
                NSLog(@"[crop] 4K nueva %@ · antigua %@", L(base), L(base2));
                [e updateInput:cam settings:@{@"width":@1440,@"height":@1080}];   // cámara 4:3
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    [e refreshLayerBorders]; NSLog(@"[crop] 4:3 nueva %@ · antigua %@", L(base), L(base2)); NSLog(@"[crop] listo");
                });
            });
        } else
        if([p[0] isEqual:@"ndi"]){
            MREngine *e=MREngine.shared; NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MRInput *col=[e addInputKind:MRInputKindColour title:@"Color prueba" settings:@{@"color":@(0xFF3366CC)}]; if(col)[e cutTo:col];
            NSLog(@"[ndi-test] disponible %d", BCNDIAvailable());
            NSString *why=nil; BOOL ok=[BCNDI.shared startOutputNamed:@"Prueba NDI" error:&why]; NSLog(@"[ndi-test] salida %d %@", ok, why ?: @"");
            [BCNDI.shared startDiscovery];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSArray *all=BCNDI.shared.allSourcesIncludingOwn; NSLog(@"[ndi-test] fuentes %@ · visibles %@", all, BCNDI.shared.sources);
                NSString *mine=nil; for(NSString *n in all) if([n hasSuffix:@"(Prueba NDI)"]) mine=n;
                if(!mine){ NSLog(@"[ndi-test] listo (sin fuente propia)"); return; }
                MRInput *in=[e addInputKind:MRInputKindScreen title:@"NDI prueba" settings:@{@"bcNDI":mine}];
                NSLog(@"[ndi-test] entrada %@ audio %d", in.title, in.volmeter!=NULL);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSLog(@"[ndi-test] recibido %ux%u · conexiones %ld", obs_source_get_width(in.source), obs_source_get_height(in.source), (long)BCNDI.shared.outputConnections);
                    uint32_t W=obs_source_get_width(in.source), H=obs_source_get_height(in.source);
                    if(W && H){
                        obs_enter_graphics(); gs_texrender_t *tr=gs_texrender_create(GS_BGRA,GS_ZS_NONE);
                        if(gs_texrender_begin(tr,320,180)){ struct vec4 bg; vec4_set(&bg,0,0,0,1); gs_clear(GS_CLEAR_COLOR,&bg,0,0); gs_ortho(0,W,0,H,-100,100); obs_source_video_render(in.source); gs_texrender_end(tr);
                            gs_stagesurf_t *st=gs_stagesurface_create(320,180,GS_BGRA); gs_stage_texture(st,gs_texrender_get_texture(tr)); uint8_t *data; uint32_t line;
                            if(gs_stagesurface_map(st,&data,&line)){ uint8_t *px=data+90*line+160*4; NSLog(@"[ndi-test] píxel central BGRA %d %d %d", px[0],px[1],px[2]); gs_stagesurface_unmap(st);} gs_stagesurface_destroy(st); }
                        gs_texrender_destroy(tr); obs_leave_graphics();
                    }
                    [BCNDI.shared stopOutput]; NSLog(@"[ndi-test] listo");
                });
            });
        } else
        if([p[0] isEqual:@"titles4k"]){
            MREngine *e=MREngine.shared; NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            NSMutableArray *ins=[NSMutableArray array];
            [ins addObject:[e addInputKind:MRInputKindTitle title:@"Texto" settings:@{@"text":@"Texto simple · Rótulo 4K nítido",@"size":@72}]];
            [ins addObject:[e addInputKind:MRInputKindTitle title:@"Gráfico" settings:@{@"bcGraphic":@"lower",@"line1":@"Jordi Boig",@"line2":@"Realizador · IA, ahora qué hago",@"accent":@(0xFF1CA8FF)}]];
            NSString *mf=NSProcessInfo.processInfo.environment[@"BC_MOTION_FILE"];
            if(mf.length) [ins addObject:[e addInputKind:MRInputKindTitle title:@"Animado" settings:@{@"bcMotion":mf,@"bcMotionStamp":@1}]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                uint32_t W=(uint32_t)lround(1920*BCCanvasScale()), H=(uint32_t)lround(1080*BCCanvasScale()); int n=0;
                for(MRInput *i in ins){ if(!i) continue; n++;
                    obs_source_t *src=i.sceneSource;
                    obs_enter_graphics();
                    gs_texrender_t *tr=gs_texrender_create(GS_BGRA,GS_ZS_NONE);
                    if(gs_texrender_begin(tr,W,H)){
                        struct vec4 bg; vec4_set(&bg,.2f,.25f,.3f,1); gs_clear(GS_CLEAR_COLOR,&bg,0,0);
                        gs_ortho(0,(float)W,0,(float)H,-100,100); obs_source_video_render(src); gs_texrender_end(tr);
                        gs_stagesurf_t *st=gs_stagesurface_create(W,H,GS_BGRA); gs_stage_texture(st,gs_texrender_get_texture(tr));
                        uint8_t *data; uint32_t line;
                        if(gs_stagesurface_map(st,&data,&line)){
                            CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                            CGContextRef c=CGBitmapContextCreate(data,W,H,8,line,cs,kCGImageAlphaNoneSkipFirst|kCGBitmapByteOrder32Little);
                            CGImageRef img=CGBitmapContextCreateImage(c);
                            NSData *png=[[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                            [png writeToFile:[out stringByAppendingPathComponent:[NSString stringWithFormat:@"t4k_%d.png",n]] atomically:YES];
                            CGImageRelease(img); CGContextRelease(c); CGColorSpaceRelease(cs); gs_stagesurface_unmap(st);
                        }
                        gs_stagesurface_destroy(st);
                    }
                    gs_texrender_destroy(tr); obs_leave_graphics();
                    NSLog(@"[t4k] %d %@ fuente %ux%u", n, i.title, obs_source_get_width(i.source), obs_source_get_height(i.source));
                }
                NSLog(@"[t4k] listo %ux%u",W,H);
            });
        } else
        if([p[0] isEqual:@"tablet"]){   // página para tablet, móvil u otro ordenador (solo perfil aislado): escribe los enlaces en BC_DEBUG_BOARD_OUT
            MREngine *e=MREngine.shared; NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp", *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
            NSMutableDictionary *g=[MREngine.generalSettings mutableCopy]; g[@"webEnabled"]=@YES; g[@"webInterface"]=@"lo0"; g[@"webPort"]=@18088; g[@"webRecording"]=@YES; [MREngine saveGeneralSettings:g];
            [BCWebRemote.shared configure:MREngine.generalSettings];
            MRInput *a=[e addInputKind:MRInputKindImage title:@"Cámara 1" settings:@{@"file":img ?: @""}];
            MRInput *c=[e addInputKind:MRInputKindColour title:@"Fondo azul" settings:@{}];
            [e addInputKind:MRInputKindTitle title:@"Rótulo" settings:@{@"text":@"Hola"}];
            if(a)[e cutTo:a]; if(c)[e setPreview:c];
            [BCRemotePanel.shared show];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                NSDictionary *d=@{@"ver":BCWebRemote.shared.viewInvitation ?: @"",@"mando":BCWebRemote.shared.invitation ?: @"",@"cver":BCWebRemote.shared.viewCode ?: @"",@"cmando":BCWebRemote.shared.controlCode ?: @""};
                [[NSJSONSerialization dataWithJSONObject:d options:0 error:nil] writeToFile:[out stringByAppendingPathComponent:@"enlaces.json"] atomically:YES];
                for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Tablet, "]){ NSView *v=x.contentView; NSBitmapImageRep *b=[v bitmapImageRepForCachingDisplayInRect:v.bounds]; [v cacheDisplayInRect:v.bounds toBitmapImageRep:b];
                    NSImage *im=[NSImage imageWithSize:v.bounds.size flipped:NO drawingHandler:^BOOL(NSRect rr){ [(x.backgroundColor ?: NSColor.blackColor) setFill]; NSRectFill(rr); [b drawInRect:rr]; return YES; }];
                    NSBitmapImageRep *f=[NSBitmapImageRep imageRepWithData:im.TIFFRepresentation];
                    [[f representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:@"panel.png"] atomically:YES]; }
            });
        } else
        if([p[0] isEqual:@"deck"]){
            [BCDeckAPI.shared showPanel];
            for(NSWindow *x in NSApp.windows) if([x.title isEqual:@"Stream Deck y Companion"]) NSLog(@"[deck] ventana %ld",(long)x.windowNumber);
        } else
        if([p[0] isEqual:@"captions"]){
            BCCaptions *cc=BCCaptions.shared; [cc showPanel]; [cc setValue:@YES forKey:@"_active"];
            for(NSWindow *x in NSApp.windows) if([x.title isEqual:@"Subtítulos en directo"]) NSLog(@"[captions] ventana %ld",(long)x.windowNumber);
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            NSArray *words=[@"Hoy te voy a enseñar tres gráficos y te voy a hacer tres preguntas. Las preguntas son las importantes y los gráficos son para que te las tomes en serio." componentsSeparatedByString:@" "];
            for(NSUInteger k=1;k<=words.count;k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(k*0.25*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                ((void(*)(id,SEL,id,NSInteger))objc_msgSend)(cc,@selector(heard:task:),[[words subarrayWithRange:NSMakeRange(0,k)] componentsJoinedByString:@" "],(NSInteger)7);
                if(k==12||k==words.count) NSLog(@"[captions] palabras %lu · %@",(unsigned long)k,[cc statusInfo][@"lineas_en_pantalla"]);
                if(k==words.count){
                    NSMutableArray *segs=[NSMutableArray array]; [words enumerateObjectsUsingBlock:^(NSString *w,NSUInteger i,BOOL *st){ [segs addObject:@{@"text":w,@"t":@(i*0.25),@"d":@(0.2)}]; }];
                    ((void(*)(id,SEL,id,NSTimeInterval))objc_msgSend)(cc,@selector(finalSegments:start:),segs,NSProcessInfo.processInfo.systemUptime-10);
                    NSLog(@"[captions] srt: %@",[cc exportSRTTo:[out stringByAppendingPathComponent:@"prueba.srt"]] ?: @"ok");
                    NSLog(@"[captions] listo");
                }
            });
        } else
        if([p[0] isEqual:@"promptermarks"]){
            NSArray *sl=[NSProcessInfo.processInfo.environment[@"BC_DEBUG_SLIDES"] componentsSeparatedByString:@"|"];
            BCSlidesImport(sl,@"Marcas",^(NSString *m){},^(NSArray<NSString *> *slides,NSString *error){
                MRInput *i=[MREngine.shared addInputKind:MRInputKindImage title:@"Marcas" settings:@{@"file":slides.firstObject,@"mesaSlides":slides,@"mesaSlideIndex":@0,@"mesaSlideDir":[slides.firstObject stringByDeletingLastPathComponent]}];
                [MREngine.shared cutTo:i];
                BCTeleprompter *tp=BCTeleprompter.shared; [tp showControls];
                NSInteger n=[tp addScriptTitle:@"Marcas" text:@"Primera línea del guion que habla de la portada.\n\nSegundo párrafo con algo más de texto para que ocupe espacio.\n\n[DIAPO 3] Ahora vamos directamente a la tercera diapositiva y seguimos hablando un rato.\n\nOtro párrafo de relleno para seguir bajando por el guion.\n\n[DIAPO -] Volvemos una atrás.\n\n[DIAPO] Y otra vez adelante.\n\nFin del guion."];
                [tp selectScript:n]; [tp setMode:BCPrompterSpeed]; [tp setWordsPerMinute:260]; [tp togglePlay];
                for(int k=1;k<=16;k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(k*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSLog(@"[marcas] t=%d s diapositiva %ld",k,(long)[i.settingsSnapshot[@"mesaSlideIndex"] integerValue]+1); if(k==16) NSLog(@"[marcas] fin"); });
            });
        } else
        if([p[0] isEqual:@"prompterai"]){
            BCTeleprompter *tp=BCTeleprompter.shared; [tp showControls];
            NSInteger n=[tp addScriptTitle:@"Prueba IA" text:@"Bueno pues hoy vamos a hablar de la IA (inteligencia artificial) en 2026, que la verdad es que ha cambiado un montón, y el 73% de las empresas ya la usan según un estudio de la OCDE. Y luego al final os cuento cómo empezar. Pero antes, lo más importante: no hace falta saber programar, porque las herramientas de hoy se manejan hablando."];
            [tp selectScript:n];
            for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Boig Prompter ·"]) NSLog(@"[prompterai] ventana %ld",(long)x.windowNumber);
            ((void(*)(id,SEL,id,id,id))objc_msgSend)(tp,@selector(askAI:title:text:),@"Adapta el guion para leerlo en voz alta frente a cámara: frases cortas y naturales, una idea por frase, cifras, símbolos y siglas escritos como se pronuncian, sin paréntesis ni listas. Conserva el contenido y el tono; no inventes nada.",@"Guion para leer en voz alta",[tp scriptAt:n][@"texto"]);
        } else
        if([p[0] isEqual:@"prompter"]){
            BCTeleprompter *tp=BCTeleprompter.shared; [tp showControls];
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            void (^shot)(NSString *)=^(NSString *name){
                NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Boig Prompter ·"]) w=x;
                NSView *v=w.contentView; NSBitmapImageRep *r=[v bitmapImageRepForCachingDisplayInRect:v.bounds]; [v cacheDisplayInRect:v.bounds toBitmapImageRep:r];
                [[r representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:name] atomically:YES];
            };
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                shot(@"prompter-1.png");
                [tp togglePlay];   // modo velocidad por defecto
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSLog(@"[prompter] velocidad: offset %@ tras 3 s · %@",[tp valueForKey:@"offset"],[tp valueForKey:@"clockText"]);
                    [tp togglePlay]; [tp restart];
                    [tp setValue:@(4) forKey:@"mode"]; [tp setValue:@YES forKey:@"playing"];
                    NSArray *frases=@[@"bienvenidos a boig caster pro",@"bienvenidos a boig caster pro este es el teleprompter escribe o pega aquí tu guion",
                                         @"o impórtalo desde un archivo de texto word o pdf",@"elige cómo avanza a una velocidad fija",@"la la la de de que el de la que en el",@"sube un poco",@"regresa regresa regresa",@"avanza avanza",@"con el modo voz el texto se desplaza solo",@"al principio",@"bienvenidos a boig caster pro"];
                    [frases enumerateObjectsUsingBlock:^(NSString *t, NSUInteger i, BOOL *stop){
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(i*1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                            ((void(*)(id,SEL,id,NSInteger))objc_msgSend)(tp,@selector(heard:task:),t,(NSInteger)i+100); NSLog(@"[prompter] oído «%@» → palabra %@ · desplazamiento %.0f ancla %.0f ritmo %.0f lh %.0f",t,[tp valueForKey:@"pos"],[[tp valueForKey:@"target"] doubleValue],[[tp valueForKey:@"vAnchor"] doubleValue],[[tp valueForKey:@"vRate"] doubleValue],[[tp valueForKey:@"lineHeight"] doubleValue]); });
                    }];
                    NSMutableString *trail=[NSMutableString string];
                    for(int k=0;k<80;k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(k*0.1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [trail appendFormat:@"%.0f ",[[tp valueForKey:@"offset"] doubleValue]]; });
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(13*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        NSLog(@"[prompter] desplazamiento cada 0,1 s: %@",trail);
                        { NSImage *im=[NSImage imageWithSize:NSMakeSize(1920,1080) flipped:NO drawingHandler:^BOOL(NSRect r){ [NSColor.darkGrayColor setFill]; NSRectFill(r); [NSColor.redColor setFill]; NSRectFill(NSMakeRect(0,780,600,300));
                              [@"ARRIBA IZQ" drawAtPoint:NSMakePoint(40,880) withAttributes:@{NSFontAttributeName:[NSFont boldSystemFontOfSize:120],NSForegroundColorAttributeName:NSColor.whiteColor}]; return YES; }];
                          NSString *ip=[out stringByAppendingPathComponent:@"orient.png"]; CGImageRef cg=[im CGImageForProposedRect:NULL context:nil hints:nil];
                          [[[[NSBitmapImageRep alloc] initWithCGImage:cg] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:ip atomically:YES];
                          MRInput *ti=[MREngine.shared addInputKind:MRInputKindImage title:@"Orientación" settings:@{@"file":ip}]; if(ti)[MREngine.shared cutTo:ti]; }
                        NSMutableDictionary *st=[tp valueForKey:@"style"]; st[@"bgMode"]=@1; st[@"bgAlpha"]=@.3; st[@"rotation"]=@90; st[@"mirrorH"]=@YES; [tp showDisplay]; [tp performSelector:@selector(updateProgramViews)];
                        for(NSWindow *x in NSApp.windows) if([x.title isEqual:@"Boig Prompter"]) NSLog(@"[prompter] ventana %ld",(long)x.windowNumber);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(6*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        shot(@"prompter-2.png"); NSLog(@"[prompter] fin");
                    });
                    });
                });
            });
        } else
        if([p[0] isEqual:@"tabmonitor"]){
            // Tab = Cut desde la ventana ampliada de una entrada (no la principal).
            MREngine *e=MREngine.shared;
            NSMutableDictionary *g=[MREngine.generalSettings mutableCopy]; NSMutableDictionary *k=[g[@"shortcuts"] mutableCopy] ?: [NSMutableDictionary dictionary];
            k[@"Cut"]=@"tab"; g[@"shortcuts"]=k; [MREngine saveGeneralSettings:g];
            MRInput *a=[e addInputKind:MRInputKindColour title:@"Rojo" settings:@{@"color":@(0xFF0000FFu)}];
            MRInput *b=[e addInputKind:MRInputKindColour title:@"Verde" settings:@{@"color":@(0xFF00FF00u)}];
            [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
            [e cutTo:a]; [e setPreview:b];
            id owner=nil; for(NSWindow *w in NSApp.windows) if([NSStringFromClass([w.windowController class]) isEqual:@"MRMainWindowController"]) owner=w.windowController;
            [owner performSelector:@selector(showInputMonitor:) withObject:a];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSWindow *mon=nil; for(NSWindow *w in NSApp.windows) if(w.isVisible && [w.title hasPrefix:@"Entrada "]) mon=w;
                [mon makeKeyAndOrderFront:nil];
                NSLog(@"[tab] antes: programa=%@ · ventana=%@ · key=%d",e.programInput.title,mon.title,mon.isKeyWindow);
                NSEvent *t=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:mon.windowNumber context:nil characters:@"\t" charactersIgnoringModifiers:@"\t" isARepeat:NO keyCode:48];
                [NSApp postEvent:t atStart:NO];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSLog(@"[tab] después: programa=%@",e.programInput.title); NSLog(@"[tab] fin");
                });
            });
        } else
        if([p[0] isEqual:@"diapos"]){
            NSString *src=NSProcessInfo.processInfo.environment[@"BC_DEBUG_SLIDES"];
            BCSlidesImport([src componentsSeparatedByString:@"|"], @"Prueba", ^(NSString *m){ NSLog(@"[diapos] %@",m); }, ^(NSArray *slides, NSString *err){
                NSLog(@"[diapos] %lu diapositivas err=%@ %@",(unsigned long)slides.count,err,slides);
                MREngine *e=MREngine.shared;
                MRInput *i=[e addInputKind:MRInputKindImage title:@"Diapos" settings:@{@"file":slides.firstObject,@"mesaSlides":slides,@"mesaSlideIndex":@0}];
                [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
                // Como tras reabrir la sesión: solo «file» y el índice, sin la lista.
                MRInput *r=[e addInputKind:MRInputKindImage title:@"Restaurada" settings:@{@"file":slides.firstObject,@"mesaSlideIndex":@0}];
                NSLog(@"[diapos] restaurada: %lu diapositivas",(unsigned long)BCSlidePaths(r.settingsSnapshot).count);
                [e cutTo:r];
                NSWindow *mw=nil; for(NSWindow *w in NSApp.windows) if([NSStringFromClass([w.windowController class]) isEqual:@"MRMainWindowController"]) mw=w;
                [mw makeKeyAndOrderFront:nil];
                NSEvent *rt=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:mw.windowNumber context:nil characters:@"\uF703" charactersIgnoringModifiers:@"\uF703" isARepeat:NO keyCode:124];
                [NSApp postEvent:rt atStart:NO];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ NSLog(@"[diapos] tras flecha derecha: índice %@ · %@",r.settingsSnapshot[@"mesaSlideIndex"],[r.settingsSnapshot[@"file"] lastPathComponent]); NSLog(@"[diapos] fin2"); });
                [e slideStep:1 input:i]; NSLog(@"[diapos] tras siguiente: %@ %@",i.settingsSnapshot[@"mesaSlideIndex"],i.settingsSnapshot[@"file"]);
                [e slideStep:5 input:i]; NSLog(@"[diapos] tope: %@",i.settingsSnapshot[@"mesaSlideIndex"]);
                NSLog(@"[diapos] activa: %@",[e activeSlidesInput].title);
                NSLog(@"[diapos] fin");
            });
        } else
        if([p[0] isEqual:@"cerrar"]){
            // Cierre: 1) ⌘Q (pregunta del delegado) → «Cancelar» = sigue; 2) botón rojo → «Cancelar» = sigue; 3) botón rojo → «Cerrar» = sale.
            __block int paso=0; NSArray *quiero=@[@"Cancelar",@"Cancelar",@"Cerrar"];
            NSTimer *t=[NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *tm){
                NSWindow *m=NSApp.modalWindow; if(!m||paso>2) return;
                NSMutableArray *pila=[NSMutableArray arrayWithObject:m.contentView];
                while(pila.count){ NSView *v=pila.lastObject; [pila removeLastObject]; [pila addObjectsFromArray:v.subviews];
                    if([v isKindOfClass:NSButton.class] && [[(NSButton *)v title] isEqual:quiero[paso]]){
                        NSLog(@"[cerrar] paso %d: aviso visto («%@»), pulso %@",paso+1,m.title.length?m.title:@"alerta",quiero[paso]); paso++; [(NSButton *)v performClick:nil]; return; }
                }
            }];
            [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSApplicationTerminateReply r=[(id<NSApplicationDelegate>)NSApp.delegate applicationShouldTerminate:NSApp];
                NSLog(@"[cerrar] ⌘Q tras Cancelar → %@",r==NSTerminateCancel?@"NO cierra (bien)":@"cierra (MAL)");
                NSWindow *w=[(NSWindowController *)[(id)NSApp.delegate valueForKey:@"wc"] window];
                NSLog(@"[cerrar] delegado de la ventana %@ · botón cerrar %d",NSStringFromClass([w.delegate class]),[w standardWindowButton:NSWindowCloseButton]!=nil);
                BOOL c1=[(id)w.delegate windowShouldClose:w]; NSLog(@"[cerrar] botón rojo tras Cancelar → %@",c1?@"cierra (MAL)":@"sigue abierta (bien)");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ BOOL c2=[(id)w.delegate windowShouldClose:w]; NSLog(@"[cerrar] botón rojo tras Cerrar → %@",c2?@"cierra (bien)":@"no cierra (MAL)"); exit(0); });
            });
        } else
        if([p[0] isEqual:@"espejoext"]){
            // Monitor externo en ventana con una imagen asimétrica en Programa: captura sin espejo y con espejo.
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            NSImage *im=[NSImage imageWithSize:NSMakeSize(1920,1080) flipped:NO drawingHandler:^BOOL(NSRect r){ [NSColor.darkGrayColor setFill]; NSRectFill(r); [NSColor.redColor setFill]; NSRectFill(NSMakeRect(0,780,600,300));
                [@"IZQUIERDA" drawAtPoint:NSMakePoint(40,880) withAttributes:@{NSFontAttributeName:[NSFont boldSystemFontOfSize:110],NSForegroundColorAttributeName:NSColor.whiteColor}]; return YES; }];
            NSString *ip=[out stringByAppendingPathComponent:@"espejo-fuente.png"]; CGImageRef cg=[im CGImageForProposedRect:NULL context:nil hints:nil];
            [[[[NSBitmapImageRep alloc] initWithCGImage:cg] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:ip atomically:YES];
            MRInput *ti=[MREngine.shared addInputKind:MRInputKindImage title:@"Espejo" settings:@{@"file":ip}]; if(ti)[MREngine.shared cutTo:ti];
            id wc=[(id)NSApp.delegate valueForKey:@"wc"];
            [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"BCExternalMirror"];
            [wc performSelector:@selector(startExternalOn:) withObject:nil];
            void (^foto)(NSString *)=^(NSString *nombre){
                NSWindow *x=[wc valueForKey:@"_external"]; MRVideoView *v=[wc valueForKey:@"_externalView"];
                NSLog(@"[espejoext] %@ · título «%@» · mirrorH %d",nombre,x.title,v.mirrorH);
                NSTask *t=[NSTask launchedTaskWithLaunchPath:@"/usr/sbin/screencapture" arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)x.windowNumber],[out stringByAppendingPathComponent:nombre]]]; [t waitUntilExit]; };
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ foto(@"ext-normal.png");
                [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"BCExternalMirror"]; [wc performSelector:@selector(applyExternalMirror)];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ foto(@"ext-espejo.png");
                    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"BCExternalMirror"]; NSLog(@"[espejoext] fin"); exit(0); }); });
        } else
        if([p[0] isEqual:@"tarjetas"]){   // lista las salidas y entradas de audio tal como salen en los menús
            for(NSDictionary *o in BCSBCards.outputs) NSLog(@"[tarjetas] salida: %@ (%@)",o[@"name"],o[@"key"]);
            for(NSDictionary *o in [[MREngine shared] availableDevicesForKind:MRInputKindAudio]) NSLog(@"[tarjetas] entrada: %@",o[@"name"]);
            exit(0);
        }
        if([p[0] isEqual:@"cerrarcondj"]){
            // DJ Caster abierto + botón rojo de la mesa: la mesa se quita, DJ sigue abierto y la app viva; el Dock la devuelve.
            [BCSoundboard.shared show];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSWindow *w=[(NSWindowController *)[(id)NSApp.delegate valueForKey:@"wc"] window];
                NSWindow *dj=BCSoundboard.shared.window;
                NSLog(@"[cerrarcondj] DJ visible %d, es DJ %d, misma ventana %d, delegado %@",dj.isVisible,[BCSoundboard isDJCasterWindow:dj],dj==w,w.delegate);
                MREngine *en=[MREngine shared]; NSLog(@"[cerrarcondj] cerrable %d, graba %d emite %d multi %d",(int)((w.styleMask&NSWindowStyleMaskClosable)!=0),en.recording,en.streaming,en.multicorderActive);
                BOOL r=[(id<NSWindowDelegate>)w.delegate windowShouldClose:w]; NSLog(@"[cerrarcondj] windowShouldClose → %d",r);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    BOOL a=!w.isVisible, b=BCSoundboard.shared.window.isVisible, c=NSApp.modalWindow==nil;
                    NSLog(@"[cerrarcondj] mesa quitada: %d · DJ abierto: %d · sin aviso: %d",a,b,c);
                    [(id)NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:YES];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        NSLog(@"[cerrarcondj] %@ (Dock devuelve la mesa: %d)",(a&&b&&c&&w.isVisible)?@"TODO OK":@"FALLO",w.isVisible);
                        exit(0);
                    });
                });
            });
        }
        if([p[0] isEqual:@"cerrarprompter"]){
            // Teleprompter a pantalla completa + botón rojo de la mesa → «Cerrar»: la app debe salir entera (sin exit aquí).
            [BCTeleprompter.shared showDisplay];
            NSTimer *t=[NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *tm){
                NSWindow *m=NSApp.modalWindow; if(!m) return;
                NSMutableArray *pila=[NSMutableArray arrayWithObject:m.contentView];
                while(pila.count){ NSView *v=pila.lastObject; [pila removeLastObject]; [pila addObjectsFromArray:v.subviews];
                    if([v isKindOfClass:NSButton.class] && [[(NSButton *)v title] isEqual:@"Cerrar"]){ NSLog(@"[cerrarprompter] aviso visto, pulso Cerrar"); [tm invalidate]; [(NSButton *)v performClick:nil]; return; } }
            }];
            [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                for(NSWindow *x in NSApp.windows) if([x.title isEqual:@"Boig Prompter"]) NSLog(@"[cerrarprompter] teleprompter abierto: %d",x.isVisible);
                NSWindow *w=[(NSWindowController *)[(id)NSApp.delegate valueForKey:@"wc"] window];
                NSLog(@"[cerrarprompter] pulso el botón rojo de la mesa"); [w performClose:nil];
            });
        } else
        if([p[0] isEqual:@"altacamara"]){
            // Alta de una cámara NUEVA desde el selector (sin «replacing»): debe crear la entrada.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                MRInputSelector *sel=[[MRInputSelector alloc] initWithEngine:MREngine.shared added:^(MRInput *i){ NSLog(@"[altacamara] resultado %@",i?[NSString stringWithFormat:@"CREADA %ld %@",(long)i.number,i.title]:@"NIL"); }];
                [sel presentFor:NSApp.windows.firstObject]; ((void(*)(id,SEL,NSInteger))objc_msgSend)(sel,NSSelectorFromString(@"selectPage:"),2);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    [sel performSelector:@selector(accept:) withObject:nil];
                    NSLog(@"[altacamara] error=%@ entradas=%lu",[[[sel valueForKey:@"controls"][@"error"] stringValue] description],(unsigned long)MREngine.shared.inputs.count);
                });
            });
        } else
        if([p[0] isEqual:@"cambiar"]){
            // «Cambiar…»: abre el selector sobre una cámara y un invitado y comprueba que sale rellenado.
            MREngine *e=MREngine.shared;
            NSArray *cams=[e availableDevicesForKind:MRInputKindCamera];
            MRInput *cam=cams.count?[e addInputKind:MRInputKindCamera title:@"Cam prueba" settings:@{@"device":cams.lastObject[@"id"],@"device_name":cams.lastObject[@"name"],@"enable_audio":@NO,@"use_preset":@YES,@"preset":AVCaptureSessionPresetHigh}]:nil;
            NSDictionary *l=BCCallMakeLinks(@"bcsalaprueba",@"",@"gprueba123",@"Ana",@{@"quality":@1,@"record":@YES,@"screenshare":@YES});
            MRInput *call=[e addInputKind:MRInputKindBrowser title:@"Invitada" settings:@{@"mesaVideoCall":@YES,@"mesaReturnVideo":@YES,@"url":l[@"receiver"],@"mesaInvite":l[@"invite"],@"mesaDirector":l[@"director"]}];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                for(MRInput *t in @[cam?:call,call]){
                    MRInputSelector *sel=[[MRInputSelector alloc] initWithEngine:e added:^(MRInput *i){ NSLog(@"[cambiar] hecho %ld %@ %@",(long)i.number,i.title,i.settingsSnapshot); }];
                    sel.replacing=t; [sel presentFor:NSApp.windows.firstObject];
                    NSDictionary *c=[sel valueForKey:@"controls"];
                    NSMutableDictionary *seen=[NSMutableDictionary dictionary];
                    for(NSString *k in c){ id v=c[k]; if([v isKindOfClass:NSPopUpButton.class]) seen[k]=[v titleOfSelectedItem]?:@"-"; else if([v isKindOfClass:NSButton.class]) seen[k]=@([v state]); else if([v isKindOfClass:NSTextField.class]&&[v isEditable]) seen[k]=[v stringValue]; }
                    NSLog(@"[cambiar] %@ · página %@ · %@",t.title,[sel valueForKey:@"page"],seen);
                    if(t==call){ [(NSPopUpButton *)c[@"quality"] selectItemAtIndex:0]; }
                    else if([c[@"resolution"] numberOfItems]>1){ [(NSPopUpButton *)c[@"resolution"] selectItemAtIndex:1]; [sel performSelector:@selector(resolutionChanged:) withObject:nil]; }
                    [sel performSelector:@selector(accept:) withObject:nil];
                    NSLog(@"[cambiar] error=%@ portapapeles=%@",[[c[@"error"] stringValue] description],[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]);
                }
                NSLog(@"[cambiar] fin");
            });
        } else
        if([p[0] isEqual:@"mover"]){
            // Arrastra la última caja hasta arriba del todo con la matriz desplazada abajo (prueba del desplazamiento automático).
            MREngine *e=MREngine.shared;
            for(int k=1;k<=20;k++) [e addInputKind:MRInputKindColour title:[NSString stringWithFormat:@"Color %d",k] settings:@{@"color":@(0xFF000000u|(uint32_t)(k*12))}];
            [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                id owner=nil; for(NSWindow *w in NSApp.windows) if([NSStringFromClass([w.windowController class]) isEqual:@"MRMainWindowController"]) owner=w.windowController;
                NSArray *tiles=[owner valueForKey:@"_tiles"]; NSScrollView *sv=[owner valueForKey:@"_gridScroll"];
                NSView *last=tiles.lastObject; NSWindow *w=last.window;
                [sv.contentView scrollToPoint:NSMakePoint(0, NSMaxY(sv.documentView.frame)-sv.contentView.bounds.size.height)]; [sv reflectScrolledClipView:sv.contentView];
                NSLog(@"[mover] antes: última = %@ (n.º %ld), visible desde y=%.0f", [last valueForKeyPath:@"input.title"], (long)[[last valueForKeyPath:@"input.number"] integerValue], sv.contentView.bounds.origin.y);
                NSPoint c=[last convertPoint:NSMakePoint(NSMidX(last.bounds),NSMidY(last.bounds)) toView:nil];
                NSRect vis=[sv convertRect:sv.bounds toView:nil];
                NSEvent *(^m)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint q){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                NSPoint top=NSMakePoint(NSMinX(vis)+60, NSMaxY(vis)+8);   // justo por encima de la matriz
                [NSApp postEvent:m(NSEventTypeLeftMouseDragged,NSMakePoint(c.x,c.y+20)) atStart:NO];
                for(int k=0;k<120;k++) [NSApp postEvent:m(NSEventTypeLeftMouseDragged,NSMakePoint(top.x,top.y+(k%2))) atStart:NO];
                [NSApp postEvent:m(NSEventTypeLeftMouseUp,top) atStart:NO];
                [last mouseDown:m(NSEventTypeLeftMouseDown,c)];
                NSMutableArray *names=[NSMutableArray array]; for(MRInput *i in e.inputs) [names addObject:[NSString stringWithFormat:@"%ld:%@",(long)i.number,i.title]];
                NSLog(@"[mover] después: %@ · desplazamiento y=%.0f", [[names subarrayWithRange:NSMakeRange(0,4)] componentsJoinedByString:@", "], sv.contentView.bounds.origin.y);
                NSLog(@"[mover] fin");
            });
        } else
        if([p[0] isEqual:@"marca"]){
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            void (^png)(CGImageRef, NSString *)=^(CGImageRef cg, NSString *name){
                if(!cg) { NSLog(@"[marca] sin imagen %@",name); return; }
                NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:cg];
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:name] atomically:YES];
            };
            // Logotipo de prueba: círculo naranja con onda turquesa y el nombre.
            NSImage *logo=[NSImage imageWithSize:NSMakeSize(900,300) flipped:NO drawingHandler:^BOOL(NSRect r){
                [[NSColor colorWithSRGBRed:.96 green:.45 blue:.12 alpha:1] setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(20,30,240,240)] fill];
                [[NSColor colorWithSRGBRed:.05 green:.62 blue:.62 alpha:1] setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(110,30,150,150)] fill];
                [@"ONDA" drawAtPoint:NSMakePoint(300,70) withAttributes:@{NSFontAttributeName:[NSFont fontWithName:@"Futura-Bold" size:150] ?: [NSFont boldSystemFontOfSize:150],NSForegroundColorAttributeName:NSColor.whiteColor}];
                return YES; }];
            CGImageRef lcg=[logo CGImageForProposedRect:NULL context:nil hints:nil]; png(lcg,@"logo-prueba.png");
            NSMutableDictionary *kit=[BCBrandKit newKitNamed:@"Onda Radio"];
            [BCBrandKit setLogoFile:[out stringByAppendingPathComponent:@"logo-prueba.png"] slot:@"main" kit:kit];
            NSArray *pal=[BCBrandKitWindow paletteFromImageAtPath:[out stringByAppendingPathComponent:@"logo-prueba.png"]];
            NSLog(@"[marca] paleta del logo %@",pal);
            kit[@"colors"]=[@{@"primary":pal.count?pal[0]:@"#F57320",@"accent":pal.count>1?pal[1]:@"#0D9E9E",@"secondary":@"#7C2D12",@"background":@"#120A06",@"surface":@"#FFF7ED",@"text":@"#FFF7ED"} mutableCopy];
            kit[@"fonts"]=[@{@"heading":@"Futura",@"body":@"Avenir Next"} mutableCopy];
            kit[@"info"]=[@{@"brand":@"Onda Radio",@"slogan":@"La radio que se ve",@"web":@"ondaradio.com",@"social":@"@ondaradio",@"hashtag":@"#OndaEnDirecto"} mutableCopy];
            // Fondo 16:9 de prueba: cielo de atardecer con colinas.
            NSImage *bgi=[NSImage imageWithSize:NSMakeSize(1920,1080) flipped:NO drawingHandler:^BOOL(NSRect r){
                [[[NSGradient alloc] initWithColors:@[[NSColor colorWithSRGBRed:.98 green:.62 blue:.30 alpha:1],[NSColor colorWithSRGBRed:.55 green:.25 blue:.45 alpha:1],[NSColor colorWithSRGBRed:.10 green:.12 blue:.30 alpha:1]]] drawInRect:r angle:90];
                [[NSColor colorWithSRGBRed:.08 green:.10 blue:.18 alpha:1] setFill];
                NSBezierPath *h=[NSBezierPath bezierPath]; [h moveToPoint:NSMakePoint(0,0)]; [h lineToPoint:NSMakePoint(0,380)];
                [h curveToPoint:NSMakePoint(1920,300) controlPoint1:NSMakePoint(600,560) controlPoint2:NSMakePoint(1200,160)]; [h lineToPoint:NSMakePoint(1920,0)]; [h fill];
                return YES; }];
            png([bgi CGImageForProposedRect:NULL context:nil hints:nil],@"fondo-prueba.png");
            [BCBrandKit setLogoFile:[out stringByAppendingPathComponent:@"fondo-prueba.png"] slot:@"background" kit:kit];
            NSLog(@"[marca] revisión %@", BCBrandPaletteReview(kit)); NSLog(@"[marca] armonía %@", BCBrandHarmonize(kit)); NSLog(@"[marca] esquema %@", BCBrandScheme(kit));
            [BCBrandKit saveKit:kit]; [BCBrandKit setActiveKitId:kit[@"id"]];
            NSString *exp=[out stringByAppendingPathComponent:@"Onda Radio.bcbrand"]; NSString *err=nil;
            NSLog(@"[marca] exportar %d", [BCBrandKit exportKit:kit toPath:exp error:&err]);
            NSDictionary *imp=[BCBrandKit importFromPath:exp error:&err]; NSLog(@"[marca] importado %@ logos %@ err %@",imp[@"name"],imp[@"logos"],err);
            NSArray *paths=[BCBrandKit generateTemplatesForKit:kit]; NSLog(@"[marca] %lu plantillas",(unsigned long)paths.count);
            CGImageRef (^frame)(NSString *, NSDictionary *)=^CGImageRef(NSString *path, NSDictionary *model){
                BCMotionTitle *t=model ? [[BCMotionTitle alloc] initWithModel:model baseDir:path.stringByDeletingLastPathComponent] : [BCMotionTitle titleWithFile:path error:nil];
                CGImageRef f=[t copyFrameAt:0 phase:BCMotionShown clock:12];
                CGContextRef c=CGBitmapContextCreate(NULL,960,540,8,0,CGColorSpaceCreateWithName(kCGColorSpaceSRGB),(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
                CGContextSetRGBFillColor(c,.35,.42,.5,1); CGContextFillRect(c,CGRectMake(0,0,960,540));
                CGContextSetRGBFillColor(c,.55,.62,.7,1); CGContextFillRect(c,CGRectMake(0,0,960,200));
                if(f){ CGContextDrawImage(c,CGRectMake(0,0,960,540),f); CGImageRelease(f); }
                CGImageRef img=CGBitmapContextCreateImage(c); CGContextRelease(c); return img;
            };
            // Hojas de contacto: 4×4 miniaturas con su nombre.
            NSMutableArray *thumbs=[NSMutableArray array];
            for(NSString *path in paths){ CGImageRef im=frame(path,nil); NSString *nm=[path.lastPathComponent.stringByDeletingPathExtension substringFromIndex:[BCBrandKit templatePrefixForKit:kit].length];
                if(im){ [thumbs addObject:@[(__bridge_transfer id)im, nm]]; } }
            void (^sheets)(NSArray *, NSString *)=^(NSArray *items, NSString *prefix){
                for(NSUInteger s0=0,page=1;s0<items.count;s0+=16,page++){
                    CGContextRef c=CGBitmapContextCreate(NULL,4*480,4*290,8,0,CGColorSpaceCreateWithName(kCGColorSpaceSRGB),(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
                    CGContextSetRGBFillColor(c,.1,.1,.1,1); CGContextFillRect(c,CGRectMake(0,0,4*480,4*290));
                    NSGraphicsContext *gc=[NSGraphicsContext graphicsContextWithCGContext:c flipped:NO]; [NSGraphicsContext saveGraphicsState]; NSGraphicsContext.currentContext=gc;
                    for(NSUInteger i=s0;i<MIN(items.count,s0+16);i++){ NSUInteger k=i-s0; CGFloat x=(k%4)*480, y=(3-k/4)*290;
                        CGContextDrawImage(c,CGRectMake(x+4,y+22,472,266),(__bridge CGImageRef)items[i][0]);
                        [items[i][1] drawAtPoint:NSMakePoint(x+6,y+3) withAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13],NSForegroundColorAttributeName:NSColor.whiteColor}]; }
                    [NSGraphicsContext restoreGraphicsState];
                    CGImageRef im=CGBitmapContextCreateImage(c); png(im,[NSString stringWithFormat:@"%@-%02lu.png",prefix,(unsigned long)page]); CGImageRelease(im); CGContextRelease(c);
                }
            };
            sheets(thumbs,@"hoja");
            // Stingers: se renderizan y se mira el fotograma del corte.
            NSMutableArray *st=[NSMutableArray array];
            for(NSDictionary *m in BCBrandStingerModels(kit)){
                NSString *sp=[out stringByAppendingPathComponent:[m[@"name"] stringByAppendingPathExtension:@"mov"]];
                NSDate *t0=NSDate.date; NSInteger cut=BCRenderStinger(m,sp);
                NSLog(@"[marca] stinger %@ corte %ld ms en %.1f s",m[@"name"],(long)cut,-t0.timeIntervalSinceNow);
                AVAssetImageGenerator *g=[AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:sp] options:nil]];
                g.requestedTimeToleranceBefore=kCMTimeZero; g.requestedTimeToleranceAfter=kCMTimeZero;
                for(NSNumber *ms in @[@(cut*0.45),@(cut),@(cut+250)]){
                    CGImageRef fr=[g copyCGImageAtTime:CMTimeMake(ms.longLongValue,1000) actualTime:NULL error:nil];
                    if(fr){ CGContextRef c=CGBitmapContextCreate(NULL,960,540,8,0,CGColorSpaceCreateWithName(kCGColorSpaceSRGB),(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
                        for(int yy=0;yy<540;yy+=30)for(int xx=0;xx<960;xx+=30){ CGFloat v=((xx+yy)/30)%2?.75:.55; CGContextSetRGBFillColor(c,v,v,v,1); CGContextFillRect(c,CGRectMake(xx,yy,30,30)); }
                        CGContextDrawImage(c,CGRectMake(0,0,960,540),fr); CGImageRelease(fr);
                        [st addObject:@[(__bridge_transfer id)CGBitmapContextCreateImage(c),[NSString stringWithFormat:@"%@ · %@ ms",m[@"name"],ms]]]; CGContextRelease(c); }
                }
            }
            sheets(st,@"stingers");
            for(NSString *name in @[@"Inferior · Titular",@"Premium · Empezamos pronto",@"Inferior · Neón",@"Ticker · Deportes"]){
                NSString *path=[[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"] stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"bctitle"]];
                NSDictionary *model=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:nil];
                CGImageRef a=frame(path,nil); png(a,[NSString stringWithFormat:@"a-%@-antes.png",name]); CGImageRelease(a);
                CGImageRef b=frame(path,[BCBrandKit applyKit:kit toTitleModel:model]); png(b,[NSString stringWithFormat:@"a-%@-marca.png",name]); CGImageRelease(b);
            }
            NSImage *ct=BCCompositionThumbnail(@"camweb",0,@"Marca",NSMakeSize(960,540)); png([ct CGImageForProposedRect:NULL context:nil hints:nil],@"c-composicion-marca.png");
            [BCBrandKitWindow.shared show];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                NSWindow *w=BCBrandKitWindow.shared.window; NSView *cv=w.contentView.superview ?: w.contentView;
                NSBitmapImageRep *rep=[cv bitmapImageRepForCachingDisplayInRect:cv.bounds]; [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:@"w-kit.png"] atomically:YES];
                [BCTitleDesigner.shared showGallerySection:@"Marca"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    NSWindow *tw=BCTitleDesigner.shared.window; NSView *tv=tw.contentView;
                    NSBitmapImageRep *r2=[tv bitmapImageRepForCachingDisplayInRect:tv.bounds]; [tv cacheDisplayInRect:tv.bounds toBitmapImageRep:r2];
                    [[r2 representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:@"w-titler.png"] atomically:YES];
                    NSLog(@"[marca] fin");
                });
            });
        } else
        if([p[0] isEqual:@"plantillas"]){
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            for(NSString *tid in @[@"camweb",@"camweb_l",@"camdesk_l",@"camipad",@"camipad_l"]) for(NSUInteger k=0;k<4;k++){
                NSImage *im=BCCompositionThumbnail(tid,k,@"Noche",NSMakeSize(384,216)); CGImageRef cg=[im CGImageForProposedRect:NULL context:nil hints:nil];
                NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithCGImage:cg];
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingFormat:@"/t-%@-%lu.png",tid,(unsigned long)k] atomically:YES];
            }
            NSLog(@"[plantillas] fin %lu", (unsigned long)BCCompositionTemplates().count);
        } else
        if([p[0] isEqual:@"graba"]){
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MREngine *e=MREngine.shared;
            MRInput *cam=[e addInputKind:MRInputKindColour title:@"Cámara falsa" settings:@{@"color":@(0xFF2080F0u)}];
            MRInput *web=[e addInputKind:MRInputKindBrowser title:@"Web" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL"] ?: @"https://example.com",@"width":@1920,@"height":@1080}];
            NSArray *comp=BCCompositionCreate(@"camweb",@"Noche",@{@"A":@(cam.number),@"B":@(web.number)},@[],@"Prueba");
            [e setPreview:comp[0]];
            void (^later)(double, dispatch_block_t)=^(double t, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(t*NSEC_PER_SEC)),dispatch_get_main_queue(),b); };
            later(5,^{
                [BCWhiteboard showForInput:web near:nil];
                NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x;
                NSView *bv=nil; for(NSView *v in w.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv=v;
                id owner=w.windowController; NSSegmentedControl *mode=[owner valueForKey:@"_mode"]; mode.selectedSegment=1; [owner performSelector:@selector(modeChanged:) withObject:nil];
                NSSegmentedControl *tl=[owner valueForKey:@"_tools"]; tl.selectedSegment=6; [owner performSelector:@selector(toolChanged:) withObject:tl];
                NSRect r=((NSRect(*)(id,SEL))objc_msgSend)(bv,NSSelectorFromString(@"content"));
                NSPoint (^at)(double,double)=^NSPoint(double x,double y){ return [bv convertPoint:NSMakePoint(r.origin.x+x/1920*r.size.width, r.origin.y+y/1080*r.size.height) toView:nil]; };
                NSEvent *(^m)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint q){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                [bv mouseDown:m(NSEventTypeLeftMouseDown,at(700,200))]; for(int k=1;k<=6;k++) [bv mouseDragged:m(NSEventTypeLeftMouseDragged,at(700+k*150,200+k*100))]; [bv mouseUp:m(NSEventTypeLeftMouseUp,at(1600,800))];
                [BCWhiteboard setPointerStyle:0 zoom:2 forInput:web];
                [BCWhiteboard pointer:web at:NSMakePoint(0.25,0.25) inside:YES];
                later(1.5,^{
                    snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"g1-web.png"]);
                    snapshotSource(((MRInput *)comp[0]).sceneSource,[out stringByAppendingPathComponent:@"g2-composicion.png"]);
                    [BCWhiteboard pointer:web at:NSZeroPoint inside:NO];
                    later(0.5,^{ snapshotSource(((MRInput *)comp[0]).sceneSource,[out stringByAppendingPathComponent:@"g3-sin-puntero.png"]);
                        NSView *cv=w.contentView; NSBitmapImageRep *rep=[cv bitmapImageRepForCachingDisplayInRect:cv.bounds]; [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
                        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[out stringByAppendingPathComponent:@"g0-ventana.png"] atomically:YES];
                        mode.selectedSegment=0; [owner performSelector:@selector(modeChanged:) withObject:mode];
                        later(0.6,^{ snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"g4-navegar-borrado.png"]); NSLog(@"[graba] fin"); }); });
                });
            });
        } else
        if([p[0] isEqual:@"video"]){
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MRInput *web=[MREngine.shared addInputKind:MRInputKindBrowser title:@"Vídeo" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL"] ?: @"https://example.com",@"width":@1920,@"height":@1080,@"mesaWebKit":@YES}];
            [MREngine.shared setPreview:web];
            void (^later)(double, dispatch_block_t)=^(double t, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(t*NSEC_PER_SEC)),dispatch_get_main_queue(),b); };
            later(5,^{
                BCWebHost *h=[BCWebHost hostFor:web.source];
                snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"v1-normal.png"]);
                [h.current evaluateJavaScript:@"document.getElementById('fs').click()" completionHandler:nil];
                later(1.5,^{
                    snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"v2-completa-a.png"]);
                    later(0.25,^{ snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"v3-completa-b.png"]);
                        [h.current evaluateJavaScript:@"document.getElementById('st').textContent+' w='+document.getElementById('player').getBoundingClientRect().width" completionHandler:^(id r, NSError *e){ NSLog(@"[video] estado %@", r); }];
                        later(1,^{ NSLog(@"[video] fin"); });
                    });
                });
            });
        } else
        if([p[0] isEqual:@"comp"]){
            // Prueba de composiciones con navegador: Safari (B) y el de antes (B en otra), pizarra compartida y pantalla completa.
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MREngine *e=MREngine.shared;
            MRInput *cam=[e addInputKind:MRInputKindColour title:@"Cámara falsa" settings:@{@"color":@(0xFF2080F0u)}];
            MRInput *saf=[e addInputKind:MRInputKindBrowser title:@"Safari" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL"] ?: @"https://example.com",@"width":@1920,@"height":@1080,@"mesaWebKit":@YES}];
            MRInput *cef=[e addInputKind:MRInputKindBrowser title:@"Web vieja" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL2"] ?: @"https://example.com",@"width":@1920,@"height":@1080}];
            NSArray *c1=BCCompositionCreate(@"camweb",@"Noche",@{@"A":@(cam.number),@"B":@(saf.number)},@[],@"Safari");
            NSArray *c2=BCCompositionCreate(@"camweb",@"Noche",@{@"A":@(cam.number),@"B":@(cef.number)},@[],@"Vieja");
            NSLog(@"[comp] tomas %lu y %lu; navegable %d %d", (unsigned long)c1.count, (unsigned long)c2.count, [BCWhiteboard canNavigate:c1[0]], [BCWhiteboard canNavigate:c2[0]]);
            [e setPreview:c2[0]];
            void (^later)(double, dispatch_block_t)=^(double t, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(t*NSEC_PER_SEC)),dispatch_get_main_queue(),b); };
            NSWindow *(^win)(void)=^NSWindow *{ NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x; return w; };
            void (^shot)(NSWindow *, NSString *)=^(NSWindow *w, NSString *name){ [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)w.windowNumber],[out stringByAppendingPathComponent:name]] error:nil terminationHandler:nil]; };
            later(5,^{
                // 1) Composición con el navegador de antes: clic en el botón de la página a través de la composición.
                [BCWhiteboard showForInput:c2[0] near:nil];
                NSWindow *w=win(); NSView *bv=nil; for(NSView *v in w.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv=v;
                NSRect r=((NSRect(*)(id,SEL))objc_msgSend)(bv,NSSelectorFromString(@"content"));
                NSPoint q=[bv convertPoint:NSMakePoint(r.origin.x+352/1920.0*r.size.width, r.origin.y+337/1080.0*r.size.height) toView:nil];
                NSEvent *(^mouse)(NSEventType)=^NSEvent *(NSEventType t){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                [bv mouseDown:mouse(NSEventTypeLeftMouseDown)]; [bv mouseUp:mouse(NSEventTypeLeftMouseUp)];
                later(1.5,^{
                    snapshotSource(((MRInput *)c2[0]).sceneSource,[out stringByAppendingPathComponent:@"c1-vieja-clic.png"]);
                    [w close];
                    // 2) Composición Safari: la página real sobre su caja; luego dibujar y ver la otra toma.
                    [BCWhiteboard showForInput:c1[0] near:nil];
                    later(2.5,^{
                        NSWindow *w2=win(); shot(w2,@"c2-ventana-safari.png");
                        id owner=w2.windowController; NSSegmentedControl *mode=[owner valueForKey:@"_mode"]; mode.selectedSegment=1; [owner performSelector:@selector(modeChanged:) withObject:nil];
                        NSView *bv2=nil; for(NSView *v in w2.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv2=v;
                        NSRect r2=((NSRect(*)(id,SEL))objc_msgSend)(bv2,NSSelectorFromString(@"content"));
                        NSPoint (^at)(double,double)=^NSPoint(double x,double y){ return [bv2 convertPoint:NSMakePoint(r2.origin.x+x/1920*r2.size.width, r2.origin.y+y/1080*r2.size.height) toView:nil]; };
                        NSEvent *(^m2)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint p){ return [NSEvent mouseEventWithType:t location:p modifierFlags:0 timestamp:0 windowNumber:w2.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                        NSSegmentedControl *tl=[owner valueForKey:@"_tools"]; tl.selectedSegment=6; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv2 mouseDown:m2(NSEventTypeLeftMouseDown,at(300,300))]; for(int k=1;k<=8;k++) [bv2 mouseDragged:m2(NSEventTypeLeftMouseDragged,at(300+k*100,300+k*60))]; [bv2 mouseUp:m2(NSEventTypeLeftMouseUp,at(1100,780))];
                        later(1,^{
                            snapshotSource(((MRInput *)c1[0]).sceneSource,[out stringByAppendingPathComponent:@"c3-toma1-dibujo.png"]);
                            snapshotSource(((MRInput *)c1[2]).sceneSource,[out stringByAppendingPathComponent:@"c4-toma3-dibujo.png"]);
                            mode.selectedSegment=0; [owner performSelector:@selector(modeChanged:) withObject:nil];
                            [owner performSelector:@selector(toggleFull:) withObject:nil];
                            later(4,^{ shot(w2,@"c5-pantalla-completa.png");
                                later(1,^{ [owner performSelector:@selector(toggleFull:) withObject:nil]; NSLog(@"[comp] fin %@", NSStringFromRect(w2.frame)); });
                            });
                        });
                    });
                });
            });
        } else
        if([p[0] isEqual:@"safari"]){
            // Prueba del navegador Safari: enlaces, atrás, pestaña nueva y captura de la ventana grande.
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MRInput *web=[MREngine.shared addInputKind:MRInputKindBrowser title:@"Safari prueba" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL"] ?: @"https://example.com",@"width":@1920,@"height":@1080,@"mesaWebKit":@YES}];
            [MREngine.shared setPreview:web];
            void (^later)(double, dispatch_block_t)=^(double t, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(t*NSEC_PER_SEC)),dispatch_get_main_queue(),b); };
            void (^state)(NSString *)=^(NSString *tag){
                BCWebHost *h=[BCWebHost hostFor:web.source];
                [h.current evaluateJavaScript:@"window.innerWidth+'x'+window.innerHeight" completionHandler:^(id r, NSError *e){
                    NSLog(@"[safari] %@: pestañas %lu activa %ld url %@ atrás %d adelante %d tamaño %@", tag, (unsigned long)h.tabs.count, (long)h.active, h.current.URL.lastPathComponent, h.current.canGoBack, h.current.canGoForward, r);
                }];
                snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:[tag stringByAppendingString:@".png"]]);
            };
            later(4,^{
                [BCWhiteboard showForInput:web near:nil];
                later(3,^{
                    NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x;
                    NSTask *t=[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)w.windowNumber],[out stringByAppendingPathComponent:@"ventana.png"]] error:nil terminationHandler:nil]; (void)t;
                    state(@"1-inicio");
                    BCWebHost *h=[BCWebHost hostFor:web.source];
                    [h.current evaluateJavaScript:@"document.getElementById('p2').click()" completionHandler:nil];
                    later(2,^{ state(@"2-pagina2"); [h goBack];
                        later(2,^{ state(@"3-atras");
                            [h.current evaluateJavaScript:@"document.getElementById('nueva').click()" completionHandler:nil];
                            later(2.5,^{ state(@"4-pestana");
                                [h selectTab:0];
                                later(1.5,^{ state(@"5-vuelta"); NSLog(@"[safari] fin"); });
                            });
                        });
                    });
                });
            });
        } else
        if([p[0] isEqual:@"pizarra"]){
            // Prueba de la ventana grande: navegar (clic y teclado en una página de prueba) y dibujar; guarda PNG en BC_DEBUG_BOARD_OUT.
            NSDictionary *env=NSProcessInfo.processInfo.environment; NSString *out=env[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            MRInput *web=[MREngine.shared addInputKind:MRInputKindBrowser title:@"Web prueba" settings:@{@"url":env[@"BC_DEBUG_BOARD_URL"] ?: @"https://example.com",@"width":@1920,@"height":@1080}];
            [MREngine.shared setPreview:web];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                [BCWhiteboard showForInput:web near:nil];
                NSWindow *w=nil; for(NSWindow *x in NSApp.windows) if([x.title hasPrefix:@"Entrada"] && x.isVisible) w=x;
                NSView *bv=nil; for(NSView *v in w.contentView.subviews) if([NSStringFromClass(v.class) isEqual:@"BCBoardView"]) bv=v;
                NSLog(@"[pizarra] ventana %@ vista %@", w.title, bv);
                if(!bv) return;
                NSPoint (^at)(double,double)=^NSPoint(double px,double py){ NSRect r=((NSRect(*)(id,SEL))objc_msgSend)(bv,NSSelectorFromString(@"content"));
                    return [bv convertPoint:NSMakePoint(r.origin.x+px/1920.0*r.size.width, r.origin.y+py/1080.0*r.size.height) toView:nil]; };
                NSEvent *(^mouse)(NSEventType,NSPoint)=^NSEvent *(NSEventType t,NSPoint q){ return [NSEvent mouseEventWithType:t location:q modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                void (^click)(double,double)=^(double x,double y){ NSPoint q=at(x,y); [bv mouseMoved:mouse(NSEventTypeMouseMoved,q)]; [bv mouseDown:mouse(NSEventTypeLeftMouseDown,q)]; [bv mouseUp:mouse(NSEventTypeLeftMouseUp,q)]; };
                click(400,250);   // botón: pone el fondo verde
                click(700,560);   // caja de texto
                for(NSString *c in @[@"H",@"o",@"l",@"a",@" ",@"B",@"o",@"i",@"g"]){
                    NSEvent *k=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:0];
                    [bv keyDown:k]; [bv keyUp:[NSEvent keyEventWithType:NSEventTypeKeyUp location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:0]];
                }
                [bv scrollWheel:[NSEvent eventWithCGEvent:CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitLine,1,0)]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"1-navegar.png"]);
                    // Dibujar: flecha roja, círculo y un emoji.
                    id owner=[bv valueForKey:@"owner"];
                    NSSegmentedControl *mode=[owner valueForKey:@"_mode"]; mode.selectedSegment=1; [owner performSelector:@selector(modeChanged:) withObject:nil];
                    NSSegmentedControl *tl=[owner valueForKey:@"_tools"];
                    void (^drag)(NSInteger,double,double,double,double)=^(NSInteger tool,double x0,double y0,double x1,double y1){
                        tl.selectedSegment=tool; [owner performSelector:@selector(toolChanged:) withObject:tl];
                        [bv mouseDown:mouse(NSEventTypeLeftMouseDown,at(x0,y0))];
                        for(int k=1;k<=10;k++) [bv mouseDragged:mouse(NSEventTypeLeftMouseDragged,at(x0+(x1-x0)*k/10,y0+(y1-y0)*k/10+(tool==0?sin(k)*40:0)))];
                        [bv mouseUp:mouse(NSEventTypeLeftMouseUp,at(x1,y1))];
                    };
                    drag(4,1500,900,1100,620);   // flecha
                    drag(6,1300,150,1800,450);   // círculo
                    drag(0,200,950,900,950);     // lápiz
                    drag(2,150,820,900,820);     // resaltador
                    tl.selectedSegment=8; [owner performSelector:@selector(toolChanged:) withObject:tl]; click(1650,800);
                    tl.selectedSegment=10; [owner performSelector:@selector(toolChanged:) withObject:tl];   // Mover: el emoji a otro sitio
                    [bv mouseDown:mouse(NSEventTypeLeftMouseDown,at(1650,800))]; for(int k=1;k<=6;k++) [bv mouseDragged:mouse(NSEventTypeLeftMouseDragged,at(1650-k*120,800-k*80))]; [bv mouseUp:mouse(NSEventTypeLeftMouseUp,at(930,320))];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        snapshotSource(web.sceneSource,[out stringByAppendingPathComponent:@"2-dibujo.png"]);
                        snapshotSource(obs_get_output_source(0) ?: web.sceneSource,[out stringByAppendingPathComponent:@"3-salida.png"]);
                        NSLog(@"[pizarra] fin");
                    });
                });
            });
            return;
        }
        if([p[0] isEqual:@"capas"] && MREngine.shared.inputs.count>=2){
            // Capa de ejemplo con marco para revisar el diseñador.
            MRInput *base=MREngine.shared.inputs[0], *other=MREngine.shared.inputs[1];
            [MREngine.shared configureLayer:1 onInput:base settings:@{@"input":@(other.number),@"visible":@YES,@"x":@1180,@"y":@600,@"width":@640,@"height":@360,
                @"rotation":@-6,@"border":@YES,@"borderWidth":@8,@"borderColor":@(0xFF00F0F6u),@"radius":@24}];
            [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:base userInfo:@{@"page":@"Capas"}];
            CGFloat scroll=[NSProcessInfo.processInfo.environment[@"BC_DEBUG_SCROLL"] doubleValue];
            if(scroll>0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                for(NSWindow *w in NSApp.windows) if([w.title hasPrefix:@"Entrada"]) {
                    NSMutableArray *views=[NSMutableArray arrayWithObject:w.contentView];
                    while(views.count){ NSView *v=views.lastObject; [views removeLastObject]; [views addObjectsFromArray:v.subviews];
                        if([v isKindOfClass:NSScrollView.class] && ((NSScrollView *)v).documentView.frame.size.height>800) [((NSScrollView *)v).contentView scrollToPoint:NSMakePoint(0,scroll)]; }
                }
            });
            return;
        }
        if([p[0] isEqual:@"composicion"]){
            // Composición de prueba con las dos primeras entradas y su página de ajustes; con :selector, el selector en Composición.
            NSArray *ins=MREngine.shared.inputs;
            if(p.count>1 && [p[1] isEqual:@"selector"]){
                static MRInputSelector *sel; sel=[[MRInputSelector alloc] initWithEngine:MREngine.shared added:^(MRInput *i){}];
                [sel presentFor:self.wc.window]; NSButton *b=[NSButton new]; b.tag=13;
                [sel performSelector:NSSelectorFromString(@"choose:") withObject:b]; return;
            }
            NSString *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
            if(ins.count<2 && img.length){   // perfil vacío: dos imágenes y un color para tener con qué componer
                [MREngine.shared addInputKind:MRInputKindImage title:@"Cámara 1" settings:@{@"file":img}];
                [MREngine.shared addInputKind:MRInputKindImage title:@"Cámara 2" settings:@{@"file":img}];
                [MREngine.shared addInputKind:MRInputKindColour title:@"Fondo" settings:@{@"color":@(0xFF3366CC)}];
                ins=MREngine.shared.inputs;
            }
            if(ins.count>=2){
                NSArray *made=BCCompositionCreate(@"podcast2",@"Cálido",@{@"A":@([ins[0] number]),@"B":@([ins[1] number])},@[],nil);
                [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
                // BC_DEBUG_CATEGORY=Composiciones: la Matriz de entradas muestra solo esa pestaña.
                NSString *cat=NSProcessInfo.processInfo.environment[@"BC_DEBUG_CATEGORY"];
                NSSegmentedControl *seg=cat.length ? [self.wc valueForKey:@"_categories"] : nil;
                for(NSInteger k=0;k<seg.segmentCount;k++) if([[seg labelForSegment:k] isEqual:cat]){ seg.selectedSegment=k; [self.wc performSelector:NSSelectorFromString(@"categoryChanged:") withObject:seg]; }
                if(cat.length) return;
                if(made.count) [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:made[0] userInfo:@{@"page":@"Composición"}];
            }
            return;
        }
        if([p[0] isEqual:@"disenador"]){
            // Diseñador de rótulos: galería; con :editar, crea un rótulo animado y lo abre para editarlo.
            if(p.count>1 && [p[1] isEqual:@"editar"]){
                NSString *dir=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"];
                MRInput *low=[MREngine.shared addInputKind:MRInputKindTitle title:@"Premium · Aurora" settings:@{@"bcMotion":[dir stringByAppendingPathComponent:@"Premium · Aurora.bctitle"],
                    @"bcMotionFields":@"{\"Nombre\":\"Laura Martín\",\"Cargo\":\"Directora de Informativos\",\"Etiqueta\":\"Invitada\"}",
                    @"bcMotionRows":@"{\"columns\":[\"Etiqueta\",\"Nombre\",\"Cargo\"],\"rows\":[[\"Invitada\",\"Laura Martín\",\"Directora de Informativos\"],[\"Invitado\",\"Pablo Ruiz\",\"Economista\"],[\"Desde Valencia\",\"Marta Soler\",\"Corresponsal\"]]}",
                    @"bcMotionRow":@0}];
                [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
                if(low) [BCTitleDesigner.shared editInput:low];
                // BC_DEBUG_DESIGNER_TAB=1: pestaña «Personas y datos».
                if(low && NSProcessInfo.processInfo.environment[@"BC_DEBUG_DESIGNER_TAB"]){ NSSegmentedControl *tab=[BCTitleDesigner.shared valueForKey:@"_tab"]; tab.selectedSegment=1; [BCTitleDesigner.shared performSelector:NSSelectorFromString(@"tabChanged:") withObject:tab]; }
                // BC_DEBUG_DESIGNER_APPLY=1: cambia el acento a rojo y la tipografía del nombre, y aplica a la entrada (que queda en Previo).
                if(low && NSProcessInfo.processInfo.environment[@"BC_DEBUG_DESIGNER_APPLY"]) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    BCTitleDesigner *d=BCTitleDesigner.shared; NSArray *pal=[d valueForKey:@"_palette"];
                    NSUInteger k=[pal indexOfObjectPassingTest:^BOOL(NSString *c, NSUInteger i, BOOL *stop){ return [c isEqual:@"#FF1E6BFF"]; }];
                    if(k!=NSNotFound){ NSColorWell *w=[NSColorWell new]; w.tag=(NSInteger)k; w.color=NSColor.systemRedColor; [d performSelector:NSSelectorFromString(@"paletteChanged:") withObject:w]; }
                    NSPopUpButton *f=[NSPopUpButton new]; [f addItemWithTitle:@"Futura"]; f.tag=0; [d performSelector:NSSelectorFromString(@"fontChanged:") withObject:f];
                    [d performSelector:NSSelectorFromString(@"primary:") withObject:nil];
                    [MREngine.shared setPreview:low];
                });
            } else {
                [BCTitleDesigner.shared showGallery];
                NSString *cat=NSProcessInfo.processInfo.environment[@"BC_DEBUG_CATEGORY"];   // p. ej. Tickers
                NSPopUpButton *f=cat.length?[BCTitleDesigner.shared valueForKey:@"_filter"]:nil;
                if(f){ [f selectItemWithTitle:cat]; [BCTitleDesigner.shared performSelector:NSSelectorFromString(@"filterChanged:") withObject:f]; }
                // BC_DEBUG_DESIGNER_ADD=N: pulsa «Agregar a la mesa» N veces (la segunda debe aplicar, no duplicar).
                NSInteger adds=[NSProcessInfo.processInfo.environment[@"BC_DEBUG_DESIGNER_ADD"] integerValue];
                for(NSInteger k=0;k<adds;k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)((2+k*1.5)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                    [BCTitleDesigner.shared performSelector:NSSelectorFromString(@"primary:") withObject:nil];
                    NSLog(@"[prueba] entradas: %lu", (unsigned long)MREngine.shared.inputs.count); });
            }
            {
                // BC_DEBUG_AI="petición 1|petición 2": abre la pestaña del asistente y envía cada petición cuando acaba la anterior.
                NSString *ai=NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI"];
                if(ai.length){
                    NSSegmentedControl *tab=[BCTitleDesigner.shared valueForKey:@"_tab"]; tab.selectedSegment=2; [BCTitleDesigner.shared performSelector:NSSelectorFromString(@"tabChanged:") withObject:tab];
                    __block NSMutableArray *queue=[[ai componentsSeparatedByString:@"|"] mutableCopy];
                    __block void (^next)(void); __weak __block void (^weakNext)(void);
                    next=^{
                        if(!queue.count){ NSLog(@"[ia] fin"); return; }
                        if(BCAssistant.shared.busy){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),weakNext); return; }
                        NSTextField *f=[BCTitleDesigner.shared valueForKey:@"_aiInput"]; f.stringValue=queue.firstObject; [queue removeObjectAtIndex:0];
                        [BCTitleDesigner.shared performSelector:NSSelectorFromString(@"aiSend:") withObject:nil];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),weakNext);
                    };
                    weakNext=next; static id keep; keep=next;
                    // BC_DEBUG_AI_LIVE=1: empieza a grabar antes, para comprobar que la IA se pausa.
                    if(NSProcessInfo.processInfo.environment[@"BC_DEBUG_AI_LIVE"]){ NSString *er=nil; NSLog(@"[ia] grabando: %d", [MREngine.shared startRecording:&er]); }
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),next);
                }
            }
            return;
        }
        if([p[0] isEqual:@"asistente"]){
            // Asistente Boig. BC_DEBUG_ASSIST_SETUP=1 crea una sesión desordenada de prueba; BC_DEBUG_ASSIST="a|b" envía peticiones;
            // BC_DEBUG_VOICE_WAV=ruta.wav transcribe ese audio y lo envía; :revisar pulsa «Revisar configuración»; :modelos abre la ventana IA local.
            NSDictionary *env=NSProcessInfo.processInfo.environment; MREngine *e=MREngine.shared;
            if(env[@"BC_DEBUG_ASSIST_SETUP"]){
                NSString *img=env[@"BC_MERGE_IMAGE"] ?: @"";
                [e addInputKind:MRInputKindTitle title:@"Texto" settings:@{@"text":@"Bienvenidos al programa"}];
                [e addInputKind:MRInputKindImage title:@"IMG_4471" settings:@{@"file":img}];
                [e addInputKind:MRInputKindColour title:@"Color" settings:@{@"color":@(0xFF3366CC)}];
                [e addInputKind:MRInputKindImage title:@"Imagen" settings:@{@"file":img}];
                [e addInputKind:MRInputKindBrowser title:@"Navegador" settings:@{@"url":@"https://www.iahoraquehago.com",@"width":@1280,@"height":@720}];
                [e addInputKind:MRInputKindColour title:@"Color" settings:@{@"color":@(0xFF000000)}];
                [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
            }
            if(p.count>1 && [p[1] isEqual:@"modelos"]){
                [BCAIModels.shared showWindow];
                // BC_DEBUG_DL_SECONDS=N: descarga N s, pausa, reanuda N s y pausa (comprueba la reanudación).
                double n=[env[@"BC_DEBUG_DL_SECONDS"] doubleValue];
                if(env[@"BC_DEBUG_DL_FULL"]){
                    [BCAIModels.shared startDownload]; CFTimeInterval t0=CACurrentMediaTime();
                    [NSTimer scheduledTimerWithTimeInterval:5 repeats:YES block:^(NSTimer *t){
                        NSLog(@"[descarga] %.0f s · %@", CACurrentMediaTime()-t0, BCAIModels.shared.statusText);
                        if(!BCAIModels.shared.downloading){ [t invalidate]; NSLog(@"[descarga] fin · llm %@ · voz %@", BCAIModels.llmPath, BCAIModels.whisperPath); }
                    }];
                }
                if(n>0){
                    NSString *part=[BCAIModels.ownDirectory stringByAppendingPathComponent:@"llm.gguf.part"];
                    long long (^size)(void)=^long long{ return (long long)[[NSFileManager.defaultManager attributesOfItemAtPath:part error:nil] fileSize]; };
                    [BCAIModels.shared startDownload];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(n*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        [BCAIModels.shared cancelDownload]; long long a=size(); NSLog(@"[descarga] pausa 1: %lld bytes · %@", a, BCAIModels.shared.statusText);
                        [BCAIModels.shared startDownload];
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(n*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                            NSLog(@"[descarga] en curso: %@", BCAIModels.shared.statusText);
                            [BCAIModels.shared cancelDownload]; NSLog(@"[descarga] pausa 2: %lld bytes (antes %lld) · %@", size(), a, BCAIModels.shared.statusText);
                        });
                    });
                }
                return;
            }
            [BCAssistantPanel.shared show];
            NSMutableArray *queue=[NSMutableArray array];
            if(p.count>1 && [p[1] isEqual:@"revisar"]) [queue addObject:@"__revisar__"];
            if([env[@"BC_DEBUG_ASSIST"] length]) [queue addObjectsFromArray:[env[@"BC_DEBUG_ASSIST"] componentsSeparatedByString:@"|"]];
            if([env[@"BC_DEBUG_VOICE_WAV"] length]) [queue addObject:@"__voz__"];
            // BC_DEBUG_MIC=N: escucha N s con el micrófono real y transcribe (prueba de la captura).
            if([env[@"BC_DEBUG_MIC"] doubleValue]>0){
                double n=[env[@"BC_DEBUG_MIC"] doubleValue];
                [BCVoice.shared startListening:^(NSString *err){
                    NSLog(@"[mic] empieza: %@", err ?: @"ok");
                    if(err) return;
                    CFTimeInterval tm0=CACurrentMediaTime();
                    BCVoice.shared.onPartial=^(NSString *t){ NSLog(@"[mic] %.1f s en vivo «%@»", CACurrentMediaTime()-tm0, t); };
                    BCVoice.shared.onTimeLimit=^{ NSLog(@"[mic] %.1f s se para sola (silencio)", CACurrentMediaTime()-tm0); BCVoice.shared.onPartial=nil;
                        [BCVoice.shared stopAndTranscribe:^(NSString *text, NSString *error){ NSLog(@"[mic] texto «%@» · %@", text ?: @"", error ?: @"sin error"); }]; };
                    __block float peak=0; id obs=[NSNotificationCenter.defaultCenter addObserverForName:BCVoiceChanged object:nil queue:nil usingBlock:^(NSNotification *x){ peak=MAX(peak,BCVoice.shared.level); }];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(n*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                        [NSNotificationCenter.defaultCenter removeObserver:obs];
                        NSLog(@"[mic] nivel máximo %.3f", peak);
                        if(!BCVoice.shared.listening) return;
                        [BCVoice.shared stopAndTranscribe:^(NSString *text, NSString *error){ NSLog(@"[mic] texto «%@» · %@", text ?: @"", error ?: @"sin error"); }];
                    });
                }];
            }
            __block void (^next)(void); __weak __block void (^weakNext)(void);
            void (^dump)(void)=^{ NSMutableArray *l=[NSMutableArray array]; for(MRInput *i in e.inputs) [l addObject:[NSString stringWithFormat:@"%ld %@ [%@]%@",(long)i.number,i.title,i.categoryName,[i.settingsSnapshot[@"mesaCollapsed"] boolValue]?@" plegada":@""]]; NSLog(@"[asistente] entradas: %@",[l componentsJoinedByString:@" | "]); };
            next=^{
                if(BCAssistant.shared.busy || BCVoice.shared.transcribing){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),weakNext); return; }
                dump();
                if(!queue.count){ NSLog(@"[asistente] fin"); return; }
                NSString *q=queue.firstObject; [queue removeObjectAtIndex:0];
                if([q isEqual:@"__revisar__"]) [BCAssistantPanel.shared review];
                else if([q isEqual:@"__deshacer__"]){ [BCAssistantPanel.shared performSelector:NSSelectorFromString(@"undoAI:") withObject:nil];
                    NSLog(@"[asistente] formato de grabación: %@", e.recordSettings[@"format"]); }
                else if([q isEqual:@"__voz__"]){
                    NSData *wav=[NSData dataWithContentsOfFile:env[@"BC_DEBUG_VOICE_WAV"]]; CFTimeInterval t0=CACurrentMediaTime();
                    [BCVoice.shared transcribeWAV:wav done:^(NSString *text, NSString *error){
                        NSLog(@"[voz] %.2f s → %@ %@", CACurrentMediaTime()-t0, text ?: @"", error ?: @"");
                        if(text.length) [BCAssistantPanel.shared send:text];
                    }];
                } else [BCAssistantPanel.shared send:q];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),weakNext);
            };
            weakNext=next; static id keepAssist; keepAssist=next;
            if(env[@"BC_DEBUG_AI_LIVE"]){ NSString *er=nil; NSLog(@"[asistente] grabando: %d", [e startRecording:&er]); }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),next);
            return;
        }
        if([p[0] isEqual:@"botonera"]){
            [BCSoundboard.shared debugSelfTest:NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"]];
            return;
        }
        if([p[0] isEqual:@"titlerdrafts"]){
            [BCTitleDesigner.shared debugDraftSelfTest:NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"]];
            return;
        }
        if([p[0] isEqual:@"rotulos"]){
            // Boig Titler en la mesa: fondo + inferior con tres personas en Previo + ticker en el overlay 1.
            // Con :selector abre Añadir entrada; con :personas abre además el panel de personas de la caja del inferior.
            if(p.count>1 && [p[1] isEqual:@"selector"]){
                static MRInputSelector *sel; sel=[[MRInputSelector alloc] initWithEngine:MREngine.shared added:^(MRInput *i){}];
                [sel presentFor:self.wc.window]; return;
            }
            NSString *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
            NSString *dir=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Rotulos"];
            MRInput *bg=img.length ? [MREngine.shared addInputKind:MRInputKindImage title:@"Plató" settings:@{@"file":img}] : nil;
            MRInput *low=[MREngine.shared addInputKind:MRInputKindTitle title:@"Premium · Aurora" settings:@{@"bcMotion":[dir stringByAppendingPathComponent:@"Premium · Aurora.bctitle"],
                @"bcMotionFields":@"{\"Nombre\":\"Laura Martín\",\"Cargo\":\"Directora de Informativos\",\"Etiqueta\":\"Invitada\"}",
                @"bcMotionRows":@"{\"columns\":[\"Etiqueta\",\"Nombre\",\"Cargo\"],\"rows\":[[\"Invitada\",\"Laura Martín\",\"Directora de Informativos\"],[\"Invitado\",\"Pablo Ruiz\",\"Economista\"],[\"Desde Valencia\",\"Marta Soler\",\"Corresponsal\"]]}",
                @"bcMotionRow":@0}];
            MRInput *tick=[MREngine.shared addInputKind:MRInputKindTitle title:@"Ticker · Premium" settings:@{@"bcMotion":[dir stringByAppendingPathComponent:@"Ticker · Premium.bctitle"],
                @"bcMotionFields":@"{\"Noticias\":\"Primera noticia de prueba | Segunda noticia con más texto | Tercera\",\"Directo\":\"EN DIRECTO\"}"}];
            [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
            if(bg) [MREngine.shared quickPlay:bg];
            if(low) [MREngine.shared setPreview:low];
            // BC_DEBUG_PEOPLE=N: elige la persona N (desde 1) como el panel del clic derecho; BC_DEBUG_PEOPLE=panel abre el panel.
            NSString *pp=NSProcessInfo.processInfo.environment[@"BC_DEBUG_PEOPLE"];
            if(low && pp.length) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                if([pp isEqual:@"panel"]){
                    NSView *tile=nil; NSMutableArray *stack=[NSMutableArray arrayWithObject:self.wc.window.contentView];
                    while(stack.count){ NSView *v=stack.lastObject; [stack removeLastObject]; if([v respondsToSelector:@selector(input)] && [v performSelector:@selector(input)]==low){ tile=v; break; } [stack addObjectsFromArray:v.subviews]; }
                    if(tile) [BCTitleDesigner showPeoplePickerForInput:low inView:tile at:NSMakePoint(NSMidX(tile.bounds),NSMidY(tile.bounds)) more:nil];
                } else { [BCTitleDesigner selectRow:pp.integerValue-1 forInput:low]; [MREngine.shared setPreview:low]; }
            });
            if(tick) dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [MREngine.shared toggleOverlay:1 input:tick]; });
            // BC_DEBUG_OVERLAY_CYCLE=1: a los 6 s pulsa el overlay 1 central (sale el ticker), a los 9 s otra vez (lo recuerda y entra),
            // a los 12 s pulsa el 2 (vacío: toma el inferior de Previo) y a los 15 s el 2 otra vez (salida).
            if(tick && NSProcessInfo.processInfo.environment[@"BC_DEBUG_OVERLAY_CYCLE"]) for(NSArray *step in @[@[@6,@1],@[@9,@1],@[@12,@2],@[@15,@2]])
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)([step[0] doubleValue]*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ NSLog(@"[prueba] overlay %@", step[1]); [MREngine.shared pressOverlay:[step[1] integerValue]]; });
            return;
        }
        if([p[0] isEqual:@"posicion"]){
            // Imagen de la entrada 3 (rótulo) movida, girada y recortada para revisar el editor visual de Posición.
            NSString *img=NSProcessInfo.processInfo.environment[@"BC_MERGE_IMAGE"];
            if(!MREngine.shared.inputs.count && img.length) [MREngine.shared addInputKind:MRInputKindImage title:@"Imagen" settings:@{@"file":img}];
            for(MRInput *inp in MREngine.shared.inputs) if(inp.number==num){
                NSSize z=inp.sourceSize;
                [inp applyVisualPosition:@{@"x":@300,@"y":@200,@"width":@(z.width*0.8),@"height":@(z.height*0.8),@"rotation":@-8,@"left":@20,@"top":@0,@"right":@0,@"bottom":@0}];
                [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:inp userInfo:@{@"page":@"Posición"}];
            }
            return;
        }
        if([p[0] isEqual:@"cajas"]){
            // Cajas 2 y 3 plegadas y monitor grande de la 1.
            NSArray *ins=MREngine.shared.inputs;
            for(NSUInteger k=1;k<MIN(3,ins.count);k++) [MREngine.shared setInput:ins[k] collapsed:YES];
            [self.wc performSelector:NSSelectorFromString(@"rebuildInputs")];
            if(ins.count) [self.wc performSelector:NSSelectorFromString(@"showInputMonitor:") withObject:ins[0]];
            return;
        }
        if([p[0] isEqual:@"camara"]){
            // Cámara en modo manual (1080p, el primer formato que haya) para revisar la sección Formato de la cámara.
            for(MRInput *inp in MREngine.shared.inputs) if(inp.kind==MRInputKindCamera){
                AVCaptureDevice *dev=[AVCaptureDevice deviceWithUniqueID:inp.settingsSnapshot[@"device"]];
                for(AVCaptureDeviceFormat *f in dev.formats) if(CMVideoFormatDescriptionGetDimensions(f.formatDescription).height==1080 && f.videoSupportedFrameRateRanges.count){
                    CMTime t=f.videoSupportedFrameRateRanges.firstObject.minFrameDuration;
                    [MREngine.shared updateInput:inp settings:@{@"use_preset":@NO,@"supported_format":f.obsPropertyListInternalRepresentation,@"frame_rate":@{@"numerator":@(t.timescale),@"denominator":@(t.value)}}]; break; }
                [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:inp userInfo:@{@"page":@"Fuente"}]; break;
            }
            return;
        }
        if([p[0] isEqual:@"licencia"]){
            // Capturas de la hoja de activación: BC_DEBUG_BOARD_OUT=<carpeta>, BC_DEBUG_LIC=<correo>|<licencia> (opcional).
            NSString *out=NSProcessInfo.processInfo.environment[@"BC_DEBUG_BOARD_OUT"] ?: @"/tmp";
            NSArray *cred=[NSProcessInfo.processInfo.environment[@"BC_DEBUG_LIC"] ?: @"" componentsSeparatedByString:@"|"];
            NSWindow *mw=self.wc.window ?: BCSoundboard.shared.window;   // en DJ Caster Boig suelto, la ventana de DJ
            NSString *px=BCLicense.isDJCaster?@"DJ":@"BC";
            void (^shot)(NSString *)=^(NSString *name){ NSTask *t=[NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x",@"-o",[NSString stringWithFormat:@"-l%ld",(long)(mw.attachedSheet ?: mw).windowNumber],[out stringByAppendingPathComponent:name]] error:nil terminationHandler:nil]; [t waitUntilExit]; NSLog(@"[licencia-debug] %@",name); };
            NSArray *steps=@[@[@"licencia-1-vacia.png",@"",@""],@[@"licencia-2-formato.png",@"ana@ejemplo.com",[px stringByAppendingString:@"-123"]],@[@"licencia-3-incorrecta.png",@"ana@ejemplo.com",[px stringByAppendingString:@"-AAAA-BBBB-CCCC-DDDD"]]];
            if(cred.count==2) steps=[steps arrayByAddingObject:@[@"licencia-4-real.png",cred[0],cred[1]]];
            __block void (^run)(NSUInteger)=nil;
            run=^(NSUInteger k){
                if(k>=steps.count){ NSLog(@"[licencia-debug] listo"); return; }
                NSArray *st=steps[k];
                [BCLicense.shared debugFill:st[1] license:st[2]];
                if(k>0) [NSApp sendAction:NSSelectorFromString(@"activate:") to:BCLicense.shared from:nil];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(4*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ shot(st[0]); run(k+1); });
            };
            run(0); return;
        }
        if([p[0] isEqual:@"general"]){ [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:nil userInfo:@{@"page":p.count>1?p[1]:@"Producción"}]; return; }
        for(MRInput *inp in MREngine.shared.inputs) if(inp.number==num){
            if([p[0] isEqual:@"audiofx"]) [BCAudioFXWindow showForInput:inp];
            else [NSNotificationCenter.defaultCenter postNotificationName:@"BCDebugOpenSettings" object:inp userInfo:@{@"page":p.count>2?p[2]:@"Fuente"}];
        }
    });
#if defined(BC_PANEL_TEST) && !defined(BC_RELEASE)
    if ([args containsObject:@"--selftest-panels"]) { @try { testPanels(); } @catch(NSException *ex) { NSLog(@"Panel test failed %@", ex); exit(1); } }
#endif
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
    if ([args containsObject:@"--qa-studio"]) exit(BCStress());
#endif
    if ([args containsObject:@"--selftest-license"]) { int rc=[BCLicense runSelfTest:args]; fprintf(stderr, "LICENCIA %s\n", rc ? "HAY FALLOS" : "TODO OK"); exit(rc); }
    NSUInteger i = [args indexOfObject:@"--selftest"];
    if (i != NSNotFound) {
        int secs = (i + 1 < args.count) ? [args[i + 1] intValue] : 5;
        run_selftest(secs > 0 ? secs : 5);
        [NSApp terminate:nil];
        return;
    }
    if ([args containsObject:@"--selftest-tbar"]) { run_selftest_tbar(); [NSApp terminate:nil]; return; }
    NSUInteger mi=[args indexOfObject:@"--selftest-meter"];
    if (mi!=NSNotFound && mi+1<args.count) { run_selftest_meter(args[mi+1]); [NSApp terminate:nil]; return; }
    NSUInteger gi=[args indexOfObject:@"--selftest-graphic"];
    if (gi!=NSNotFound && gi+1<args.count) { run_selftest_graphic(args[gi+1]); [NSApp terminate:nil]; return; }
    NSUInteger ri=[args indexOfObject:@"--selftest-replace"];
    if (ri!=NSNotFound && ri+1<args.count) run_selftest_replace(args[ri+1]);
    NSUInteger si=[args indexOfObject:@"--selftest-seek"];
    if (si!=NSNotFound && si+1<args.count) run_selftest_seek(args[si+1]);
    if ([args containsObject:@"--selftest-calllinks"]) run_selftest_calllinks();
    if ([args containsObject:@"--selftest-guestrecv"]) run_selftest_guestrecv(args);
    if ([args containsObject:@"--selftest-audiofx"]) run_selftest_audiofx();
    if ([args containsObject:@"--selftest-motion"]) { run_selftest_motion(); return; }
    if ([args containsObject:@"--selftest-undo-events"]) { run_selftest_undo_events(); return; }
    if ([args containsObject:@"--selftest-undo"]) { run_selftest_undo(); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-guestbus"]) { run_selftest_guestbus(); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-camformat"]) { run_selftest_camformat(); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-lut"]) { run_selftest_lut(args); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-composition"]) { run_selftest_composition(); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-merge"]) { run_selftest_merge(); [NSApp terminate:nil]; return; }
    if ([args containsObject:@"--selftest-layers"]) { run_selftest_layers(); [NSApp terminate:nil]; return; }
    for (NSString *f in @[@"--selftest-browser", @"--selftest-screen", @"--selftest-stream"])
        if ([args containsObject:f]) {
            run_selftest_input(args);
            [NSApp terminate:nil];
            return;
        }
    if ([args containsObject:@"--check-screen"]) {
        BOOL ok = CGPreflightScreenCaptureAccess();
        NSLog(@"CHECK permiso grabación de pantalla: %@ (bundle %@, ruta %@)", ok ? @"SÍ" : @"NO",
              NSBundle.mainBundle.bundleIdentifier, NSBundle.mainBundle.bundlePath);
        BOOL req = ok ? YES : CGRequestScreenCaptureAccess();
        NSString *out = [NSString stringWithFormat:@"preflight=%d request=%d\n", ok, req];
        [out writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MesaRealizacion/check-screen.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [NSApp terminate:nil];
        return;
    }
    if ([args containsObject:@"--list-devices"]) {
        MREngine *e = [MREngine shared];
        NSString *err = nil;
        if ([e startWithError:&err]) {
            for (NSNumber *k in @[@(MRInputKindCamera), @(MRInputKindAudio), @(MRInputKindScreen)])
                for (NSDictionary *d in [e availableDevicesForKind:k.integerValue])
                    fprintf(stderr, "DEVICE %ld %s\n", (long)k.integerValue, [d[@"name"] UTF8String]);
            [e shutdown];
        }
        [NSApp terminate:nil];
        return;
    }
    // DJ Caster Boig suelto: motor de audio sin mesa de vídeo, solo la ventana de DJ Caster.
    // Se cierra la app al cerrar esa ventana. Pide su propia licencia (DJ-…) y busca sus propias actualizaciones.
    if (soloDJ) {
        NSString *err = nil;
        if (![[MREngine shared] startWithError:&err]) {
            NSAlert *a = [NSAlert new]; a.messageText = @"No se pudo iniciar el motor de audio"; a.informativeText = err ?: @""; [a runModal];
            [NSApp terminate:nil]; return;
        }
        BCSoloDJApplyOutputs();
        // Si cambia la salida del Mac (auriculares, tarjeta), el máster la sigue.
        static AudioObjectPropertyAddress defOut = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &defOut, dispatch_get_main_queue(), ^(UInt32 n, const AudioObjectPropertyAddress *a){ BCSoloDJApplyOutputs(); });
        if (NSProcessInfo.processInfo.environment[@"BC_SOLO_DJ_METER"]) {
            obs_add_raw_audio_callback(0, NULL, soloDJMeter, NULL);
            [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t){
                float pk = soloDJPeak; soloDJPeak = 0;
                NSLog(@"[solo-dj] máster → %@ · pico %.1f dB", [BCBusOutputs.shared deviceNameForBus:0] ?: [BCBusOutputs.shared errorForBus:0] ?: @"(ninguna salida)", pk > 0 ? 20 * log10f(pk) : -96.f);
            }];
        }
        [BCSoundboard.shared show];
        BCSoundboard.shared.window.title = @"DJ Caster Boig";   // la app suelta no es «Boig Caster Pro · DJ Caster»
        BCSoloDJMenu();
        [BCLicense.shared startWithWindow:BCSoundboard.shared.window];
        [BCUpdater.shared start];
        NSLog(@"[solo-dj] motor arrancado, ventana %@, máster → %@", BCSoundboard.shared.window.title, [BCBusOutputs.shared deviceNameForBus:0] ?: @"(ninguna salida)");
        [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:BCSoundboard.shared.window queue:nil usingBlock:^(NSNotification *note){ [NSApp terminate:nil]; }];
#ifndef BC_RELEASE
        // Capturas para la web (BC_DJ_SHOTS=<carpeta>): A sonando, B cargada, con y sin botonera. El Botonera.json del perfil trae las canciones.
        NSString *djOut = NSProcessInfo.processInfo.environment[@"BC_DJ_SHOTS"];
        if (djOut.length) {
            BCSoundboard *sb = BCSoundboard.shared;
            void (^act)(NSString *) = ^(NSString *name){
                SEL sel = NSSelectorFromString(@"djAction:down:mods:value:");
                if (![sb respondsToSelector:sel]) return;
                ((void (*)(id, SEL, NSString *, BOOL, NSEventModifierFlags, double))objc_msgSend)(sb, sel, name, YES, 0, 1);
                ((void (*)(id, SEL, NSString *, BOOL, NSEventModifierFlags, double))objc_msgSend)(sb, sel, name, NO, 0, 1); };
            void (^shot)(NSString *) = ^(NSString *n){ NSTask *t = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"] arguments:@[@"-x", @"-o", [NSString stringWithFormat:@"-l%ld", (long)sb.window.windowNumber], [djOut stringByAppendingPathComponent:n]] error:nil terminationHandler:nil]; [t waitUntilExit]; NSLog(@"[dj-shots] %@", n); };
            void (^later)(double, dispatch_block_t) = ^(double t, dispatch_block_t b){ dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t * NSEC_PER_SEC)), dispatch_get_main_queue(), b); };
            [sb.window setFrame:NSMakeRect(0, 0, 1500, 960) display:YES]; [sb.window center];
            later(3, ^{ act(@"A · PLAY / PAUSA"); act(@"B · Siguiente"); });
            later(5, ^{ act(@"B · Siguiente"); });
            later(14, ^{ act(@"A · Hot cue 1"); });
            later(22, ^{ shot(@"dj-cabina.png"); act(@"Ver/ocultar botonera"); });
            later(25, ^{ shot(@"dj-sin-botonera.png"); act(@"Ver/ocultar botonera"); NSLog(@"[dj-shots] listo"); });
        }
#endif
        [NSApp activateIgnoringOtherApps:YES];
        return;
    }
    Class c = NSClassFromString(@"MRMainWindowController");
    if (c) {
        self.wc = [c new];
        [self.wc showWindow:nil];
        // Licencia: si no hay certificado válido, hoja «Activa tu Boig Caster Pro» sobre la ventana principal.
        [BCLicense.shared startWithWindow:self.wc.window];
        [BCUpdater.shared start];   // busca versión nueva al abrir y una vez al día (sin instalar nada)
        [BCCameraExtension updateIfInstalled];   // cámara virtual propia: se pone al día con la app
        if ([args containsObject:@"--demo"]) {
            MREngine *e = [MREngine shared];
            if (!e.inputs.count) {
                MRInput *a = [e addInputKind:MRInputKindColour title:@"Fondo azul" settings:@{@"color": @(0xFF8A3A1E)}];
                [e addInputKind:MRInputKindColour title:@"Fondo rojo" settings:@{@"color": @(0xFF2020B0)}];
                [e addInputKind:MRInputKindTitle title:@"Rótulo" settings:@{@"text": @"Boig Caster Pro"}];
                NSArray *cams = [e availableDevicesForKind:MRInputKindCamera];
                if (cams.count)
                    [e addInputKind:MRInputKindCamera title:cams[0][@"name"] settings:@{@"device": cams[0][@"id"], @"device_name": cams[0][@"name"], @"use_preset": @YES, @"preset": @"AVCaptureSessionPreset1920x1080"}];
                for (NSDictionary *m in [e availableDevicesForKind:MRInputKindAudio])
                    if ([m[@"name"] containsString:@"MacBook"]) {
                        [e addInputKind:MRInputKindAudio title:m[@"name"] settings:@{@"device_id": m[@"id"]}];
                        break;
                    }
                [e cutTo:a];
                [e setPreview:e.inputs[1]];
                [self.wc performSelector:@selector(rebuildInputs)];
            }
        }
    }
    [NSApp activateIgnoringOtherApps:YES];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)s {
#ifdef BC_STRESS_TEST
    if([NSProcessInfo.processInfo.arguments containsObject:@"--qa-studio"])return NO;
#endif
    return YES;
}
// Clic en el Dock con la mesa de vídeo quitada (DJ Caster siguió abierto): vuelve la mesa.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)s hasVisibleWindows:(BOOL)v {
    if (self.wc && !self.wc.window.isVisible) { [self.wc.window makeKeyAndOrderFront:nil]; return NO; }
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)s {
    // ⌘Q / menú Salir: misma confirmación que el botón rojo, solo con la mesa abierta.
    if (BCQuitConfirmed || !self.wc || !self.wc.window.isVisible) return NSTerminateNow;
    return [self.wc confirmQuit] ? NSTerminateNow : NSTerminateCancel;
}
- (void)applicationWillTerminate:(NSNotification *)n { [self.wc performSelector:@selector(prepareToTerminate)]; [[MREngine shared] shutdown]; }
@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
#ifndef BC_RELEASE
        if (argc > 2 && !strcmp(argv[1], "--selftest-language")) {
            BOOL en = !strcmp(argv[2], "en");
            if (BCUsesEnglish() != en) return 1;
            if (![BCTr(@"Archivo") isEqual:(en ? @"File" : @"Archivo")]) return 2;
            if (![BCTr(@"Mezclar canales a mono") isEqual:(en ? @"Mix channels to mono" : @"Mezclar canales a mono")]) return 3;
            if (![BCTr(@"¿Desactivar este Mac?") isEqual:(en ? @"Deactivate this Mac?" : @"¿Desactivar este Mac?")]) return 4;
            puts(en ? "OK EN" : "OK ES");
            return 0;
        }
#endif
        // Match AppKit menus and dialogs for this process only. Do not write AppleLanguages.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSString *chosen = [defaults stringForKey:@"BCProInterfaceLanguage"];
        if (([chosen isEqual:@"en"] || [chosen isEqual:@"es"]) && ![NSProcessInfo.processInfo.arguments containsObject:@"--solo-dj"] &&
            !NSProcessInfo.processInfo.environment[@"BC_SOLO_DJ"] && ![[NSBundle.mainBundle objectForInfoDictionaryKey:@"BCSoloDJ"] boolValue]) {
            NSMutableDictionary *args = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
            args[@"AppleLanguages"] = @[chosen];
            [defaults setVolatileDomain:args forName:NSArgumentDomain];
        }
        NSApplication *app = [NSApplication sharedApplication];
        BCThemeInstall();   // apariencia oscura y tema de DJ Caster en todas las ventanas y menús
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        MRAppDelegate *d = [MRAppDelegate new];
        app.delegate = d;
        [app run];
    }
    return 0;
}
