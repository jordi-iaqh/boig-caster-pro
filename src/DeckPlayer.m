#import "DeckPlayer.h"
#import <AVFoundation/AVFoundation.h>
#include <util/platform.h>
#include <util/threading.h>
#include <callback/proc.h>

static const AVAudioFrameCount kChunk = 480;   // 10 ms a 48 kHz
static const AVAudioFrameCount kCache = 32768;

// Velocidad sin Key Lock: remuestreo propio (interpolación cúbica) leyendo el archivo; preciso a la muestra y sin retardo.
// Con Key Lock: el mismo lector a velocidad normal → AVAudioUnitTimePitch (cambia el tempo, no el tono).
@interface BCDeckEngine : NSObject {
@public
    obs_source_t *src; NSLock *lock;
    AVAudioFile *file; NSString *path; double sr, fileSR; int64_t fileFrames;
    AVAudioPCMBuffer *fbuf; int64_t fbase; AVAudioFrameCount flen; AVAudioChannelCount fch;
    volatile enum obs_media_state state; double pos;   // cabeza de lectura (muestras del archivo)
    double outPos;                                     // lo que ya ha salido (con Key Lock el time-pitch lee por delante)
    double loopStart, loopEnd;                         // bucle activo (muestras del archivo); loopEnd 0 = sin bucle
    // Costura del bucle: al volver al inicio, 4 ms de fundido con lo que seguiría tras el final (sin «clic»).
    AVAudioPCMBuffer *tbuf; int64_t tbase; AVAudioFrameCount tlen; double tailPos; int xfLeft, xfN;
    double rate; BOOL keylock, tpDirty;
    AVAudioEngine *eng; AVAudioSourceNode *node; AVAudioUnitTimePitch *tp; AVAudioPCMBuffer *obuf;
    float *outL, *outR;
    volatile BOOL alive; dispatch_semaphore_t done; uint64_t ts;
}
@end
@implementation BCDeckEngine
- (BOOL)setup {
    struct obs_audio_info ai; sr = obs_get_audio_info(&ai) ? ai.samples_per_sec : 48000;
    outL = calloc(4096, sizeof(float)); outR = calloc(4096, sizeof(float)); rate = 1;
    AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:sr channels:2];
    eng = [AVAudioEngine new]; tp = [AVAudioUnitTimePitch new];
    __unsafe_unretained BCDeckEngine *me = self;
    node = [[AVAudioSourceNode alloc] initWithFormat:f renderBlock:^OSStatus(BOOL *silence, const AudioTimeStamp *t, AVAudioFrameCount n, AudioBufferList *abl) {
        float *L = abl->mBuffers[0].mData, *R = abl->mNumberBuffers > 1 ? abl->mBuffers[1].mData : NULL;
        [me produce:L right:R frames:n step:me->fileSR / me->sr]; return noErr;
    }];
    [eng attachNode:node]; [eng attachNode:tp];
    NSError *e = nil;
    if (![eng enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:f maximumFrameCount:4096 error:&e]) { blog(LOG_WARNING, "[deck] render manual: %s", e.description.UTF8String); return NO; }
    [eng connect:node to:tp format:f]; [eng connect:tp to:eng.mainMixerNode format:f];
    obuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:eng.manualRenderingFormat frameCapacity:4096];
    if (![eng startAndReturnError:&e]) { blog(LOG_WARNING, "[deck] arranque: %s", e.description.UTF8String); return NO; }
    return YES;
}
- (void)dealloc { free(outL); free(outR); }
// Deja en memoria las muestras [a, b] del archivo.
- (void)ensure:(int64_t)a to:(int64_t)b {
    a = MAX(0, a); if (b >= fileFrames) b = fileFrames - 1; if (b < a) return;
    if (fbuf && a >= fbase && b < fbase + (int64_t)flen) return;
    if (!fbuf) fbuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:kCache];
    file.framePosition = a; fbuf.frameLength = 0;
    [file readIntoBuffer:fbuf frameCount:(AVAudioFrameCount)MIN((int64_t)kCache, fileFrames - a) error:nil];
    fbase = a; flen = fbuf.frameLength;
}
static inline float dkTail(BCDeckEngine *k, int c, int64_t i) {
    int64_t j = i - k->tbase; if (!k->tbuf || j < 0 || j >= (int64_t)k->tlen) return 0;
    return k->tbuf.floatChannelData[MIN((AVAudioChannelCount)c, k->fch - 1)][j];
}
static inline float dkCubic(float y0, float y1, float y2, float y3, float f) {
    return y1 + .5f * f * (y2 - y0 + f * (2 * y0 - 5 * y1 + 4 * y2 - y3 + f * (3 * (y1 - y2) + y3 - y0)));
}
// Guarda en memoria lo que hay justo después del final del bucle (para el fundido de la costura).
static void dkReadTail(BCDeckEngine *k) {
    if (!k->file || k->loopEnd <= k->loopStart) return;
    AVAudioFrameCount need = (AVAudioFrameCount)(k->fileSR * .004 * 4) + 64;
    if (!k->tbuf || k->tbuf.frameCapacity < need) k->tbuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:k->file.processingFormat frameCapacity:need];
    int64_t a = MAX(0, (int64_t)floor(k->loopEnd) - 8); k->tbase = a; k->tlen = 0;
    if (a >= k->fileFrames) return;
    AVAudioFramePosition keep = k->file.framePosition; k->file.framePosition = a; k->tbuf.frameLength = 0;
    [k->file readIntoBuffer:k->tbuf frameCount:(AVAudioFrameCount)MIN((int64_t)need, k->fileFrames - a) error:nil];
    k->tlen = k->tbuf.frameLength; k->file.framePosition = keep;   // la caché principal no cambia: «ensure» siempre fija su posición
}
static inline float dkAt(BCDeckEngine *k, int c, int64_t i) {
    if (i < 0 || i >= k->fileFrames) return 0;
    int64_t j = i - k->fbase; if (j < 0 || j >= (int64_t)k->flen) return 0;
    return k->fbuf.floatChannelData[MIN((AVAudioChannelCount)c, k->fch - 1)][j];
}
// Rellena n muestras avanzando «step» muestras del archivo por cada una (cúbica de Catmull-Rom).
- (void)produce:(float *)L right:(float *)R frames:(AVAudioFrameCount)n step:(double)step {
    if (!file) { memset(L, 0, n * sizeof(float)); if (R) memset(R, 0, n * sizeof(float)); return; }
    for (AVAudioFrameCount i = 0; i < n; i++) {
        int64_t i0 = (int64_t)floor(pos); float f = (float)(pos - i0);
        if (i0 - 1 < fbase || i0 + 2 >= fbase + (int64_t)flen) [self ensure:i0 - 2 to:i0 + 3 + (int64_t)(step * (n - i))];
        float gIn = 1, gOut = 0; int64_t t0 = 0; float tf = 0;
        if (xfLeft > 0) {   // fundido de potencia constante entre el inicio del bucle y lo que seguiría tras su final
            float g = (float)(xfN - xfLeft + .5f) / xfN; gIn = sinf(g * (float)M_PI_2); gOut = cosf(g * (float)M_PI_2);
            t0 = (int64_t)floor(tailPos); tf = (float)(tailPos - t0);
        }
        for (int c = 0; c < 2; c++) {
            float v = dkCubic(dkAt(self, c, i0 - 1), dkAt(self, c, i0), dkAt(self, c, i0 + 1), dkAt(self, c, i0 + 2), f);
            if (xfLeft > 0) v = v * gIn + dkCubic(dkTail(self, c, t0 - 1), dkTail(self, c, t0), dkTail(self, c, t0 + 1), dkTail(self, c, t0 + 2), tf) * gOut;
            if (c == 0) L[i] = v; else if (R) R[i] = v;
        }
        if (xfLeft > 0) { tailPos += step; xfLeft--; }
        pos += step;
        if (loopEnd > loopStart && pos >= loopEnd) {   // bucle exacto, sin hueco
            tailPos = pos; pos -= loopEnd - loopStart;
            xfN = MAX(1, (int)(sr * .004)); xfLeft = tlen ? xfN : 0;
        }
    }
}
- (void)load:(NSString *)p {
    [lock lock];
    file = nil; fbuf = nil; flen = 0; fileFrames = 0; pos = outPos = 0; loopStart = loopEnd = 0; xfLeft = 0; tlen = 0; state = OBS_MEDIA_STATE_NONE; path = p;
    NSError *e = nil;
    AVAudioFile *f = p.length ? [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:p] commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&e] : nil;
    if (f) { file = f; fileSR = f.processingFormat.sampleRate; fileFrames = f.length; fch = MAX(1, f.processingFormat.channelCount); state = OBS_MEDIA_STATE_STOPPED; }
    else if (p.length) { blog(LOG_WARNING, "[deck] no se puede abrir %s", p.UTF8String); state = OBS_MEDIA_STATE_ERROR; }
    [lock unlock];
}
- (void)loop {
    while (alive) {
        uint64_t now = os_gettime_ns();
        AVAudioFrameCount frames = 0; float *L = outL, *R = outR;
        [lock lock];
        if (state == OBS_MEDIA_STATE_PLAYING && file) {
            if (!ts || ts + 200000000ULL < now) ts = now;   // arranque o retraso: vuelve a la hora actual
            if (ts > now + 30000000ULL) { [lock unlock]; os_sleepto_ns(ts - 30000000ULL); continue; }
            double r = MAX(.25, MIN(4, rate > 0 ? rate : 1));
            if (keylock) {
                if (tpDirty) { [tp reset]; pos = outPos; tpDirty = NO; }
                tp.rate = r; NSError *e = nil;
                if ([eng renderOffline:kChunk toBuffer:obuf error:&e] == AVAudioEngineManualRenderingStatusSuccess) { frames = obuf.frameLength; L = obuf.floatChannelData[0]; R = obuf.floatChannelData[1]; }
                outPos += frames * r * fileSR / sr;
                if (loopEnd > loopStart && outPos >= loopEnd) outPos -= loopEnd - loopStart;
            } else { [self produce:outL right:outR frames:kChunk step:r * fileSR / sr]; frames = kChunk; outPos = pos; }
            if (outPos >= fileFrames) { state = OBS_MEDIA_STATE_ENDED; pos = outPos = fileFrames; }
        } else ts = 0;
        uint64_t when = ts;
        if (frames) ts += (uint64_t)(frames * 1000000000.0 / sr);
        [lock unlock];
        if (frames) {
            struct obs_source_audio a = {0};
            a.data[0] = (const uint8_t *)L; a.data[1] = (const uint8_t *)R;
            a.frames = frames; a.speakers = SPEAKERS_STEREO; a.format = AUDIO_FORMAT_FLOAT_PLANAR; a.samples_per_sec = (uint32_t)sr; a.timestamp = when;
            obs_source_output_audio(src, &a);
        } else os_sleep_ms(5);
    }
    dispatch_semaphore_signal(done);
}
@end

#pragma mark Fuente OBS

static const char *dkName(void *u) { return "Boig · Reproductor de lista"; }
static void dkUpdate(void *d, obs_data_t *s) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d;
    NSString *p = @(obs_data_get_string(s, "local_file") ?: "");
    if (![p isEqual:k->path ?: @""]) [k load:p];
    double sp = obs_data_get_double(s, "speed"); BOOL kl = obs_data_get_bool(s, "keylock");
    [k->lock lock]; k->rate = sp > 0 ? sp : 1; if (kl != k->keylock) k->tpDirty = YES; k->keylock = kl; [k->lock unlock];
    if (getenv("BC_DEBUG_BOARD_OUT")) blog(LOG_INFO, "[deck] %s: velocidad %.4f key %d (%s)", obs_source_get_name(k->src), k->rate, kl, p.lastPathComponent.UTF8String);
}
static void dkSetTime(void *d, int64_t ms);
static void dkProcSeek(void *d, calldata_t *cd);
static void dkPlayPause(void *d, bool pause);
// Bucle: start_ms/end_ms en tiempo de la canción; end 0 = quitar. Pausa inmediata (CUE).
static void dkProcLoop(void *d, calldata_t *cd) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; double a = calldata_float(cd, "start"), b = calldata_float(cd, "end");
    [k->lock lock];
    if (b > a && k->fileSR > 0) {
        k->loopStart = a / 1000 * k->fileSR; k->loopEnd = MIN((double)k->fileFrames, b / 1000 * k->fileSR);
        // La cabeza de lectura va unos ms por delante (y puede haber dado ya la vuelta al bucle anterior): se lleva dentro del nuevo con la misma fase.
        double len = k->loopEnd - k->loopStart;
        if (len > 0) for (int i = 0; i < 2; i++) { double *q = i ? &k->outPos : &k->pos;
            if (*q < k->loopStart || *q >= k->loopEnd) *q = k->loopStart + fmod(fmod(*q - k->loopStart, len) + len, len); }
        k->xfLeft = 0; dkReadTail(k);
    }
    else { k->loopStart = k->loopEnd = 0; k->xfLeft = 0; }
    [k->lock unlock];
}
static void dkProcPause(void *d, calldata_t *cd) { dkPlayPause(d, calldata_bool(cd, "paused")); }
static void *dkCreate(obs_data_t *s, obs_source_t *src) {
    BCDeckEngine *k = [BCDeckEngine new]; k->src = src; k->lock = [NSLock new]; k->done = dispatch_semaphore_create(0);
    if (![k setup]) return NULL;
    k->alive = YES;
    NSThread *t = [[NSThread alloc] initWithBlock:^{ [k loop]; }]; t.qualityOfService = NSQualityOfServiceUserInteractive; t.name = @"Boig deck"; [t start];
    dkUpdate((__bridge void *)k, s);
    void *data = (__bridge_retained void *)k;
    proc_handler_t *ph = obs_source_get_proc_handler(src);
    proc_handler_add(ph, "void seek_ms(int ms)", dkProcSeek, data);
    proc_handler_add(ph, "void loop_ms(float start, float end)", dkProcLoop, data);
    proc_handler_add(ph, "void set_paused(bool paused)", dkProcPause, data);
    return data;
}
static void dkDestroy(void *d) {
    BCDeckEngine *k = (__bridge_transfer BCDeckEngine *)d;
    k->alive = NO; dispatch_semaphore_wait(k->done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    [k->lock lock]; [k->eng stop]; [k->lock unlock];
}
static void dkDefaults(obs_data_t *s) { obs_data_set_default_double(s, "speed", 1); obs_data_set_default_bool(s, "keylock", false); }
static void dkPlayPause(void *d, bool pause) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; [k->lock lock];
    if (pause && k->state == OBS_MEDIA_STATE_PLAYING) k->state = OBS_MEDIA_STATE_PAUSED;
    else if (!pause && k->state == OBS_MEDIA_STATE_PAUSED) { k->state = OBS_MEDIA_STATE_PLAYING; k->ts = 0; }
    [k->lock unlock];
}
static void dkRestart(void *d) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; [k->lock lock];
    if (k->file) { k->pos = k->outPos = 0; k->loopStart = k->loopEnd = 0; k->tpDirty = YES; k->state = OBS_MEDIA_STATE_PLAYING; k->ts = 0; }
    [k->lock unlock];
}
static void dkStop(void *d) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; [k->lock lock];
    if (k->file) k->state = OBS_MEDIA_STATE_STOPPED; k->pos = k->outPos = 0; k->loopStart = k->loopEnd = 0;
    [k->lock unlock];
}
static int64_t dkDuration(void *d) { BCDeckEngine *k = (__bridge BCDeckEngine *)d; return k->fileSR > 0 ? (int64_t)(k->fileFrames / k->fileSR * 1000) : 0; }
static double dkPosMs(BCDeckEngine *k) { return k->fileSR > 0 ? k->outPos / k->fileSR * 1000 : 0; }
static int64_t dkTime(void *d) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; double p = dkPosMs(k); uint64_t ts = k->ts, now = os_gettime_ns();
    double r = k->rate > 0 ? k->rate : 1;
    if (k->state == OBS_MEDIA_STATE_PLAYING && ts > now) p -= (ts - now) / 1e6 * r;   // lo preparado que aún no ha sonado
    if (k->loopEnd > k->loopStart && k->fileSR > 0) { double a = k->loopStart / k->fileSR * 1000, b = k->loopEnd / k->fileSR * 1000; if (p < a && p > a - 300) p += b - a; }   // recién dada la vuelta
    return (int64_t)MAX(0, p);
}
static void dkSetTime(void *d, int64_t ms) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; [k->lock lock];
    if (k->file) {
        if (k->state == OBS_MEDIA_STATE_ENDED) k->state = OBS_MEDIA_STATE_PAUSED;
        double tf = ms / 1000.0 * k->fileSR;
        if (k->loopEnd > k->loopStart && (tf < k->loopStart - 1 || tf >= k->loopEnd)) k->loopStart = k->loopEnd = 0;
        // El audio ya preparado (hasta ts) sigue sonando: la posición pedida tiene que oírse «ahora», así que se adelanta lo que falta.
        double ahead = 0; uint64_t now = os_gettime_ns();
        if (k->state == OBS_MEDIA_STATE_PLAYING && k->ts > now) ahead = (k->ts - now) / 1e6 * (k->rate > 0 ? k->rate : 1);
        k->pos = k->outPos = MAX(0, MIN((double)k->fileFrames, (ms + ahead) / 1000.0 * k->fileSR)); k->tpDirty = YES; k->xfLeft = 0;
    }
    [k->lock unlock];
}
static enum obs_media_state dkState(void *d) { return ((__bridge BCDeckEngine *)d)->state; }
// Salto inmediato (sin esperar al siguiente fotograma, para cuadrar golpes con SYNC).
static void dkProcSeek(void *d, calldata_t *cd) {
    BCDeckEngine *k = (__bridge BCDeckEngine *)d; int64_t before = dkTime(d);
    dkSetTime(d, calldata_int(cd, "ms"));
    if (getenv("BC_DEBUG_BOARD_OUT")) blog(LOG_INFO, "[deck] seek %lld: antes %lld, ahora %lld, estado %d", (long long)calldata_int(cd, "ms"), (long long)before, (long long)dkTime(d), (int)k->state);
}

void BCRegisterDeckPlayer(void) {
    struct obs_source_info info = {
        .id = "boig_deck_player", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_AUDIO | OBS_SOURCE_CONTROLLABLE_MEDIA | OBS_SOURCE_CAP_DISABLED,
        .get_name = dkName, .create = dkCreate, .destroy = dkDestroy, .update = dkUpdate, .get_defaults = dkDefaults,
        .media_play_pause = dkPlayPause, .media_restart = dkRestart, .media_stop = dkStop,
        .media_get_duration = dkDuration, .media_get_time = dkTime, .media_set_time = dkSetTime, .media_get_state = dkState,
    };
    obs_register_source(&info);
}

#pragma mark BPM

// Envolvente de ataques (energía que sube, con los graves reforzados) a ~100 valores por segundo,
// autocorrelación entre 70 y 180 BPM con preferencia suave por el tempo habitual, y fase del primer golpe.
BOOL BCDeckAnalyzeBPM(NSString *path, double *bpmOut, double *firstOut) {
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil]; if (!f) return NO;
    double sr = f.processingFormat.sampleRate; if (sr <= 0) return NO;
    AVAudioFramePosition total = MIN(f.length, (AVAudioFramePosition)(sr * 240));
    NSInteger hop = (NSInteger)round(sr / 100); double fr = sr / hop;
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:(AVAudioFrameCount)(hop * 200)];
    NSMutableData *envD = [NSMutableData data]; double lp = 0, a = exp(-2 * M_PI * 150 / sr), prev = 0;
    while (f.framePosition < total) {
        b.frameLength = 0; if (![f readIntoBuffer:b frameCount:b.frameCapacity error:nil] || !b.frameLength) break;
        AVAudioChannelCount nc = b.format.channelCount; float *const *ch = b.floatChannelData;
        for (AVAudioFrameCount i = 0; i + hop <= b.frameLength; i += hop) {
            double eAll = 0, eLow = 0;
            for (NSInteger j = 0; j < hop; j++) {
                double x = 0; for (AVAudioChannelCount c = 0; c < nc; c++) x += ch[c][i + j]; x /= nc;
                lp = a * lp + (1 - a) * x; eAll += x * x; eLow += lp * lp;
            }
            double e = log1p(1000 * (eAll + 4 * eLow) / hop);
            float o = (float)MAX(0, e - prev); prev = e; [envD appendBytes:&o length:sizeof o];
        }
    }
    NSInteger n = envD.length / sizeof(float); const float *o = envD.bytes;
    if (n < fr * 8) return NO;
    // Quita la media local (deja solo los picos).
    float *env = calloc(n, sizeof(float)); NSInteger w = (NSInteger)(fr * .5);
    double run = 0; for (NSInteger i = 0; i < n; i++) { run += o[i]; if (i >= w) run -= o[i - w]; env[i] = MAX(0, o[i] - (float)(run / MIN(i + 1, w))); }
    NSInteger lmin = (NSInteger)floor(60 * fr / 180), lmax = (NSInteger)ceil(60 * fr / 70);
    double *ac = calloc(lmax * 4 + 2, sizeof(double));
    for (NSInteger L = 1; L <= lmax * 4 && L < n; L++) { double s = 0; for (NSInteger i = 0; i + L < n; i++) s += env[i] * env[i + L]; ac[L] = s / (n - L); }
    double best = -1, bestL = 0, sum = 0; NSInteger cnt = 0;
    for (NSInteger L = lmin; L <= lmax; L++) {
        double sc = ac[L] + .5 * ac[MIN(L * 2, lmax * 4)] + .25 * ac[MIN(L * 4, lmax * 4)];
        double bpm = 60 * fr / L, wgt = exp(-pow(log2(bpm / 122), 2) / (2 * .55 * .55));
        sc *= .6 + .4 * wgt; sum += sc; cnt++;
        if (sc > best) { best = sc; bestL = L; }
    }
    BOOL ok = cnt && best > 1.25 * sum / cnt;
    double L = bestL;
    if (bestL > lmin && bestL < lmax) { double y0 = ac[(NSInteger)bestL - 1], y1 = ac[(NSInteger)bestL], y2 = ac[(NSInteger)bestL + 1], den = y0 - 2 * y1 + y2; if (fabs(den) > 1e-12) L += .5 * (y0 - y2) / den; }
    // Afinar el periodo y la fase con un peine sobre toda la canción.
    double bestP = L, bestPh = 0, bestS = -1;
    for (double P = L - .6; P <= L + .6; P += .05) for (double ph = 0; ph < P; ph += .5) {
        double s = 0; for (double t = ph; t < n; t += P) s += env[(NSInteger)t];
        if (s > bestS) { bestS = s; bestP = P; bestPh = ph; }
    }
    // Segunda pasada fina: un error de 0,05 BPM ya descuadra la rejilla 75 ms a los 3 minutos (y con ella los loops).
    { double P0 = bestP, ph0 = bestPh;
      for (double P = P0 - .06; P <= P0 + .06; P += .002) for (double ph = MAX(0, ph0 - 1.5); ph < MIN(P, ph0 + 1.5); ph += .1) {
          double s = 0; for (double t = ph; t < n; t += P) s += env[(NSInteger)t];
          if (s > bestS) { bestS = s; bestP = P; bestPh = ph; } } }
    free(env); free(ac);
    if (!ok) return NO;
    double bpm = 60 * fr / bestP;   // sin redondear: la rejilla de golpes tiene que cuadrar en toda la canción
    if (bpmOut) *bpmOut = bpm;
    if (firstOut) *firstOut = bestPh / fr * 1000;
    return YES;
}
