#import "Portrait.h"
#import "BCLanguage.h"
#import "ProductionProfile.h"
#import "Engine.h"
#import "ControlSurface.h"
#import "Shortcuts.h"
#import "RecordingSequence.h"

@implementation BCProductionProfile
+ (NSDictionary *)defaults {
    NSDictionary *stream=MRStreamOutput.defaultSettings;
    return @{@"version":@1,@"studio":MREngine.defaultGeneralSettings,
             @"record":@{@"segmentMinutes":@0,@"format":@"MOV",@"quality":@"Estándar"},@"streams":@[stream,stream,stream]};
}
+ (NSDictionary *)snapshot:(MREngine *)engine {
    NSMutableArray *outputs=[NSMutableArray array];
    for(MRStreamOutput *output in engine.streams) [outputs addObject:output.settings];
    NSMutableDictionary *studio=[MREngine.generalSettings mutableCopy];
    [studio removeObjectsForKeys:@[@"monitorDevice",@"monitorName",@"midiDevice",@"webEnabled",@"webInterface",@"webPort",@"webRecording",@"busOutputs"]];
    return @{@"version":@1,@"studio":studio,@"record":[engine.recordSettings dictionaryWithValuesForKeys:@[@"format",@"quality",@"segmentMinutes",@"resolution",@"audioBus",@"fileKbps",@"avcProfile"]],@"streams":outputs};
}
static BOOL choices(NSDictionary *d, NSDictionary *allowed) {
    if(![d isKindOfClass:NSDictionary.class]) return NO;
    for(NSString *key in allowed) if(![allowed[key] containsObject:d[key] ?: NSNull.null]) return NO;
    return YES;
}
+ (BOOL)valid:(NSDictionary *)p {
    if(![p isKindOfClass:NSDictionary.class] || ![p[@"version"] isEqual:@1]) return NO;
    NSDictionary *s=p[@"studio"];
    if(![@[@4,@8] containsObject:s[@"overlayCount"] ?: @8] || ![@[@YES,@NO] containsObject:s[@"followOverlays"] ?: @NO])return NO;
    if(!choices(s,@{@"height":@[@720,@1080,@2160],@"fps":@[@"23,98",@"24",@"25",@"29,97",@"30",@"50",@"59,94",@"60"],
        @"decoder":@[@NO,@YES],@"uiHz":@[@10,@15,@30],@"autosave":@[@5,@15,@30,@60,@120],@"audioBuffer":@[@0,@50,@100,@250,@500,@1000],@"audioTiming":@[@"Fijo",@"Adaptativo"],
        @"pgmFormat":[MREngine.fileFormats arrayByAddingObject:@"Desactivado"],@"external":@[@"Programa",@"Preview",@"Multiview 4",@"Multiview 9"],
        @"diskAlert":@[@0,@1,@5,@10,@25],@"renderAlert":@[@YES,@NO],@"waveMaster":@[@YES,@NO],@"waveA":@[@YES,@NO],@"waveB":@[@YES,@NO]})) return NO;
    if(!choices(s,@{@"tileSize":@[@148,@196,@244],@"monitorSize":@[@42,@52,@62]})) return NO;
    for(NSString *key in @[@"previewColor",@"programColor"]) {
        NSNumber *color=s[key]; if(![color isKindOfClass:NSNumber.class] || color.longLongValue<0 || color.longLongValue>UINT32_MAX) return NO;
    }
    NSNumber *channel=s[@"midiChannel"];
    if(![channel isKindOfClass:NSNumber.class] || channel.intValue<1 || channel.intValue>16 || channel.doubleValue!=channel.intValue ||
       ![@[@YES,@NO] containsObject:s[@"midiEnabled"] ?: NSNull.null] || ![s[@"midiNotes"] isKindOfClass:NSDictionary.class]) return NO;
    NSMutableSet *pitches=[NSMutableSet set];
    for(NSString *action in s[@"midiNotes"]) {
        NSNumber *note=s[@"midiNotes"][action];
        if(![BCControlSurface.actions containsObject:action] || ![note isKindOfClass:NSNumber.class] || note.intValue< -1 || note.intValue>127 ||
           note.doubleValue!=note.intValue || (note.intValue>=0 && [pitches containsObject:note])) return NO;
        [pitches addObject:note];
    }
    for(NSString *key in @[@"waveC",@"waveD",@"waveE",@"defaultHeadphones"]) if(s[key] && ![@[@YES,@NO] containsObject:s[key]]) return NO;
    if(s[@"defaultBuses"] && (![s[@"defaultBuses"] isKindOfClass:NSNumber.class] || [s[@"defaultBuses"] intValue]<0 || [s[@"defaultBuses"] intValue]>63)) return NO;
    if(s[@"headphonesVolume"] && (![s[@"headphonesVolume"] isKindOfClass:NSNumber.class] || [s[@"headphonesVolume"] doubleValue]<0 || [s[@"headphonesVolume"] doubleValue]>1.42)) return NO;
    if (s[@"pauseAfterTransition"] && ![@[@YES,@NO] containsObject:s[@"pauseAfterTransition"]]) return NO;
    if(s[@"scaling"] && ![@[@"Bilineal",@"Bicúbico",@"Lanczos",@"Área"] containsObject:s[@"scaling"]]) return NO;
    if(s[@"videoRange"] && ![@[@"Limitado",@"Completo"] containsObject:s[@"videoRange"]]) return NO;
    if(s[@"shortcuts"]) {
        NSDictionary *keys=s[@"shortcuts"]; if(![keys isKindOfClass:NSDictionary.class]) return NO;
        NSMutableSet *used=[NSMutableSet set];
        for(NSString *key in keys) {
            NSString *v=keys[key];
            if(![BCKeyboardActions() containsObject:key] || ![v isKindOfClass:NSString.class])return NO;
            if(!v.length)continue;
            if(!BCShortcut(v) || [used containsObject:BCShortcut(v)]) return NO;
            [used addObject:BCShortcut(v)];
        }
    }
    for(NSInteger n=1;n<=8;n++) {
        NSDictionary *o=s[[NSString stringWithFormat:@"overlay%ld",(long)n]];
        if(o && (!choices(o,@{@"effect":@[@"Cut",@"Fade",@"Swipe",@"Slide"]}) ||
             ![o[@"duration"] isKindOfClass:NSNumber.class] || [o[@"duration"] integerValue]<1 || [o[@"duration"] integerValue]>10000)) return NO;
    }
    if(!choices(p[@"record"],@{@"format":[MREngine.fileFormats arrayByAddingObjectsFromArray:@[@"MOV",@"MP4"]],@"quality":@[@"Alta",@"Estándar"]})) return NO;
    if(p[@"record"][@"resolution"] && ![@[@1080,@2160] containsObject:p[@"record"][@"resolution"]])return NO;
    if(p[@"record"][@"audioBus"] && ![@[@"Master",@"A",@"B",@"C",@"D",@"E"] containsObject:p[@"record"][@"audioBus"]])return NO;
    if (![BCRates() containsObject:p[@"record"][@"fileKbps"] ?: @0] || ![BCProfiles() containsObject:p[@"record"][@"avcProfile"] ?: @"auto"]) return NO;
    if (![BCBlockMinutes() containsObject:p[@"record"][@"segmentMinutes"] ?: @0]) return NO;
    NSArray *streams=p[@"streams"]; if(![streams isKindOfClass:NSArray.class] || streams.count!=3) return NO;
    for(NSDictionary *stream in streams) if(!choices(stream,@{@"provider":@[@"YouTube",@"Facebook",@"RTMP personalizado",@"SRT"],
        @"height":@[@1080,@720,@480],@"encoder":@[@"Apple VT",@"x264",@"auto"],@"quality":@[@"Alta",@"Estándar"]}) ||
        ![stream[@"bitrate"] isKindOfClass:NSNumber.class] || [stream[@"bitrate"] intValue]<250 || [stream[@"bitrate"] intValue]>50000 || ![MRStreamOutput validAdvanced:stream]) return NO;
    return YES;
}
+ (BOOL)write:(NSDictionary *)p engine:(MREngine *)engine {
    NSMutableDictionary *studio=[NSMutableDictionary dictionary];
    NSDictionary *s=p[@"studio"]; NSMutableArray *keys=[MREngine.defaultGeneralSettings.allKeys mutableCopy];
    [keys addObject:@"shortcuts"];
    for(NSInteger n=1;n<=8;n++) [keys addObject:[NSString stringWithFormat:@"overlay%ld",(long)n]];
    for(NSString *key in keys) if(s[key]) studio[key]=s[key];
    for(NSString *key in @[@"monitorName",@"monitorDevice",@"midiDevice",@"webEnabled",@"webInterface",@"webPort",@"webRecording",@"busOutputs"]) if(MREngine.generalSettings[key]) studio[key]=MREngine.generalSettings[key];
    NSMutableDictionary *record=[p[@"record"] mutableCopy]; record[@"segmentMinutes"]=record[@"segmentMinutes"] ?: @0; record[@"folder"]=engine.recordSettings[@"folder"] ?: @"";
    if(![MREngine saveGeneralSettings:studio] || ![engine saveRecordSettings:record]) return NO;
    for(NSUInteger i=0;i<engine.streams.count;i++)
        if(![engine.streams[i] saveSettings:p[@"streams"][i]]) return NO;
    return YES;
}
+ (BOOL)apply:(NSDictionary *)profile engine:(MREngine *)engine error:(NSString **)error {
    // Older English builds serialized two UI labels as protocol values.
    if([profile isKindOfClass:NSDictionary.class] && [profile[@"streams"] isKindOfClass:NSArray.class]){
        NSMutableDictionary *fixed=profile.mutableCopy;
        NSMutableArray *streams=[NSMutableArray array];
        for(id row in profile[@"streams"]){
            if(![row isKindOfClass:NSDictionary.class]){[streams addObject:row]; continue;}
            [streams addObject:[MRStreamOutput canonicalSettings:row]];
        }
        fixed[@"streams"]=streams; profile=fixed;
    }
    if(![self valid:profile]) { if(error) *error=BCTr(@"Formato de perfil incompatible o valores no válidos."); return NO; }
    if(engine.recording || engine.multicorderActive || engine.streaming) {
        if(error) *error=BCTr(@"Detén las salidas antes de importar el perfil."); return NO;
    }
    for(MRStreamOutput *out in engine.streams) if(out.busy) { if(error) *error=BCTr(@"Hay una salida en uso."); return NO; }
    NSDictionary *old=[self snapshot:engine];
    if([self write:profile engine:engine]) return YES;
    BOOL restored=[self write:old engine:engine];
    if(error) *error=restored?BCTr(@"No se pudo guardar el perfil. Se recuperaron los ajustes anteriores."):BCTr(@"Error de escritura. Comprueba el disco y los ajustes de salida.");
    return NO;
}
@end
