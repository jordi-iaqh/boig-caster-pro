#import "LoadPlan.h"
#import "VolumeSpace.h"
#import "Portrait.h"
#import "MacCapacity.h"
#import "BCLanguage.h"
#import "RecordingPlan.h"
#import "SystemStats.h"
#import "Theme.h"
#import <AVFoundation/AVFoundation.h>
#import <sys/sysctl.h>
#import <VideoToolbox/VideoToolbox.h>

static double uptime(void){return NSProcessInfo.processInfo.systemUptime;}
static BOOL pressure(void){
    return NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious || BCSystemStats.shared.memoryPressure;
}
// Read and write short synthetic clips only. No OBS channels or capture devices.
@interface BCVideoLane : NSObject
@property AVAssetWriter *writer;
@property AVAssetWriterInput *input;
@property AVAssetWriterInputPixelBufferAdaptor *adaptor;
@property AVAssetReader *reader;
@property AVAssetReaderTrackOutput *track;
@property NSURL *url;
@end
@implementation BCVideoLane
- (void)dealloc {
    if(_reader.status==AVAssetReaderStatusReading)[_reader cancelReading];
    if(_writer.status==AVAssetWriterStatusWriting)[_writer cancelWriting];
}
@end
@implementation BCCapacityProbe
- (BCVideoLane *)lane:(NSURL *)url seed:(NSURL *)seed {
    int width=_height*16/9;
    BCVideoLane *lane=[BCVideoLane new];lane.url=url;
    NSDictionary *format=@{(id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
    if(seed){
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:seed options:nil];
        AVAssetTrack *video=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        if(!video)return nil;
        lane.reader=[AVAssetReader assetReaderWithAsset:asset error:NULL];
        lane.track=[AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:video outputSettings:format];
        lane.track.alwaysCopiesSampleData=NO;
        if(![lane.reader canAddOutput:lane.track])return nil;
        [lane.reader addOutput:lane.track];
        if(![lane.reader startReading])return nil;
    }
    NSDictionary *compression=@{AVVideoAverageBitRateKey:@(_height==2160?24000000:6000000),
        AVVideoExpectedSourceFrameRateKey:@(round(_fps)),AVVideoAllowFrameReorderingKey:@NO};
    NSDictionary *config=@{AVVideoCodecKey:AVVideoCodecTypeH264,AVVideoWidthKey:@(width),AVVideoHeightKey:@(_height),AVVideoCompressionPropertiesKey:compression};
    lane.writer=[AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:NULL];
    lane.input=[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:config];
    lane.input.expectsMediaDataInRealTime=YES;
    lane.adaptor=[AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:lane.input sourcePixelBufferAttributes:format];
    if(![lane.writer canAddInput:lane.input])return nil;
    [lane.writer addInput:lane.input];
    if(![lane.writer startWriting])return nil;
    [lane.writer startSessionAtSourceTime:kCMTimeZero];
    return lane;
}
- (BOOL)append:(BCVideoLane *)lane index:(int)n {
    CMTime pts=CMTimeMakeWithSeconds(n/_fps,60000);
    if(lane.track){
        CMSampleBufferRef sample=[lane.track copyNextSampleBuffer];
        if(!sample)return NO;
        CVPixelBufferRef image=CMSampleBufferGetImageBuffer(sample);
        BOOL ok=image && [lane.adaptor appendPixelBuffer:image withPresentationTime:pts];
        CFRelease(sample);return ok;
    }
    CVPixelBufferRef image=NULL;
    if(!lane.adaptor.pixelBufferPool || CVPixelBufferPoolCreatePixelBuffer(NULL,lane.adaptor.pixelBufferPool,&image)!=kCVReturnSuccess)return NO;
    if(CVPixelBufferLockBaseAddress(image,0)!=kCVReturnSuccess){CVPixelBufferRelease(image);return NO;}
    for(int plane=0;plane<2;plane++){
        uint8_t *p=CVPixelBufferGetBaseAddressOfPlane(image,plane);
        size_t stride=CVPixelBufferGetBytesPerRowOfPlane(image,plane);
        for(size_t y=0;y<CVPixelBufferGetHeightOfPlane(image,plane);y++){
            // Moving edges and gradients with deterministic spatial detail.
            uint8_t *row=p+y*stride;
            if(plane){
                for(size_t x=0;x<stride;x+=2){row[x]=80+((x/32+n)%96);row[x+1]=80+((y/8+n)%96);}
            }else{
                for(size_t x=0;x<stride;x++){
                    unsigned u=(unsigned)x+7*n, v=(unsigned)y+3*n;
                    row[x]=24+((u/2+v/3+((u/48 ^ v/48)&1)*69+((x*y)>>5)%14)%201);
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(image,0);
    BOOL ok=[lane.adaptor appendPixelBuffer:image withPresentationTime:pts];
    CVPixelBufferRelease(image);return ok;
}
- (BOOL)trial:(int)count directory:(NSURL *)dir seed:(NSURL *)seed {
    NSMutableArray<BCVideoLane *> *lanes=[NSMutableArray array];
    for(int n=0;n<count;n++){
        if(self.cancelled || pressure())return NO;
        NSString *name=seed?[NSString stringWithFormat:@"%d-%d.mp4",count,n]:@"signal.mp4";
        BCVideoLane *lane=[self lane:[dir URLByAppendingPathComponent:name] seed:seed];
        if(!lane)return NO;
        [lanes addObject:lane];
    }
    int frames=MAX(24,(int)round(2*_fps));
    double start=uptime(),deadline=start+4;
    int late=0;
    for(int n=0;n<frames;n++) @autoreleasepool {
        if(self.cancelled || pressure() || uptime()>deadline)return NO;
        double due=start+n/_fps;
        if(uptime()<due)[NSThread sleepUntilDate:[NSDate dateWithTimeIntervalSinceNow:MAX(0,due-uptime())]];
        for(BCVideoLane *lane in lanes){
            while(!lane.input.readyForMoreMediaData){
                if(self.cancelled || uptime()>deadline || lane.writer.status!=AVAssetWriterStatusWriting)return NO;
                [NSThread sleepForTimeInterval:.002];
            }
            if(![self append:lane index:n])return NO;
        }
        if(n>=_fps*.35 && uptime()>due+2/_fps)late++;
    }
    dispatch_group_t group=dispatch_group_create();
    for(BCVideoLane *lane in lanes){
        [lane.input markAsFinished];dispatch_group_enter(group);
        [lane.writer finishWritingWithCompletionHandler:^{dispatch_group_leave(group);}];
    }
    if(dispatch_group_wait(group,dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC)))return NO;
    for(BCVideoLane *lane in lanes){
        if(lane.writer.status!=AVAssetWriterStatusCompleted)return NO;
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:lane.url options:nil];
        if(!asset.playable || !(CMTimeGetSeconds(asset.duration)>1.9))return NO;
    }
    return !seed || late<=frames*.03;
}
- (void)runIn:(NSString *)dir height:(int)height fps:(double)fps {
    _height=height;_fps=fps;_passed=0;
    NSURL *root=[[NSURL fileURLWithPath:dir isDirectory:YES] URLByAppendingPathComponent:[@".boig-test-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSFileManager *fm=NSFileManager.defaultManager;
    if(![fm createDirectoryAtURL:root withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL]){_cleaned=YES;return;}
    @try {
        for(int count=0;count<=4;count=count?count*2:1) @autoreleasepool {
            if(self.cancelled || pressure())break;
            if(count)self.progress=[NSString stringWithFormat:BCTr(@"Prueba en curso · %d vídeos y %d grabaciones H.264"),count,count];
            if(![self trial:MAX(1,count) directory:root seed:count?[root URLByAppendingPathComponent:@"signal.mp4"]:nil])break;
            _passed=count;
        }
    } @finally { _cleaned=[fm removeItemAtURL:root error:NULL]; }
}
@end

static NSString *cpuModel(void){
    char model[256]={0};size_t n=sizeof(model);
    return sysctlbyname("machdep.cpu.brand_string",model,&n,NULL,0)==0?@(model):@"Mac";
}
static BOOL active(MREngine *e){
    if(e.recording || e.streaming || e.multicorderActive)return YES;
    for(MRStreamOutput *s in e.streams)if(s.busy)return YES;
    return NO;
}
@implementation BCMacCapacity {
    MREngine *_engine;
    BCCapacityProbe *_probe;
    NSTextField *_machine,*_load,*_sources,*_io,*_state,*_advice,*_report,*_details;
    NSButton *_test;
    BOOL _busy;
    dispatch_group_t _jobs;
    NSString *_result,*_testedPath;
    int _height;
    double _fps;
}
- (NSTextField *)row:(CGFloat)y height:(CGFloat)height bold:(BOOL)bold {
    NSTextField *f=[NSTextField wrappingLabelWithString:@""];
    f.frame=NSMakeRect(18,y,664,height);
    f.font=[NSFont systemFontOfSize:bold?15:13 weight:bold?NSFontWeightSemibold:NSFontWeightRegular];
    f.textColor=bold?BCLitYellow():BCThemeText();
    [self addSubview:f];return f;
}
- (instancetype)initWithEngine:(MREngine *)engine {
    if(!(self=[super initWithFrame:NSMakeRect(20,79,700,430)]))return nil;
    _engine=engine;_jobs=dispatch_group_create();BCThemeStyleCard(self);
    _machine=[self row:388 height:24 bold:YES];_load=[self row:362 height:22 bold:NO];
    _sources=[self row:337 height:23 bold:NO];_io=[self row:297 height:40 bold:NO];
    _state=[self row:267 height:24 bold:YES];_advice=[self row:182 height:82 bold:NO];
    _report=[self row:116 height:60 bold:NO];_details=[self row:52 height:57 bold:NO];
    _details.textColor=BCThemeDim();
    _details.stringValue=BCTr(@"Prueba opcional de 1, 2 y 4 vídeos H.264 con grabación simultánea en la carpeta de REC. Solo usa archivos sintéticos temporales. El USB, las capturadoras, los efectos y el audio requieren un ensayo real.");
    _test=BCThemeKey(BCTr(@"Probar capacidad"),BCLitBlue(),self,@selector(toggleTest));
    _test.frame=NSMakeRect(14,12,260,33);[self addSubview:_test];
    NSString *decode=VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)?@"HW":@"—";
    NSString *encode=engine.hardwareAVC?@"HW":@"—";
    _machine.stringValue=[NSString stringWithFormat:BCTr(@"%@ · %.0f GB RAM · %ld núcleos · H.264 lectura %@ / escritura %@"),BCLoadPlan.machine,NSProcessInfo.processInfo.physicalMemory/1073741824.,(long)NSProcessInfo.processInfo.activeProcessorCount,decode,encode];
    return self;
}
- (void)stop { _probe.cancelled=YES; }
- (void)finish { [self stop];dispatch_group_wait(_jobs,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)); }
- (void)toggleTest {
    if(_running){[self stop];return;}
    if(_busy || active(_engine) || !_height || _fps<=0 || pressure())return;
    NSString *path=_engine.recordDir;
    _running=YES;_passed=0;_cleaned=NO;_testedPath=path;
    BCCapacityProbe *probe=[BCCapacityProbe new];_probe=probe;
    probe.progress=BCTr(@"Preparando señal sintética…");
    _test.title=BCTr(@"Cancelar prueba");
    _report.stringValue=probe.progress;
    int height=_height;double fps=_fps;
    double minGB=[MREngine.generalSettings[@"diskAlert"] doubleValue]+1;
    dispatch_group_async(_jobs,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        double freeGB=[BCFreeBytes(path) doubleValue]/1e9;
        BOOL enough=freeGB>minGB;
        if(enough && !probe.cancelled)[probe runIn:path height:height fps:fps];
        dispatch_async(dispatch_get_main_queue(),^{
            self->_running=NO;self->_cleaned=probe.cleaned || !enough;
            self->_test.title=BCTr(@"Probar capacidad");
            self->_passed=probe.cancelled?0:probe.passed;
            if(probe.cancelled)self->_result=BCTr(@"Prueba cancelada.");
            else if(!enough)self->_result=BCTr(@"Comprueba el destino. Se necesita 1 GB libre además de la reserva.");
            else if(!probe.cleaned)self->_result=BCTr(@"No se pudo eliminar la carpeta temporal de prueba. Revisa el destino.");
            else if(!probe.passed)self->_result=BCTr(@"No se validó una salida. Revisa el disco, cierra otras apps y repite la prueba.");
            else self->_result=[NSString stringWithFormat:BCTr(@"Prueba breve a %dp%.2f · %ld vídeos y %ld grabaciones simultáneas H.264 verificados. Para dejar margen, empieza con %ld. No es un límite de cámaras."),height,fps,(long)probe.passed,(long)probe.passed,(long)MAX(1,probe.passed-1)];
            self->_report.stringValue=self->_result;
            self->_probe=nil;
        });
    });
}
- (void)refreshSpeed:(double)speed lag:(double)lag busy:(BOOL)busy {
    _busy=busy || active(_engine);
    MREngine *e=_engine;
    video_t *v=e.programCanvas?obs_canvas_get_video(e.programCanvas):NULL;
    int h=v?video_output_get_height(v):0;
    double fps=v?video_output_get_frame_rate(v):0;
    if(h!=_height || fps!=_fps || (_testedPath && ![_testedPath isEqual:e.recordDir])){
        [self stop];_result=nil;_passed=0;_testedPath=nil;
    }
    _height=h;_fps=fps;
    if(_busy || pressure())[self stop];
    _test.enabled=_running || (!_busy && h && !pressure());
    _report.stringValue=_running?_probe.progress:(_result ?: (_busy?BCTr(@"Detén las salidas para ejecutar la prueba opcional."):BCTr(@"Aún no hay resultados de la prueba de vídeo.")));
    BCSystemStats *st=BCSystemStats.shared;
    NSString *gpu=st.gpuPercent<0?@"—":[NSString stringWithFormat:@"%.0f%%",st.gpuPercent];
    _load.stringValue=[NSString stringWithFormat:BCTr(@"%dp%.2f   ·   CPU %.0f%%   ·   GPU %@   ·   RAM en uso %.1f GB   ·   Render tardío %.1f%%"),h,fps,st.cpuSystem,gpu,st.ramUsedGB,lag];
    int cams=0,files=0,playing=0,vertical=0,streams=0;
    for(MRInput *i in e.inputs){
        if(i.kind==MRInputKindCamera)cams++;
        if(i.kind==MRInputKindVideoFile){files++;if(i.source && obs_source_media_get_state(i.source)==OBS_MEDIA_STATE_PLAYING)playing++;}
        if([e.multicorderInputs containsObject:@(i.number)] && BCVerticalInput(i) && ![i.isoFormat hasPrefix:@"WAV"] && ![BCIsoOptions(i.isoOptions)[@"mode"] isEqual:@"wide"])vertical++;
    }
    for(MRStreamOutput *o in e.streams)if(o.busy)streams++;
    _sources.stringValue=[NSString stringWithFormat:BCTr(@"Cámaras %d   ·   Vídeos en reproducción %d de %d   ·   Verticales previstas %d   ·   Emisiones %d"),cams,playing,files,vertical,streams];
    NSDictionary *plan=BCStoragePlan(e);
    double rec=[plan[@"rec"] doubleValue],iso=[plan[@"iso"] doubleValue],pgm=[plan[@"pgm"] doubleValue];
    double demand=iso?iso+pgm:rec,mb=demand/3.6;
    int count=iso?[plan[@"files"] intValue]+(pgm>0):1;
    NSString *drive=speed>0?[NSString stringWithFormat:BCTr(@"Disco probado a %.0f MB/s"),speed]:BCTr(@"Velocidad sin medir");
    _io.stringValue=[NSString stringWithFormat:BCTr(@"%@ · %d archivos · ≈ %.2f GB/h (%.2f MB/s)   ·   %@"),iso?@"MultiCorder":@"REC",count,demand,mb,drive];
    double reserve=[MREngine.generalSettings[@"diskAlert"] doubleValue];
    BOOL disk=st.diskFreeGB>=0 && st.diskFreeGB<=reserve;
    BOOL bad=disk || speed<0 || (speed>0 && mb>=speed) || st.thermal>=2 || e.recordFailed || e.recordDrops>0 || lag>=3 || [plan[@"invalid"] boolValue];
    BOOL limited=_passed>0 && (playing>_passed || vertical>_passed);
    BCLoadPlan *planLoad=[BCLoadPlan forEngine:e target:BCLoadPreview stream:nil];
    BOOL warn=planLoad.risk || limited || st.cpuSystem>=80 || st.gpuPercent>=85 || st.memoryPressure || lag>=1 || (speed>0 && mb*2>=speed) || st.diskFreeGB<0 || (st.diskFreeGB-reserve<demand);
    _state.stringValue=bad?BCTr(@"Riesgo de interrupción"):warn?BCTr(@"Precaución · poco margen"):BCTr(@"Carga actual estable");
    _state.textColor=bad?BCLitRed():warn?BCLitAmber():BCLitGreen();
    NSMutableArray *tips=[NSMutableArray array];
    if([plan[@"invalid"] boolValue])[tips addObject:BCTr(@"Revisa las entradas que faltan en MultiCorder.")];
    if(disk || speed<0 || e.recordFailed || st.diskFreeGB<0)[tips addObject:BCTr(@"Comprueba el destino y libera espacio antes de grabar.")];
    if(st.thermal>=2 || st.memoryPressure || st.cpuSystem>=80 || st.gpuPercent>=85)[tips addObject:BCTr(@"Cierra otras apps, pausa clips y evita añadir cámaras hasta recuperar margen.")];
    if(lag>=1 || e.recordDrops || (speed>0 && mb*2>=speed))[tips addObject:BCTr(@"Reduce las ISO simultáneas y prueba a 1080p30 o menos en un disco rápido.")];
    if(st.diskFreeGB>=0 && (st.diskFreeGB-reserve<demand || rec>20))[tips addObject:BCTr(@"Para ahorrar disco usa H.264 en MP4 y revisa los WAV y la copia de Programa.")];
    if(limited)[tips addObject:BCTr(@"Hay más vídeos o salidas verticales que en la prueba. Haz un ensayo antes de emitir.")];
    if(planLoad.risk || !tips.count)[tips addObject:planLoad.advice];
    if(!tips.count)[tips addObject:BCTr(@"Mantén la configuración y prueba cada cámara adicional por separado. Ensaya con las salidas previstas antes del directo.")];
    _advice.stringValue=[[tips subarrayWithRange:NSMakeRange(0,MIN(tips.count,2))] componentsJoinedByString:@" "];_advice.toolTip=[tips componentsJoinedByString:@" "];
}
@end
