#import "RecordingPlan.h"
#import "LoadAlerts.h"
#import "VolumeSpace.h"
#import "MacCapacity.h"
#import "StudioCheck.h"
#import "BCLanguage.h"
#import "Engine.h"
#import "BusOutputs.h"
#import "Recovery.h"
#import "SystemStats.h"
#import "Theme.h"
#import <AVKit/AVKit.h>
#import <Network/Network.h>
#include <fcntl.h>
#include <unistd.h>

// Keep probes off the render and main threads. A unique, unlinked file cannot
// overwrite a recording or leave test data in the customer's session folder.
static double writeProbe(NSString *folder) {
    char path[PATH_MAX];
    if (![[folder stringByAppendingPathComponent:@".bc-check-XXXXXX"] getFileSystemRepresentation:path maxLength:sizeof path]) return -1;
    int fd=mkstemp(path);
    if(fd<0) return -1;
    if(unlink(path)<0){close(fd);return -1;}
    fcntl(fd,F_NOCACHE,1);
    NSMutableData *block=[NSMutableData dataWithLength:1024*1024];
    arc4random_buf(block.mutableBytes,block.length);
    double start=NSProcessInfo.processInfo.systemUptime;
    BOOL ok=YES;
    for(int i=0;i<16;i++) {
        if(write(fd,block.bytes,block.length)!=(ssize_t)block.length){ok=NO;break;}
    }
    if(fsync(fd)!=0)ok=NO;
    if(close(fd)!=0)ok=NO;
    return ok ? 16.777216/MAX(.0001,NSProcessInfo.processInfo.systemUptime-start) : -1;
}

static BOOL outputsBusy(MREngine *e) {
    if(e.recording || e.multicorderActive || e.streaming) return YES;
    for(MRStreamOutput *o in e.streams) if(o.busy)return YES;
    return NO;
}
static NSUInteger selectedBus(MREngine *e) {
    NSUInteger bus=[BCBusOutputs.busNames indexOfObject:e.recordSettings[@"audioBus"] ?: @"Master"];
    return bus==NSNotFound ? 0 : bus;
}
static NSString *level(NSString *name, float db, BOOL muted) {
    if(muted) return [NSString stringWithFormat:BCTr(@"%@ está silenciado. Comprueba el bus."),name];
    if(db < -70) return [NSString stringWithFormat:BCTr(@"%@ sin señal. Habla o reproduce audio y repite."),name];
    return [NSString stringWithFormat:db>=-0.2 ? BCTr(@"%@ · %.1f dBFS · riesgo de saturación") : BCTr(@"%@ · pico de %.1f dBFS"),name,db];
}
enum { Program, Cameras, Microphones, Master, RecordBus, Files, Drive, Performance, Recovery, NetworkRoute, Streaming, Count };
typedef NS_ENUM(NSInteger, BCCheckState) { Neutral, Pass, Warn, Fail };

@implementation BCStudioCheck {
    MREngine *_engine;
    BCRecovery *_recovery;
    NSTextField *_detail[Count], *_dot[Count], *_heading, *_note;
    BCCheckState _states[Count];
    NSButton *_again, *_sample, *_back;
    NSTimer *_timer;
    double _start, _lastRefresh, _stopTime;
    NSUInteger _bus, _epoch;
    uint32_t _frameBaseline, _lagBaseline;
    double _lag;
    NSString *_sampleError;
    float _max[BCBusCount];
    NSMutableDictionary *_microphones;
    nw_path_monitor_t _monitor;
    BOOL _scanning, _driveDone, _finalizing;
    dispatch_group_t _writers;
    NSMutableSet<NSString *> *_pendingDirectories;
    uint32_t _skippedBefore;
    NSString *_dir, *_temp;
    obs_output_t *_out;
    AVPlayerView *_player;
    NSView *_table;
    BCMacCapacity *_capacity;
    NSButton *_capacityButton;
    double _driveSpeed;
}

- (NSTextField *)label:(NSString *)text in:(NSView *)parent rect:(NSRect)r weight:(NSFontWeight)weight size:(CGFloat)size {
    NSTextField *f=[NSTextField labelWithString:text];
    f.frame=r;
    f.font=[NSFont systemFontOfSize:size weight:weight];
    f.lineBreakMode=NSLineBreakByTruncatingTail;
    f.textColor=BCThemeText();
    [parent addSubview:f]; return f;
}
- (instancetype)initWithEngine:(MREngine *)engine recovery:(BCRecovery *)recovery {
    NSWindow *w=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,740,592)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    if(!(self=[super initWithWindow:w]))return nil;
    _engine=engine; _recovery=recovery; _writers=dispatch_group_create(); _pendingDirectories=[NSMutableSet set];
    w.delegate=self; w.releasedWhenClosed=NO;
    w.title=BCTr(@"Comprobar mi estudio"); w.backgroundColor=BCThemeBg();
    w.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; BCThemeSkipWindow(w);
    NSView *v=w.contentView;
    v.wantsLayer=YES; v.layer.backgroundColor=BCThemeBg().CGColor;
    _heading=[self label:@"" in:v rect:NSMakeRect(22,550,693,28) weight:NSFontWeightBold size:20];
    _note=[self label:@"" in:v rect:NSMakeRect(23,523,698,21) weight:NSFontWeightRegular size:13];
    _note.textColor=BCThemeDim();
    _table=[[NSView alloc] initWithFrame:NSMakeRect(20,79,700,430)];
    [v addSubview:_table]; BCThemeStyleCard(_table);
    NSArray *names=@[BCTr(@"Programa"),BCTr(@"Cámaras"),BCTr(@"Micrófonos"),@"Master",
        BCTr(@"Audio de REC"),BCTr(@"Medios e ISO"),BCTr(@"Disco de REC"),
        BCTr(@"Rendimiento"),BCTr(@"Autoguardado"),BCTr(@"Red"),BCTr(@"Emisión")];
    for(int i=0;i<Count;i++){
        CGFloat y=394-i*38;
        _dot[i]=[self label:@"–" in:_table rect:NSMakeRect(16,y,22,22) weight:NSFontWeightBold size:15];
        [self label:names[i] in:_table rect:NSMakeRect(43,y,131,21) weight:NSFontWeightSemibold size:13];
        _detail[i]=[self label:@"" in:_table rect:NSMakeRect(177,y,510,21) weight:NSFontWeightRegular size:13];
    }
    _again=BCThemeKey(BCTr(@"Volver a comprobar"), BCLitYellow(),self,@selector(scan));
    _again.frame=NSMakeRect(524,23,198,34); [v addSubview:_again];
    _sample=BCThemeKey(BCTr(@"Grabar ensayo de 5 s"), BCLitBlue(),self,@selector(rehearse));
    _sample.frame=NSMakeRect(15,23,208,34); [v addSubview:_sample];
    _capacity=[[BCMacCapacity alloc] initWithEngine:engine]; _capacity.hidden=YES;[v addSubview:_capacity];
    _capacityButton=BCThemeKey(BCTr(@"Capacidad de mi Mac"),BCLitGreen(),self,@selector(toggleCapacity));
    _capacityButton.frame=NSMakeRect(241,23,260,34);[v addSubview:_capacityButton];
    _back=BCThemeKey(BCTr(@"Borrar ensayo y volver"), BCLitAmber(),self,@selector(clearSample));
    _back.frame=NSMakeRect(15,23,226,34); _back.hidden=YES; [v addSubview:_back];
    _player=[[AVPlayerView alloc] initWithFrame:_table.frame]; _player.hidden=YES; [v addSubview:_player];
    [w center]; return self;
}
- (void)row:(int)i state:(BCCheckState)s text:(NSString *)text {
    _states[i]=s;
    _dot[i].stringValue=(@[@"–",@"✓",@"!",@"×"])[s];
    _dot[i].textColor=(@[BCThemeDim(),NSColor.systemGreenColor,NSColor.systemOrangeColor,NSColor.systemRedColor])[s];
    _detail[i].stringValue=text; _detail[i].toolTip=text;
    _detail[i].textColor=s==Neutral ? BCThemeDim() : BCThemeText();
}
+ (NSString *)sourceWarning:(MREngine *)e {
    // Read metering and source dimensions only. No device opens, prompts or file writes.
    if(!e.started)return nil;
    if(e.missingAudioDevice)return BCTr(@"CoreAudio no encuentra un dispositivo. Comprueba la conexión.");
    if(!e.programInput && e.inputs.count) return BCTr(@"Selecciona una fuente de vídeo en Programa.");
    if(e.ftbActive)return BCTr(@"Fundido a negro activo.");
    for(MRInput *i in e.inputs) {
        if(i.kind==MRInputKindCamera && (!i.source || !obs_source_get_width(i.source) || !obs_source_get_height(i.source)))
            return [NSString stringWithFormat:BCTr(@"Revisa la conexión o la imagen de %@."),i.title];
        if((i.kind==MRInputKindCamera || i.kind==MRInputKindAudio) && i.peakTime>0 &&
            NSProcessInfo.processInfo.systemUptime-i.peakTime<.5 && fmaxf(i.inputPeakL,i.inputPeakR)>=-.2f)
            return [NSString stringWithFormat:@"%@ · %@",i.title,BCTr(@"posible saturación")];
    }
    if(e.multicorderInputs.count && ![e.multicorderInputs isSubsetOfSet:[NSSet setWithArray:[e.inputs valueForKey:@"number"]]])
        return BCTr(@"Faltan entradas de MultiCorder. Revisa la selección antes de grabar.");
    if(e.inputs.count){
        NSUInteger bus=selectedBus(e);
        if([e isBusMuted:bus])return level(BCBusOutputs.busNames[bus],-96,YES);
    }
    return nil;
}
- (void)showCheck {
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
    if(![NSProcessInfo.processInfo.arguments containsObject:@"--qa-studio"])
#endif
    [self.window makeKeyAndOrderFront:nil];
    if(!_timer){
        _scanning=NO;
        __weak typeof(self) weak=self;
        _timer=[NSTimer timerWithTimeInterval:.05 repeats:YES block:^(NSTimer *t){ [weak tick]; }];
        [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
        _monitor=nw_path_monitor_create();
        nw_path_monitor_set_queue(_monitor,dispatch_get_main_queue());
        nw_path_monitor_set_update_handler(_monitor,^(nw_path_t path){
            BOOL ok=nw_path_get_status(path)==nw_path_status_satisfied;
            [weak row:NetworkRoute state:ok?Pass:Warn text:ok?BCTr(@"Hay ruta de red. No se ha probado el destino."):BCTr(@"Sin ruta de red. La grabación local sigue disponible.")];
        });
        nw_path_monitor_start(_monitor);
    }
    if(!_out && !_player.player) [self scan];
}
- (void)toggleCapacity {
    if(_player.player || _out || _finalizing || _scanning)return;
    BOOL opening=_capacity.hidden;
    _capacity.hidden=!opening;_table.hidden=_sample.hidden=opening;
    _capacityButton.title=opening?BCTr(@"Volver al estudio"):BCTr(@"Capacidad de mi Mac");
    if(!opening)[_capacity stop];
    _lastRefresh=0;[self tick];
}
- (void)scan {
    if(_out || _finalizing || _player.player || _scanning)return;
    if(_capacity.running)return;
    _driveSpeed=0;_capacityButton.enabled=NO;
    _sampleError=nil;
    _frameBaseline=obs_get_total_frames(); _lagBaseline=obs_get_lagged_frames(); _lag=0;
    _bus=selectedBus(_engine); _microphones=[NSMutableDictionary dictionary];
    for(int j=0;j<BCBusCount;j++) _max[j]=-96;
    _scanning=YES; _start=NSProcessInfo.processInfo.systemUptime; _lastRefresh=0;
    _again.enabled=_sample.enabled=NO; _driveDone=NO;
    _heading.stringValue=BCTr(@"Comprobando el estudio…");
    _note.stringValue=BCTr(@"Habla tres segundos o reproduce audio. Esta comprobación no inicia ninguna salida.");
    for(int i=0;i<Count;i++) if(i!=NetworkRoute) [self row:i state:Neutral text:BCTr(@"Comprobando…")];
    [self checkSources];
    MREngine *e=_engine;
    NSString *dir=e.recordDir; _dir=dir;
    NSUInteger epoch=++_epoch;
    BOOL idle=!outputsBusy(e);
    NSInteger minimum=MAX(1,[MREngine.generalSettings[@"diskAlert"] integerValue]);
    __weak typeof(self) weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSFileManager *fm=NSFileManager.defaultManager; BOOL folder=NO;
        BOOL writable=[fm fileExistsAtPath:dir isDirectory:&folder] && folder && [fm isWritableFileAtPath:dir];
        NSNumber *free=BCFreeBytes(dir);
        double gb=free.doubleValue/1e9;
        double speed=writable && idle && gb>minimum ? writeProbe(dir) : 0;
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) strong=weak;
            if(!strong || strong->_epoch!=epoch)return;
            strong->_driveDone=YES;strong->_driveSpeed=speed;
            if(speed!=0) BCRememberDriveProbe(dir,speed);
            if(!writable || speed<0) [strong row:Drive state:Fail text:BCTr(@"No se puede escribir en la carpeta de grabación.")];
            else if(!free) [strong row:Drive state:Warn text:BCTr(@"No se pudo medir el espacio libre.")];
            else if(gb<=minimum) [strong row:Drive state:Fail text:[NSString stringWithFormat:BCTr(@"Solo %.1f GB libres. Libera espacio antes de grabar."),gb]];
            else [strong row:Drive state:gb<20?Warn:Pass text:[NSString stringWithFormat:speed>0 ? BCTr(@"%.1f GB libres · %.0f MB/s en una prueba breve") : BCTr(@"%.1f GB libres · prueba omitida con salidas activas"),gb,speed]];
        });
    });
}
- (void)checkSources {
    MREngine *e=_engine;
    NSMutableArray *bad=[NSMutableArray array], *missing=[NSMutableArray array];
    NSArray *devices=nil;
    int count=0;
    for(MRInput *input in e.inputs){
        if(input.kind==MRInputKindCamera){
            count++;
            if(!devices)devices=[[e availableDevicesForKind:MRInputKindCamera] valueForKey:@"id"];
            NSString *uid=input.settingsSnapshot[@"device"];
            if((uid.length && ![devices containsObject:uid]) || !input.source ||
               !obs_source_get_width(input.source) || !obs_source_get_height(input.source)) [bad addObject:input.title];
        } else if(input.kind==MRInputKindVideoFile || input.kind==MRInputKindImage){
            NSDictionary *s=input.settingsSnapshot;
            NSString *path=input.kind==MRInputKindImage ? s[@"file"] : s[@"local_file"];
            if(path.length && ![NSFileManager.defaultManager isReadableFileAtPath:path]) [missing addObject:input.title];
        }
    }
    if(bad.count) [self row:Cameras state:Warn text:[NSString stringWithFormat:BCTr(@"Revisa la conexión o la imagen de %@."),[bad componentsJoinedByString:@", "]]];
    else [self row:Cameras state:count?Pass:Neutral text:count ? [NSString stringWithFormat:BCTr(@"Detectadas con tamaño de vídeo válido · %d"),count] : BCTr(@"Sin cámaras en esta sesión.")];
    BOOL stale=![e.multicorderInputs isSubsetOfSet:[NSSet setWithArray:[e.inputs valueForKey:@"number"]]];
    if(stale) [missing addObject:@"MultiCorder"];
    [self row:Files state:missing.count?Fail:Pass text:missing.count ? [NSString stringWithFormat:BCTr(@"Revisa los archivos o las entradas de %@."),[missing componentsJoinedByString:@", "]] : BCTr(@"Archivos y entradas de MultiCorder disponibles.")];
}
- (void)audioResults {
    MREngine *e=_engine;
    NSMutableArray *notReady=[NSMutableArray array];
    NSArray *available=nil;
    int count=0;
    for(MRInput *i in e.inputs){
        if(i.kind!=MRInputKindAudio && i.kind!=MRInputKindCamera) continue;
        NSDictionary *settings=i.settingsSnapshot;
        NSString *uid=settings[i.kind==MRInputKindAudio ? @"device_id" : @"mesaAudioDevice"];
        if(i.kind==MRInputKindCamera && !uid.length && ![settings[@"enable_audio"] boolValue]) continue;
        count++;
        if(uid.length && !available) available=[[e availableDevicesForKind:MRInputKindAudio] valueForKey:@"id"];
        NSNumber *db=_microphones[@(i.number)];
        NSString *why=nil;
        if(uid.length && ![uid isEqual:@"default"] && ![available containsObject:uid]) why=BCTr(@"sin dispositivo");
        else if([e isMuted:i]) why=BCTr(@"silenciado");
        else if(!db || db.floatValue < -70) why=BCTr(@"sin señal");
        else if(db.floatValue>=-0.2) why=BCTr(@"posible saturación");
        else if(![i onBus:_bus]) why=BCTr(@"fuera del bus de REC");
        if(why) [notReady addObject:[NSString stringWithFormat:@"%@ (%@)",i.title,why]];
    }
    if(e.missingAudioDevice && !notReady.count)
        [notReady addObject:BCTr(@"CoreAudio no encuentra un dispositivo. Comprueba la conexión.")];
    [self row:Microphones state:notReady.count?Warn:count?Pass:Neutral text:notReady.count ? [notReady componentsJoinedByString:@" · "] :
        count ? BCTr(@"Hay señal en las entradas de audio configuradas.") : BCTr(@"Sin entradas de micrófono configuradas.")];
    for(int j=0;j<2;j++){
        NSUInteger bus=j?_bus:0;
        BOOL muted=[e isBusMuted:bus];
        [self row:j?RecordBus:Master state:muted || _max[bus]<-70 || _max[bus]>=-0.2?Warn:Pass text:level(BCBusOutputs.busNames[bus],_max[bus],muted)];
    }
}
- (void)readStatus {
    MREngine *e=_engine;
    BOOL video=e.programInput && e.programInput.kind!=MRInputKindAudio;
    [self row:Program state:(!video || e.ftbActive)?Warn:Pass text:e.ftbActive?BCTr(@"Fundido a negro activo."):!video?BCTr(@"Selecciona una fuente de vídeo en Programa."):e.programInput.title];
    BCSystemStats *st=BCSystemStats.shared;
    st.volumePath=e.recordDir; [st sampleIfNeeded];
    uint32_t frames=obs_get_total_frames(), late=obs_get_lagged_frames();
    if(frames-_frameBaseline>=30) {
        _lag=100.0*(late-_lagBaseline)/(frames-_frameBaseline);
        _frameBaseline=frames; _lagBaseline=late;
    }
    BOOL slow=obs_get_frame_interval_ns() && obs_get_average_frame_time_ns()>obs_get_frame_interval_ns();
    BCLoadAlerts *alerts=BCLoadAlerts.shared;
    NSString *metrics=[NSString stringWithFormat:BCTr(@"CPU %.0f %% · render tarde %.1f %% · REC perdidos %ld · %@"),st.cpuSystem,_lag,(long)e.recordDrops,st.thermal>=2 ? BCTr(@"temperatura alta") : st.memoryPressure?BCTr(@"memoria limitada"):st.gpuPercent>=0 ? [NSString stringWithFormat:@"GPU %.0f %%",st.gpuPercent] : BCTr(@"temperatura normal")];
    [self row:Performance state:alerts.critical?Fail:(alerts.first || st.warning || slow || _lag>1 || e.recordDrops)?Warn:Pass text:alerts.first?:metrics];
    if(alerts.details)_detail[Performance].toolTip=[NSString stringWithFormat:@"%@\n%@",alerts.details,metrics];
    [self row:Recovery state:_recovery.failed?Fail:[_recovery.status isEqual:BCTr(@"Pendiente del primer autoguardado")]?Neutral:Pass text:_recovery.status ?: @"–"];
    int active=0, dropped=0; BOOL failed=NO, standby=NO, invalid=NO;
    for(MRStreamOutput *o in e.streams){
        if(o.phase==MRLive){active++;dropped+=(int)o.dropped;}
        if(o.phase==MRFailed)failed=YES;
        if(o.busy && o.phase!=MRLive)standby=YES;
        if(![MRStreamOutput validAdvanced:o.settings])invalid=YES;
    }
    [self row:Streaming state:failed || invalid ? Fail : standby || dropped ? Warn : active ? Pass:Neutral
       text:failed || invalid ? BCTr(@"Revisa la salida con error en STREAM.") : standby ? BCTr(@"Hay una salida cambiando de estado.") :
       active ? [NSString stringWithFormat:BCTr(@"En directo · %d salidas · %d fotogramas perdidos"),active,dropped] : BCTr(@"Inactiva. La comprobación no inicia emisiones.")];
    if(e.recordFailed) [self row:Drive state:Fail text:BCTr(@"Ha fallado una grabación. Revisa los archivos y el disco.")];
}
- (void)tick {
    double now=NSProcessInfo.processInfo.systemUptime;
    if(_capacity.running && outputsBusy(_engine))[_capacity stop];
    if(_finalizing)return;
    if(_out){
        BOOL discard=outputsBusy(_engine) || !obs_output_active(_out);
        if(discard || now>=_stopTime) [self finalizeSample:discard];
        return;
    }
    if(_player.player){
        if(outputsBusy(_engine)){[_player.player pause];[self clearSample];}
        return;
    }
    if(_scanning) {
        for(int j=0;j<BCBusCount;j++)
            _max[j]=fmaxf(_max[j],fmaxf([_engine busPeak:j right:NO],[_engine busPeak:j right:YES]));
        for(MRInput *i in _engine.inputs) if((i.kind==MRInputKindAudio || i.kind==MRInputKindCamera) && i.peakTime>=_start){
            float db=fmaxf(i.inputPeakL,i.inputPeakR);
            if(!_microphones[@(i.number)] || [_microphones[@(i.number)] floatValue]<db) _microphones[@(i.number)]=@(db);
        }
        if(now-_start>=3 && (_driveDone || now-_start>7)){
            if(!_driveDone) [self row:Drive state:Warn text:BCTr(@"El disco tarda en responder.")];
            [self audioResults]; [self checkSources];
            _scanning=NO; _again.enabled=YES; _lastRefresh=0;
        }
    }
    if(now-_lastRefresh<1) return;
    _lastRefresh=now;
    [self readStatus];
    if(_scanning)return;
    if(_bus!=selectedBus(_engine) || ![_dir isEqual:_engine.recordDir]){ [self scan];return; }
    _capacityButton.enabled=YES;_again.enabled=!_capacity.running;
    if(!_capacity.hidden){
        [_capacity refreshSpeed:_driveSpeed lag:_lag busy:outputsBusy(_engine)];
        _heading.stringValue=BCTr(@"Capacidad de mi Mac");
        _note.stringValue=BCTr(@"Recomendaciones para la mesa actual. No se cambian tus ajustes.");
        return;
    }
    int issues=0;
    for(int i=0;i<Count;i++) if(_states[i]>=Warn) issues++;
    _heading.stringValue=issues?[NSString stringWithFormat:BCTr(@"Puntos que conviene revisar · %d"),issues]:BCTr(@"Comprobación sin avisos");
    BOOL busy=outputsBusy(_engine);
    _sample.enabled=!_capacity.running && !busy && _engine.programInput!=nil;
    _note.stringValue=_sampleError ?: (busy ? BCTr(@"Salidas en uso. El ensayo está desactivado.") :
        BCTr(@"Ensayo de Programa hasta 1080p con audio de REC. Se borra al cerrar."));
}
- (void)rehearse {
    if(_capacity.running || !_capacity.hidden || _out || _finalizing || _scanning || _player.player || !_engine.programInput || outputsBusy(_engine))return;
    _capacityButton.enabled=NO;
    _temp=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if(![NSFileManager.defaultManager createDirectoryAtPath:_temp withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL]){_temp=nil;_note.stringValue=_sampleError=BCTr(@"No se pudo crear el archivo temporal.");return;}
    _skippedBefore=video_output_get_skipped_frames(obs_canvas_get_video(_engine.programCanvas));
    _out=[_engine newStudioSampleAt:[_temp stringByAppendingPathComponent:@"sample.mp4"] bus:selectedBus(_engine)];
    _lastRefresh=NSProcessInfo.processInfo.systemUptime;
    if(!_out){ [self removeTemp];_note.stringValue=_sampleError=BCTr(@"No se pudo iniciar el ensayo.");return; }
    _sampleError=nil;
    _sample.enabled=_again.enabled=NO;
    _stopTime=_lastRefresh+5;
    _heading.stringValue=BCTr(@"Grabando ensayo local…");
    _note.stringValue=BCTr(@"Cinco segundos de Programa. El archivo se borra al cerrar.");
}
// obs_output_active may turn false BEFORE the muxer and the VT compressor
// have drained. Never wait for obs_output_destroy on the AppKit thread.
- (void)finalizeSample:(BOOL)discard {
    obs_output_t *output=_out;
    if(!output)return;
    _out=NULL; _finalizing=YES;
    NSUInteger epoch=_epoch;
    NSString *folder=_temp; _temp=nil;
    [_pendingDirectories addObject:folder];
    NSURL *url=[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"sample.mp4"]];
    BOOL skipped=video_output_get_skipped_frames(obs_canvas_get_video(_engine.programCanvas))!=_skippedBefore;
    _heading.stringValue=BCTr(@"Finalizando el ensayo…");
    dispatch_group_async(_writers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        if(discard)obs_output_force_stop(output); else obs_output_stop(output);
        for(int i=0;i<150 && obs_output_active(output);i++) usleep(20000);
        BOOL timeout=obs_output_active(output);
        if(timeout)obs_output_force_stop(output);
        BOOL bad=discard || skipped || timeout || obs_output_get_frames_dropped(output)>0;
        obs_output_release(output);
        AVURLAsset *asset=bad?nil:[AVURLAsset URLAssetWithURL:url options:nil];
        BOOL valid=asset.playable && CMTimeGetSeconds(asset.duration)>=4.5 &&
            [asset tracksWithMediaType:AVMediaTypeAudio].count && [asset tracksWithMediaType:AVMediaTypeVideo].count;
        if(!valid) [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        dispatch_async(dispatch_get_main_queue(),^{
            [self->_pendingDirectories removeObject:folder];
            if(self->_epoch!=epoch || !self->_timer) {
                if(valid) [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
                return;
            }
            self->_finalizing=NO;
            if(!valid || outputsBusy(self->_engine)){
                if(valid) [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
                self->_again.enabled=YES;
                self->_sampleError=BCTr(@"Ensayo interrumpido o incompleto");
                self->_note.stringValue=self->_sampleError;
                self->_lastRefresh=0;
                return;
            }
            self->_temp=folder;
            [self preview:url];
        });
    });
}
- (void)preview:(NSURL *)url {
    _table.hidden=_sample.hidden=YES;_back.hidden=_player.hidden=NO;
    _player.player=[AVPlayer playerWithURL:url];
    _heading.stringValue=BCTr(@"Revisa la imagen y el sonido");
    _note.stringValue=BCTr(@"Pulsa reproducir para escuchar el ensayo. Se elimina al cerrar esta ventana.");
}
- (void)removeTemp {
    if(_temp){ [NSFileManager.defaultManager removeItemAtPath:_temp error:NULL]; _temp=nil; }
}
- (void)clearSample {
    [_player.player pause]; _player.player=nil; [self removeTemp];
    _table.hidden=_sample.hidden=NO;_back.hidden=_player.hidden=YES;_again.enabled=YES;
    if(_timer)[self scan];
}
- (void)cancelCheck {
    [_capacity stop];_capacity.hidden=YES;_table.hidden=NO;_capacityButton.title=BCTr(@"Capacidad de mi Mac");
    _epoch++; _scanning=NO; [_timer invalidate]; _timer=nil;
    if(_monitor){nw_path_monitor_cancel(_monitor);_monitor=nil;}
    if(_out)[self finalizeSample:YES];
    _finalizing=NO;
    [self clearSample];
}
- (void)windowWillClose:(NSNotification *)n { [self cancelCheck]; }
- (void)finish {
    [self cancelCheck];
    [_capacity finish];
    // Called only during engine shutdown. libobs must outlive its outputs.
    dispatch_group_wait(_writers, DISPATCH_TIME_FOREVER);
    for(NSString *folder in _pendingDirectories) [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    [_pendingDirectories removeAllObjects];
}
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
- (BOOL)verifyStudio:(NSString *)home {
    [self showCheck];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3.5]];
    BOOL basic=!_scanning && _states[Program]==Pass && _states[Master]==Pass && _states[RecordBus]==Pass &&
        _states[Files]==Pass && _states[Drive]==Pass && _states[Microphones]==Neutral;
    NSView *v=self.window.contentView;
    [v displayIfNeeded];
    NSBitmapImageRep *bitmap=[v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:bitmap];
    [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[home stringByAppendingPathComponent:@"panel.png"] atomically:YES];
    NSDictionary *before=_engine.recordSettings;
    if([NSProcessInfo.processInfo.environment[@"QA_CAPACITY"] boolValue]){
        if(NSProcessInfo.processInfo.environment[@"QA_VOLUME"].length){
            BCSystemStats *stats=BCSystemStats.shared;
            NSNumber *bytes=BCFreeBytes(_engine.recordDir);
            fprintf(stderr,"VOLUME %.3f GB stats=%.3f GB %s\n",bytes.doubleValue/1e9,stats.diskFreeGB,stats.summary.UTF8String);
            if(!bytes || ![stats.volumePath isEqual:_engine.recordDir] || fabs(stats.diskFreeGB-bytes.doubleValue/1e9)>.1 || _states[Drive]!=Pass)return NO;
        }
        [self toggleCapacity];
        [_capacity refreshSpeed:.01 lag:4 busy:YES];
        [_capacity toggleTest];
        if(_capacity.running || ![[[_capacity valueForKey:@"state"] stringValue] isEqual:BCTr(@"Riesgo de interrupción")])return NO;
        [_capacity refreshSpeed:_driveSpeed lag:_lag busy:NO];
        [_capacity toggleTest];
        for(int i=0;i<240 && _capacity.running;i++)[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        [_capacity refreshSpeed:_driveSpeed lag:_lag busy:NO];
        fprintf(stderr,"CAPACITY %s passed=%ld cleaned=%d\n",_heading.stringValue.UTF8String,(long)_capacity.passed,_capacity.cleaned);
        if(!_capacity.passed || !_capacity.cleaned || _capacity.running)return NO;
        NSBitmapImageRep *pic=[v bitmapImageRepForCachingDisplayInRect:v.bounds];
        [v cacheDisplayInRect:v.bounds toBitmapImageRep:pic];
        [[pic representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[home stringByAppendingPathComponent:@"capacity.png"] atomically:YES];
        [_capacity toggleTest];[_capacity stop];
        for(int i=0;i<60 && _capacity.running;i++)[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.1]];
        [self toggleCapacity];
        BOOL ok=basic && !_capacity.running && _capacity.passed==0 && [before isEqual:_engine.recordSettings];
        [self finish];return ok;
    }
    [self rehearse];
    NSString *tmp=_temp;
    for(int n=0;n<200 && (_out || _finalizing);n++)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    if(_out || _finalizing){[self finish];return NO;}
    BOOL video=_player.player && tmp.length && !_engine.recording;
    if(video) [NSFileManager.defaultManager copyItemAtPath:[tmp stringByAppendingPathComponent:@"sample.mp4"] toPath:[home stringByAppendingPathComponent:@"check.mp4"] error:NULL];
    [self clearSample];
    BOOL removed=tmp && ![NSFileManager.defaultManager fileExistsAtPath:tmp];
    NSMutableDictionary *r=before.mutableCopy; r[@"audioBus"]=@"A";
    [_engine saveRecordSettings:r]; [_engine setBus:1 muted:YES];
    [_engine.multicorderInputs addObject:@99999]; _scanning=NO; [self scan];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3.5]];
    BOOL warning=(_states[RecordBus]==Warn && _states[Master]==Pass && _states[Files]==Fail && [BCStudioCheck sourceWarning:_engine].length>0);
    [_engine.multicorderInputs removeObject:@99999]; [_engine setBus:1 muted:NO];
    [_engine saveRecordSettings:before];
    [self finish];
    // Exercise close during recording without touching the real REC state.
    [self showCheck];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3.5]];
    [self rehearse];
    NSString *partial=_temp;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.4]];
    [self cancelCheck];
    [self finish];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.2]];
    removed=removed && partial.length && ![NSFileManager.defaultManager fileExistsAtPath:partial];
    BOOL unchanged=[_engine.recordSettings isEqual:before] && ![BCStudioCheck sourceWarning:_engine];
    fprintf(stderr,"DIAG basics=%d sample=%d cleanup=%d warnings=%d restored=%d\n",basic,video,removed,warning,unchanged);
    return basic && video && removed && warning && unchanged;
}
#endif
@end
