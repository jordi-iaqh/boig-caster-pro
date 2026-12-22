#import "LoadPlan.h"
#import "Portrait.h"
#import "SystemStats.h"
#import "BCLanguage.h"
#import <sys/sysctl.h>
#import <IOKit/IOKitLib.h>

static NSString *product(void) {
    static NSString *name;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        io_registry_entry_t node=IORegistryEntryFromPath(kIOMainPortDefault,"IODeviceTree:/product");
        if (node) {
            id value=CFBridgingRelease(IORegistryEntryCreateCFProperty(node,CFSTR("product-name"),kCFAllocatorDefault,0));
            IOObjectRelease(node);
            if ([value isKindOfClass:NSData.class])
                value=[[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
            if ([value isKindOfClass:NSString.class])
                name=[[value componentsSeparatedByString:@" ("] firstObject];
        }
        if (!name.length) name=@"Mac";
    });
    return name;
}
static NSString *chip(void) {
    char buffer[256]={0};size_t size=sizeof buffer;
    return sysctlbyname("machdep.cpu.brand_string",buffer,&size,NULL,0)==0 ? @(buffer) : @"";
}
// Relative pixel throughput at 1080p30. Policy thresholds trigger a rehearsal,
// never certify a device or modify running outputs.
typedef struct {
    BOOL air, proChip, hardware, cpuReady, pressure, softwareBusy;
    int memory, cores, uhd, vertical, videos, streams;
    double units, cpu, fps;
} BCLoad;
@implementation BCLoadPlan
+ (NSString *)machine { return [NSString stringWithFormat:@"%@ · %@",product(),chip()]; }
- (instancetype)initWithLoad:(BCLoad)l {
    if (!(self=[super init])) return nil;
    BOOL limited=l.air || l.memory<16 || l.cores<8 || !l.proChip;
    BOOL lowMargin=l.pressure || l.cpu>=70;
    BOOL heavy=l.units>=(limited?5.0:12.0) || l.uhd>=(limited?2:3);
    BOOL canOffload=!limited && l.cpuReady && l.cpu<55 && !l.pressure && !l.softwareBusy;
    _risk=lowMargin || heavy || !l.hardware;
    _recommended=(!l.hardware || (heavy && canOffload))?@"x264":@"Apple VT";
    if (lowMargin)
        _advice=BCTr(@"Poco margen de CPU, memoria o temperatura. Reduce las salidas antes de empezar.");
    else if (!l.hardware)
        _advice=BCTr(@"H.264 por hardware no disponible. Prueba x264 con una sola salida.");
    else if (heavy && canOffload)
        _advice=BCTr(@"Reduce las grabaciones simultáneas. x264 puede proteger el directo, pero las ISO aún pueden sufrir retrasos.");
    else if (heavy)
        _advice=BCTr(@"Carga alta. Reduce las salidas o ensaya a 1080p30 antes del directo.");
    else if (l.air)
        _advice=BCTr(@"En un MacBook Air, ensaya con la duración prevista y vigila la temperatura.");
    else
        _advice=BCTr(@"Ensaya con todas las fuentes antes del directo. La capacidad real depende de la carga.");
    return self;
}
+ (instancetype)forEngine:(MREngine *)e target:(BCLoadTarget)target stream:(NSDictionary *)settings {
    BCSystemStats *st=BCSystemStats.shared;
    [st sampleIfNeeded];
    NSProcessInfo *pi=NSProcessInfo.processInfo;
    NSString *soc=chip();
    video_t *v=e.programCanvas?obs_canvas_get_video(e.programCanvas):NULL;
    int height=v?video_output_get_height(v):1080;
    BCLoad l={0};
    l.fps=v?video_output_get_frame_rate(v):30;
    l.air=[product() containsString:@"MacBook Air"];
    l.proChip=[soc containsString:@" Pro"] || [soc containsString:@" Max"] || [soc containsString:@" Ultra"];
    l.hardware=e.hardwareAVC;
    l.memory=(int)(pi.physicalMemory>>30); l.cores=(int)pi.activeProcessorCount;
    l.cpu=st.cpuSystem; l.cpuReady=st.ramTotalGB>0 && l.cpu>0;
    l.pressure=st.memoryPressure || pi.thermalState>=NSProcessInfoThermalStateFair ||
        (st.ramTotalGB>0 && st.ramTotalGB-st.ramUsedGB<1.5) || st.gpuPercent>=90;
    BOOL multi=e.multicorderActive || target==BCLoadMulti || (target==BCLoadPreview && e.multicorderInputs.count);
    BOOL regular=(e.recording && !e.multiOwnsProgram) || target==BCLoadRecording;
    BOOL pgm=regular || e.multiOwnsProgram || (multi && ![MREngine.generalSettings[@"pgmFormat"] isEqual:@"Desactivado"]);
    if (pgm) {
        int h=regular?MAX(height,[e.recordSettings[@"resolution"] intValue]):height;
        l.videos++;l.uhd+=h>=2160;l.units+=pow(h/1080.,2);
    }
    if (multi) for (MRInput *i in e.inputs) {
        if (![e.multicorderInputs containsObject:@(i.number)] || [i.isoFormat hasPrefix:@"WAV"]) continue;
        NSString *mode=BCVerticalInput(i)?BCIsoOptions(i.isoOptions)[@"mode"]:@"wide";
        if (![mode isEqual:@"portrait"]) {
            l.videos++;l.uhd+=height>=2160;l.units+=pow(height/1080.,2);
        }
        if (![mode isEqual:@"wide"]) {l.vertical++;l.videos++;l.units++;}
    }
    for (MRStreamOutput *o in e.streams) if (o.busy) {
        l.streams++; l.units+=pow(o.activeHeight/1080.,2);
        l.softwareBusy|=[o.activeEncoder isEqual:@"x264"];
    }
    if (settings) {l.streams++;l.units+=pow(([settings[@"height"] intValue]?:1080)/1080.,2);}
    l.units*=l.fps/30.;
    BCLoadPlan *p=[[self alloc] initWithLoad:l];
    NSString *counts=[NSString stringWithFormat:BCTr(@"Vídeos REC/ISO %d · 4K %d · Verticales %d · Emisiones %d · %.2f fps"),l.videos,l.uhd,l.vertical,l.streams,l.fps];
    NSString *title=[NSString stringWithFormat:BCTr(@"%@ · %d GB · %d núcleos"),self.machine,l.memory,l.cores];
    NSString *rec=settings?[NSString stringWithFormat:BCTr(@"Emisión recomendada · %@"),p.recommended]:@"";
    p->_detail=[NSString stringWithFormat:@"%@\n%@\n%@%@%@",title,counts,p.advice,rec.length?@"\n":@"",rec];
    return p;
}
- (NSDictionary *)resolve:(NSDictionary *)settings {
    if (![settings[@"encoder"] isEqual:@"auto"]) return settings;
    NSMutableDictionary *result=settings.mutableCopy;
    result[@"encoder"]=self.recommended;
    return result.copy;
}
#ifdef BC_STRESS_TEST
+ (BOOL)selfTest {
    BCLoad l={.proChip=YES,.hardware=YES,.cpuReady=YES,.cores=14,.memory=24,.units=14,.cpu=30};
    NSDictionary *prefs=@{@"encoder":@"auto",@"bitrate":@6000};
    BCLoadPlan *p=[[self alloc] initWithLoad:l];
    if (!p.risk || ![[p resolve:prefs][@"encoder"] isEqual:@"x264"] || ![prefs[@"encoder"] isEqual:@"auto"])return NO;
    NSDictionary *manual=@{@"encoder":@"Apple VT"};
    if ([p resolve:manual]!=manual)return NO;
    for (int i=0;i<7;i++) {
        BCLoad m=l;
        switch(i){case 0:m.air=YES;break;case 1:m.memory=8;break;case 2:m.pressure=YES;break;
            case 3:m.cpu=80;break;case 4:m.cpuReady=NO;break;case 5:m.softwareBusy=YES;break;case 6:m.proChip=NO;break;}
        BCLoadPlan *q=[[self alloc] initWithLoad:m];
        if (!q.risk || ![q.recommended isEqual:@"Apple VT"])return NO;
    }
    l.units=5;
    if ([[self alloc] initWithLoad:l].risk)return NO;
    l.air=YES;l.proChip=NO;l.memory=16;l.cores=8;
    BCLoadPlan *heavyAir=[[self alloc] initWithLoad:l];
    if(!heavyAir.risk || ![heavyAir.recommended isEqual:@"Apple VT"])return NO;
    l.units=2;
    if([[self alloc] initWithLoad:l].risk)return NO;
    l.pressure=YES;
    BCLoadPlan *pressureAir=[[self alloc] initWithLoad:l];
    if(!pressureAir.risk || [pressureAir resolve:manual]!=manual)return NO;
    fprintf(stderr,"AIR16 %s | %s\n",heavyAir.advice.UTF8String,pressureAir.advice.UTF8String);
    l.pressure=NO;l.units=5;l.memory=8;
    if (![[self alloc] initWithLoad:l].risk)return NO;
    l.units=2;
    BCLoadPlan *air=[[self alloc] initWithLoad:l];
    fprintf(stderr,"POLICY %s | %s\n",air.advice.UTF8String,p.advice.UTF8String);
    return !air.risk && [air.recommended isEqual:@"Apple VT"];
}
#endif
@end
