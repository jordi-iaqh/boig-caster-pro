#import "../src/Podcast.h"
#import "../src/Highlights.h"
@interface BCHighlights (StudioTests)
+ (int)verifyAudio:(NSString *)home;
+ (int)verifyChapters:(NSString *)home;
+ (int)verifyProject:(NSString *)home;
+ (int)verifyFaces:(NSString *)home;
+ (int)verifyTranscript:(NSString *)home;
+ (int)verifyAfterRecording:(NSString *)home;
@end
#include "MemoryQA.inc"
#import "../src/LoadPlan.h"
#import "../src/StreamDeckAPI.h"
#import "../src/RecordingJournal.h"
#import "../src/Shortcuts.h"
#import "../src/RecordingPlan.h"
#import "../src/StudioSettings.h"
#import "../src/OutputEditor.h"
@interface MRStudioSettings (QAApply)
- (BOOL)applyPage;
@end
@interface MROutputEditor (QAApply)
- (void)save;
@end
#import "../src/Portrait.h"
// Private, opt-in harness. Never compiled into release builds.
#import "../src/ProductionProfile.h"
#import "../src/Recovery.h"
#import "../src/StudioCheck.h"
@interface BCStudioCheck (Testing)
- (BOOL)verifyStudio:(NSString *)home;
@end
static int BCStress(void)
{
    NSDictionary *env=NSProcessInfo.processInfo.environment;
    NSString *home=NSHomeDirectory().stringByResolvingSymlinksInPath;
    NSFileManager *fm=NSFileManager.defaultManager;
    if (!([home hasPrefix:@"/private/tmp/"] || [home hasPrefix:@"/tmp/"]) || ![home hasSuffix:@"/isolated-qa"] ||
        ![home isEqual:[env[@"CFFIXED_USER_HOME"] stringByResolvingSymlinksInPath]] ||
        ![fm fileExistsAtPath:[home stringByAppendingPathComponent:@"QA_ONLY"]]) return 90;
    if(env[@"QA_PERF"]){
        extern BOOL BCCheckMeterRefresh(void);
        if(!BCCheckMeterRefresh() || ![BCLoadPlan selfTest])return 211;
        fprintf(stderr,"METER_REFRESH OK\n");
        return 0;
    }
    if(env[@"QA_AUDIO"])return [BCHighlights verifyAudio:home];
    if(env[@"QA_CHAPTERS"])return [BCHighlights verifyChapters:home];
    if(env[@"QA_PROJECT"])return [BCHighlights verifyProject:home];
    if([env[@"QA_FACES"] boolValue])return [BCHighlights verifyFaces:home];
    if([env[@"QA_TRANSCRIPT"] boolValue])return [BCHighlights verifyTranscript:home];
    if([env[@"QA_MEMORY"] boolValue])return memoryQA(home);
    if (![BCLoadPlan selfTest] || ![BCEncoderWatch selfTest]) return 151;
    MREngine *e=MREngine.shared;
    if (![e.supportDir.stringByResolvingSymlinksInPath hasPrefix:[home stringByAppendingString:@"/"]]) return 91;
    if([env[@"QA_REPORT_ONLY"] boolValue]){
        NSString *root=[home stringByAppendingPathComponent:@"Movies"];
        NSMutableArray *files=[NSMutableArray array];
        for(NSString *folder in [fm contentsOfDirectoryAtPath:root error:nil]){
            NSString *dir=[root stringByAppendingPathComponent:folder];
            for(NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]){
                if(![f hasPrefix:@"0001."])continue;
                NSString *path=[dir stringByAppendingPathComponent:f];
                if(![path.stringByResolvingSymlinksInPath hasPrefix:[root stringByAppendingString:@"/"]])return 137;
                if([folder hasSuffix:@"_PGM"])[files insertObject:path atIndex:0];else [files addObject:path];
            }
        }
        if(!files.count)return 138;
        // Replay a pair of reference timelines in the isolated QA directory.
        if([env[@"QA_REPLAY_REPORT"] boolValue]){
            NSDictionary *fixture=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:@"timeline.json"]] options:0 error:NULL];
            if(files.count<2 || ![fixture[@"marks"] count])return 139;
            BCRecordingJournal *pg=[BCRecordingJournal begin:@[files.firstObject] blocks:YES reference:NULL];
            [files removeObjectAtIndex:0];
            BCRecordingJournal *mc=[BCRecordingJournal begin:files blocks:YES reference:NULL];
            for(BCRecordingJournal *rec in @[pg,mc]){
                [rec setValue:rec==pg?@1000000000:@(1000000000ULL+[fixture[@"offset"] unsignedLongLongValue]) forKey:@"fallback"];
                [rec setValue:[fixture[@"marks"] mutableCopy] forKey:@"marks"];
            }
            [mc finishWithDrops:NSNotFound failed:NO];[pg finishWithDrops:NSNotFound failed:NO];
            [BCRecordingJournal waitForReports];return 0;
        }
        BCRecordingJournal *j=[BCRecordingJournal begin:files blocks:YES reference:NULL];
        [j finishWithDrops:NSNotFound failed:NO];
        [BCRecordingJournal waitForReports];
        return 0;
    }
    NSString *err=nil, *signal=[home stringByAppendingPathComponent:@"signal.mp4"];
    int height=[env[@"QA_HEIGHT"] intValue], duration=[env[@"QA_SECONDS"] intValue], port=[env[@"QA_PORT"] intValue];
    if (![fm fileExistsAtPath:signal] || (height!=1080 && height!=2160) || duration<1 || duration>43200) return 92;
    [fm createDirectoryAtPath:e.supportDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSMutableDictionary *s=[MREngine.defaultGeneralSettings mutableCopy];
    s[@"height"]=@(height); s[@"defaultHeadphones"]=@NO; s[@"waveMaster"]=@YES;
    NSString *fmt=height>1080 ? @"HEVC / MP4" : @"H.264 / MP4";
    s[@"pgmFormat"]=[env[@"QA_REVERSE"] boolValue]?@"Desactivado":fmt;
    if (![MREngine saveGeneralSettings:s] || ![e startWithError:&err]) {fprintf(stderr,"START %s\n",err.UTF8String);return 2;}
    BOOL dual=[env[@"QA_DUAL"] boolValue];
    NSDictionary *rec=@{@"folder":@"", @"format":fmt,@"quality":@"Estándar",@"fileKbps":dual?@6000:@0,@"avcProfile":dual?@"baseline":@"auto",@"segmentMinutes":dual?@15:@5,@"audioBus":@"Master",@"resolution":@(height)};
    if(env[@"QA_SPLIT_SECONDS"]){
        NSMutableDictionary *probe=rec.mutableCopy;
        probe[@"fileKbps"]=@6000;
        probe[@"segmentMinutes"]=[env[@"QA_SPLIT_SECONDS"] integerValue]?@15:@0;
        rec=probe;
    }
    // Optional real disk QA. Keep preferences in the isolated home and accept
    // only a fresh, explicitly marked test folder on a mounted volume.
    NSString *disk=env[@"QA_DISK_FOLDER"];
    if(disk.length){
        if(![disk hasPrefix:@"/Volumes/"] || ![disk isEqual:disk.stringByResolvingSymlinksInPath] ||
           ![disk.lastPathComponent hasPrefix:@"BC-QA-"] ||
           ![[fm contentsOfDirectoryAtPath:disk error:nil] isEqual:@[@"QA_ONLY"]])return 93;
        NSMutableDictionary *real=rec.mutableCopy;
        real[@"folder"]=disk;real[@"fileKbps"]=@6000;real[@"segmentMinutes"]=@5;
        rec=real;
    }
    if (![e saveRecordSettings:rec])return 93;
    NSString *actualFolder=e.recordDir.stringByResolvingSymlinksInPath;
    if (disk.length ? ![actualFolder isEqual:disk] : ![actualFolder hasPrefix:[home stringByAppendingString:@"/"]]) return 93;
    BOOL profile=[BCProductionProfile apply:[BCProductionProfile snapshot:e] engine:e error:&err];
    NSMutableDictionary *alternate=rec.mutableCopy;
    alternate[@"audioBus"]=@"B"; alternate[@"resolution"]=@2160;
    BOOL roundtrip=[e saveRecordSettings:alternate];
    NSMutableDictionary *legacy=[[BCProductionProfile snapshot:e] mutableCopy];
    NSMutableArray *streams=[legacy[@"streams"] mutableCopy];
    if(streams.count){
        NSMutableDictionary *row=[streams[0] mutableCopy]; row[@"quality"]=@"High"; row[@"provider"]=@"Custom RTMP"; streams[0]=row;
    }
    legacy[@"streams"]=streams;
    roundtrip=roundtrip && [e saveRecordSettings:rec] && [BCProductionProfile apply:legacy engine:e error:&err]
        && [e.recordSettings[@"audioBus"] isEqual:@"B"] && [e.recordSettings[@"resolution"] isEqual:@2160]
        && [e.streams.firstObject.settings[@"provider"] isEqual:@"RTMP personalizado"]
        && [e.streams.firstObject.settings[@"quality"] isEqual:@"Alta"];
    NSMutableDictionary *corrupt=legacy.mutableCopy; corrupt[@"streams"]=@[];
    roundtrip=roundtrip && ![BCProductionProfile apply:corrupt engine:e error:NULL];
    profile &= roundtrip;
    fprintf(stderr,"PROFILE %d %s\n",profile,err.UTF8String?:"");
    if(![e saveRecordSettings:rec]) return 94;
    [e.multicorderInputs addObject:@99999];
    BOOL rejected=![e startMultiCorder:&err];
    if(!rejected) [e stopMultiCorder];
    [e.multicorderInputs removeAllObjects];
    NSMutableDictionary *bad=rec.mutableCopy; bad[@"folder"]=signal;
    BOOL guard=[e saveRecordSettings:bad] && ![e startRecording:&err];
    if(e.recording) [e stopRecording];
    if(![e saveRecordSettings:rec]) return 95;
    fprintf(stderr,"GUARDS missing=%d file=%d\n",rejected,guard);
    MRInput *a=[e addInputKind:MRInputKindVideoFile title:@"QA" settings:@{@"local_file":signal,@"looping":@YES}];
    MRInput *b=[e addInputKind:MRInputKindTitle title:@"QA title" settings:@{@"text":@"Boig Caster Pro"}];
    if(!a || !b) return 3;
    [e cutTo:a]; [e mediaRestart:a];
    if([env[@"QA_PODCAST"] boolValue]){int result=[BCPodcast quickTest];[e shutdown];return result;}
    if([env[@"QA_PLANS"] boolValue]){
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.5]];
        for(int n=1;n<=5;n++){
            MROutputEditor *editor=[[MROutputEditor alloc] initWithIndex:3];
            NSPopUpButton *menu=[editor valueForKey:@"plan"];
            [menu selectItemAtIndex:n];[menu sendAction:menu.action to:menu.target];[editor save];
            if(![e.recordSettings[@"format"] isEqual:BCPlanFormat(n)])return 110;
            if(n<5 && ![e.recordSettings[@"fileKbps"] isEqual:BCPlanRates(NO)[n]])return 111;
            if(![e startRecording:&err]){fprintf(stderr,"PLAN ERROR %s\n",err.UTF8String);return 112;}
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2.5]];
            [e stopRecording];
            fprintf(stderr,"FILE PLAN %d %s\n",n,menu.title.UTF8String);
        }
        [e shutdown];return 0;
    }
    [e toggleOverlay:1 input:b];
    a.isoFormat=fmt; b.isoFormat=fmt;
    [e.multicorderInputs addObjectsFromArray:@[@(a.number),@(b.number)]];
    if(dual){
        [e.multicorderInputs removeObject:@(b.number)];
        MROutputEditor *editor=[[MROutputEditor alloc] initWithIndex:3];
        if([[editor valueForKey:@"fileRate"] indexOfSelectedItem]!=[BCRates() indexOfObject:@6000] ||
           [[editor valueForKey:@"avc"] indexOfSelectedItem]!=1 ||
           [[editor valueForKey:@"sequence"] indexOfSelectedItem]!=3)return 98;
        [editor save];
        MRStudioSettings *panel=[[MRStudioSettings alloc] initWithInput:nil page:@"MultiCorder"];
        NSDictionary *fields=[panel valueForKey:@"fields"];
        NSString *prefix=[NSString stringWithFormat:@"iso.%ld.",(long)a.number];
        NSPopUpButton *mode=fields[[prefix stringByAppendingString:@"mode"]];
        if(!mode || mode.indexOfSelectedItem!=0)return 99;
        [mode selectItemAtIndex:1];[mode sendAction:mode.action to:mode.target];
        for(NSString *k in @[@"rate",@"verticalRate",@"profile"]){
            NSPopUpButton *menu=fields[[prefix stringByAppendingString:k]];
            if(!menu.enabled)return 100;
            [menu selectItemAtIndex:[k isEqual:@"profile"]?2:[BCRates() indexOfObject:[k isEqual:@"rate"]?@5000:@3000]];
        }
        if(![panel applyPage] || ![a.isoOptions[@"mode"] isEqual:@"dual"])return 101;
        fprintf(stderr,"UI-DUAL %s %s\n",mode.title.UTF8String,[[editor valueForKey:@"sequence"] title].UTF8String);
        NSMutableDictionary *framing=a.isoOptions.mutableCopy;
        framing[@"x"]=@([env[@"QA_X"] doubleValue]);framing[@"zoom"]=@([env[@"QA_Z"] doubleValue]);a.isoOptions=framing;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        NSDictionary *crop=BCEditPortrait(a,a.isoOptions);
        if(!crop)return 97;
        NSMutableDictionary *options=a.isoOptions.mutableCopy;[options addEntriesFromDictionary:crop];a.isoOptions=options;
        NSDictionary *saved=[e presetForPath:[home stringByAppendingPathComponent:@"dual.json"]];
        if(![saved[@"inputs"][0][@"isoOptions"] isEqual:a.isoOptions])return 102;
    }
    BOOL verified=YES;
    BCRecovery *recovery=nil;
    if([env[@"QA_DIAG"] boolValue]){
        recovery=[[BCRecovery alloc] initWithEngine:e];
        BCStudioCheck *check=[[BCStudioCheck alloc] initWithEngine:e recovery:recovery];
        NSString *volume=env[@"QA_VOLUME"];
        NSDictionary *original=e.recordSettings;
        if(volume.length){
            NSMutableDictionary *settings=original.mutableCopy;
            settings[@"folder"]=volume;
            if(![e saveRecordSettings:settings] || ![e.recordDir isEqual:volume])return 121;
        }
        verified=[check verifyStudio:home];
        if(volume.length && ![e saveRecordSettings:original])return 122;
        BOOL audio=BCAudioFXSelfTest(), voice=BCVoiceCleanSelfTest();
        fprintf(stderr,"DIAG dsp=%d voice=%d\n",audio,voice);
        verified &= audio && voice;
    }
    // Reuse two live sources across 12 displays, like repeated views of one camera.
    // Exercise scrolling, category filtering, collapsing and restoring the grid.
    NSWindow *gridWindow=nil;
    NSMutableArray<MRVideoView *> *views=nil;
    NSScrollView *scroll=nil;
    if([env[@"QA_GRID"] boolValue]){
        gridWindow=[[NSWindow alloc] initWithContentRect:NSMakeRect(24,24,640,90) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        gridWindow.releasedWhenClosed=NO;
        scroll=[[NSScrollView alloc] initWithFrame:gridWindow.contentView.bounds];
        NSView *doc=[[NSView alloc] initWithFrame:NSMakeRect(0,0,640,270)];
        scroll.documentView=doc;[gridWindow.contentView addSubview:scroll];
        views=[NSMutableArray array];
        for(int i=0;i<12;i++){
            NSView *tile=[[NSView alloc] initWithFrame:NSMakeRect(160*(i%4),90*(i/4),160,90)];
            MRVideoView *view=[[MRVideoView alloc] initWithFrame:tile.bounds];
            view.mode=MRVideoViewInput;view.input=i%2?a:b;
            [tile addSubview:view];[doc addSubview:tile];[views addObject:view];
        }
        [gridWindow orderBack:nil];
        [scroll.contentView scrollToPoint:NSZeroPoint];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
    }
    NSInteger gridStage=-1;
    BOOL gridOK=YES;
    BOOL markers=[env[@"QA_MARKERS"] boolValue];
    if(markers){
        if([BCRecordingJournal mark:0 seconds:0 note:@""])return 131;
        NSDictionary *keys=BCMigrateKeys(@{@"Cut":@"ctrl+shift+1"});
        if([keys[@"Marcar buena toma"] length] || ![keys[@"Marcar error"] isEqual:@"ctrl+shift+2"])return 132;
        [BCRecordingJournal show];
        BCDeckAPI.shared.perform=^(NSString *action){[BCRecordingJournal markAction:action];};
    }
    int marked=0;
    BOOL iso=[env[@"QA_ISO"] boolValue];
    err=nil;
    BOOL joint=iso && [env[@"QA_JOINT"] boolValue];
    if(joint) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    if(joint) a.isoOptions=@{@"mode":@"dual",@"rate":@4000,@"verticalRate":@3000};
    if ([env[@"AB"] intValue]==2) {
        [e.multicorderInputs removeObject:@(b.number)];
        a.isoOptions=@{@"mode":@"wide",@"rate":@4000};
    }
    if ([env[@"AB"] intValue]==3) [e.multicorderInputs removeObject:@(b.number)];
    BOOL five=[env[@"QA_FIVE"] boolValue];
    if(five){
        extern BOOL BCTestCue(void);
        if(!BCTestCue() || !joint)return 181;
        MRInput *pad=[e addInputKind:MRInputKindVideoFile title:@"Tablet" settings:@{@"local_file":signal,@"looping":@YES}];
        if(![pad.isoFormat isEqual:@"H.264 / MP4"])return 182;
        [e setMuted:YES input:pad];
        [e setMergeLayer:a onInput:b right:YES];
        b.isoFormat=pad.isoFormat=@"ProRes 422 LT";
        if(![e configureLayer:2 onInput:b settings:@{@"input":@(pad.number),@"x":@0,@"y":@0,@"width":@980,@"height":@560,@"visible":@YES}])return 187;
        if([e overlayInput:1])[e toggleOverlay:1 input:b];
        [e mediaRestart:pad];
        [e.multicorderInputs addObjectsFromArray:@[@(b.number),@(pad.number)]];
        if([BCStoragePlan(e)[@"files"] intValue]!=5 || !BCWriteWarning(e,YES))return 183;
        BCRememberDriveProbe(e.recordDir,32);
        NSString *warning=BCWriteWarning(e,YES);
        if(!warning)return 184;
        fprintf(stderr,"DRIVE %s | %s\n",warning.UTF8String,BCTr(@"Guardando los archivos de grabación…").UTF8String);
        BCRememberDriveProbe(e.recordDir,500);
        if(BCWriteWarning(e,YES))return 185;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    }
    BOOL reverse=iso && !joint && [env[@"QA_REVERSE"] boolValue];
    if(reverse){
        if(![e startMultiCorder:&err] || e.recording)return 140;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    }
    if((!joint && ![e startRecording:&err]) || (iso && !reverse && ![e startMultiCorder:&err])) {
        fprintf(stderr,"REC FAIL %s\n",err.UTF8String); [e stopRecording];[e shutdown];return 4;
    }
    NSMutableDictionary *test=MRStreamOutput.defaultSettings.mutableCopy;
    if ([env[@"SW"] boolValue]) test[@"encoder"]=@"x264";
    if ([env[@"AUTOLOAD"] boolValue]) test[@"encoder"]=@"auto";
    MROutputEditor *ed=[[MROutputEditor alloc] initWithIndex:0];
    NSPopUpButton *menu=[ed valueForKey:@"encoder"];
    if (menu.numberOfItems!=3 || ![[menu itemAtIndex:2].representedObject isEqual:@"auto"]) return 152;
    BCLoadPlan *plan=[BCLoadPlan forEngine:e target:BCLoadStream stream:test];
    fprintf(stderr,"PLAN %s | %s | %s | %s\n",[menu itemAtIndex:2].title.UTF8String,[menu itemAtIndex:1].title.UTF8String,BCLoadPlan.machine.UTF8String,plan.recommended.UTF8String);
    [ed close];
    if(port && ![e startStream:0 server:[NSString stringWithFormat:@"rtmp://127.0.0.1:%d/live",port] key:@"qa" settings:test error:&err]){
        fprintf(stderr,"RTMP FAIL %s\n",err.UTF8String); [e stopMultiCorder]; [e stopRecording]; [e shutdown]; return 5;
    }
    double start=NSProcessInfo.processInfo.systemUptime, now=0, next=0, change=2;
    BCSystemStats *st=BCSystemStats.shared; st.volumePath=e.recordDir;
    MRStreamOutput *out=e.streams.firstObject;
    int rc=0; BOOL live=NO; float peak=-96;
    BCUsageWindow *meter=[BCUsageWindow new];
    if([env[@"QA_CAPACITY"] boolValue]){
        for(int n=0;n<190;n++)[meter sample:@[@((n+1)*1000000),@((n+1)*500000)] generation:1 time:1000+n];
        if(fabs(meter.gbHour-5.4)>.001)return 115;
        [meter sample:@[@190000000,@95500000] generation:1 time:1196];
        if(!meter.stalled)return 116;
        [meter sample:@[@42] generation:2 time:1197];
        if(meter.gbHour || meter.stalled)return 117;
        fprintf(stderr,"METER reset + stall OK\n");
    }
    NSInteger priorLevel=-1;
    while(now<duration) @autoreleasepool {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        now=NSProcessInfo.processInfo.systemUptime-start;
        [e refreshRecordingState]; [st sampleIfNeeded];
        BCEncoderWatch *watch=e.encodingWatch;
        if (watch.level!=priorLevel) {
            fprintf(stderr,"ENC %.2f %ld %s REC=%ld\n",now,(long)watch.level,(watch.message?:@"OK").UTF8String,(long)e.recordDrops);
            priorLevel=watch.level;
        }
        if(views){
            NSInteger phase=MIN(3,(NSInteger)(now*4/duration));
            if(phase!=gridStage){
                gridStage=phase;
                [scroll.contentView scrollToPoint:NSMakePoint(0,phase==1?180:0)];
                fprintf(stderr,"RECT %s\n",NSStringFromRect(scroll.documentVisibleRect).UTF8String);
                views[0].superview.hidden=phase==2;
                views[1].hidden=phase==2;
                for(MRVideoView *v in views){
                    if(![env[@"QA_GRID_BASELINE"] boolValue])[v syncTileVisibility];
                    v.previewFrames=0;
                }
            }
            if(now>=duration || (phase<3 && (NSInteger)((now+0.10)*4/duration)>phase)){
                NSInteger shown=0,hidden=0,minDraw=NSIntegerMax,n=0;
                for(MRVideoView *v in views){
                    BOOL visible=!v.isHiddenOrHasHiddenAncestor && NSIntersectsRect(v.superview.frame,scroll.documentVisibleRect);
                    NSInteger count=v.previewFrames;
                    if(visible){shown+=count;n++;minDraw=MIN(minDraw,count);}else hidden+=count;
                }
                fprintf(stderr,"GRID phase=%ld n=%ld shown=%ld hidden=%ld min=%ld render=%.3f gpu=%.1f cpu=%.2f thermal=%ld drops=%ld\n",(long)phase,(long)n,(long)shown,(long)hidden,(long)minDraw,obs_get_average_frame_time_ns()/1e6,st.gpuPercent,st.cpuApp,(long)st.thermal,(long)e.recordDrops);
                if(n!=(phase==2?2:4)||minDraw<3||([env[@"QA_GRID_STRICT"] boolValue] && hidden>12))gridOK=NO;
            }
        }
        if(markers && marked<9 && now>=.45+marked*.5){
            if(marked==0 || marked==5 || marked==6){
                NSWindow *panel=nil;
                for(NSWindow *w in NSApp.windows)if([w.title isEqual:BCTr(@"Marcadores e informe de grabación")])panel=w;
                if(!panel)return 135;
                NSButton *b=nil,*undo=nil,*retro=nil;
                for(NSView *v in panel.contentView.subviews){
                    if([v isKindOfClass:NSTextField.class] && [(NSTextField *)v isEditable] && marked==5)
                        [(NSTextField *)v setStringValue:@"Jordi <test> & señal"];
                    if([v isKindOfClass:NSButton.class] && [(NSButton *)v action]==NSSelectorFromString(@"clicked:") && v.tag==(marked==6?3:marked))b=(NSButton *)v;
                    if([v isKindOfClass:NSButton.class] && [(NSButton *)v action]==NSSelectorFromString(@"selectBack:") && v.tag==1)retro=(NSButton *)v;
                    if([v isKindOfClass:NSButton.class] && [(NSButton *)v action]==NSSelectorFromString(@"undo:"))undo=(NSButton *)v;
                }
                if(!b.enabled || !undo || !retro)return 136;
                if(marked==6)[retro performClick:nil];
                if(!marked){[b performClick:nil];[undo performClick:nil];}
                [b performClick:nil];
            }else{
                NSString *name=[BCMarkerActions()[marked] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
                NSString *url=[NSString stringWithFormat:@"/api/accion?nombre=%@&clave=%@",name,BCDeckAPI.shared.key];
                if(![[BCDeckAPI.shared handlePath:url remote:NO][@"ok"] boolValue])return 133;
            }
            marked++;
        }
        [meter sample:e.recordByteCounts generation:e.recordingGeneration time:NSProcessInfo.processInfo.systemUptime];
        live |= out.phase==MRLive;
        peak=fmaxf(peak,e.masterPeakL);
        if(!five && now>=change) { [e toggleOverlay:1 input:b]; change+=3; }
        if(now>=next || now>=duration){
            fprintf(stderr,"QA %.1f %s peak=%.1f phase=%ld drops=%ld RAM=%.3f CPU=%.1f GPU=%.1f thermal=%ld free=%.1f\n",now,e.statusLine.UTF8String,peak,(long)out.phase,(long)out.dropped,st.appRamGB,st.cpuApp,st.gpuPercent,(long)st.thermal,st.diskFreeGB);
            fprintf(stderr,"MET %.2f %.3f %.3f %.3f %.3f %ld %.3f %ld %ld %u %u %ld\n",now,st.cpuApp,st.cpuSystem,st.gpuPercent,st.appRamGB,(long)st.thermal,obs_get_average_frame_time_ns()/1e6,(long)e.recordDrops,(long)out.dropped,obs_get_total_frames(),obs_get_lagged_frames(),(long)watch.level);
            next+=1;
        }
        if(e.recordFailed || !e.recording || (iso && !e.multicorderActive) || out.phase==MRFailed){rc=6;break;}
        if([fm fileExistsAtPath:[home stringByAppendingPathComponent:@"STOP"]] ||
           st.thermal>=NSProcessInfoThermalStateSerious || (st.diskFreeGB>0 && st.diskFreeGB<25) || st.memoryPressure){
            fprintf(stderr,"QA safety stop pressure=%d thermal=%ld free=%.1f\n",(int)st.memoryPressure,(long)st.thermal,(double)st.diskFreeGB);
            rc=7;break;
        }
    }
    if([env[@"QA_CAPACITY"] boolValue]){
        fprintf(stderr,"METER %.4f %s %s\n",meter.gbHour,[meter display:90 reserve:5 expected:100].UTF8String,e.recordByteCounts.description.UTF8String);
        if(meter.stalled || meter.gbHour<1 || e.recordByteCounts.count!=4)rc=118;
    }
    if(port && !live) rc=8;
    if(!rc && iso && [env[@"QA_FAULT"] boolValue]){
        // Inject only the callback status, never remove a real disk or device.
        [e setValue:@YES forKey:@"isoFailed"];
        [e refreshRecordingState];
        BOOL kept=e.recording && !e.multicorderActive;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.1]];
        BOOL restart=[e startMultiCorder:&err];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
        [e setValue:@YES forKey:@"programFailed"];
        [e refreshRecordingState];
        BOOL keptISOs=e.multicorderActive && !e.recording;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.1]];
        [e stopMultiCorder];
        int cycles=0;
        for(int i=0;i<6;i++) @autoreleasepool {
            if(![e startRecording:&err])break;
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.25]];
            [e stopRecording];
            if(e.recordFailed)break;
            cycles++;
        }
        fprintf(stderr,"FAULT pgm=%d restart=%d iso=%d cycles=%d\n",kept,restart,keptISOs,cycles);
        [e shutdown];
        return kept && restart && keptISOs && cycles==6 ? 0:12;
    }
    if(markers){
        for(NSWindow *w in NSApp.windows)if([w.title isEqual:BCTr(@"Marcadores e informe de grabación")]){
            NSView *v=w.contentView;
            NSBitmapImageRep *rep=[v bitmapImageRepForCachingDisplayInRect:v.bounds];
            [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[home stringByAppendingPathComponent:@"markers.png"] atomically:YES];
        }
    }
    if(views){[scroll removeFromSuperview];[gridWindow orderOut:nil];if(!gridOK)rc=141;}
    [e stopStreaming];
    if(reverse)[e stopRecording];
    if(five){
        double t=NSProcessInfo.processInfo.systemUptime;
        [e finishCaptureInBackground:YES];
        if(!e.closingRecording || [e startRecording:NULL] || [e startMultiCorder:NULL])return 186;
        int ticks=0; double worst=0;
        while(e.closingRecording){
            double tick=NSProcessInfo.processInfo.systemUptime;
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
            worst=MAX(worst,NSProcessInfo.processInfo.systemUptime-tick);
            ticks++;
        }
        fprintf(stderr,"ASYNC %.3f ticks %d longest %.4f\n",NSProcessInfo.processInfo.systemUptime-t,ticks,worst);
    } else if(iso) [e stopMultiCorder];
    if(!reverse && e.recording==joint) rc=9;
    [e stopRecording]; if(e.recordFailed)rc=10;
    if(!rc && markers && (marked!=9 || BCRecordingJournal.active))rc=134;
    if(recovery){
        BOOL saved=[recovery saveLayout:@{@"cycle":@1}] && [recovery saveLayout:@{@"cycle":@2}];
        NSString *file=[e.supportDir stringByAppendingPathComponent:@"Recuperacion/actual.mesapreset"];
        BOOL broken=[@"{" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [recovery restore];
        BOOL restored=saved && broken && !recovery.failed && [recovery.layout[@"cycle"] isEqual:@1] && e.inputs.count==2;
        fprintf(stderr,"DIAG fallback=%d\n",restored);
        verified &= restored;
    }
    if(recovery){
        for(int i=0;i<5;i++) blog(LOG_WARNING,"[coreaudio_get_device_name] failed to get name: %d",560947818);
        BOOL alert=e.missingAudioDevice && [BCStudioCheck sourceWarning:e].length>0;
        fprintf(stderr,"DIAG simulated_audio_disconnect=%d\n",alert);
        verified &= alert;
    }
    if(!rc && !(verified && profile && guard && rejected))rc=11;
    if(!rc && [env[@"QA_HIGHLIGHTS"] boolValue]){
        [BCRecordingJournal waitForReports];
        rc=[BCHighlights verifyAfterRecording:home];
    }
    [e shutdown];
    fprintf(stderr,"END rc=%d seconds=%.1f\n",rc,now);
    return rc;
}
