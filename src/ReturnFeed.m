#import "ReturnFeed.h"
#include <os/lock.h>
#include <util/platform.h>

// Cada fuente entrega su audio en ráfagas a su ritmo; aquí se guarda en una cola por
// fuente y un reloj de 10 ms la consume a tiempo real (48 kHz), con un colchón de 60 ms.
static const uint32_t kRate = 48000, kCap = 48000, kPrime = 2880, kMaxFill = 14400;

@interface BCTap : NSObject {
@public
    obs_source_t *source;
    os_unfair_lock lock;
    float L[kCap], R[kCap];
    uint32_t rd, wr, fill;
    BOOL primed;
}
@end
@implementation BCTap
@end

@interface BCReturnConsumer () {
@public
    obs_source_t *own;
    NSMutableData *pending;
    dispatch_semaphore_t ready;
    double level;
}
@end
@implementation BCReturnConsumer
- (instancetype)init { if ((self = [super init])) { pending = [NSMutableData data]; ready = dispatch_semaphore_create(0); level = -96; } return self; }
- (double)level { return level; }
- (NSData *)waitForAudio:(NSTimeInterval)timeout {
    if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)))) return nil;
    @synchronized (self) { NSData *d = [pending copy]; pending.length = 0; return d.length ? d : nil; }
}
- (void)push:(const float *)interleaved frames:(uint32_t)n {
    @synchronized (self) {
        [pending appendBytes:interleaved length:n * 8];
        NSUInteger max = kRate / 2 * 8; // nadie lo lee: no acumular más de 0,5 s
        if (pending.length > max) [pending replaceBytesInRange:NSMakeRange(0, pending.length - max) withBytes:NULL length:0];
    }
    dispatch_semaphore_signal(ready);
}
@end

static void tapAudio(void *param, obs_source_t *source, const struct audio_data *data, bool muted) {
    BCTap *t = (__bridge BCTap *)param;
    const float *l = (const float *)data->data[0], *r = (const float *)(data->data[1] ?: data->data[0]);
    if (!l) return;
    os_unfair_lock_lock(&t->lock);
    for (uint32_t i = 0; i < data->frames; i++) {
        t->L[t->wr] = l[i]; t->R[t->wr] = r[i]; t->wr = (t->wr + 1) % kCap;
        if (t->fill < kCap) t->fill++; else t->rd = (t->rd + 1) % kCap;
    }
    os_unfair_lock_unlock(&t->lock);
}

@implementation BCReturnMixer {
    NSMutableArray<BCTap *> *_taps;
    NSMutableArray<BCReturnConsumer *> *_consumers;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    uint64_t _start, _produced;
    float *_mix, *_tmpL, *_tmpR, *_out;
}
+ (instancetype)shared { static BCReturnMixer *m; static dispatch_once_t once; dispatch_once(&once, ^{ m = [BCReturnMixer new]; }); return m; }
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _taps = [NSMutableArray array]; _consumers = [NSMutableArray array];
    _queue = dispatch_queue_create("boig.return.mix", DISPATCH_QUEUE_SERIAL);
    _tmpL = calloc(kCap, sizeof(float)); _tmpR = calloc(kCap, sizeof(float)); _mix = calloc(kCap * 2, sizeof(float)); _out = calloc(kCap * 2, sizeof(float));
    return self;
}
- (void)tapSource:(obs_source_t *)source {
    if (!source) return;
    dispatch_sync(_queue, ^{
        for (BCTap *t in self->_taps) if (t->source == source) return;
        BCTap *t = [BCTap new]; t->source = source; t->lock = OS_UNFAIR_LOCK_INIT;
        [self->_taps addObject:t];
        obs_source_add_audio_capture_callback(source, tapAudio, (__bridge void *)t);
    });
}
- (void)untapSource:(obs_source_t *)source {
    dispatch_sync(_queue, ^{
        for (BCTap *t in [self->_taps copy]) if (t->source == source) {
            obs_source_remove_audio_capture_callback(source, tapAudio, (__bridge void *)t);
            [self->_taps removeObject:t];
        }
        for (BCReturnConsumer *c in self->_consumers) if (c->own == source) c->own = NULL;
    });
}
- (BCReturnConsumer *)addConsumerExcluding:(obs_source_t *)own {
    BCReturnConsumer *c = [BCReturnConsumer new]; c->own = own;
    dispatch_sync(_queue, ^{
        [self->_consumers addObject:c];
        if (!self->_timer) {
            self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
            dispatch_source_set_timer(self->_timer, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, 1 * NSEC_PER_MSEC);
            __weak BCReturnMixer *weak = self;
            dispatch_source_set_event_handler(self->_timer, ^{ [weak tick]; });
            self->_start = os_gettime_ns(); self->_produced = 0;
            dispatch_resume(self->_timer);
        }
    });
    return c;
}
- (void)removeConsumer:(BCReturnConsumer *)consumer {
    if (!consumer) return;
    dispatch_sync(_queue, ^{
        [self->_consumers removeObject:consumer];
        dispatch_semaphore_signal(consumer->ready);
        if (!self->_consumers.count && self->_timer) { dispatch_source_cancel(self->_timer); self->_timer = nil; }
    });
}
- (void)stop {
    dispatch_sync(_queue, ^{
        if (self->_timer) { dispatch_source_cancel(self->_timer); self->_timer = nil; }
        for (BCTap *t in self->_taps) obs_source_remove_audio_capture_callback(t->source, tapAudio, (__bridge void *)t);
        [self->_taps removeAllObjects];
        for (BCReturnConsumer *c in self->_consumers) dispatch_semaphore_signal(c->ready);
        [self->_consumers removeAllObjects];
    });
}
// Lee n muestras de una fuente; si no hay bastante, silencio (y se vuelve a cebar).
static void pull(BCTap *t, uint32_t n, float *outL, float *outR) {
    os_unfair_lock_lock(&t->lock);
    if (t->fill > kMaxFill) { uint32_t drop = t->fill - kPrime; t->rd = (t->rd + drop) % kCap; t->fill -= drop; }
    if (!t->primed && t->fill >= kPrime) t->primed = YES;
    for (uint32_t i = 0; i < n; i++) {
        if (t->primed && t->fill) { outL[i] = t->L[t->rd]; outR[i] = t->R[t->rd]; t->rd = (t->rd + 1) % kCap; t->fill--; }
        else { outL[i] = outR[i] = 0; t->primed = NO; }
    }
    os_unfair_lock_unlock(&t->lock);
}
- (void)tick {
    uint64_t due = (os_gettime_ns() - _start) * kRate / 1000000000ULL;
    if (due <= _produced) return;
    uint32_t n = (uint32_t)MIN(due - _produced, (uint64_t)kRate / 10);
    _produced = due;
    NSUInteger taps = _taps.count, consumers = _consumers.count;
    if (!consumers) return;
    // Mezcla total de lo que suena en Master y la aportación de cada fuente.
    float *contrib = calloc((size_t)taps * n * 2, sizeof(float));
    memset(_mix, 0, n * 2 * sizeof(float));
    for (NSUInteger k = 0; k < taps; k++) {
        BCTap *t = _taps[k];
        uint32_t fillBefore = t->fill;
        pull(t, n, _tmpL, _tmpR);
        obs_source_t *s = t->source;
        float gain = (obs_source_muted(s) || !(obs_source_get_audio_mixers(s) & 1)) ? 0 : obs_source_get_volume(s);
        if (getenv("BC_RETURN_DEBUG") && _produced % 96000 < n) {
            float pk = 0; for (uint32_t i = 0; i < n; i++) pk = MAX(pk, fabsf(_tmpL[i]));
            blog(LOG_INFO, "[retorno] %s fill=%u primed=%d mixers=%u vol=%.2f muted=%d pk=%.4f", obs_source_get_name(s), fillBefore, t->primed, obs_source_get_audio_mixers(s), obs_source_get_volume(s), obs_source_muted(s), pk);
        }
        if (gain <= 0) continue;
        float *c = contrib + k * n * 2;
        for (uint32_t i = 0; i < n; i++) {
            c[2 * i] = _tmpL[i] * gain; c[2 * i + 1] = _tmpR[i] * gain;
            _mix[2 * i] += c[2 * i]; _mix[2 * i + 1] += c[2 * i + 1];
        }
    }
    for (BCReturnConsumer *consumer in _consumers) {
        memcpy(_out, _mix, n * 2 * sizeof(float));
        for (NSUInteger k = 0; k < taps; k++) if (_taps[k]->source == consumer->own) {
            float *c = contrib + k * n * 2;
            for (uint32_t i = 0; i < n * 2; i++) _out[i] -= c[i]; // menos su propia señal (exacto: misma muestra)
        }
        float peak = 0;
        for (uint32_t i = 0; i < n * 2; i++) {
            float v = _out[i]; v = v > 1 ? 1 : v < -1 ? -1 : v; _out[i] = v; // sin saturar el códec
            if (fabsf(v) > peak) peak = fabsf(v);
        }
        consumer->level = peak > 0 ? MAX(-96, 20 * log10f(peak)) : -96;
        [consumer push:_out frames:n];
    }
    free(contrib);
}
@end

#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>

static const uint32_t kFeedW = 960, kFeedH = 540;

@interface BCProgramFeed ()
- (void)encode:(struct video_data *)frame;
@end

// Salida "raw" propia sobre el lienzo de Programa: así libobs activa su lectura a CPU,
// igual que con las salidas reales (la API de callbacks crudos solo cubre el lienzo principal).
typedef struct { obs_output_t *output; uint32_t divisor, n; } BCTapOutput;
static const char *tapName(void *u) { return "Retorno de Programa"; }
static void *tapCreate(obs_data_t *s, obs_output_t *o) { BCTapOutput *t = calloc(1, sizeof(*t)); t->output = o; t->divisor = 1; return t; }
static void tapDestroy(void *p) { free(p); }
static bool tapStart(void *p) { return obs_output_begin_data_capture(((BCTapOutput *)p)->output, 0); }
static void tapStop(void *p, uint64_t ts) { obs_output_end_data_capture(((BCTapOutput *)p)->output); }
static void tapVideo(void *p, struct video_data *frame) {
    BCTapOutput *t = p;
    if (t->n++ % t->divisor) return;
    @autoreleasepool { [BCProgramFeed.shared encode:frame]; }
}
@implementation BCProgramFeed {
    NSCondition *_cond;
    NSData *_jpeg; uint64_t _seq;
    NSInteger _viewers; obs_output_t *_output;
    CGColorSpaceRef _space;
}
+ (instancetype)shared { static BCProgramFeed *f; static dispatch_once_t once; dispatch_once(&once, ^{ f = [BCProgramFeed new]; }); return f; }
- (instancetype)init { if ((self = [super init])) { _cond = [NSCondition new]; _space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); } return self; }

- (void)encode:(struct video_data *)frame {
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, frame->data[0], (size_t)frame->linesize[0] * kFeedH, NULL);
    CGImageRef img = CGImageCreate(kFeedW, kFeedH, 8, 32, frame->linesize[0], _space,
                                   kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, dp, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(dp);
    if (!img) return;
    NSMutableData *out = [NSMutableData dataWithCapacity:80000];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
    if (dst) {
        CGImageDestinationAddImage(dst, img, (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.72});
        BOOL ok = CGImageDestinationFinalize(dst); CFRelease(dst);
        if (ok) { [_cond lock]; _jpeg = out; _seq++; [_cond broadcast]; [_cond unlock]; }
    }
    CGImageRelease(img);
}
- (void)setVideo:(video_t *)video { @synchronized (self) { [self disconnect]; _video = video; if (_viewers > 0) [self connect]; } }
- (void)connect {
    if (_output || !_video) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct obs_output_info info = {.id = "boig_return_program", .flags = OBS_OUTPUT_VIDEO, .get_name = tapName,
            .create = tapCreate, .destroy = tapDestroy, .start = tapStart, .stop = tapStop, .raw_video = tapVideo};
        obs_register_output(&info);
    });
    _output = obs_output_create("boig_return_program", "Retorno de Programa", NULL, NULL);
    if (!_output) return;
    const struct video_output_info *info = video_output_get_info(_video);
    double fps = info && info->fps_den ? (double)info->fps_num / info->fps_den : 30;
    BCTapOutput *t = obs_obj_get_data(_output); t->divisor = MAX(1, (uint32_t)lround(fps / 15)); // ~15 fps
    struct video_scale_info conv = {.format = VIDEO_FORMAT_BGRA, .width = kFeedW, .height = kFeedH, .range = VIDEO_RANGE_FULL, .colorspace = VIDEO_CS_709};
    obs_output_set_media(_output, _video, NULL);
    obs_output_set_video_conversion(_output, &conv);
    BOOL ok = obs_output_start(_output);
    blog(LOG_INFO, "Retorno de vídeo del Programa %s (%ux%u, 1/%u)", ok ? "activo" : "no disponible", kFeedW, kFeedH, t->divisor);
    if (!ok) { obs_output_release(_output); _output = NULL; }
}
- (void)disconnect {
    if (_output) { obs_output_stop(_output); obs_output_release(_output); _output = NULL; }
}
- (void)addViewer { @synchronized (self) { if (++_viewers == 1) [self connect]; } }
- (void)removeViewer { @synchronized (self) { if (_viewers > 0 && --_viewers == 0) [self disconnect]; } }
- (void)stop { @synchronized (self) { [self disconnect]; _video = NULL; _viewers = 0; } [_cond lock]; [_cond broadcast]; [_cond unlock]; }
- (NSData *)waitForFrameAfter:(uint64_t *)seq timeout:(NSTimeInterval)timeout {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    [_cond lock];
    while (_seq <= *seq) if (![_cond waitUntilDate:limit]) break;
    NSData *d = _seq > *seq ? _jpeg : nil; if (d) *seq = _seq;
    [_cond unlock];
    return d;
}
@end
