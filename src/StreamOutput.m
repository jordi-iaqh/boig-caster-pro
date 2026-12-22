#import "EncoderWatch.h"
#import "BCLanguage.h"
#import "StreamOutput.h"

static NSURL *settingsURL(NSString *name)
{
    NSURL *base=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    return [[base URLByAppendingPathComponent:@"MesaRealizacion"] URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"plist"]];
}
NSDictionary *MRReadOutputSettings(NSString *name)
{
    return [NSDictionary dictionaryWithContentsOfURL:settingsURL(name)];
}
BOOL MRWriteOutputSettings(NSString *name, NSDictionary *settings)
{
    return [settings writeToURL:settingsURL(name) atomically:YES];
}

@interface MRStreamOutput ()
@property (atomic, readwrite) MRStreamPhase phase;
@property (atomic) NSTimeInterval since, ended;
@end

@implementation MRStreamOutput {
    obs_output_t *_output;
    uint32_t _skippedAtStart;
    NSInteger _finalDrops;
    obs_encoder_t *_video, *_audio;
    obs_service_t *_service;
}

- (instancetype)initWithNumber:(NSInteger)n
{
    if ((self = [super init])) _number = n;
    return self;
}
- (NSString *)preferencesKey { return [NSString stringWithFormat:@"output.stream.%ld",(long)_number]; }
+ (NSDictionary *)defaultSettings {
    return @{@"provider":@"RTMP personalizado",@"height":@1080,@"bitrate":@6000,@"encoder":@"Apple VT",@"quality":@"Alta",
             @"audioBus":@"Master",@"audioKbps":@160,@"keyframe":@2,@"retries":@3,@"retrySeconds":@2};
}
+ (NSDictionary *)canonicalSettings:(NSDictionary *)values {
    NSMutableDictionary *s=values.mutableCopy;
    if([s[@"provider"] isEqual:@"Custom RTMP"]) s[@"provider"]=@"RTMP personalizado";
    if([s[@"quality"] isEqual:@"High"]) s[@"quality"]=@"Alta";
    return s;
}
+ (BOOL)validAdvanced:(NSDictionary *)s {
    NSDictionary *options=@{@"audioBus":@[@"Master",@"A",@"B",@"C",@"D",@"E"],@"audioKbps":@[@96,@128,@160,@192,@256,@320],
        @"keyframe":@[@1,@2,@3,@4],@"retries":@[@0,@3,@5,@10,@20],@"retrySeconds":@[@1,@2,@5,@10]};
    for(NSString *k in options) if(s[k] && ![options[k] containsObject:s[k]]) return NO;
    return YES;
}
- (NSDictionary *)settings {
    NSMutableDictionary *s=[MRStreamOutput.defaultSettings mutableCopy]; [s addEntriesFromDictionary:MRReadOutputSettings(self.preferencesKey) ?: @{}]; return [MRStreamOutput canonicalSettings:s];
}
- (BOOL)saveSettings:(NSDictionary *)values {
    if(self.busy || ![MRStreamOutput validAdvanced:values]) return NO;
    NSMutableDictionary *s=[self.settings mutableCopy];
    for(NSString *key in MRStreamOutput.defaultSettings) if(values[key]) s[key]=values[key];
    return MRWriteOutputSettings(self.preferencesKey,[MRStreamOutput canonicalSettings:s]);
}
+ (NSString *)platformServer:(NSString *)provider
{
    NSString *name = [provider isEqual:@"YouTube"] ? @"YouTube - RTMPS" : ([provider isEqual:@"Facebook"] ? @"Facebook Live" : nil);
    if (!name) return nil;
    NSString *path = [NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"rtmp-services.plugin/Contents/Resources/services.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *catalog = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    for (NSDictionary *service in catalog[@"services"])
        if ([service[@"name"] isEqual:name])
            for (NSDictionary *item in service[@"servers"])
                if ([[NSURLComponents componentsWithString:item[@"url"]].scheme isEqual:@"rtmps"]) return item[@"url"];
    return nil;
}
- (BOOL)busy
{
    MRStreamPhase p = self.phase;
    return p != MRIdle && p != MRFailed;
}
- (NSInteger)elapsed
{
    NSTimeInterval start = self.since;
    return start ? MAX(0,(NSInteger)((self.ended ?: NSProcessInfo.processInfo.systemUptime) - start)) : 0;
}
- (void)observeEncoding:(BCEncoderWatch *)watch recording:(BOOL)recording {
    if (self.phase==MRLive) [watch observe:_video group:recording?BCTr(@"Programa y emisión"):BCTr(@"Emisión")];
}
- (NSInteger)currentDrops
{
    if (!_output || !_video) return 0;
    video_t *video=obs_encoder_video(_video);
    uint32_t skipped=video ? video_output_get_skipped_frames(video) : 0;
    return obs_output_get_frames_dropped(_output) + (skipped>=_skippedAtStart ? skipped-_skippedAtStart : skipped);
}
- (NSInteger)dropped { return self.ended ? _finalDrops : [self currentDrops]; }

static void live(void *ctx, calldata_t *data)
{
    MRStreamOutput *s = (__bridge MRStreamOutput *)ctx;
    if (!s.since) s.since = NSProcessInfo.processInfo.systemUptime;
    if (s.phase != MRStopping) s.phase = MRLive;
}
static void retrying(void *ctx, calldata_t *data)
{
    MRStreamOutput *s = (__bridge MRStreamOutput *)ctx;
    if (s.phase != MRStopping) s.phase = MRReconnecting;
}
static void stopped(void *ctx, calldata_t *data)
{
    MRStreamOutput *s = (__bridge MRStreamOutput *)ctx;
    s->_finalDrops=[s currentDrops];
    s.ended = NSProcessInfo.processInfo.systemUptime;
    s.phase = (s.phase == MRStopping || calldata_int(data,"code") == OBS_OUTPUT_SUCCESS) ? MRIdle : MRFailed;
}
- (void)signals:(BOOL)add
{
    signal_handler_t *h = obs_output_get_signal_handler(_output);
    void (*update)(signal_handler_t *, const char *, signal_callback_t, void *) = add ? signal_handler_connect : signal_handler_disconnect;
    update(h,"start",live,(__bridge void *)self);
    update(h,"reconnect_success",live,(__bridge void *)self);
    update(h,"reconnect",retrying,(__bridge void *)self);
    update(h,"stop",stopped,(__bridge void *)self);
}
- (BOOL)startOn:(video_t *)video server:(NSString *)server key:(NSString *)key settings:(NSDictionary *)s error:(NSString **)err
{
    if (self.busy) { if(err) *err=BCTr(@"Esta salida ya está en uso."); return NO; }
    [self close];
    if(![MRStreamOutput validAdvanced:s]) { if(err) *err=BCTr(@"Revisa los ajustes avanzados de la salida."); return NO; }
    NSMutableDictionary *merged=[MRStreamOutput.defaultSettings mutableCopy]; [merged addEntriesFromDictionary:s]; s=[MRStreamOutput canonicalSettings:merged];
    BOOL srt = [s[@"provider"] isEqual:@"SRT"];
    NSURLComponents *destination = [NSURLComponents componentsWithString:server ?: @""];
    NSInteger height = [s[@"height"] integerValue], rate = [s[@"bitrate"] integerValue];
    if (!destination.host.length || !(srt ? [destination.scheme isEqual:@"srt"] && destination.port.integerValue > 0 :
          [@[@"rtmp",@"rtmps"] containsObject:destination.scheme] && key.length) ||
        ![@[@1080,@720,@480] containsObject:@(height)] || rate < 250 || rate > 50000) {
        if (err) *err=BCTr(@"Revisa el destino, las credenciales y el bitrate de esta salida.");
        return NO;
    }
    NSString *name = [NSString stringWithFormat:@"STREAM %ld",(long)_number];
    obs_data_t *ss=obs_data_create();
    obs_data_set_string(ss,"server",server.UTF8String);
    obs_data_set_string(ss,"key",key.UTF8String ?: "");
    _service=obs_service_create_private("rtmp_custom",name.UTF8String,ss);
    obs_data_release(ss);
    if (![@[@"Apple VT",@"x264"] containsObject:s[@"encoder"]]) {
        [self close];
        if (err) *err=BCTr(@"Revisa el codificador de emisión.");
        return NO;
    }
    _activeEncoder=[s[@"encoder"] copy];
    _activeHeight=height;
    BOOL software = [s[@"encoder"] isEqual:@"x264"];
    BOOL high = [s[@"quality"] isEqual:@"Alta"];
    obs_data_t *vs=obs_data_create(), *as=obs_data_create();
    obs_data_set_string(vs,"rate_control","CBR");
    obs_data_set_string(vs,"profile",high ? "high" : "main");
    obs_data_set_string(vs,"preset",high ? "veryfast" : "superfast");
    // A live output must not leave lookahead/B frames behind at RTMP stop.
    if (software) obs_data_set_string(vs,"tune","zerolatency");
    obs_data_set_int(vs,"bitrate",rate);
    obs_data_set_int(vs,"keyint_sec",[s[@"keyframe"] intValue]);
    obs_data_set_int(as,"bitrate",[s[@"audioKbps"] intValue]);
    if (_service) obs_service_apply_encoder_settings(_service,vs,as);
    _video=obs_video_encoder_create(software ? "obs_x264" : "com.apple.videotoolbox.videoencoder.ave.avc",name.UTF8String,vs,NULL);
    size_t bus=[@[@"Master",@"A",@"B",@"C",@"D",@"E"] indexOfObject:s[@"audioBus"]];
#ifdef BC_STRESS_TEST
    if (_video) fprintf(stderr,"ACTIVE %s %ld %ld\n",obs_encoder_get_id(_video),(long)height,(long)rate);
#endif
    _audio=obs_audio_encoder_create("ffmpeg_aac",name.UTF8String,as,bus,NULL);
    obs_data_release(vs); obs_data_release(as);
    _output=obs_output_create(srt ? "ffmpeg_mpegts_muxer" : "rtmp_output",name.UTF8String,NULL,NULL);
    if (_output) [self signals:YES];
    if (_service && _video && _audio && _output) {
        obs_encoder_set_scaled_size(_video,height==480 ? 854 : (uint32_t)(height*16/9),(uint32_t)height);
        obs_encoder_set_gpu_scale_type(_video,OBS_SCALE_BICUBIC);
        obs_encoder_set_preferred_video_format(_video,VIDEO_FORMAT_NV12);
        obs_encoder_set_video(_video,video);
        obs_encoder_set_audio(_audio,obs_get_audio());
        obs_output_set_video_encoder(_output,_video);
        obs_output_set_audio_encoder(_output,_audio,0);
        obs_output_set_service(_output,_service);
        obs_output_set_reconnect_settings(_output,[s[@"retries"] intValue],[s[@"retrySeconds"] intValue]);
        _skippedAtStart=video_output_get_skipped_frames(video);
        self.phase=MRConnecting;
        if (obs_output_start(_output)) return YES;
    }
    [self close];
    self.phase=MRFailed;
    if (err) *err=BCTr(@"No se pudo iniciar esta salida. Revisa el destino y el codificador.");
    return NO;
}
- (void)stop
{
    if (!_output || !self.busy || self.phase==MRStopping) return;
    self.phase=MRStopping;
    obs_output_stop(_output);
}
- (void)close
{
    if (_output) {
        [self signals:NO];
        if (self.busy || obs_output_active(_output)) obs_output_force_stop(_output);
        obs_output_release(_output); _output=NULL;
    }
    obs_encoder_release(_video); _video=NULL;
    obs_encoder_release(_audio); _audio=NULL;
    obs_service_release(_service); _service=NULL;
    _activeEncoder=nil; _activeHeight=0;
    self.since=0; self.ended=0; _finalDrops=0; self.phase=MRIdle;
}
@end
