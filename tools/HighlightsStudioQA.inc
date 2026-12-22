#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
#import <mach/mach.h>
#import "../src/MCPServer.h"
static double BCClipMemory(void){
    task_vm_info_data_t info={0};
    mach_msg_type_number_t n=TASK_VM_INFO_COUNT;
    task_info(mach_task_self(),TASK_VM_INFO,(task_info_t)&info,&n);
    return info.phys_footprint/1048576.;
}
@implementation BCHighlights (StudioTests)
+ (int)verifyAudio:(NSString *)home {
    [self present:[home stringByAppendingPathComponent:@"quiet.mp4"] automatic:NO live:^BOOL{return NO;}];
    return [shared audioCheck:home];
}
- (int)audioCheck:(NSString *)home {
    NSLog(@"AUDIO %@ %f",normalize.title,normalize.fittingSize.width);
    if(normalize.state || !normalize.enabled || ![normalize.title hasPrefix:BCUsesEnglish()?@"Normalize":@"Normalizar"])return 221;
    NSMutableArray *plans=[NSMutableArray arrayWithObject:[self cut]];
    normalize.state=1;[self normalizationChanged:nil];[self play:nil];[self waitFace];
    NSLog(@"AUDIO %@ %@",audioInfo.stringValue,status.stringValue);
    if(!viewer.player.currentItem.audioMix || ![audioInfo.stringValue hasPrefix:BCUsesEnglish()?@"Input":@"Entrada"])return 222;
    [self stop:nil];
    [plans addObject:[self cut]];
    NSMutableDictionary *edit=[[self cut] mutableCopy];
    edit[@"cleanup"]=@[@{@"inicio":@0,@"fin":@1},@{@"inicio":@2,@"fin":@4}];
    [plans addObject:edit];
    for(NSString *name in @[@"loud",@"silent",@"peaks",@"voice",@"mute"]){
        [self loadReport:[home stringByAppendingPathComponent:[name stringByAppendingString:@".mp4"]]];
        if(normalize.state)return 223;
        normalize.state=1;[self normalizationChanged:nil];
        if([name isEqual:@"mute"])break;
        [plans addObject:[self cut]];
    }
    [self play:nil];[self waitFace];NSLog(@"AUDIO %@",status.stringValue);
    if(viewer.player || ![status.stringValue isEqual:BCTr(@"La fuente elegida no tiene audio.")])return 224;
    NSURL *dest=[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Exports"] isDirectory:YES];
    [self start:@[plans[1]] to:dest];[self stop:nil];if(levelJob || busy)return 225;
    [self start:plans to:dest];[self waitFace];NSLog(@"AUDIO %@",status.stringValue);
    return busy || [NSFileManager.defaultManager contentsOfDirectoryAtPath:dest.path error:nil].count!=plans.count?226:0;
}
+ (int)verifyChapters:(NSString *)home {
    [self present:[home stringByAppendingPathComponent:@"report.json"] automatic:NO live:^BOOL{return NO;}];
    return [shared checkChapters:home];
}
- (void)waitChapters {
    for(int i=0;i<120 && !chapterText.editable;i++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
}
- (int)checkChapters:(NSString *)home {
    BOOL recover=getenv("QA_REOPEN")!=NULL;
    if(!recover){
        [self buildTranscript];lastTranscriptKey=self.textKey;
        NSArray *titles=BCUsesEnglish()?@[@"Setting up a home studio.",@"Choosing the right camera.",@"Microphone placement.",@"Balancing audio levels.",@"Recording the interview.",@"Exporting the video."]:@[@"Preparar el estudio en casa.",@"Elegir la cámara.",@"Colocar el micrófono.",@"Ajustar los niveles de audio.",@"Grabar la entrevista.",@"Exportar el vídeo."];
        NSMutableArray *lines=[NSMutableArray array];
        for(int i=0;i<6;i++)[lines addObject:@{@"start":@(5+i*10),@"end":@(15+i*10),@"text":titles[i]}];
        transcripts[self.textKey]=lines;quietBySource[self.textKey]=@[@[@20,@24]];
    }
    [self showTranscript:nil];
    if(busy || !chapterButton.enabled)return 161;
    [paragraphs selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1,5)] byExtendingSelection:NO];
    removeQuiet.state=1;[self cleanupChanged:nil];
    [self openChapters:nil];[self waitChapters];
    fprintf(stderr,"CHAPTERS %s\n%s\n",chapterPanel.title.UTF8String,chapterText.string.UTF8String);
    if(![chapterPanel.title isEqual:BCUsesEnglish()?@"YouTube chapters":@"Capítulos de YouTube"] || !chapterCopy.enabled)return 162;
    if(recover){
        if(![chapterText.string containsString:@"00:00 Café & studio"])return 163;
        [self closeChapters:nil];return 0;
    }
    if(![chapterText.string containsString:@"00:20 "] || ![chapterText.string containsString:@"00:40 "])return 164;
    chapterScope.selectedSegment=1;[self planChapters:nil];[self waitChapters];
    fprintf(stderr,"CUT\n%s\n",chapterText.string.UTF8String);
    if(!chapterCopy.enabled || ![chapterText.string containsString:@"00:26 "])return 165;
    if(getenv("QA_CREATOR")){
        chapterText.string=[@"00:00 Café" stringByAppendingString:[chapterText.string substringFromIndex:[chapterText.string rangeOfString:@"\n"].location]];
        [self chaptersEdited:nil];[self closeChapters:nil];
        [self useText:nil];
        if(!creator.enabled || ![creator.title isEqual:BCUsesEnglish()?@"Prepare content…":@"Preparar contenido…"])return 181;
        NSDictionary *clip=[self cut],*data=[self creatorData:clip];
        NSLog(@"PACKAGE %@ %@ %@",creator.title,data[@"chapters"],data[@"duration"]);
        if(![data[@"chapters"] hasPrefix:@"00:00 Café"] || [data[@"rows"] count]!=5)return 182;
        NSMutableDictionary *tiny=clip.mutableCopy;
        [tiny removeObjectForKey:@"cleanup"];tiny[@"out"]=@17;tiny[@"captions"]=@[];
        [batch addObject:tiny];
        NSArray *buttons=[self creatorOptions:data];
        for(NSButton *b in buttons){if(!b.enabled)return 183;b.state=1;}
        NSURL *url=[NSURL fileURLWithPath:home isDirectory:YES];
        [self creatorStart:clip data:data checks:buttons parent:url];[self stop:nil];
        if(busy || creatorStage || batch.count!=1)return 184;
        [self creatorStart:clip data:data checks:buttons parent:url];[self waitFace];
        NSLog(@"PACKAGE %@",status.stringValue);
        if(busy || batch.count!=1 || ![status.stringValue hasPrefix:BCTr(@"Contenido")])return 185;
        for(NSButton *b in buttons)b.state=0;
        [buttons[3] setState:1];[self creatorStart:clip data:data checks:buttons parent:url];
        if(busy || creatorStage || batch.count!=1)return 186;
        NSArray *filtered=[self outputRows:self.textRows origin:5 ranges:@[@{@"inicio":@0,@"fin":@10},@{@"inicio":@20,@"fin":@60}]];
        if(filtered.count!=5 || [filtered[1][@"start"] doubleValue]!=10 || ![filtered[1][@"text"] isEqual:self.textRows[2][@"text"]])return 187;
        [lengths selectItemWithTag:-1];[self rangeChanged:lengths];
        NSDictionary *full=[self creatorData:[self cut]];
        if(fabs([full[@"duration"] doubleValue]-60)>.001 || [full[@"rows"] count]!=6 || ![full[@"chapters"] containsString:@"00:40 "])return 188;
        NSLog(@"PACKAGE FULL %@ %@",lengths.title,full[@"duration"]);
        return 0;
    }
    chapterScope.selectedSegment=0;[self planChapters:nil];[self waitChapters];
    NSString *original=chapterText.string.copy;
    chapterText.string=@"00:00 Bad\n00:05 Invalid\n00:10 Too short";[self chaptersEdited:nil];
    if(chapterCopy.enabled || chapterSave.enabled)return 166;
    chapterText.string=[@"00:00 Café & studio" stringByAppendingString:[original substringFromIndex:[original rangeOfString:@"\n"].location]];
    [self chaptersEdited:nil];[self copyChapters:nil];
    NSPasteboard *board=[NSPasteboard pasteboardWithName:@"BoigChaptersIsolatedQA"];
    fprintf(stderr,"COPY %d %s %s\n",chapterCopy.enabled,chapterHint.stringValue.UTF8String,chapterText.string.UTF8String);
    if(![[board stringForType:NSPasteboardTypeString] isEqual:chapterText.string])return 167;
    [board releaseGlobally];
    [self closeChapters:nil];[self finishProject:nil];return 0;
}
+ (int)verifyProject:(NSString *)home {
    NSString *mode=NSProcessInfo.processInfo.environment[@"QA_PROJECT"];
    NSString *video=[home stringByAppendingPathComponent:@"Test_PGM/0001.mp4"];
    [self present:[mode isEqual:@"write"]?video:nil automatic:NO live:^BOOL{return NO;}];
    return [shared checkProject:mode home:home];
}
- (int)checkProject:(NSString *)mode home:(NSString *)home {
    fprintf(stderr,"OPEN %s %s\n",panel.subtitle.UTF8String,projectFile.UTF8String);
    if([mode isEqual:@"missing"])return !loaded && !batch.count?0:91;
    if(!loaded || ![projectFile hasPrefix:home])return 92;
    if([mode isEqual:@"changed"])return !batch.count && !captions.count && !transcripts.count?0:93;
    if([mode isEqual:@"write"]){
        [self buildTranscript];lastTranscriptKey=self.textKey;
        transcripts[self.textKey]=[@[@{@"start":@0,@"end":@1,@"text":@"Original"},@{@"start":@2,@"end":@3,@"text":@"Segunda frase"}] mutableCopy];
        quietBySource[self.textKey]=@[@[@1,@2]];
        [self showTranscript:nil];
        [paragraphs selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,2)] byExtendingSelection:NO];
        removeQuiet.state=1;removeFiller.state=1;removeTakes.state=1;[protectedTakes addObject:@0];[self cleanupChanged:nil];
        [self tableView:paragraphs setObjectValue:@"Corrección café" forTableColumn:paragraphs.tableColumns[1] row:0];
        [self useText:applyText];portrait.state=1;zoom.doubleValue=1.25;[self adjust:zoom];
        facePath=@[@[@0,@.42,@.5],@[@1,@.55,@.5]];
        [self enqueue:nil];
        for(int i=0;i<80 && !BCProjectRead(projectFile);i++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        if(!BCProjectRead(projectFile))return 94;
        line.stringValue=@"Final caption";[self editCaption:nil];
        for(int i=0;i<80 && ![BCProjectRead(projectFile)[@"subtitles"][0][@"text"] isEqual:@"Final caption"];i++)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        if(![BCProjectRead(projectFile)[@"subtitles"][0][@"text"] isEqual:@"Final caption"])return 95;
        fprintf(stderr,"SAVED %s\n",panel.subtitle.UTF8String);fflush(stderr);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:10]];return 96;
    }
    if([mode isEqual:@"empty"])return batch.count?97:0;
    BOOL backup=[mode isEqual:@"backup"];
    if(![panel.subtitle isEqual:backup?BCTr(@"Proyecto recuperado de la copia anterior"):BCTr(@"Proyecto recuperado")])return 98;
    if(![self.textRows.firstObject[@"text"] isEqual:@"Corrección café"] || ![captions.firstObject[@"text"] isEqual:backup?@"Corrección café":@"Final caption"])return 99;
    if(!portrait.state || zoom.doubleValue!=1.25 || facePath.count!=2 || cleanParts.count!=2 || batch.count!=1 || grant || busy || viewer.player)return 100;
    [self showTranscript:nil];
    if(!removeTakes.state || ![protectedTakes containsObject:@0] || !removeQuiet.state || !removeFiller.state || paragraphs.numberOfSelectedRows!=2 || speech || busy)return 101;
    if(![mode isEqual:@"export"])return 0;
    [transcriptPanel orderOut:nil];
    [self start:batch.copy to:[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Exports"] isDirectory:YES]];
    [self waitFace];
    if(busy || batch.count)return 102;
    [panel close];return 0;
}
+ (int)verifyFaces:(NSString *)home {
    [self present:[home stringByAppendingPathComponent:@"Test_PGM/0001.mp4"] automatic:NO live:^BOOL{return NO;}];
    return [shared checkFaces:home];
}
- (void)waitFace {
    for(int n=0;n<400 && busy;n++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
}
- (int)checkFaces:(NSString *)home {
    if(follow.enabled || facePath || ![follow.title isEqual:BCUsesEnglish()?@"Track face":@"Seguir rostro"])return 201;
    portrait.state=1;[self adjust:portrait];horizontal.doubleValue=.25;
    if(!follow.enabled || faceJob)return 202;
    [self trackFace:nil];[self waitFace];
    fprintf(stderr,"FACE %s count=%ld %s\n",status.stringValue.UTF8String,(long)facePath.count,facePath.description.UTF8String);
    if(busy || facePath.count<10 || horizontal.enabled || !viewer.player)return 203;
    [viewer.player pause];
    AVVideoComposition *vc=viewer.player.currentItem.videoComposition;
    if(!CGSizeEqualToSize(vc.renderSize,CGSizeMake(1080,1920)))return 204;
    AVVideoCompositionInstruction *inst=(AVVideoCompositionInstruction *)vc.instructions.firstObject;
    AVVideoCompositionLayerInstruction *layer=inst.layerInstructions.firstObject;
    for(int i=1;i<=3;i++){
        CGAffineTransform m;
        if(![layer getTransformRampForTime:sec(i) startTransform:&m endTransform:NULL timeRange:NULL])return 205;
        fprintf(stderr,"PREVIEW %d %.5f %.5f\n",i,m.a,m.tx);
    }
    [self enqueue:nil];[self trackFace:nil];
    if(facePath || !horizontal.enabled || horizontal.doubleValue!=.25 || ![batch.firstObject[@"faces"] count])return 206;
    [self start:batch.copy to:[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Exports"] isDirectory:YES]];
    [self waitFace];if(busy || batch.count)return 207;
    [self loadReport:[home stringByAppendingPathComponent:@"blank.mp4"]];
    portrait.state=1;[self adjust:portrait];horizontal.doubleValue=.7;
    [self trackFace:nil];[self waitFace];
    fprintf(stderr,"EMPTY %s\n",status.stringValue.UTF8String);
    if(facePath || busy || horizontal.doubleValue!=.7 || ![status.stringValue hasPrefix:BCUsesEnglish()?@"No faces":@"No se detectaron"])return 208;
    [self trackFace:nil];[BCHighlights interrupt];if(busy || faceJob || facePath)return 209;
    [panel close];return 0;
}
+ (int)verifyTranscript:(NSString *)home {
    [self present:[home stringByAppendingPathComponent:@"report.json"] automatic:NO live:^BOOL{return NO;}];
    return [shared checkTranscript:home];
}
- (int)checkTranscript:(NSString *)home {
    if(![markers.firstObject[@"unmarked"] boolValue] || !transcriptButton.enabled)return 231;
    [self showTranscript:nil];
    for(int n=0;n<1000 && busy;n++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    fprintf(stderr,"TEXT %s %s %s\n",transcriptPanel.title.UTF8String,transcriptInfo.stringValue.UTF8String,[self textDocument:NO].UTF8String);
    BOOL cleaning=getenv("QA_CLEAN")!=NULL;
    double expected=0;
    BOOL moments=getenv("QA_MOMENTS")!=NULL;
    BOOL takes=getenv("QA_TAKES")!=NULL;
    if(takes){
        if(busy || removeTakes.state || self.textRows.count<2)return 151;
        NSIndexSet *all=[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,self.textRows.count)];
        [paragraphs selectRowIndexes:all byExtendingSelection:NO];
        removeTakes.state=1;[self cleanupChanged:nil];
        fprintf(stderr,"TAKES %s %s\n",removeTakes.title.UTF8String,takeMenu.itemTitles.description.UTF8String);
        if(!takeMenu.enabled || takeMenu.numberOfItems<2)return 152;
        [takeMenu selectItemAtIndex:1];[self reviewTake:takeMenu];
        if(!protectedTakes.count)return 153;
        [self useText:applyText];
        if(cleanParts)return 154;
        [self showTranscript:nil];[takeMenu selectItemAtIndex:1];[self reviewTake:takeMenu];
        if(protectedTakes.count)return 155;
        [self useText:applyText];if(!cleanParts.count || !captions.count || captions.count>=self.textRows.count)return 156;
        expected=[self editedTime:1e6 parts:cleanParts];
        fprintf(stderr,"EDIT %.3f %s\n",expected,[[captions valueForKey:@"text"] componentsJoinedByString:@" "].UTF8String);
        [self showTranscript:nil];removeTakes.state=0;[self cleanupChanged:nil];[self useText:applyText];
        if(cleanParts || captions.count!=self.textRows.count)return 157;
        [self showTranscript:nil];removeTakes.state=1;[self cleanupChanged:nil];
    }else if(moments){
        for(int i=0;i<80 && !momentMenu.enabled;i++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        fprintf(stderr,"PICKS %s %s\n",momentMenu.accessibilityLabel.UTF8String,momentMenu.itemTitles.description.UTF8String);
        if(!momentMenu.enabled || momentMenu.numberOfItems>6 || ![momentMenu.accessibilityLabel isEqual:BCUsesEnglish()?@"Highlights":@"Momentos destacados"])return 246;
        [momentMenu selectItemAtIndex:1];[self chooseMoment:nil];
        NSDictionary *pick=momentMenu.selectedItem.representedObject;
        expected=[pick[@"end"] doubleValue]-[pick[@"start"] doubleValue];
        fprintf(stderr,"PICK %.3f %.3f %s\n",[pick[@"start"] doubleValue],expected,momentMenu.title.UTF8String);
        if(expected<8 || expected>60 || paragraphs.numberOfSelectedRows<2 || !playText.enabled)return 247;
    }else if(cleaning){
        if(busy || self.textRows.count<3 || removeQuiet.state || removeFiller.state)return 241;
        NSIndexSet *all=[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,self.textRows.count)];
        [paragraphs selectRowIndexes:all byExtendingSelection:NO];
        for(int mask=0;mask<=3;mask++){
            removeQuiet.state=(mask&1)!=0;removeFiller.state=(mask&2)!=0;
            [self cleanupChanged:nil];
            fprintf(stderr,"MASK %d %s %s\n",mask,transcriptInfo.stringValue.UTF8String,[self keptRanges:all].description.UTF8String);
            [self useText:applyText];
            if(!!cleanParts!=(mask!=0))return 242;
            if(captions.count!=self.textRows.count-((mask&2)?1:0))return 243;
            if(mask!=3)[self showTranscript:nil];
        }
        expected=[self editedTime:1e6 parts:cleanParts];
        [self showTranscript:nil];removeQuiet.state=removeFiller.state=0;[self useText:applyText];
        if(cleanParts || captions.count!=self.textRows.count)return 244;
        [self showTranscript:nil];removeQuiet.state=removeFiller.state=1;
    }else{
    if(busy || self.textRows.count<2 || [self.textRows.lastObject[@"end"] doubleValue]<=90)return 232;
    if(![transcriptPanel.title hasPrefix:BCUsesEnglish()?@"Full transcript":@"Transcripción completa"])return 233;
    searchText.stringValue=BCUsesEnglish()?@"this video":@"este video";[self findText:searchText];
    if(!paragraphs.numberOfSelectedRows)return 234;
    NSIndexSet *selection=paragraphs.selectedRowIndexes;
    [self tableView:paragraphs setObjectValue:BCUsesEnglish()?@"Edited text":@"Texto corregido" forTableColumn:paragraphs.tableColumns[1] row:0];
    for(int i=0;i<2;i++)if(![[self textDocument:i] writeToFile:[home stringByAppendingPathComponent:i?@"Full.srt":@"Full.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil])return 235;
    [paragraphs selectRowIndexes:selection byExtendingSelection:NO];
    }
    [self useText:playText];
    for(int n=0;n<140 && viewer.player.currentItem.status!=AVPlayerItemStatusReadyToPlay;n++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    if(!viewer.player || viewer.player.currentItem.status!=AVPlayerItemStatusReadyToPlay || !captions.count || [captions.firstObject[@"start"] doubleValue]!=0)return 236;
    if((cleaning || moments || takes) && fabs(CMTimeGetSeconds(viewer.player.currentItem.duration)-expected)>.04)return 245;
    [viewer.player pause];[self enqueue:nil];portrait.state=NSControlStateValueOn;[self adjust:portrait];[self enqueue:nil];
    if(batch.count!=2)return 237;
    [self start:batch.copy to:[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Exports"] isDirectory:YES]];
    for(int n=0;n<500 && busy;n++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    if(busy || batch.count)return 238;
    [self loadReport:[home stringByAppendingPathComponent:@"Test_PGM/0001.mp4"]];
    [self showTranscript:nil];if(!busy)return 239;
    [BCHighlights interrupt];if(busy || speech || self.textRows.count)return 240;
    [panel close];return 0;
}
+ (int)verifyAfterRecording:(NSString *)home {
    NSDate *timeout=[NSDate dateWithTimeIntervalSinceNow:8];
    while(!shared || !shared->panel.visible){
        if(timeout.timeIntervalSinceNow<=0)return 201;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    }
    return [shared verifyStudio:home];
}
- (int)verifyStudio:(NSString *)home {
    fprintf(stderr,"CLIPS auto marks=%ld sources=%ld RAM=%.1f\n",(long)markers.count,(long)keys.count,BCClipMemory());
    if(!markers.count || !keys.count || ![keys.firstObject hasSuffix:@"_PGM"])return 202;
    [marks selectItemAtIndex:marks.numberOfItems-1];[self markChanged:nil];
    begin.stringValue=@"1.000";finish.stringValue=@"4.000";
    if(getenv("QA_SHORTS")){
        if(![BCMCPServer.socketPath.stringByResolvingSymlinksInPath hasPrefix:[home stringByAppendingString:@"/"]])return 221;
        [BCMCPServer.shared start];
        if(![[BCHighlights shorts:@"shorts_clip" args:@{}][@"error"] boolValue])return 222;
        captions=[@[@{@"start":@0,@"end":@1.5,@"text":@"Uno"},@{@"start":@1.5,@"end":@3,@"text":@"Dos"}] mutableCopy];
        captionOn.state=1;[self update];[share performClick:nil];
        if(!grant)return 223;
        fprintf(stderr,"SHORTS ready\n");
        for(int i=0;i<1200;i++){
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
            if([NSFileManager.defaultManager fileExistsAtPath:[home stringByAppendingPathComponent:@"done"]])break;
        }
        if(![shortState[@"status"] isEqual:@"ready"])return 224;
        [share performClick:nil];
        if(grant || ![[BCHighlights shorts:@"shorts_clip" args:@{}][@"error"] boolValue])return 225;
        [panel close];return 0;
    }
    if(getenv("QA_CAPTIONS")){
        [self generate:nil];
        for(int i=0;i<1200 && busy;i++)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        fprintf(stderr,"CLIPS captions=%ld %s %s\n",(long)captions.count,line.stringValue.UTF8String,status.stringValue.UTF8String);
        if(!captions.count || !captionOn.state || !viewer.player)return 209;
        line.stringValue=BCUsesEnglish()?@"Edited captions":@"Subtítulos corregidos";
        [self editCaption:nil];
        [self chooseCue:cue];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
        [self displayCaption:nil];
        if(subtitle.hidden || ![subtitle.stringValue isEqual:line.stringValue])return 210;
        captionOn.state=NSControlStateValueOff;[self enqueue:nil];
        captionOn.state=NSControlStateValueOn;
        [self enqueue:nil];
    }else [self enqueue:nil];
    portrait.state=NSControlStateValueOn;
    [self adjust:portrait];[self play:nil];
    for(int i=0;i<140 && viewer.player.currentItem.status!=AVPlayerItemStatusReadyToPlay;i++)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    if(!viewer.player || viewer.player.currentItem.status!=AVPlayerItemStatusReadyToPlay)return 203;
    [viewer.player pause];
    horizontal.doubleValue=0;zoom.doubleValue=1.5;vertical.doubleValue=.7;[self adjust:zoom];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
    if(!CGSizeEqualToSize(viewer.player.currentItem.videoComposition.renderSize,CGSizeMake(1080,1920)))return 204;
    fprintf(stderr,"CLIPS preview RAM=%.1f\n",BCClipMemory());
    [self enqueue:nil];
    if(!getenv("QA_CAPTIONS")){horizontal.doubleValue=1;[self enqueue:nil];}
    if(getenv("QA_CAPTIONS")){if(batch.count!=3 || [batch[0][@"captions"] count] || ![batch[2][@"captions"] count])return 211;}else if(batch.count!=3 || [batch[0][@"portrait"] boolValue] || [batch[1][@"x"] doubleValue]!=0 || [batch[2][@"x"] doubleValue]!=1)return 205;
    [self recenter:nil];
    if(horizontal.doubleValue!=.5 || vertical.doubleValue!=.5 || zoom.doubleValue!=1)return 206;
    NSURL *out=[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Exports"] isDirectory:YES];
    if(![NSFileManager.defaultManager createDirectoryAtURL:out withIntermediateDirectories:YES attributes:nil error:nil])return 207;
    [self start:batch.copy to:out];
    double peak=0;
    for(int i=0;i<1500 && busy;i++){@autoreleasepool{
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.04]];
        peak=MAX(peak,BCClipMemory());
    }}
    fprintf(stderr,"CLIPS export RAM=%.1f %s\n",peak,status.stringValue.UTF8String);
    if(busy || batch.count || [NSFileManager.defaultManager contentsOfDirectoryAtPath:out.path error:nil].count!=3)return 208;
    [panel close];return 0;
}
@end
#endif
