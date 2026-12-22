#import "Podcast.h"
#import "Engine.h"
#import "BCLanguage.h"
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
static BOOL injected;
static float testLevels[4];
#endif

// -1 = hold, 0…3 = speaker, 4 = generalShot. Times use the switcher's monotonic clock.
typedef struct {
    int candidate;
    double since,lastCut,lastPoll;
} BCVoiceSwitch;
static int chooseShot(BCVoiceSwitch *s,const float levels[4],double now,float gate,double wait,double hold,double silence,BOOL generalShot,BOOL fresh){
    int best=-1;float top=-INFINITY,second=-INFINITY;
    for(int i=0;i<4;i++){
        float db=levels[i];
        if(!isfinite(db)||db<gate)continue;
        if(db>top){second=top;top=db;best=i;}else second=fmaxf(second,db);
    }
    BOOL quiet=best<0;
    if(quiet || top-second<6)best=(generalShot && fresh)?4:-1;
    // A long gap in UI samples must never count as sustained speech.
    int candidate=quiet && best==4?5:best;
    if(s->candidate!=candidate || now-s->lastPoll>.65 || now<s->lastPoll){
        s->candidate=candidate;s->since=now;
    }
    s->lastPoll=now;
    if(best<0 || now-s->lastCut<hold || now-s->since<(quiet?silence:best==4?MAX(.8,wait):wait))return -1;
    return best;
}
@interface BCPodcast () <NSWindowDelegate> {
    NSPanel *panel;
    NSPopUpButton *mic[4],*shot[4],*generalShot,*gate,*delay,*hold,*silence;
    NSTextField *level[4],*status;
    NSButton *trial,*start,*stop,*reload;
    NSMapTable *refs;
    BOOL running,onAir;
    BCVoiceSwitch state;
    NSUInteger generation;
    __weak MRInput *expected;
    int shown;
    double next;
}
@end
static BCPodcast *pod;
@implementation BCPodcast
+ (void)show {
    if(!pod){pod=[BCPodcast new];[pod build];}
    if(!pod->running)[pod reload:nil];
    [pod->panel makeKeyAndOrderFront:nil];
}
+ (BOOL)automatic {return pod && pod->onAir;}
+ (void)tick:(double)now {if(pod && pod->running && now>=pod->next)[pod sample:now];}
- (NSTextField *)label:(NSString *)text x:(int)x y:(int)y width:(int)width {
    NSTextField *f=[NSTextField labelWithString:text];f.frame=NSMakeRect(x,y,width,22);
    f.lineBreakMode=NSLineBreakByTruncatingTail;[panel.contentView addSubview:f];return f;
}
- (NSPopUpButton *)menu:(NSString *)name x:(int)x y:(int)y width:(int)width {
    NSPopUpButton *b=[[NSPopUpButton alloc]initWithFrame:NSMakeRect(x,y,width,30) pullsDown:NO];
    [b setAccessibilityLabel:name];[panel.contentView addSubview:b];return b;
}
- (NSPopUpButton *)timing:(NSString *)title x:(int)x options:(NSArray *)values initial:(int)n unit:(NSString *)unit {
    [self label:title x:x y:196 width:172];
    NSPopUpButton *b=[self menu:title x:x y:163 width:170];
    for(NSNumber *v in values){
        [b addItemWithTitle:[NSString stringWithFormat:@"%@ %@",v,unit]];
        b.lastItem.representedObject=v;
    }
    [b selectItemAtIndex:n];return b;
}
- (NSButton *)button:(NSString *)name action:(SEL)action x:(int)x width:(int)w {
    NSButton *b=[NSButton buttonWithTitle:name target:self action:action];
    b.frame=NSMakeRect(x,18,w,36);[panel.contentView addSubview:b];return b;
}
- (void)build {
    refs=[NSMapTable strongToWeakObjectsMapTable];
    panel=[[NSPanel alloc]initWithContentRect:NSMakeRect(0,0,752,500) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    panel.title=BCTr(@"Podcast automático");panel.delegate=self;panel.releasedWhenClosed=NO;
    panel.hidesOnDeactivate=NO;panel.floatingPanel=YES;
    panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];[panel center];
    [self label:BCTr(@"Asigna un micrófono independiente y un plano a cada participante.") x:22 y:460 width:705].font=[NSFont boldSystemFontOfSize:15];
    [self label:BCTr(@"Micrófono") x:54 y:425 width:270];
    [self label:BCTr(@"Nivel") x:346 y:425 width:86];
    [self label:BCTr(@"Cámara o composición") x:436 y:425 width:286];
    for(int i=0;i<4;i++){
        int y=387-38*i;
        [self label:@(i+1).stringValue x:22 y:y+3 width:25];
        mic[i]=[self menu:[NSString stringWithFormat:BCTr(@"Micrófono %d"),i+1] x:48 y:y width:287];
        level[i]=[self label:@"—" x:345 y:y+3 width:86];
        shot[i]=[self menu:[NSString stringWithFormat:BCTr(@"Plano %d"),i+1] x:430 y:y width:300];
    }
    [self label:BCTr(@"Plano general para pausas y voces simultáneas") x:22 y:236 width:401];
    generalShot=[self menu:BCTr(@"Plano general") x:430 y:233 width:300];
    gate=[self timing:BCTr(@"Umbral de voz") x:19 options:@[@(-48),@(-42),@(-36),@(-30),@(-24),@(-18)] initial:2 unit:@"dBFS"];
    delay=[self timing:BCTr(@"Confirmar voz") x:199 options:@[@0.25,@0.5,@0.8,@1.2] initial:1 unit:@"s"];
    hold=[self timing:BCTr(@"Plano mínimo") x:379 options:@[@1,@2,@3,@5,@8] initial:1 unit:@"s"];
    silence=[self timing:BCTr(@"Pausa para general") x:559 options:@[@1,@2,@3,@5,@8] initial:2 unit:@"s"];
    [self label:BCTr(@"Ensayar solo sugiere planos. En automático, un corte manual o cerrar este panel detiene los cambios.") x:22 y:126 width:710];
    status=[self label:BCTr(@"Desactivado") x:22 y:66 width:708];
    status.frame=NSMakeRect(22,66,708,48);status.maximumNumberOfLines=2;status.lineBreakMode=NSLineBreakByWordWrapping;
    reload=[self button:BCTr(@"Actualizar entradas") action:@selector(reload:) x:15 width:185];
    trial=[self button:BCTr(@"Ensayar") action:@selector(arm:) x:205 width:130];
    start=[self button:BCTr(@"Activar en Programa") action:@selector(arm:) x:340 width:235];
    stop=[self button:BCTr(@"Detener") action:@selector(disarm:) x:580 width:155];
    [self disarm:nil];
}
- (MRInput *)value:(NSPopUpButton *)m {
    return m.selectedItem.representedObject?[refs objectForKey:m.selectedItem.representedObject]:nil;
}
- (void)reload:(id)sender {
    if(running)return;
    for(int i=0;i<9;i++){
        BOOL audio=i<4;
        NSPopUpButton *m=audio?mic[i]:i==8?generalShot:shot[i-4];
        MRInput *old=[self value:m];
        for(NSMenuItem *item in m.itemArray)if(item.representedObject)[refs removeObjectForKey:item.representedObject];
        [m removeAllItems];[m addItemWithTitle:i==8?BCTr(@"Mantener el plano actual"):BCTr(@"Sin asignar")];
        for(MRInput *v in MREngine.shared.inputs){
            if(audio ? (!v.volmeter || !v.audioSource) : (v.kind==MRInputKindAudio || !v.sceneSource))continue;
            [m addItemWithTitle:[NSString stringWithFormat:@"%02ld · %@",(long)v.number,v.title]];
            NSString *key=NSUUID.UUID.UUIDString;
            [refs setObject:v forKey:key];m.lastItem.representedObject=key;
            if(old==v)[m selectItem:m.lastItem];
        }
    }
}
- (void)controls {
    for(NSControl *c in @[generalShot,gate,delay,hold,silence,reload,trial])c.enabled=!running;
    for(int i=0;i<4;i++)mic[i].enabled=shot[i].enabled=!running;
    start.enabled=!onAir;stop.enabled=running;
}
- (void)disarm:(id)sender {
    running=onAir=NO;expected=nil;[self controls];
    for(int i=0;i<4;i++)level[i].stringValue=@"—";
    status.stringValue=BCTr(@"Desactivado");status.textColor=NSColor.secondaryLabelColor;
}
- (void)windowWillClose:(NSNotification *)n {[self disarm:nil];}
- (BOOL)valid:(MREngine *)e {
    int pairs=0;
    for(int i=0;i<4;i++){
        if(!mic[i].indexOfSelectedItem && !shot[i].indexOfSelectedItem)continue;
        MRInput *m=[self value:mic[i]],*v=[self value:shot[i]];
        if(!m || !v || ![e.inputs containsObject:m] || ![e.inputs containsObject:v] || !m.volmeter || !m.audioSource || !v.sceneSource)return NO;
        for(int j=0;j<i;j++){
            MRInput *other=[self value:mic[j]];
            if(other && other.audioSource==m.audioSource)return NO;
        }
        pairs++;
    }
    MRInput *w=[self value:generalShot];
    return pairs>=2 && (!generalShot.indexOfSelectedItem || (w && [e.inputs containsObject:w] && w.sceneSource));
}
- (void)arm:(id)sender {
    MREngine *e=MREngine.shared;
    [self disarm:nil];
    if(![self valid:e]){
        status.stringValue=BCTr(@"Asigna al menos dos micrófonos distintos con sus planos. Revisa las filas incompletas o actualiza las entradas.");return;
    }
    if(sender==start && (!e.programInput || e.podcastBusy)){
        status.stringValue=BCTr(@"Selecciona Programa y termina la transición o el fundido a negro.");return;
    }
    running=YES;onAir=sender==start;generation=e.takeGeneration;expected=e.programInput;
    state=(BCVoiceSwitch){.candidate=-1};shown=-1;next=0;
    [self controls];status.textColor=onAir?NSColor.systemOrangeColor:NSColor.systemGreenColor;
    status.stringValue=onAir?BCTr(@"Automático activo · esperando voz"):BCTr(@"Ensayo · esperando voz");
}
- (void)sample:(double)now {
    next=now+.075;
    MREngine *e=MREngine.shared;
    if(onAir && (e.takeGeneration!=generation || e.programInput!=expected || e.podcastBusy)){
        [self disarm:nil];status.stringValue=BCTr(@"Automático detenido · control manual");return;
    }
    if(![self valid:e]){
        [self disarm:nil];status.stringValue=BCTr(@"Entrada no disponible. Actualiza las entradas y revisa las asignaciones.");return;
    }
    float levels[4];BOOL fresh=NO;
    for(int i=0;i<4;i++){
        MRInput *m=[self value:mic[i]];
        double age=now-m.peakTime;
        BOOL ok=m && age>=-.05 && age<.5 && ![e isMuted:m] && [e volumeOf:m]>0;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
        if(injected)ok=m && ![e isMuted:m] && [e volumeOf:m]>0;
#endif
        fresh|=ok;
        levels[i]=ok?fmaxf(m.peakL,m.peakR):-INFINITY;
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
        if(injected && ok)levels[i]=testLevels[i];
#endif
        NSString *text=isfinite(levels[i]) && levels[i]>-100?[NSString stringWithFormat:@"%.0f dB",levels[i]]:@"—";
        if(![level[i].stringValue isEqual:text])level[i].stringValue=text;
    }
    int pick=chooseShot(&state,levels,now,[gate.selectedItem.representedObject floatValue],
        [delay.selectedItem.representedObject doubleValue],[hold.selectedItem.representedObject doubleValue],
        [silence.selectedItem.representedObject doubleValue],generalShot.indexOfSelectedItem>0,fresh);
    if(pick<0)return;
    MRInput *target=[self value:pick==4?generalShot:shot[pick]];
    if(!target || !target.source || !obs_source_get_width(target.source) || !obs_source_get_height(target.source)){
        [self disarm:nil];status.stringValue=BCTr(@"Plano sin imagen. Comprueba la fuente antes de volver a activar.");return;
    }
    if(shown==pick)return;
    if(onAir && target!=e.programInput){
        [e cutTo:target];
        if(e.programInput!=target){[self disarm:nil];return;}
        expected=target;generation=e.takeGeneration;
    }
    state.lastCut=now;shown=pick;
    status.stringValue=[NSString stringWithFormat:onAir?BCTr(@"Automático · Programa · %@"):BCTr(@"Ensayo · plano sugerido · %@"),target.title];
}
#include "../tools/PodcastQA.inc"
@end
