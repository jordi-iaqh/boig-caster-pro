// A cut's ranges are relative to its source in-point. Convert to the final timeline once.
- (NSArray *)outputRows:(NSArray *)rows origin:(double)origin ranges:(NSArray *)ranges {
    NSMutableArray *result=[NSMutableArray array];
    // Binary search for the first span ending after each phrase boundary.
    NSMutableArray *offsets=[NSMutableArray array];double total=0;
    for(NSDictionary *r in ranges){
        [offsets addObject:@(total)];total+=[r[@"fin"] doubleValue]-[r[@"inicio"] doubleValue];
    }
    double (^map)(double)=^double(double t){
        NSUInteger lo=0,hi=ranges.count;
        while(lo<hi){
            NSUInteger mid=lo+(hi-lo)/2;
            if([ranges[mid][@"fin"] doubleValue]<=t)lo=mid+1;else hi=mid;
        }
        return lo==ranges.count?total:[offsets[lo] doubleValue]+MAX(0,t-[ranges[lo][@"inicio"] doubleValue]);
    };
    for(NSDictionary *r in rows){
        double a=map([r[@"start"] doubleValue]-origin),b=map([r[@"end"] doubleValue]-origin);
        if(llround(b*1000)<=llround(a*1000))continue;
        NSMutableDictionary *entry=r.mutableCopy;entry[@"start"]=@(a);entry[@"end"]=@(b);
        [result addObject:entry.copy];
    }
    return result.copy;
}
- (NSString *)draftKey:(NSInteger)scope origin:(double)origin ranges:(NSArray *)ranges {
    NSMutableArray *identity=[NSMutableArray arrayWithObjects:self.textKey,@(scope),@(origin),nil];
    for(NSDictionary *part in ranges)[identity addObject:@[part[@"inicio"],part[@"fin"]]];
    return BCProjectDigest(BCProjectData(identity));
}
- (NSString *)outputChapters:(NSArray *)rows markers:(NSArray *)sourceMarks origin:(double)a ranges:(NSArray *)ranges duration:(double)duration {
    NSMutableArray *mapped=[NSMutableArray array];
    for(NSDictionary *m in sourceMarks){
        NSNumber *t=m[@"start"]?:m[@"end"];if(!t)continue;
        double time=BCChapterMap(ranges,t.doubleValue-a);
        if(time<0)continue;
        NSMutableDictionary *copy=m.mutableCopy;copy[@"start"]=@(time);[mapped addObject:copy];
    }
    return BCChapterPlan(rows,mapped,0,@[@{@"inicio":@0,@"fin":@(duration)}],duration);
}
- (NSDictionary *)creatorData:(NSDictionary *)cut {
    double a=[cut[@"in"] doubleValue],d=[cut[@"out"] doubleValue]-a;
    NSArray *ranges=cut[@"cleanup"]?:@[@{@"inicio":@0,@"fin":@(d)}];
    double duration=[self editedTime:DBL_MAX parts:ranges];
    NSArray *rows=captions.count?captions.copy:[self outputRows:self.textRows origin:a ranges:ranges];
    NSString *draft=chapterDrafts[[self draftKey:1 origin:a ranges:ranges]];
    NSArray *files=cut[@"files"];
    double origin=[files.firstObject[@"start"] doubleValue];
    double full=[files.lastObject[@"start"] doubleValue]+[files.lastObject[@"duration"] doubleValue]-origin;
    if(!draft && !cut[@"cleanup"] && fabs(a-origin)<.00051 && fabs(full-d)<.00051)
        draft=chapterDrafts[[self draftKey:0 origin:origin ranges:@[@{@"inicio":@0,@"fin":@(full)}]]];
    NSString *chapters=draft?:[self outputChapters:rows markers:markers origin:a ranges:ranges duration:duration];
    return @{@"rows":rows,@"chapters":BCChapterValid(chapters,duration)?chapters:@"",@"duration":@(duration)};
}
- (NSArray *)creatorOptions:(NSDictionary *)data {
    NSArray *titles=@[BCTr(@"Vídeo principal · encuadre original"),batch.count?BCTr(@"Verticales 9:16 · todos los clips del lote"):BCTr(@"Vertical 9:16 · tramo actual"),BCTr(@"Normalizar audio para redes · −16 LUFS"),BCTr(@"Subtítulos SRT"),BCTr(@"Transcripción TXT"),BCTr(@"Capítulos de YouTube"),BCTr(@"Podcast · audio M4A"),BCTr(@"Tres fotogramas para miniaturas · JPEG")];
    NSMutableArray *checks=[NSMutableArray array];
    for(NSInteger i=0;i<titles.count;i++){
        NSButton *b=[NSButton checkboxWithTitle:titles[i] target:self action:@selector(estimateCreator:)];
        b.frame=NSMakeRect(0,230-27*i,414,25);
        b.enabled=(i==5)?[data[@"chapters"] length]>0:(i==3 || i==4)?[data[@"rows"] count]>0:YES;
        b.state=b.enabled && (i==0 || (i==2 && normalize.state) || (i>=3 && i<=5));
        [checks addObject:b];
    }
    return checks;
}
- (void)estimateCreator:(id)sender {
    double seconds=[creatorDataSet[@"duration"] doubleValue];
    double video=[creatorChecks[0] state]?seconds:0;
    if([creatorChecks[1] state]){
        if(!batch.count)video+=seconds;
        for(NSDictionary *clip in batch)video+=clip[@"cleanup"]?[self editedTime:DBL_MAX parts:clip[@"cleanup"]]:[clip[@"out"] doubleValue]-[clip[@"in"] doubleValue];
    }
    double bytes=video*1500000+([creatorChecks[6] state]?seconds*32000:0)+([creatorChecks[7] state]?6000000:0);
    bytes+=([creatorChecks[3] state]+[creatorChecks[4] state])*[creatorDataSet[@"rows"] count]*256+([creatorChecks[5] state]?4096:0);
    creatorSize.stringValue=[NSString stringWithFormat:BCTr(@"Estimación orientativa · %@ · vídeo a 12 Mbps"),[NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile]];
}
- (void)prepareCreator:(id)sender {
    if(busy || isLive())return;
    [panel makeFirstResponder:nil];
    NSDictionary *cut=[self cut];if(!cut)return;
    creatorDataSet=[self creatorData:cut];creatorChecks=[self creatorOptions:creatorDataSet];
    NSAlert *alert=[NSAlert new];alert.messageText=[NSString stringWithFormat:BCTr(@"Preparar contenido · %@"),clockText([creatorDataSet[@"duration"] doubleValue])];
    alert.informativeText=BCTr(@"Se usará el tramo actual. Los textos requieren transcripción y los capítulos, al menos 30 s y tiempos válidos. La normalización se aplica a todos los archivos de audio y vídeo elegidos.");
    NSView *v=[[NSView alloc]initWithFrame:NSMakeRect(0,0,420,260)];
    for(NSButton *b in creatorChecks)[v addSubview:b];
    creatorSize=[NSTextField labelWithString:@""];creatorSize.frame=NSMakeRect(0,4,418,24);
    [v addSubview:creatorSize];[self estimateCreator:nil];alert.accessoryView=v;
    [alert addButtonWithTitle:BCTr(@"Elegir carpeta…")];[alert addButtonWithTitle:BCTr(@"Cancelar")];
    if([alert runModal]==NSAlertFirstButtonReturn && !busy && !isLive()){
        NSOpenPanel *p=NSOpenPanel.openPanel;p.canChooseDirectories=YES;p.canChooseFiles=NO;p.canCreateDirectories=YES;
        if([p runModal]==NSModalResponseOK)[self creatorStart:cut data:creatorDataSet checks:creatorChecks parent:p.URL];
    }
    creatorChecks=nil;creatorDataSet=nil;creatorSize=nil;
}
- (void)creatorStart:(NSDictionary *)cut data:(NSDictionary *)data checks:(NSArray *)checks parent:(NSURL *)parent {
    if(busy || isLive() || !parent)return;
    NSMutableArray *plans=[NSMutableArray array];
    BOOL normal=[checks[2] state];
    void (^addPlan)(NSDictionary *,NSString *,NSString *)=^(NSDictionary *source,NSString *kind,NSString *file){
        NSMutableDictionary *plan=source.mutableCopy;
        plan[@"packageKind"]=kind;plan[@"relative"]=file;
        if(source==cut && normal && ![kind isEqual:@"images"])plan[@"mainAudio"]=@YES;
        plan[@"portrait"]=@([kind isEqual:@"vertical"]);plan[@"normalize"]=@(normal && ![kind isEqual:@"images"]);
        [plans addObject:plan];
    };
    if([checks[0] state])addPlan(cut,@"video",@"YouTube/Video.mp4");
    if([checks[1] state]){
        NSInteger n=0;
        for(NSDictionary *clip in batch.count?batch:@[cut])
            addPlan(clip,@"vertical",[NSString stringWithFormat:@"Shorts/Clip-%03ld.mp4",(long)++n]);
    }
    if([checks[6] state])addPlan(cut,@"audio",@"Podcast/Podcast.m4a");
    if([checks[7] state])addPlan(cut,@"images",@"JPEG");
    NSMutableDictionary *docs=[NSMutableDictionary dictionary];
    if([checks[3] state])docs[@"YouTube/Video.srt"]=[self documentRows:data[@"rows"] srt:YES];
    if([checks[4] state])docs[@"TXT/Transcript.txt"]=[self documentRows:data[@"rows"] srt:NO];
    if([checks[5] state])docs[@"YouTube/Chapters.txt"]=data[@"chapters"];
    if(!plans.count && !docs.count){status.stringValue=BCTr(@"Elige al menos un archivo para exportar.");return;}
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *tmp=[parent URLByAppendingPathComponent:[@".boig-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    NSError *err=nil;
    if(![fm createDirectoryAtURL:tmp withIntermediateDirectories:NO attributes:nil error:&err]){status.stringValue=err.localizedDescription;return;}
    creatorStage=tmp;
    NSMutableSet *dirs=[NSMutableSet set];
    for(NSString *name in docs)[dirs addObject:name.stringByDeletingLastPathComponent];
    for(NSDictionary *plan in plans)[dirs addObject:[plan[@"packageKind"] isEqual:@"images"]?@"JPEG":[plan[@"relative"] stringByDeletingLastPathComponent]];
    for(NSString *dir in dirs)if(![fm createDirectoryAtURL:[tmp URLByAppendingPathComponent:dir] withIntermediateDirectories:NO attributes:nil error:&err]){[self fail:err.localizedDescription];return;}
    for(NSString *file in docs)if(![docs[file] writeToURL:[tmp URLByAppendingPathComponent:file] atomically:YES encoding:NSUTF8StringEncoding error:&err]){[self fail:err.localizedDescription];return;}
    NSUInteger copies=0;
    for(NSDictionary *plan in plans)if(plan[@"mainAudio"])copies++;
    reuseMainAudio=copies>1;
    [self start:plans to:tmp];
    if(!busy && creatorStage)[self stop:nil];
}
- (void)finishCreator {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *parent=creatorStage.URLByDeletingLastPathComponent;
    NSString *base=BCTr(@"Contenido");
    for(int i=0;i<10000;i++){
        NSURL *target=[parent URLByAppendingPathComponent:i?[NSString stringWithFormat:@"%@-%d",base,i]:base isDirectory:YES];
        if([fm fileExistsAtPath:target.path])continue;
        NSError *error=nil;
        if(![fm moveItemAtURL:creatorStage toURL:target error:&error]){[self fail:error.localizedDescription];return;}
        creatorStage=nil;[self stop:nil];
        status.stringValue=[NSString stringWithFormat:BCTr(@"Contenido preparado · %@"),target.path];return;
    }
    [self fail:BCTr(@"Elige otra carpeta de destino.")];
}
- (void)creatorImages:(AVComposition *)mix token:(NSUInteger)token {
    NSURL *dir=[creatorStage URLByAppendingPathComponent:@"JPEG"];
    AVAssetImageGenerator *g=[[AVAssetImageGenerator alloc]initWithAsset:mix];
    g.appliesPreferredTrackTransform=YES;g.maximumSize=CGSizeMake(1920,1920);
    g.requestedTimeToleranceBefore=g.requestedTimeToleranceAfter=kCMTimeZero;
    NSProgress *task=[NSProgress progressWithTotalUnitCount:3];levelJob=task;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSError *err=nil;int i=0;
        for(;i<3 && !task.cancelled;i++){@autoreleasepool{
            CGImageRef image=[g copyCGImageAtTime:sec(CMTimeGetSeconds(mix.duration)*(.15+.35*i)) actualTime:nil error:&err];
            if(!image)break;
            NSBitmapImageRep *bitmap=[[NSBitmapImageRep alloc]initWithCGImage:image];CGImageRelease(image);
            NSData *jpeg=[bitmap representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.9}];
            if(![jpeg writeToURL:[dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%d.jpg",i+1]] options:NSDataWritingAtomic error:&err])break;
        }}
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->serial)return;
            if(i!=3){[self fail:err.localizedDescription?:BCInvalidClipMedia()];return;}
            self->index++;[self next];
        });
    });
}
