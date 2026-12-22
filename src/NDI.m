#import "BCLanguage.h"
#import "NDI.h"
#import "Engine.h"
#include <obs.h>
#include <media-io/video-io.h>
#include <media-io/audio-io.h>
#include <util/platform.h>
#include <util/threading.h>
#include <dlfcn.h>
#include <pthread.h>
#include <pwd.h>
#include <unistd.h>

#pragma mark - API de NDI (estructuras públicas del SDK, cargadas con dlsym)

typedef struct { const char *p_ndi_name; const char *p_url_address; } NDISource;
typedef struct { bool show_local_sources; const char *p_groups; const char *p_extra_ips; } NDIFindCreate;
typedef struct { NDISource source; int color_format; int bandwidth; bool allow_video_fields; const char *p_ndi_recv_name; } NDIRecvCreate;
typedef struct { const char *p_ndi_name; const char *p_groups; bool clock_video, clock_audio; } NDISendCreate;
typedef struct {
    int xres, yres; uint32_t FourCC; int frame_rate_N, frame_rate_D; float picture_aspect_ratio; int frame_format_type;
    int64_t timecode; uint8_t *p_data; int line_stride_in_bytes; const char *p_metadata; int64_t timestamp;
} NDIVideo;
typedef struct {
    int sample_rate, no_channels, no_samples; int64_t timecode; uint32_t FourCC; uint8_t *p_data;
    int channel_stride_in_bytes; const char *p_metadata; int64_t timestamp;
} NDIAudio;
typedef struct { char *p_data; int length; int64_t timecode; } NDIMeta;

#define FOURCC(a, b, c, d) ((uint32_t)(a) | ((uint32_t)(b) << 8) | ((uint32_t)(c) << 16) | ((uint32_t)(d) << 24))
enum { kFrameNone = 0, kFrameVideo = 1, kFrameAudio = 2, kFrameMeta = 3, kFrameError = 4 };
static const int64_t kSynthesize = INT64_MAX, kUndefined = INT64_MAX;

static struct {
    void *lib; BOOL ready;
    bool (*initialize)(void); const char *(*version)(void);
    void *(*find_create_v2)(const NDIFindCreate *); void (*find_destroy)(void *);
    const NDISource *(*find_get_current_sources)(void *, uint32_t *);
    void *(*recv_create_v3)(const NDIRecvCreate *); void (*recv_destroy)(void *);
    int (*recv_capture_v3)(void *, NDIVideo *, NDIAudio *, NDIMeta *, uint32_t);
    void (*recv_free_video_v2)(void *, const NDIVideo *); void (*recv_free_audio_v3)(void *, const NDIAudio *); void (*recv_free_metadata)(void *, const NDIMeta *);
    int (*recv_get_no_connections)(void *);
    void *(*send_create)(const NDISendCreate *); void (*send_destroy)(void *);
    void (*send_send_video_v2)(void *, const NDIVideo *); void (*send_send_audio_v3)(void *, const NDIAudio *);
    int (*send_get_no_connections)(void *, uint32_t);
} N;

static NSString *realHome(void) { struct passwd *pw = getpwuid(getuid()); return pw && pw->pw_dir ? @(pw->pw_dir) : NSHomeDirectory(); }
static BOOL loadNDI(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *paths = [NSMutableArray array];
        for (NSString *env in @[@"NDI_RUNTIME_DIR_V6", @"NDI_RUNTIME_DIR_V5"]) {
            NSString *d = NSProcessInfo.processInfo.environment[env]; if (d.length) [paths addObject:[d stringByAppendingPathComponent:@"libndi.dylib"]];
        }
        [paths addObjectsFromArray:@[[realHome() stringByAppendingPathComponent:@"Library/Application Support/NDI/Runtime v6/libndi.dylib"],
                                     @"/Library/Application Support/NDI/Runtime v6/libndi.dylib",
                                     @"/usr/local/lib/libndi.dylib", @"/Library/NDI SDK for Apple/lib/macOS/libndi.dylib",
                                     @"/Applications/NDI Video Monitor.app/Contents/Frameworks/libndi.dylib",
                                     @"/Applications/NDI Studio Monitor.app/Contents/Frameworks/libndi.dylib"]];
        for (NSString *p in paths) {
            if (![NSFileManager.defaultManager fileExistsAtPath:p]) continue;
            N.lib = dlopen(p.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW);
            if (N.lib) { blog(LOG_INFO, "[ndi] librería: %s", p.UTF8String); break; }
            blog(LOG_WARNING, "[ndi] no se pudo cargar %s: %s", p.UTF8String, dlerror());
        }
        if (!N.lib) { blog(LOG_INFO, "[ndi] no hay NDI Runtime instalado"); return; }
#define SYM(f) N.f = dlsym(N.lib, "NDIlib_" #f); if (!N.f) { blog(LOG_WARNING, "[ndi] falta NDIlib_" #f); return; }
        SYM(initialize) SYM(version) SYM(find_create_v2) SYM(find_destroy) SYM(find_get_current_sources)
        SYM(recv_create_v3) SYM(recv_destroy) SYM(recv_capture_v3) SYM(recv_free_video_v2) SYM(recv_free_audio_v3) SYM(recv_free_metadata)
        SYM(recv_get_no_connections) SYM(send_create) SYM(send_destroy) SYM(send_send_video_v2) SYM(send_send_audio_v3) SYM(send_get_no_connections)
#undef SYM
        if (!N.initialize()) { blog(LOG_WARNING, "[ndi] este procesador no es compatible con NDI"); return; }
        N.ready = YES; blog(LOG_INFO, "[ndi] %s", N.version());
    });
    return N.ready;
}
BOOL BCNDIAvailable(void) { return loadNDI(); }
NSString *BCNDIMissingHint(void) { return BCTr(@"Instala NDI Tools (gratis, en ndi.video/tools) y vuelve a abrir Boig Caster Pro."); }

#pragma mark - Fuente de entrada NDI

typedef struct {
    obs_source_t *source; pthread_t thread; volatile bool running, threadUp;
    pthread_mutex_t lock; char *wanted; bool lowBandwidth; volatile bool changed;
} NDIIn;

static void *recvThread(void *p) {
    NDIIn *in = p; void *recv = NULL; char *name = NULL; uint64_t lastFrame = 0; bool blank = true;
    os_set_thread_name("boig-ndi-recv");
    while (in->running) {
        if (in->changed || !recv) {
            pthread_mutex_lock(&in->lock); in->changed = false;
            bfree(name); name = in->wanted ? bstrdup(in->wanted) : NULL; bool low = in->lowBandwidth;
            pthread_mutex_unlock(&in->lock);
            if (recv) { N.recv_destroy(recv); recv = NULL; }
            if (!name || !*name) { os_sleep_ms(200); continue; }
            NDIRecvCreate rc = {{name, NULL}, 1 /* UYVY o BGRA si trae alfa */, low ? 0 : 100, false, "Boig Caster Pro"};
            recv = N.recv_create_v3(&rc);
            if (!recv) { os_sleep_ms(1000); continue; }
            blog(LOG_INFO, "[ndi] recibiendo «%s»", name);
        }
        NDIVideo v; NDIAudio a; NDIMeta m;
        int type = N.recv_capture_v3(recv, &v, &a, &m, 200);
        if (type == kFrameVideo) {
            struct obs_source_frame f = {0}; enum video_format fmt = VIDEO_FORMAT_NONE;
            switch (v.FourCC) {
                case FOURCC('U','Y','V','Y'): fmt = VIDEO_FORMAT_UYVY; break;
                case FOURCC('B','G','R','A'): fmt = VIDEO_FORMAT_BGRA; break;
                case FOURCC('B','G','R','X'): fmt = VIDEO_FORMAT_BGRX; break;
                case FOURCC('R','G','B','A'): case FOURCC('R','G','B','X'): fmt = VIDEO_FORMAT_RGBA; break;
                case FOURCC('N','V','1','2'): fmt = VIDEO_FORMAT_NV12; break;
                case FOURCC('I','4','2','0'): fmt = VIDEO_FORMAT_I420; break;
            }
            if (fmt != VIDEO_FORMAT_NONE && v.p_data) {
                f.format = fmt; f.width = v.xres; f.height = v.yres;
                f.timestamp = v.timestamp != kUndefined && v.timestamp > 0 ? (uint64_t)v.timestamp * 100 : os_gettime_ns();
                f.data[0] = v.p_data; f.linesize[0] = v.line_stride_in_bytes;
                if (fmt == VIDEO_FORMAT_NV12) { f.data[1] = v.p_data + v.line_stride_in_bytes * v.yres; f.linesize[1] = v.line_stride_in_bytes; }
                if (fmt == VIDEO_FORMAT_I420) {
                    f.data[1] = v.p_data + v.line_stride_in_bytes * v.yres; f.linesize[1] = v.line_stride_in_bytes / 2;
                    f.data[2] = f.data[1] + f.linesize[1] * (v.yres / 2); f.linesize[2] = f.linesize[1];
                }
                bool yuv = fmt == VIDEO_FORMAT_UYVY || fmt == VIDEO_FORMAT_NV12 || fmt == VIDEO_FORMAT_I420;
                f.full_range = !yuv;
                video_format_get_parameters_for_format(v.yres >= 720 ? VIDEO_CS_709 : VIDEO_CS_601, yuv ? VIDEO_RANGE_PARTIAL : VIDEO_RANGE_FULL,
                                                       fmt, f.color_matrix, f.color_range_min, f.color_range_max);
                obs_source_output_video(in->source, &f);
                lastFrame = os_gettime_ns(); blank = false;
            }
            N.recv_free_video_v2(recv, &v);
        } else if (type == kFrameAudio) {
            if (a.p_data && a.no_samples > 0 && a.no_channels > 0) {
                struct obs_source_audio o = {0}; int ch = a.no_channels >= 2 ? 2 : 1;
                for (int i = 0; i < ch; i++) o.data[i] = a.p_data + (size_t)i * a.channel_stride_in_bytes;
                o.frames = (uint32_t)a.no_samples; o.speakers = ch == 2 ? SPEAKERS_STEREO : SPEAKERS_MONO;
                o.format = AUDIO_FORMAT_FLOAT_PLANAR; o.samples_per_sec = (uint32_t)a.sample_rate;
                o.timestamp = a.timestamp != kUndefined && a.timestamp > 0 ? (uint64_t)a.timestamp * 100 : os_gettime_ns();
                obs_source_output_audio(in->source, &o);
            }
            N.recv_free_audio_v3(recv, &a);
        } else if (type == kFrameMeta) {
            N.recv_free_metadata(recv, &m);
        } else if (type == kFrameError) {
            N.recv_destroy(recv); recv = NULL; os_sleep_ms(500);
        }
        if (!blank && os_gettime_ns() - lastFrame > 3000000000ULL) { obs_source_output_video(in->source, NULL); blank = true; }   // fuente perdida: negro, no imagen congelada
    }
    if (recv) N.recv_destroy(recv);
    bfree(name);
    return NULL;
}
static const char *ndiInName(void *u) { return "Fuente NDI"; }
static void ndiInUpdate(void *d, obs_data_t *s) {
    NDIIn *in = d; const char *name = obs_data_get_string(s, "bcNDI");
    pthread_mutex_lock(&in->lock);
    if (!in->wanted || strcmp(in->wanted, name ?: "") || in->lowBandwidth != obs_data_get_bool(s, "bcNDILow")) {
        bfree(in->wanted); in->wanted = bstrdup(name ?: ""); in->lowBandwidth = obs_data_get_bool(s, "bcNDILow"); in->changed = true;
    }
    pthread_mutex_unlock(&in->lock);
}
static void *ndiInCreate(obs_data_t *s, obs_source_t *src) {
    NDIIn *in = bzalloc(sizeof *in); in->source = src; pthread_mutex_init(&in->lock, NULL);
    ndiInUpdate(in, s);
    if (loadNDI()) { in->running = true; in->threadUp = pthread_create(&in->thread, NULL, recvThread, in) == 0; }
    return in;
}
static void ndiInDestroy(void *d) {
    NDIIn *in = d; in->running = false;
    if (in->threadUp) pthread_join(in->thread, NULL);
    pthread_mutex_destroy(&in->lock); bfree(in->wanted); bfree(in);
}
static obs_properties_t *ndiInProps(void *d) {
    obs_properties_t *p = obs_properties_create();
    obs_property_t *list = obs_properties_add_list(p, "bcNDI", "Fuente NDI", OBS_COMBO_TYPE_EDITABLE, OBS_COMBO_FORMAT_STRING);
    for (NSString *n in BCNDI.shared.sources) obs_property_list_add_string(list, n.UTF8String, n.UTF8String);
    obs_properties_add_bool(p, "bcNDILow", "Calidad reducida (menos red)");
    return p;
}

#pragma mark - Salida de Programa por NDI

typedef struct { obs_output_t *output; pthread_mutex_t lock; void *sender; int fpsN, fpsD; float *planar; size_t planarCap; } NDIOut;
static const char *ndiOutName(void *u) { return "NDI · Programa"; }
static void *ndiOutCreate(obs_data_t *s, obs_output_t *o) { NDIOut *n = bzalloc(sizeof *n); n->output = o; pthread_mutex_init(&n->lock, NULL); return n; }
static void ndiOutDestroy(void *d) { NDIOut *n = d; pthread_mutex_destroy(&n->lock); bfree(n->planar); bfree(n); }
static bool ndiOutStart(void *d) { return obs_output_begin_data_capture(((NDIOut *)d)->output, 0); }
static void ndiOutStop(void *d, uint64_t ts) { obs_output_end_data_capture(((NDIOut *)d)->output); }
static void ndiOutVideo(void *d, struct video_data *frame) {
    NDIOut *n = d; pthread_mutex_lock(&n->lock);
    if (n->sender) {
        video_t *vo = obs_output_video(n->output); uint32_t w = video_output_get_width(vo), h = video_output_get_height(vo);
        const struct video_scale_info *conv = obs_output_get_video_conversion(n->output);
        if (conv && conv->width) { w = conv->width; h = conv->height; }
        NDIVideo v = {(int)w, (int)h, FOURCC('U','Y','V','Y'), n->fpsN, n->fpsD, (float)w / (float)h, 1 /* progresivo */,
                      kSynthesize, frame->data[0], (int)frame->linesize[0], NULL, 0};
        N.send_send_video_v2(n->sender, &v);   // síncrono: copia antes de volver, el búfer de libobs sigue siendo nuestro
    }
    pthread_mutex_unlock(&n->lock);
}
static void ndiOutAudio(void *param, size_t mix, struct audio_data *data) {
    NDIOut *n = param; pthread_mutex_lock(&n->lock);
    if (n->sender && data->frames) {
        size_t need = (size_t)data->frames * 2;
        if (need > n->planarCap) { n->planar = brealloc(n->planar, need * sizeof(float)); n->planarCap = need; }
        memcpy(n->planar, data->data[0], data->frames * sizeof(float));
        memcpy(n->planar + data->frames, data->data[1] ?: data->data[0], data->frames * sizeof(float));
        NDIAudio a = {48000, 2, (int)data->frames, kSynthesize, FOURCC('F','L','T','p'), (uint8_t *)n->planar, (int)(data->frames * sizeof(float)), NULL, 0};
        N.send_send_audio_v3(n->sender, &a);
    }
    pthread_mutex_unlock(&n->lock);
}

void BCRegisterNDI(void) {
    struct obs_source_info in = {
        .id = "bc_ndi_source", .type = OBS_SOURCE_TYPE_INPUT,
        .output_flags = OBS_SOURCE_ASYNC_VIDEO | OBS_SOURCE_AUDIO | OBS_SOURCE_DO_NOT_DUPLICATE,
        .get_name = ndiInName, .create = ndiInCreate, .destroy = ndiInDestroy, .update = ndiInUpdate, .get_properties = ndiInProps,
        .icon_type = OBS_ICON_TYPE_MEDIA,
    };
    obs_register_source(&in);
    struct obs_output_info out = {
        .id = "boig_ndi_output", .flags = OBS_OUTPUT_VIDEO, .get_name = ndiOutName,
        .create = ndiOutCreate, .destroy = ndiOutDestroy, .start = ndiOutStart, .stop = ndiOutStop, .raw_video = ndiOutVideo,
    };
    obs_register_output(&out);
}

#pragma mark - Búsqueda de fuentes y control de la salida

@implementation BCNDI {
    void *_finder; NSArray<NSString *> *_sources, *_all; NSTimer *_poll;
    obs_output_t *_out; NSString *_outputName; BOOL _audioConnected;
}
+ (instancetype)shared { static BCNDI *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCNDI new]; }); return s; }
- (NSArray<NSString *> *)sources { @synchronized (self) { return _sources ?: @[]; } }
- (void)startDiscovery {
    if (_finder || !loadNDI()) return;
    NDIFindCreate fc = {true, NULL, NULL}; _finder = N.find_create_v2(&fc);
    if (!_finder) return;
    _poll = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) { [self refresh]; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self refresh]; });
}
- (void)refresh {
    if (!_finder) return;
    uint32_t count = 0; const NDISource *list = N.find_get_current_sources(_finder, &count);
    NSMutableArray *names = [NSMutableArray array], *all = [NSMutableArray array];
    for (uint32_t i = 0; i < count; i++) {
        NSString *s = list[i].p_ndi_name ? @(list[i].p_ndi_name) : nil; if (s) [all addObject:s];
        if (s.length && !(_outputName && [s hasSuffix:[NSString stringWithFormat:@"(%@)", _outputName]])) [names addObject:s];   // no ofrecer nuestra propia salida
    }
    [names sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    @synchronized (self) { _sources = names; _all = all; }
}
- (NSArray<NSString *> *)allSourcesIncludingOwn { @synchronized (self) { return _all ?: @[]; } }
- (NSString *)outputName { return _outputName; }
- (NSInteger)outputConnections {
    if (!_out) return 0; NDIOut *n = obs_obj_get_data(_out); return n && n->sender ? N.send_get_no_connections(n->sender, 0) : 0;
}
- (BOOL)startOutputNamed:(NSString *)name error:(NSString **)error {
    if (_out) return YES;
    if (!loadNDI()) { if (error) *error = BCNDIMissingHint(); return NO; }
    obs_canvas_t *canvas = MREngine.shared.programCanvas; struct obs_video_info ovi;
    if (!canvas || !obs_canvas_get_video_info(canvas, &ovi)) { if (error) *error = BCTr(@"El lienzo de Programa no está listo."); return NO; }
    NDISendCreate sc = {name.UTF8String, NULL, false, false};
    void *sender = N.send_create(&sc);
    if (!sender) { if (error) *error = BCTr(@"NDI no pudo crear la salida. Comprueba que no haya otra con el mismo nombre."); return NO; }
    _out = obs_output_create("boig_ndi_output", "NDI · Programa", NULL, NULL);
    if (!_out) { N.send_destroy(sender); if (error) *error = BCTr(@"No se pudo crear la salida."); return NO; }
    NDIOut *n = obs_obj_get_data(_out);
    pthread_mutex_lock(&n->lock); n->sender = sender; n->fpsN = (int)ovi.fps_num; n->fpsD = (int)ovi.fps_den; pthread_mutex_unlock(&n->lock);
    struct video_scale_info conv = {.format = VIDEO_FORMAT_UYVY, .width = ovi.output_width, .height = ovi.output_height, .colorspace = VIDEO_CS_709, .range = VIDEO_RANGE_PARTIAL};
    obs_output_set_media(_out, obs_canvas_get_video(canvas), NULL);
    obs_output_set_video_conversion(_out, &conv);
    if (!obs_output_start(_out)) { [self stopOutput]; if (error) *error = BCTr(@"No se pudo conectar la salida NDI al lienzo de Programa."); return NO; }
    struct audio_convert_info ac = {.samples_per_sec = 48000, .speakers = SPEAKERS_STEREO, .format = AUDIO_FORMAT_FLOAT_PLANAR};
    _audioConnected = audio_output_connect(obs_get_audio(), 0, &ac, ndiOutAudio, n);
    _outputName = [name copy];
    MRLog(@"NDI: Programa sale como «%@» (%ux%u%@)", name, ovi.output_width, ovi.output_height, _audioConnected ? @", con audio Master" : @", sin audio");
    return YES;
}
- (void)stopOutput {
    if (!_out) return;
    NDIOut *n = obs_obj_get_data(_out);
    if (_audioConnected) { audio_output_disconnect(obs_get_audio(), 0, ndiOutAudio, n); _audioConnected = NO; }
    obs_output_stop(_out);
    pthread_mutex_lock(&n->lock); void *sender = n->sender; n->sender = NULL; pthread_mutex_unlock(&n->lock);
    if (sender) N.send_destroy(sender);
    obs_output_release(_out); _out = NULL;
    if (_outputName) MRLog(@"NDI: salida «%@» detenida", _outputName);
    _outputName = nil;
}
@end
