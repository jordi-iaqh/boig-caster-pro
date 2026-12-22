#import "RecordingRescue.h"
#if defined(__aarch64__)
#include <arm_neon.h>
#endif
#import "PremiereXML.h"
#import "Highlights.h"
#import "Assistant.h"
#import "Shortcuts.h"
#import "Engine.h"
#import "RecordingJournal.h"
#import "BCLanguage.h"
#import "RecordingSequence.h"
#import <AVFoundation/AVFoundation.h>
#include <util/platform.h>

static NSArray *labels(void) {
    return @[BCTr(@"Buena toma"),BCTr(@"Error de toma"),BCTr(@"Repetición"),BCTr(@"Short"),BCTr(@"Capítulo"),BCTr(@"Nota")];
}
static NSArray *symbols(void) { return @[@"🟢",@"🔴",@"🟡",@"🔵",@"🟣",@"⚪"]; }
static NSArray *codes(void) { return @[@"good",@"mistake",@"retake",@"short",@"chapter",@"note"]; }
static NSString *stamp(double t) {
    long long n=llround(MAX(0,t)*1000);
    return [NSString stringWithFormat:@"%02lld:%02lld:%02lld.%03lld",n/3600000,n/60000%60,n/1000%60,n%1000];
}
static NSString *escape(NSString *s) {
    return [[[s stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"] stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"] stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
}
static dispatch_queue_t journalQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t token;
    dispatch_once(&token,^{q=dispatch_queue_create("com.iahoraquehago.recording-journal",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));});
    return q;
}
static NSMutableArray *live;
static NSString *lastReport, *message;
static NSTimeInterval statusUntil;
static dispatch_queue_t markerQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t token;
    dispatch_once(&token,^{q=dispatch_queue_create("com.iahoraquehago.recording-markers",DISPATCH_QUEUE_SERIAL);});
    return q;
}
static NSPanel *panel;
static NSTextView *list;
static NSTextField *noteField,*summary;
static NSArray<NSButton *> *ranges;
static NSUInteger selectedRange;
static void selectRange(NSUInteger idx) {
    selectedRange=idx;
    for(NSButton *b in ranges)b.title=b.tag==idx?[@"✓  " stringByAppendingString:b.identifier]:b.identifier;
}
static NSButton *openReport,*undoButton,*showXML;
static NSString *lastXML,*clipReport;
static NSButton *highlightsButton;
static BOOL clipBlocked(void){return live.count || [BCAssistant productionIsLive];}
static void showClips(BOOL automatic){
    [BCHighlights present:clipReport automatic:automatic live:^BOOL{return clipBlocked();}];
}
static NSArray *buttons;
static NSArray *recent;
static void refresh(void);

static BOOL saveJSON(NSDictionary *value, NSString *path) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];
    return [data writeToFile:path options:NSDataWritingAtomic error:nil];
}
static double lengthOf(AVAssetTrack *track) {
    double t=track?CMTimeGetSeconds(track.timeRange.duration):0;
    return isfinite(t)&&t>0?t:0;
}
// Interleaved Float32. Use the loudest channel, never a mono downmix.
// Measure 100 ms windows so a single short click cannot mask a quiet take.
typedef struct {
    size_t window, count, windows, active;
    float peak, current;
    BOOL failed;
} BCSignal;
static void closeWindow(BCSignal *s) {
    if(!s->count)return;
    s->windows++;
    if(s->current>0.001f)s->active++;
    s->peak=fmaxf(s->peak,s->current);
    s->current=0;s->count=0;
}
// Evaluate a window at a time. Magnitudes of IEEE 754 floats have the same
// ordering as their unsigned bits. NaN/Inf sort above every finite magnitude.
static void consumeSignal(BCSignal *s,const float *samples,size_t remaining) {
    while(remaining){
        size_t span=MIN(remaining,s->window-s->count),i=0;
#if defined(__aarch64__)
        if(span>=16){
            uint32x4_t a=vdupq_n_u32(0),b=a,c=a,d=a;
            for(;i+16<=span;i+=16){
                a=vmaxq_u32(a,vreinterpretq_u32_f32(vabsq_f32(vld1q_f32(samples+i))));
                b=vmaxq_u32(b,vreinterpretq_u32_f32(vabsq_f32(vld1q_f32(samples+i+4))));
                c=vmaxq_u32(c,vreinterpretq_u32_f32(vabsq_f32(vld1q_f32(samples+i+8))));
                d=vmaxq_u32(d,vreinterpretq_u32_f32(vabsq_f32(vld1q_f32(samples+i+12))));
            }
            uint32_t bits=vmaxvq_u32(vmaxq_u32(vmaxq_u32(a,b),vmaxq_u32(c,d)));
            if(bits>=0x7f800000u)i=0; // scalar path flags invalid data, retaining valid peaks
            else {
                float level;
                memcpy(&level,&bits,sizeof(level));
                if(level>s->current)s->current=level;
            }
        }
#endif
        for(;i<span;i++){
            float level=fabsf(samples[i]);
            if(!isfinite(level))s->failed=YES;
            else if(level>s->current)s->current=level;
        }
        s->count+=span;
        if(s->count==s->window)closeWindow(s);
        samples+=span;remaining-=span;
    }
}
static void analyze(BCSignal *s,CMSampleBufferRef buffer) {
    const AudioStreamBasicDescription *fmt=CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(buffer));
    CMBlockBufferRef block=CMSampleBufferGetDataBuffer(buffer);
    if(!fmt || !block || !fmt->mChannelsPerFrame || fmt->mSampleRate<=0 || fmt->mBitsPerChannel!=32 ||
       !(fmt->mFormatFlags & kAudioFormatFlagIsFloat) || (fmt->mFormatFlags & kAudioFormatFlagIsNonInterleaved)){s->failed=YES;return;}
    s->window=MAX(1,llround(fmt->mSampleRate*0.1))*fmt->mChannelsPerFrame;
    size_t size=CMBlockBufferGetDataLength(block);
    if(size%sizeof(float)){s->failed=YES;return;}
    char *bytes=NULL;
    float *copy=NULL;
    if(!CMBlockBufferIsRangeContiguous(block,0,size) || CMBlockBufferGetDataPointer(block,0,NULL,NULL,&bytes)!=noErr || !bytes){
        copy=malloc(size);
        if(!copy || CMBlockBufferCopyDataBytes(block,0,size,copy)!=noErr){free(copy);s->failed=YES;return;}
        bytes=(char *)copy;
    }
    consumeSignal(s,(const float *)bytes,size/sizeof(float));
    free(copy);
}

// Read compressed video samples without decoding the image. This counts the
// actual file, not packets offered to the writer after the stop boundary.
static NSDictionary *inspectFile(NSString *path, NSString *name, double start) {
    @autoreleasepool {
        NSDictionary *attr=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
        AVURLAsset *asset=[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
        AVAssetTrack *v=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        AVAssetTrack *a=[asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
        BOOL wav=[path.pathExtension.lowercaseString isEqual:@"wav"];
        double vt=lengthOf(v),at=lengthOf(a);
        NSUInteger frames=0,gaps=0;
        BOOL readOK=NO;
        AVAssetReader *reader=[[AVAssetReader alloc] initWithAsset:asset error:nil];
        NSMutableArray *signalWarnings=[NSMutableArray array];
        NSMutableArray *audioTracks=[NSMutableArray array];
        NSMutableArray *outputs=[NSMutableArray array];
        for(AVAssetTrack *track in asset.tracks) {
            if(![track.mediaType isEqual:AVMediaTypeAudio] && ![track.mediaType isEqual:AVMediaTypeVideo])continue;
            AVAssetReaderTrackOutput *out=[[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:[track.mediaType isEqual:AVMediaTypeAudio]?
                @{AVFormatIDKey:@(kAudioFormatLinearPCM),AVLinearPCMBitDepthKey:@32,AVLinearPCMIsFloatKey:@YES,AVLinearPCMIsNonInterleaved:@NO,AVLinearPCMIsBigEndianKey:@NO}:nil];
            out.alwaysCopiesSampleData=NO;
            if([reader canAddOutput:out]) { [reader addOutput:out]; [outputs addObject:out]; }
        }
        NSUInteger audioBuffers=0;
        if(outputs.count && [reader startReading]) {
            for (AVAssetReaderTrackOutput *out in outputs) {
                BOOL video=[out.track.mediaType isEqual:AVMediaTypeVideo];
                BCSignal signal={0};
                CMTime next=kCMTimeInvalid;
                CMSampleBufferRef buf;
                while((buf=[out copyNextSampleBuffer])) {
                    if(video){
                        CMTime dts=CMSampleBufferGetDecodeTimeStamp(buf);
                        if(!CMTIME_IS_NUMERIC(dts))dts=CMSampleBufferGetPresentationTimeStamp(buf);
                        CMTime dur=CMSampleBufferGetDuration(buf);
                        if(CMTIME_IS_NUMERIC(next) && fabs(CMTimeGetSeconds(CMTimeSubtract(dts,next)))>0.0001)gaps++;
                        next=CMTimeAdd(dts,dur);
                        frames+=CMSampleBufferGetNumSamples(buf);
                    } else {audioBuffers++;analyze(&signal,buf);}
                    CFRelease(buf);
                }
                if(!video){
                    closeWindow(&signal);
                    double ratio=signal.windows?(double)signal.active/signal.windows:0;
                    NSString *state=@"signal",*warning=nil;
                    if(signal.failed || !signal.windows || reader.status==AVAssetReaderStatusFailed){
                        state=@"unknown";warning=BCTr(@"No se pudo analizar el nivel de audio");
                    }else if(!signal.active){
                        state=@"silent";warning=BCTr(@"Pista silenciosa");
                    }else if(signal.windows>=100 && ratio<0.05){
                        state=@"sparse";warning=BCTr(@"Audio muy esporádico");
                    }
                    if(warning)[signalWarnings addObject:[asset tracksWithMediaType:AVMediaTypeAudio].count==1?warning:[NSString stringWithFormat:@"%@ %lu · %@",BCTr(@"Pista"),(unsigned long)audioTracks.count+1,warning]];
                    [audioTracks addObject:@{@"state":state,@"peakDBFS":signal.peak>0?@(20*log10(signal.peak)):NSNull.null,@"activity":@(ratio),@"windows":@(signal.windows),@"track":@(audioTracks.count+1)}];
                }
            }
            readOK=reader.status==AVAssetReaderStatusCompleted;
        }
        CMAudioFormatDescriptionRef desc=(__bridge CMAudioFormatDescriptionRef)a.formatDescriptions.firstObject;
        const AudioStreamBasicDescription *fmt=desc?CMAudioFormatDescriptionGetStreamBasicDescription(desc):NULL;
        double hz=fmt?fmt->mSampleRate:0;
        NSMutableArray *warnings=[NSMutableArray array];
        if(!attr.fileSize || !readOK) [warnings addObject:BCTr(@"Archivo ausente o lectura incompleta")];
        if(!wav && (!frames || !vt)) [warnings addObject:BCTr(@"Vídeo ausente o vacío")];
        if(!audioBuffers || !at) [warnings addObject:BCTr(@"Audio ausente o vacío")];
        if(readOK && audioTracks.count==[asset tracksWithMediaType:AVMediaTypeAudio].count)[warnings addObjectsFromArray:signalWarnings];
        else if(at)[warnings addObject:BCTr(@"No se pudo analizar el nivel de audio")];
        if(gaps) [warnings addObject:BCTr(@"Discontinuidad en las marcas de tiempo de vídeo")];
        if(vt && at && fabs(vt-at)>0.10) [warnings addObject:BCTr(@"Diferencia de duración de audio y vídeo superior a 100 ms")];
        return @{@"file":name,@"start":@(start),@"duration":@(wav?at:vt),@"frames":@(frames),@"audioSeconds":@(at),@"channels":@(fmt?fmt->mChannelsPerFrame:0),@"audioRate":@(hz),@"audioSamples":@(llround(hz*at)),
                 @"fps":@(v.nominalFrameRate),@"width":@(v.naturalSize.width),@"height":@(v.naturalSize.height),
                 @"bytes":@(attr.fileSize),@"audioTracks":audioTracks,@"gaps":@(gaps),@"warnings":warnings};
    }
}

static NSString *html(NSDictionary *data) {
    NSString *title=data[@"sessions"]?BCTr(@"Informe consolidado de Programa y MultiCorder"):BCTr(@"Informe de grabación");
    NSMutableString *s=[NSMutableString stringWithFormat:@"<!doctype html><html lang='%@'><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><title>%@</title><style>body{font:15px/1.5 system-ui;background:#111721;color:#ecf2fb;margin:4%%}h1{font-size:26px}h2{margin-top:2em}small,p{color:#bbcadc}strong{color:#65dfbc}em{color:#ffbb66}table{width:100%%;border-collapse:collapse;font-variant-numeric:tabular-nums}td,th{text-align:left;padding:10px;border-bottom:1px solid #384459;overflow-wrap:anywhere}th{color:#9bc6ff}section{overflow:auto}article{background:#1b2635;border-radius:12px;padding:15px;margin:10px 0}summary{cursor:pointer}</style><h1>%@</h1><p>%@</p>",BCUsesEnglish()?@"en":@"es",title,title,escape(data[@"session"])];
    for(NSDictionary *session in data[@"sessions"])
        [s appendFormat:@"<p><b>%@</b> · %@ +%@ · %@ %@</p>",[session[@"name"] containsString:@"_PGM-REC"]?BCTr(@"Programa"):@"MultiCorder",BCTr(@"Inicio"),stamp([session[@"offset"] doubleValue]),BCTr(@"Duración"),stamp([session[@"duration"] doubleValue])];
    NSArray *issues=data[@"issues"];
    if(issues.count) {
        [s appendFormat:@"<p><em>%@</em></p><ul>",BCTr(@"Revisa las incidencias del informe")];
        for(NSString *issue in issues){
            NSString *detail=@"";
            for(NSDictionary *f in data[@"files"])if([issue isEqual:f[@"file"]]){
                detail=[f[@"warnings"] componentsJoinedByString:@" · "];break;
            }
            [s appendFormat:@"<li><em>%@</em> %@</li>",escape(detail),escape(issue)];
        }
        [s appendString:@"</ul>"];
    }
    else [s appendFormat:@"<strong>%@</strong>",BCTr(@"Comprobación de archivos sin incidencias")];
    [s appendFormat:@"<p>%@ · %@ · %.3f GB · %@ %@</p>",stamp([data[@"duration"] doubleValue]),[NSString stringWithFormat:BCTr(@"Archivos · %ld"),(long)[data[@"files"] count]],[data[@"bytes"] doubleValue]/1e9,BCTr(@"Pérdidas indicadas por el motor"),data[@"drops"]==NSNull.null?@"—":data[@"drops"]];
    [s appendFormat:@"<h2>%@ · %lu</h2>",BCTr(@"Marcadores"),(unsigned long)[data[@"markers"] count]];
    for(NSDictionary *m in data[@"markers"]){
        [s appendFormat:@"<article><b>%@ %@ · %@</b> %@ ",symbols()[[m[@"kind"] integerValue]],m[@"label"],stamp([m[@"start"] doubleValue]),[m[@"back"] intValue]?[NSString stringWithFormat:@"→ %@",stamp([m[@"end"] doubleValue])]:@""];
        [s appendFormat:@"<div>%@</div><small>%@</small>",escape(m[@"note"]),escape(m[@"source"])];
        for(NSDictionary *r in m[@"ranges"]) [s appendFormat:@"<br><small>%@ · %@ → %@</small>",escape(r[@"file"]),stamp([r[@"in"] doubleValue]),stamp([r[@"out"] doubleValue])];
        [s appendString:@"</article>"];
    }
    [s appendFormat:@"<h2>%@</h2><section><table><tr>",BCTr(@"Archivos")];
    for(NSString *t in @[BCTr(@"Archivo"),BCTr(@"Inicio"),BCTr(@"Duración"),BCTr(@"Fotogramas"),BCTr(@"Audio"),BCTr(@"Muestras por canal"),BCTr(@"Pico y actividad"),@"MB",BCTr(@"Estado")]) [s appendFormat:@"<th>%@</th>",t];
    [s appendString:@"</tr>"];
    for(NSDictionary *f in data[@"files"]){
        NSString *spec=[f[@"frames"] integerValue]?[NSString stringWithFormat:@"%@ × %@ · %.2f fps",f[@"width"],f[@"height"],[f[@"fps"] doubleValue]]:@"WAV";
        NSMutableArray *levels=[NSMutableArray array];
        for(NSDictionary *track in f[@"audioTracks"]){
            NSString *peak=track[@"peakDBFS"]==NSNull.null?@"−∞":[NSString stringWithFormat:@"%.1f",[track[@"peakDBFS"] doubleValue]];
            [levels addObject:[track[@"state"] isEqual:@"unknown"]?@"—":[NSString stringWithFormat:@"%@ dBFS · %.1f%%",peak,100*[track[@"activity"] doubleValue]]];
        }
        [s appendFormat:@"<tr><td>%@<br><small>%@</small></td><td>%@</td><td>%@</td><td>%@</td><td>%@</td><td>%@</td><td>%@</td><td>%.1f</td><td>%@</td></tr>",escape(f[@"file"]),spec,stamp([f[@"start"] doubleValue]),stamp([f[@"duration"] doubleValue]),[f[@"frames"] integerValue]?f[@"frames"]:@"—",stamp([f[@"audioSeconds"] doubleValue]),f[@"audioSamples"],[levels componentsJoinedByString:@"<br>"],[f[@"bytes"] doubleValue]/1e6,[f[@"warnings"] count]?[f[@"warnings"] componentsJoinedByString:@" · "]:@"OK"];
    }
    [s appendFormat:@"</table></section><p>%@</p></html>",BCTr(@"Actividad por archivo en intervalos de 100 ms con algún canal por encima de −60 dBFS. Sin actividad se indica silencio. Por debajo del 5 % en archivos de al menos 10 s se indica audio muy esporádico. No se comprueba la sincronía labial.")];
    return s;
}

static void mapRanges(NSMutableDictionary *m,NSArray *files,NSMutableArray *issues) {
    NSMutableArray *ranges=[NSMutableArray array];
    double from=[m[@"start"] doubleValue],to=[m[@"end"] doubleValue];
    for(NSDictionary *f in files){
        double a=[f[@"start"] doubleValue], b=a+[f[@"duration"] doubleValue];
        if(b<=a || from>=b || (from==to?to<a:to<=a))continue;
        [ranges addObject:@{@"file":f[@"file"],@"in":@(MAX(0,from-a)),@"out":@(MIN(b,to)-a)}];
    }
    m[@"ranges"]=ranges;
    if(!ranges.count)[issues addObject:BCTr(@"Marcador fuera de los archivos disponibles")];
}
// The main thread assigns a common collection only to overlapping recordings.
// Its contents are read/written exclusively on journalQueue, in stop order.
static NSDictionary *consolidate(NSArray *parts, NSString *base) {
    NSArray *ordered=[parts sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"origin"] compare:b[@"origin"]];
    }];
    uint64_t zero=[ordered.firstObject[@"origin"] unsignedLongLongValue];
    NSMutableArray *files=[NSMutableArray array],*issues=[NSMutableArray array],*sessions=[NSMutableArray array];
    NSMutableDictionary *unique=[NSMutableDictionary dictionary];
    double duration=0;
    uint64_t bytes=0,drops=0;
    BOOL known=YES;
    for(NSDictionary *part in ordered){
        NSDictionary *d=part[@"data"];
        double offset=([part[@"origin"] unsignedLongLongValue]-zero)/1e9;
        duration=MAX(duration,offset+[d[@"duration"] doubleValue]);
        [sessions addObject:@{@"name":d[@"session"],@"offset":@(offset),@"duration":d[@"duration"],@"drops":d[@"drops"]}];
        bytes+=[d[@"bytes"] unsignedLongLongValue];
        if(d[@"drops"]==NSNull.null)known=NO;else drops+=[d[@"drops"] unsignedLongLongValue];
        [issues addObjectsFromArray:d[@"issues"]];
        for(NSDictionary *f in d[@"files"]){
            NSMutableDictionary *row=f.mutableCopy;
            row[@"start"]=@(offset+[f[@"start"] doubleValue]);
            [files addObject:row];
        }
        for(NSDictionary *m in d[@"markers"]){
            if(unique[m[@"id"]])continue;
            NSMutableDictionary *row=m.mutableCopy;
            double end=offset+[m[@"end"] doubleValue];
            row[@"end"]=@(end);row[@"start"]=@(MAX(0,end-[m[@"back"] doubleValue]));
            unique[m[@"id"]]=row;
        }
    }
    NSArray *marks=[unique.allValues sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"end" ascending:YES]]];
    // Include earlier blocks even if one track had stopped before the retrospective mark.
    for(NSMutableDictionary *m in marks)mapRanges(m,files,issues);
    return @{@"session":base.lastPathComponent,@"schema":@2,@"sessions":sessions,@"markers":marks,@"files":files,@"issues":issues,@"duration":@(duration),@"drops":known?@(drops):NSNull.null,@"bytes":@(bytes)};
}

@implementation BCRecordingJournal {
    NSMutableArray *_parts;
    NSString *_groupBase;
    NSString *_ticket;
    NSArray *_paths;
    NSString *_base;
    BOOL _blocks;
    NSMutableArray *_marks;
    obs_output_t *_reference;
    uint64_t _origin, _fallback;
}
static void firstVideo(obs_output_t *o, struct encoder_packet *p, struct encoder_packet_time *t, void *ctx) {
    if(p->type!=OBS_ENCODER_VIDEO || p->sys_dts_usec<=0)return;
    BCRecordingJournal *j=(__bridge BCRecordingJournal *)ctx;
    uint64_t zero=0;
    __atomic_compare_exchange_n(&j->_origin,&zero,(uint64_t)p->sys_dts_usec*1000,false,__ATOMIC_RELEASE,__ATOMIC_RELAXED);
}
+ (instancetype)begin:(NSArray *)files blocks:(BOOL)blocks reference:(obs_output_t *)out {
    if(!files.count)return nil;
    [BCHighlights interrupt];
    BCRecordingJournal *j=[self new];
    j->_ticket=[BCRecordingRescue begin:files blocks:blocks];
    j->_paths=files.copy; j->_blocks=blocks; j->_marks=[NSMutableArray array];
    NSString *first=files.firstObject;
    NSString *root=blocks?first.stringByDeletingLastPathComponent:first.stringByDeletingPathExtension;
    j->_base=[root stringByAppendingString:@"-REC"];
    j->_fallback=os_gettime_ns();
    if(out){
        j->_reference=obs_output_get_ref(out);
        obs_output_add_packet_callback(out,firstVideo,(__bridge void *)j);
    }
    if(!live.count && panel) {noteField.stringValue=@"";selectRange(0);}
    if(!live)live=[NSMutableArray array];
    BCRecordingJournal *peer=live.firstObject;
    j->_parts=peer?peer->_parts:[NSMutableArray array];
    j->_groupBase=peer?peer->_groupBase:[root stringByAppendingString:@"-SESSION"];
    [live addObject:j]; message=nil; refresh();
    return j;
}
- (NSArray *)timeline {
    uint64_t origin=__atomic_load_n(&_origin,__ATOMIC_ACQUIRE)?:_fallback;
    NSMutableArray *result=[NSMutableArray array];
    for(NSDictionary *m in _marks){
        NSMutableDictionary *row=m.mutableCopy;
        double t=MAX(0.,((int64_t)[m[@"tick"] unsignedLongLongValue]-(int64_t)origin)/1e9);
        row[@"label"]=labels()[[row[@"kind"] unsignedIntegerValue]];
        row[@"end"]=@(t); row[@"start"]=@(MAX(0,t-[m[@"back"] integerValue]));
        [row removeObjectForKey:@"tick"]; [result addObject:row];
    }
    return result;
}
- (void)checkpoint {
    NSArray *snapshot=self.timeline;
    NSString *path=[_base stringByAppendingString:@"-markers.json"];
    dispatch_async(markerQueue(),^{
        if(!saveJSON(@{@"markers":snapshot,@"schema":@1},path))dispatch_async(dispatch_get_main_queue(),^{
            statusUntil=NSProcessInfo.processInfo.systemUptime+30;message=BCTr(@"No se pudieron guardar los marcadores. Revisa el disco.");refresh();
        });
    });
}
+ (BOOL)markAction:(NSString *)action {
    NSUInteger k=[BCMarkerActions() indexOfObject:action];
    if(k==NSNotFound)return NO;
    NSUInteger back=k<6?selectedRange:k-5;
    if(![self mark:k<6?k:3 seconds:[@[@0,@15,@30,@60,@90][back] unsignedIntegerValue] note:noteField.stringValue?:@""])return NO;
    noteField.stringValue=@"";selectRange(0);
    if(panel.isKeyWindow)[panel makeFirstResponder:nil];
    return YES;
}
+ (BOOL)active { return live.count>0; }
+ (NSString *)status { return statusUntil>NSProcessInfo.processInfo.systemUptime?message:nil; }
+ (BOOL)mark:(NSUInteger)kind seconds:(NSUInteger)seconds note:(NSString *)text {
    if(!live.count || kind>=codes().count || ![@[@0,@15,@30,@60,@90] containsObject:@(seconds)])return NO;
    uint64_t now=os_gettime_ns();
    MRInput *source=MREngine.shared.programInput;
    NSDictionary *m=@{@"id":NSUUID.UUID.UUIDString,@"kind":@(kind),@"type":codes()[kind],@"label":labels()[kind],@"tick":@(now),@"back":@(seconds),@"note":text.copy?:@"",@"source":source.title?:@"",@"input":@(source.number)};
    for(BCRecordingJournal *j in live){[j->_marks addObject:m];[j checkpoint];}
    message=[NSString stringWithFormat:@"%@ %@ · %@",symbols()[kind],labels()[kind],stamp([[[live.lastObject timeline] lastObject][@"end"] doubleValue])];
    statusUntil=NSProcessInfo.processInfo.systemUptime+4;refresh();return YES;
}
- (void)cancel {
    [BCRecordingRescue finish:_ticket failed:NO];_ticket=nil;
    if(_reference){
        obs_output_remove_packet_callback(_reference,firstVideo,(__bridge void *)self);
        obs_output_release(_reference); _reference=NULL;
    }
    [live removeObject:self];refresh();
}
- (void)finishWithDrops:(NSUInteger)drops failed:(BOOL)failed {
    if(![live containsObject:self])return;
    NSString *ticket=_ticket;_ticket=nil;
    [self cancel];
    BOOL last=!live.count;
    uint64_t origin=__atomic_load_n(&_origin,__ATOMIC_ACQUIRE)?:_fallback;
    NSArray *marks=self.timeline;
    recent=marks;
    statusUntil=NSProcessInfo.processInfo.systemUptime+8;
    message=BCTr(@"Comprobando archivos…");refresh();
    dispatch_async(journalQueue(),^{@autoreleasepool{
        NSMutableArray *files=[NSMutableArray array],*issues=[NSMutableArray array];
        double total=0;uint64_t bytes=0;
        if(failed)[issues addObject:BCTr(@"El motor notificó un error de grabación")];
        if(drops && drops!=NSNotFound)[issues addObject:BCTr(@"El motor notificó pérdidas de fotogramas")];
        NSMutableDictionary *baseline=[NSMutableDictionary dictionary];
        BOOL broken=failed;
        NSInteger parts=-1;
        for(NSString *first in self->_paths){
            NSString *dir=first.stringByDeletingLastPathComponent;
            NSInteger count=1;
            if(self->_blocks) {
                for(NSString *entry in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]){
                    NSInteger n=entry.integerValue;
                    if(n>count && n<=100000 && [entry isEqual:BCSequencePart(first,n).lastPathComponent])count=n;
                }
            }
            if(parts>=0 && parts!=count && ![issues containsObject:BCTr(@"Número de bloques distinto entre pistas")])
                [issues addObject:BCTr(@"Número de bloques distinto entre pistas")];
            parts=count;
            double pos=0;
            for(NSInteger n=1;n<=count;n++){
                NSString *path=n==1?first:BCSequencePart(first,n);
                NSString *name=self->_blocks?[dir.lastPathComponent stringByAppendingPathComponent:path.lastPathComponent]:path.lastPathComponent;
                NSDictionary *f=inspectFile(path,name,pos);
                if(![f[@"bytes"] unsignedLongLongValue] || ![f[@"duration"] doubleValue] || [f[@"warnings"] containsObject:BCTr(@"Archivo ausente o lectura incompleta")])broken=YES;
                [files addObject:f]; bytes+=[f[@"bytes"] unsignedLongLongValue];
                pos+=[f[@"duration"] doubleValue];
                if([f[@"warnings"] count])[issues addObject:name];
                if([f[@"frames"] integerValue]){
                    NSDictionary *other=baseline[@(n)];
                    if(other && ![other[@"frames"] isEqual:f[@"frames"]])
                        [issues addObject:[NSString stringWithFormat:BCTr(@"Distinto número de fotogramas en %@"),name]];
                    else baseline[@(n)]=f;
                }
            }
            total=MAX(total,pos);
        }
        // Compare the Master WAV with Program when both are present. Durations
        // are presentation lengths, not a waveform or lip-sync measurement.
        NSMutableDictionary *pgm=[NSMutableDictionary dictionary];
        for(NSDictionary *f in files) {
            NSString *file=f[@"file"];
            NSString *part=self->_blocks?file.lastPathComponent.stringByDeletingPathExtension:@"single";
            if([file containsString:@"_PGM/"] || [file.stringByDeletingPathExtension hasSuffix:@"_PGM"])
                pgm[part]=f;
            if([file containsString:@"_Bus-Master/"] || [file hasSuffix:@"_Bus-Master.wav"]){
                NSDictionary *ref=pgm[part];
                if(ref && fabs([ref[@"audioSeconds"] doubleValue]-[f[@"audioSeconds"] doubleValue])>0.001)
                    [issues addObject:[NSString stringWithFormat:BCTr(@"La duración del WAV y la del audio de Programa difieren en %@"),file]];
            }
        }
        for(NSMutableDictionary *m in marks)mapRanges(m,files,issues);
        NSString *base=self->_base;
        NSDictionary *data=@{@"session":base.lastPathComponent,@"schema":@1,@"markers":marks,@"files":files,@"issues":issues,@"duration":@(total),@"drops":drops==NSNotFound?NSNull.null:@(drops),@"bytes":@(bytes)};
        NSString *report=[base stringByAppendingPathExtension:@"html"];
        BOOL ok=saveJSON(data,[base stringByAppendingPathExtension:@"json"]);
        dispatch_sync(markerQueue(),^{});
        if(marks.count)ok=saveJSON(@{@"schema":@1,@"markers":marks},[base stringByAppendingString:@"-markers.json"]) && ok;
        BOOL ready=[html(data) writeToFile:report atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSDictionary *editing=data;
        NSArray *consolidatedMarks=nil;
        [self->_parts addObject:@{@"origin":@(origin),@"data":data}];
        if(last && self->_parts.count>1){
            NSString *group=self->_groupBase;
            NSDictionary *merged=consolidate(self->_parts,group);
            editing=merged;issues=merged[@"issues"];consolidatedMarks=merged[@"markers"];
            report=[group stringByAppendingPathExtension:@"html"];
            ok=saveJSON(merged,[group stringByAppendingPathExtension:@"json"]) && ok;
            if([merged[@"markers"] count])ok=saveJSON(@{@"schema":@2,@"markers":merged[@"markers"]},[group stringByAppendingString:@"-markers.json"]) && ok;
            ready=[html(merged) writeToFile:report atomically:YES encoding:NSUTF8StringEncoding error:nil] && ready;
        }
        NSString *xml=[report.stringByDeletingPathExtension stringByAppendingString:@"-Premiere.xml"];
        BOOL exported=BCWritePremiereXML(editing,report.stringByDeletingLastPathComponent,xml);
        // Complete clean tickets on the journal queue before shutdown drains it.
        if(ticket && !broken)[NSFileManager.defaultManager removeItemAtPath:ticket error:nil];
        if(!ok || !ready)NSLog(@"[REC] Report write failed: %@",base.lastPathComponent);
        dispatch_async(dispatch_get_main_queue(),^{
            if(broken)[BCRecordingRescue finish:ticket failed:YES];
            statusUntil=NSProcessInfo.processInfo.systemUptime+12;lastReport=ready?report:nil;lastXML=exported?xml:nil;
            if(consolidatedMarks && !live.count)recent=consolidatedMarks;
            if(last && [editing[@"files"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *f,NSDictionary *bindings){return [f[@"frames"] integerValue]>0;}]].count){
                clipReport=[report.stringByDeletingPathExtension stringByAppendingPathExtension:@"json"];
                if([editing[@"markers"] count] && !clipBlocked() && ok)showClips(YES);
            }
            message=(!ok || !ready)?BCTr(@"No se pudo guardar el informe completo. Revisa el disco."):issues.count?BCTr(@"Revisa las incidencias del informe"):BCTr(@"Informe de grabación listo");
            refresh();
        });
    }});
}
+ (void)waitForReports { dispatch_sync(journalQueue(),^{}); dispatch_sync(markerQueue(),^{}); }
static void refresh(void) {
    if(!panel)return;
    NSArray *rows=recent;
    for(BCRecordingJournal *j in live)if(!rows || j==live.firstObject || j->_marks.count>rows.count)rows=j.timeline;
    NSMutableString *text=[NSMutableString string];
    for(NSDictionary *m in rows.reverseObjectEnumerator){
        [text appendFormat:@"%@  %@%@   %@   %@\n",symbols()[[m[@"kind"] integerValue]],stamp([m[@"start"] doubleValue]),[m[@"back"] intValue]?[NSString stringWithFormat:@" → %@",stamp([m[@"end"] doubleValue])]:@"",m[@"label"],m[@"note"]];
    }
    list.string=text;
    summary.stringValue=message?:(live.count?BCTr(@"Grabando · marca un momento o un intervalo anterior"):BCTr(@"Inicia REC o MultiCorder para marcar momentos."));
    for(NSButton *b in buttons)b.enabled=live.count>0;
    undoButton.enabled=live.count && rows.count;
    openReport.enabled=lastReport!=nil;
    openReport.toolTip=lastReport;
    highlightsButton.enabled=!live.count;
    showXML.enabled=lastXML!=nil;
    showXML.toolTip=lastXML?:BCTr(@"Disponible al terminar una grabación de vídeo con archivos accesibles y la misma frecuencia de fotogramas.");
}
+ (void)selectBack:(NSButton *)sender {selectRange(sender.tag);}
+ (void)clicked:(NSButton *)sender { [self markAction:BCMarkerActions()[sender.tag]]; }
+ (void)undo:(id)sender {
    BCRecordingJournal *last=live.firstObject;
    if(!last)return;
    for(BCRecordingJournal *j in live)if(j->_marks.count>last->_marks.count)last=j;
    if(!last->_marks.count)return;
    NSDictionary *m=last->_marks.lastObject;
    for(BCRecordingJournal *j in live)if(j->_marks.lastObject==m){[j->_marks removeLastObject];[j checkpoint];}
    message=BCTr(@"Último marcador eliminado");refresh();
}
+ (void)revealXML:(id)sender {
    if(lastXML && [NSFileManager.defaultManager isReadableFileAtPath:lastXML]){
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:lastXML]]];
    }else{
        message=BCTr(@"No se encuentra el XML. Comprueba el disco de grabación.");
        statusUntil=NSProcessInfo.processInfo.systemUptime+8;refresh();
    }
}
+ (void)open:(id)sender {
    if(lastReport && ![NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:lastReport]]){
        message=BCTr(@"No se pudo abrir el informe. Comprueba el disco.");refresh();
    }
}
+ (void)clips:(id)sender { showClips(NO); }
+ (void)show {
    if(!panel){
        panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,560,452) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskUtilityWindow backing:NSBackingStoreBuffered defer:NO];
        panel.title=BCTr(@"Marcadores e informe de grabación");panel.releasedWhenClosed=NO;
        panel.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];[panel center];
        NSView *v=panel.contentView;
        summary=[NSTextField labelWithString:@""];summary.frame=NSMakeRect(18,410,524,24);
        summary.font=[NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];[v addSubview:summary];
        NSArray *times=@[BCTr(@"Ahora"),BCTr(@"Últimos 15 s"),BCTr(@"Últimos 30 s"),BCTr(@"Últimos 60 s"),BCTr(@"Últimos 90 s")];
        NSMutableArray *choices=[NSMutableArray array];
        for(int k=0;k<5;k++){
            NSButton *button=[NSButton buttonWithTitle:times[k] target:self action:@selector(selectBack:)];
            button.tag=k;button.identifier=times[k];button.frame=NSMakeRect(10+108*k,370,108,34);button.font=[NSFont systemFontOfSize:11];
            [v addSubview:button];[choices addObject:button];
        }
        ranges=choices;selectRange(0);
        noteField=[NSTextField textFieldWithString:@""];noteField.placeholderString=BCTr(@"Nota opcional para el próximo marcador");
        noteField.frame=NSMakeRect(18,332,524,26);[v addSubview:noteField];
        NSMutableArray *items=[NSMutableArray array];
        for(int k=0;k<6;k++){
            NSString *title=[NSString stringWithFormat:@"%@  %@",symbols()[k],labels()[k]];
            NSButton *b=[NSButton buttonWithTitle:title target:self action:@selector(clicked:)];
            b.tag=k;b.frame=NSMakeRect(13+k%3*178,288-k/3*39,178,35);
            [items addObject:b];[v addSubview:b];
        }
        buttons=items;
        NSScrollView *sv=[[NSScrollView alloc] initWithFrame:NSMakeRect(18,94,524,145)];
        sv.hasVerticalScroller=YES;sv.borderType=NSBezelBorder;
        list=[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,500,145)];
        list.editable=NO;list.verticallyResizable=YES;list.autoresizingMask=NSViewWidthSizable;
        list.textContainer.widthTracksTextView=YES;list.textContainerInset=NSMakeSize(6,8);
        list.font=[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
        sv.documentView=list;[v addSubview:sv];
        showXML=[NSButton buttonWithTitle:BCTr(@"Mostrar XML de Premiere Pro en Finder") target:self action:@selector(revealXML:)];
        showXML.frame=NSMakeRect(12,50,340,32);[v addSubview:showXML];
        highlightsButton=[NSButton buttonWithTitle:BCTr(@"Clips destacados") target:self action:@selector(clips:)];
        highlightsButton.frame=NSMakeRect(352,50,196,32);[v addSubview:highlightsButton];
        undoButton=[NSButton buttonWithTitle:BCTr(@"Deshacer último marcador") target:self action:@selector(undo:)];
        undoButton.frame=NSMakeRect(12,12,246,32);[v addSubview:undoButton];
        openReport=[NSButton buttonWithTitle:BCTr(@"Abrir último informe") target:self action:@selector(open:)];
        openReport.frame=NSMakeRect(288,12,260,32);[v addSubview:openReport];
    }
    refresh();[panel makeKeyAndOrderFront:nil];[panel makeFirstResponder:nil];
}
@end
