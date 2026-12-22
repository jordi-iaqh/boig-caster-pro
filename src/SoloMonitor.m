#import "SoloMonitor.h"
#include <stdatomic.h>

static const char *name(void *unused) {return "Escucha Solo";}
static void *create(obs_data_t *s,obs_source_t *src) {return src;}
static void destroy(void *ptr) {}
void BCRegisterSoloMonitor(void) {
    struct obs_source_info info={.id="boig_solo_monitor",.type=OBS_SOURCE_TYPE_INPUT,.output_flags=OBS_SOURCE_AUDIO,
        .get_name=name,.create=create,.destroy=destroy};
    obs_register_source(&info);
    info.id="boig_solo_loopback";
    info.output_flags|=OBS_SOURCE_DO_NOT_SELF_MONITOR;
    obs_register_source(&info);
}
// Track arrivals against real playback time. Never touch the source or the REC mix.
#include <util/platform.h>
typedef struct { obs_source_t *sink; _Atomic(float) gain; uint64_t last, queued; } BCCue;
static void discardAudio(obs_source_t *sink) {
    if(!sink)return;
    calldata_t stopped={0};
    calldata_set_ptr(&stopped,"source",sink);
    signal_handler_signal(obs_source_get_signal_handler(sink),"media_stopped",&stopped);
    calldata_free(&stopped);
}
static bool cueBehind(BCCue *tap,uint64_t now,uint32_t frames) {
    uint64_t elapsed=now-tap->last;
    bool gap=tap->last && elapsed>250000000ULL;
    tap->last=now;
    tap->queued=(tap->queued>elapsed ? tap->queued-elapsed : 0)+audio_frames_to_ns(48000,frames);
    if(!gap && tap->queued<200000000ULL)return false;
    tap->queued=0;
    return true;
}
#if defined(BC_STRESS_TEST) && !defined(BC_RELEASE)
BOOL BCTestCue(void){
    BCCue c={0};
    for(int i=1;i<=500;i++)if(cueBehind(&c,10000000ULL*i,480))return NO;
    if(!cueBehind(&c,11000000000ULL,480))return NO;
    for(int i=1;i<30;i++)if(cueBehind(&c,11000000000ULL+i,480))return YES;
    return NO;
}
#endif
static void routeSolo(void *context,obs_source_t *src,const struct audio_data *data,bool muted) {
    BCCue *tap=context;
    if(!data->data[0]) return;
    float gain=atomic_load_explicit(&tap->gain,memory_order_relaxed),buffer[2][AUDIO_OUTPUT_FRAMES];
    for(uint32_t offset=0;offset<data->frames;offset+=AUDIO_OUTPUT_FRAMES) {
        uint32_t count=MIN(AUDIO_OUTPUT_FRAMES,data->frames-offset);
        struct obs_source_audio out={.frames=count,.samples_per_sec=48000,.speakers=SPEAKERS_STEREO,.format=AUDIO_FORMAT_FLOAT_PLANAR,
            .timestamp=data->timestamp+audio_frames_to_ns(48000,offset)};
        for(int ch=0;ch<2;ch++) {
            const float *p=(const float *)(data->data[ch] ?: data->data[0])+offset;
            if(gain==1) out.data[ch]=(const uint8_t *)p;
            else {for(uint32_t n=0;n<count;n++)buffer[ch][n]=p[n]*gain;out.data[ch]=(const uint8_t *)buffer[ch];}
        }
        if(cueBehind(tap,os_gettime_ns(),count))discardAudio(tap->sink);
        obs_source_output_audio(tap->sink,&out);
    }
}
@implementation BCSoloMonitor {
    BCCue _tap;
    obs_source_t *_source;
}
- (instancetype)initWithSource:(obs_source_t *)source gain:(float)gain {
    if(!(self=[super init]) || !source)return nil;
    BOOL loopback=(obs_source_get_output_flags(source)&OBS_SOURCE_DO_NOT_SELF_MONITOR)!=0;
    obs_data_t *device=loopback?obs_source_get_settings(source):NULL;
    _tap.sink=obs_source_create_private(loopback?"boig_solo_loopback":"boig_solo_monitor","Auriculares",device);
    obs_data_release(device);
    if(!_tap.sink)return nil;
    atomic_init(&_tap.gain,gain);
    obs_source_set_audio_mixers(_tap.sink,0);
    obs_source_inc_active(_tap.sink);
    obs_source_set_monitoring_enabled(_tap.sink,true);
    _source=obs_source_get_ref(source);
    obs_source_add_audio_capture_callback(_source,routeSolo,&_tap);
    return self;
}
- (obs_source_t *)monitorSource{return _tap.sink;}
- (void)discardBacklog { discardAudio(_tap.sink); }
- (void)setGain:(float)gain {atomic_store_explicit(&_tap.gain,gain,memory_order_relaxed);}
- (void)dealloc {
    if(_source){obs_source_remove_audio_capture_callback(_source,routeSolo,&_tap);obs_source_release(_source);}
    if(_tap.sink){
        // Discard pending headphone samples before CoreAudio resets this private queue.
        calldata_t stopped={0};
        calldata_set_ptr(&stopped,"source",_tap.sink);
        signal_handler_signal(obs_source_get_signal_handler(_tap.sink),"media_stopped",&stopped);
        calldata_free(&stopped);
        obs_source_set_monitoring_enabled(_tap.sink,false);obs_source_dec_active(_tap.sink);obs_source_release(_tap.sink);}
}
@end

// ── Escucha de un bus: la mezcla sale de libobs (audio_output_connect) y entra en una fuente
// privada con monitorización, como la escucha de una entrada. La fuente no va a ninguna pista.
typedef BCCue BCBusTap;
static void routeBus(void *context,size_t mix,struct audio_data *data) {
    BCBusTap *tap=context;
    if(!data->data[0]) return;
    float gain=atomic_load_explicit(&tap->gain,memory_order_relaxed),buffer[2][AUDIO_OUTPUT_FRAMES];
    for(uint32_t offset=0;offset<data->frames;offset+=AUDIO_OUTPUT_FRAMES) {
        uint32_t count=MIN(AUDIO_OUTPUT_FRAMES,data->frames-offset);
        struct obs_source_audio out={.frames=count,.samples_per_sec=48000,.speakers=SPEAKERS_STEREO,.format=AUDIO_FORMAT_FLOAT_PLANAR,
            .timestamp=data->timestamp+audio_frames_to_ns(48000,offset)};
        for(int ch=0;ch<2;ch++) {
            const float *p=(const float *)(data->data[ch] ?: data->data[0])+offset;
            for(uint32_t n=0;n<count;n++)buffer[ch][n]=p[n]*gain;
            out.data[ch]=(const uint8_t *)buffer[ch];
        }
        if(cueBehind(tap,os_gettime_ns(),count))discardAudio(tap->sink);
        obs_source_output_audio(tap->sink,&out);
    }
}
@implementation BCBusMonitor {
    BCBusTap _tap;
    size_t _mix;
    BOOL _connected;
}
- (instancetype)initWithMix:(NSUInteger)mix gain:(float)gain {
    if(!(self=[super init]) || !obs_get_audio()) return nil;
    _mix=mix;
    _tap.sink=obs_source_create_private("boig_solo_monitor","Auriculares (bus)",NULL);
    if(!_tap.sink) return nil;
    atomic_init(&_tap.gain,gain);
    obs_source_set_audio_mixers(_tap.sink,0);
    obs_source_inc_active(_tap.sink);
    obs_source_set_monitoring_enabled(_tap.sink,true);
    struct audio_convert_info conv={.samples_per_sec=48000,.speakers=SPEAKERS_STEREO,.format=AUDIO_FORMAT_FLOAT_PLANAR};
    _connected=audio_output_connect(obs_get_audio(),_mix,&conv,routeBus,&_tap);
    return _connected?self:nil;
}
- (void)discardBacklog { discardAudio(_tap.sink); }
- (void)setGain:(float)gain {atomic_store_explicit(&_tap.gain,gain,memory_order_relaxed);}
- (void)dealloc {
    if(_connected) audio_output_disconnect(obs_get_audio(),_mix,routeBus,&_tap);
    if(_tap.sink){
        calldata_t stopped={0};
        calldata_set_ptr(&stopped,"source",_tap.sink);
        signal_handler_signal(obs_source_get_signal_handler(_tap.sink),"media_stopped",&stopped);
        calldata_free(&stopped);
        obs_source_set_monitoring_enabled(_tap.sink,false);obs_source_dec_active(_tap.sink);obs_source_release(_tap.sink);}
}
@end
