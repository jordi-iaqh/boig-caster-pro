#import "RecordingPlan.h"
#import "Portrait.h"
#import "BusOutputs.h"
#import "BCLanguage.h"
NSArray *BCPlanNames(void){
    return @[BCTr(@"Personalizado"),BCTr(@"Ahorro de espacio"),BCTr(@"Redes sociales"),BCTr(@"Calidad equilibrada"),BCTr(@"Alta calidad"),BCTr(@"Edición profesional")];
}
NSArray *BCPlanRates(BOOL vertical){
    return vertical?@[@0,@3000,@3000,@4000,@6000,@0]:@[@0,@3000,@4000,@6000,@10000,@0];
}
NSString *BCPlanFormat(NSInteger n){return n==5?@"ProRes 422 LT":@"H.264 / MP4";}
NSString *BCPlanProfile(NSInteger n){return n==4?@"high":@"main";}
NSInteger BCPlanIndex(NSString *format,NSNumber *rate,NSString *profile,NSNumber *vertical){
    if([format isEqual:BCPlanFormat(5)])return 5;
    for(int n=1;n<=4;n++)if([format isEqual:BCPlanFormat(n)] && [rate isEqual:BCPlanRates(NO)[n]] &&
        [profile isEqual:BCPlanProfile(n)] && (!vertical || [vertical isEqual:BCPlanRates(YES)[n]]))return n;
    return 0;
}
// Decimal GB per hour. PCM is 48 kHz x 24 bits x 2 channels.
double BCFileGB(NSString *format,NSInteger kbps,int height,double fps){
    if([format hasPrefix:@"WAV"])return 2.304*.45;
    if([format hasSuffix:@"MP4"])return ((kbps?:10000)/1000.+.192)*.45;
    double mbps=[@{@"ProRes 422 Proxy":@45,@"ProRes 422 LT":@102,@"ProRes 422":@147,@"ProRes 422 HQ":@220}[format] doubleValue] ?: 147;
    return (mbps*pow(height/1080.,2)*fps/29.97+2.304)*.45;
}
NSDictionary *BCStoragePlan(MREngine *e){
    NSDictionary *g=MREngine.generalSettings,*r=e.recordSettings;
    video_t *v=e.programCanvas?obs_canvas_get_video(e.programCanvas):NULL;
    int height=v?video_output_get_height(v):[g[@"height"] intValue];
    double fps=v?video_output_get_frame_rate(v):[[g[@"fps"] stringByReplacingOccurrencesOfString:@"," withString:@"."] doubleValue];
    BOOL high=[r[@"quality"] isEqual:@"Alta"], upscale=[r[@"resolution"] intValue]==2160 && height<2160;
    NSString *fmt=r[@"format"];
    if([fmt isEqual:@"MOV"])fmt=high?@"ProRes 422 HQ":@"ProRes 422";
    NSInteger custom=[r[@"fileKbps"] integerValue];
    double rec=BCFileGB(fmt,custom ?: (upscale?(high?80000:45000):(high?20000:10000)),upscale?2160:height,fps);
    double pgm=[g[@"pgmFormat"] isEqual:@"Desactivado"]?0:BCFileGB(g[@"pgmFormat"],custom ?: (high?20000:10000),height,fps);
    double iso=0;
    int files=0,found=0;
    for(MRInput *i in e.inputs)if([e.multicorderInputs containsObject:@(i.number)]){
        found++;
        NSDictionary *opts=BCIsoOptions(i.isoOptions);
        NSString *mode=BCVerticalInput(i) && ![i.isoFormat hasPrefix:@"WAV"]?opts[@"mode"]:@"wide";
        if(![mode isEqual:@"portrait"]){iso+=BCFileGB(i.isoFormat,[opts[@"rate"] integerValue],height,fps);files++;}
        if(![mode isEqual:@"wide"]){iso+=BCFileGB(i.isoFormat,[opts[@"verticalRate"] integerValue],1080,fps);files++;}
    }
    for(NSString *bus in BCBusOutputs.busNames)if([g[[@"wave" stringByAppendingString:bus]] boolValue]){
        iso+=BCFileGB(@"WAV",0,0,0);files++;
    }
    if(e.recording && !e.multiOwnsProgram)pgm=rec;
    return @{@"rec":@(rec),@"iso":@(iso),@"pgm":@(pgm),@"files":@(files),@"invalid":@(found!=e.multicorderInputs.count)};
}
static NSString *durationText(double space,double rate){
    long minutes=(long)floor(60*space/rate);
    return [NSString stringWithFormat:@"%ld h %02ld min",minutes/60,minutes%60];
}
NSString *BCStorageText(NSDictionary *plan,double freeGB,double reserve){
    if(freeGB<0)return BCTr(@"Disco de grabación · espacio disponible desconocido");
    double available=MAX(0,freeGB-reserve),rec=[plan[@"rec"] doubleValue],iso=[plan[@"iso"] doubleValue],pgm=[plan[@"pgm"] doubleValue];
    NSString *disk=[NSString stringWithFormat:BCTr(@"%.1f GB libres · reserva %.0f GB"),freeGB,reserve];
    NSString *single=[NSString stringWithFormat:@"REC ≈ %.2f GB/h · %@",rec,durationText(available,rec)];
    NSString *multi=@"";
    if([plan[@"invalid"] boolValue])multi=BCTr(@"MultiCorder · faltan entradas");
    else if(iso>0){
        multi=[NSString stringWithFormat:BCTr(@"MultiCorder · %d archivos ≈ %.2f GB/h · %@"),[plan[@"files"] intValue]+(pgm>0),iso+pgm,durationText(available,iso+pgm)];
        if(fabs(pgm-rec)>.0001)multi=[multi stringByAppendingFormat:@"    |    REC + ISO ≈ %.2f GB/h · %@",rec+iso,durationText(available,rec+iso)];
    }
    return [NSString stringWithFormat:@"%@    |    %@%@%@",disk,single,multi.length?@"    |    ":@"",multi];
}

@implementation BCUsageWindow {
    NSUInteger _generation;
    NSArray<NSNumber *> *_previous;
    NSMutableArray<NSNumber *> *_lastGrowth;
    NSMutableArray<NSArray *> *_history;
    double _span;
}
- (void)sample:(NSArray<NSNumber *> *)bytes generation:(NSUInteger)generation time:(double)now {
    if(!bytes.count && !_previous.count)return;
    BOOL reset=!bytes.count || _previous.count!=bytes.count || _generation!=generation ||
        (_history.count && (now-[_history.lastObject[0] doubleValue]>10 || now<[_history.lastObject[0] doubleValue]));
    uint64_t total=0;
    for(NSUInteger i=0;i<bytes.count;i++){
        total+=bytes[i].unsignedLongLongValue;
        if(!reset && bytes[i].unsignedLongLongValue<_previous[i].unsignedLongLongValue)reset=YES;
    }
    if(reset){
        _generation=generation;_history=[NSMutableArray new];_lastGrowth=[NSMutableArray new];
        for(NSUInteger i=0;i<bytes.count;i++)[_lastGrowth addObject:@(now)];
        _gbHour=_span=0;_stalled=NO;_previous=bytes.copy;
        if(!bytes.count)return;
    }
    BOOL idle=NO,ready=YES;
    for(NSUInteger i=0;i<bytes.count;i++){
        if(![bytes[i] isEqual:_previous[i]])_lastGrowth[i]=@(now);
        if(now-_lastGrowth[i].doubleValue>=6)idle=YES;
        if(!bytes[i].unsignedLongLongValue)ready=NO;
    }
    _previous=bytes.copy;
    if(idle || _stalled || !ready){[_history removeAllObjects];_gbHour=_span=0;}
    _stalled=idle;
    if(idle || !ready)return;
    if(_history.count && now-[_history.lastObject[0] doubleValue]<.4)return;
    [_history addObject:@[@(now),@(total)]];
    while(_history.count>1 && now-[_history.firstObject[0] doubleValue]>120)[_history removeObjectAtIndex:0];
    _span=now-[_history.firstObject[0] doubleValue];
    _gbHour=_span>=5?(total-[_history.firstObject[1] unsignedLongLongValue])*3.6e-6/_span:0;
}
- (NSString *)display:(double)freeGB reserve:(double)reserve expected:(double)expected {
    if(_stalled)return BCTr(@"REC · Una salida no genera datos. Comprueba los archivos y el disco.");
    if(freeGB<0)return BCTr(@"Disco de grabación · espacio disponible desconocido");
    double rate=_gbHour ?: expected;
    if(rate<=0)return BCTr(@"Midiendo el consumo…");
    NSString *label=_gbHour?[NSString stringWithFormat:BCTr(@"Media medida · %.0f s"),_span]:BCTr(@"Estimación inicial · midiendo…");
    double left=MAX(0,freeGB-reserve);
    NSString *remaining=left<=0?BCTr(@"Reserva alcanzada"):durationText(left,rate);
    return [NSString stringWithFormat:BCTr(@"REC · %.1f GB libres · reserva %.0f GB   |   %@ · %.2f GB/h   |   Tiempo restante ≈ %@"),freeGB,reserve,label,rate,remaining];
}
@end

// A short probe cannot guarantee sustained throughput. Use a 2x safety margin.
static NSString *probeFolder;
static double probeTime,probeSpeed;
void BCRememberDriveProbe(NSString *path,double speed){
    probeFolder=path.copy;probeSpeed=speed;probeTime=NSProcessInfo.processInfo.systemUptime;
}
NSString *BCWriteWarning(MREngine *e,BOOL multi){
    NSDictionary *p=BCStoragePlan(e);
    double demand=(multi ? [p[@"iso"] doubleValue]+[p[@"pgm"] doubleValue] :
        [p[@"rec"] doubleValue]+(e.multicorderActive?[p[@"iso"] doubleValue]:0))/3.6;
    BOOL tested=[probeFolder isEqual:e.recordDir] && NSProcessInfo.processInfo.systemUptime-probeTime<300;
    if(tested && probeSpeed<0)return BCTr(@"Falló la prueba de escritura. Revisa la unidad antes de grabar.");
    if(tested && probeSpeed>0){
        if(demand*2<probeSpeed)return nil;
        return [NSString stringWithFormat:BCTr(@"Se estiman %.1f MB/s y el disco alcanzó %.1f MB/s en una prueba breve. Hay poco margen. Usa un SSD más rápido o reduce las pistas ProRes."),demand,probeSpeed];
    }
    if(demand>=20)return [NSString stringWithFormat:BCTr(@"Se estiman %.1f MB/s sin prueba reciente del disco. Comprueba la unidad en Estudio o reduce las pistas ProRes."),demand];
    return nil;
}
