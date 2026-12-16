// Limpieza de voz con IA: DeepFilterNet 3 dentro de un filtro de audio de libobs.
#import "VoiceClean.h"
#import <CoreAudio/CoreAudio.h>
#import <stdatomic.h>

typedef struct DFState DFState;
DFState *df_create(const char *path, float atten_lim, const char *log_level);
size_t   df_get_frame_length(DFState *st);
void     df_set_atten_lim(DFState *st, float lim_db);
float    df_process_frame(DFState *st, float *input, float *output);
void     df_free(DFState *st);

#define VC_NAME   "BC Limpieza de voz"
#define VC_FRAME  480                      // 10 ms a 48 kHz
#define VC_CAP    48000                    // colas de 1 s
#define VC_MAXCH  8
// Retardo total: 1440 muestras del modelo (medido) + 480 del colchón de entrada = 40 ms.
#define VC_DELAY_NS 40000000ULL

static char gModel[1024];

// El modelo se carga en segundo plano (≈ 200 ms) y lo comparten el filtro y la carga: el último libera.
typedef struct { _Atomic(DFState *) df; _Atomic int refs; } DFBox;
static void boxRelease(DFBox *b) {
    if (atomic_fetch_sub(&b->refs, 1) == 1) { DFState *d = atomic_load(&b->df); if (d) df_free(d); free(b); }
}

typedef struct {
    obs_source_t *src;
    DFBox *box; _Atomic int loading;
    _Atomic float atten; float attenNow;
    float in[VC_CAP], out[VC_CAP];
    size_t inN, outN;
    BOOL primed; uint64_t nextTs;
} VC;

static const char *vcName(void *u) { return "Boig limpieza de voz (IA)"; }
static void vcDefaults(obs_data_t *s) { obs_data_set_default_double(s, "atten", 100); }
static void vcUpdate(void *data, obs_data_t *s) {
    VC *vc = data; atomic_store(&vc->atten, (float)fmin(100, fmax(3, obs_data_get_double(s, "atten"))));
}
static void *vcCreate(obs_data_t *s, obs_source_t *src) {
    VC *vc = bzalloc(sizeof(VC)); vc->src = src; vc->attenNow = -1;
    vc->box = calloc(1, sizeof(DFBox)); atomic_store(&vc->box->refs, 1);
    vcUpdate(vc, s);
    return vc;
}
static void vcDestroy(void *data) { VC *vc = data; boxRelease(vc->box); bfree(vc); }

static void vcLoad(VC *vc) {
    if (atomic_exchange(&vc->loading, 1) || !gModel[0]) return;
    DFBox *b = vc->box; atomic_fetch_add(&b->refs, 1);
    float atten = atomic_load(&vc->atten);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        DFState *d = df_create(gModel, atten, NULL);
        if (d && df_get_frame_length(d) != VC_FRAME) { df_free(d); d = NULL; }
        atomic_store(&b->df, d);
        boxRelease(b);
    });
}

static struct obs_audio_data *vcProcess(void *data, struct obs_audio_data *a) {
    VC *vc = data; size_t n = a->frames;
    int ch = (int)audio_output_get_channels(obs_get_audio()); if (ch > VC_MAXCH) ch = VC_MAXCH;
    float **p = (float **)a->data; for (int c = 0; c < ch; c++) if (!p[c]) { ch = c; break; }
    if (!ch || !n || n > VC_CAP / 4) return a;
    DFState *df = atomic_load(&vc->box->df);
    if (!df) { vcLoad(vc); return a; }                      // mientras carga, pasa tal cual
    float atten = atomic_load(&vc->atten);
    if (atten != vc->attenNow) { df_set_atten_lim(df, atten); vc->attenNow = atten; }
    // Tras un corte (filtro desactivado y vuelto a activar, fuente reiniciada) se vacían las colas.
    if (vc->primed && (a->timestamp > vc->nextTs + 50000000ULL || a->timestamp + 50000000ULL < vc->nextTs)) vc->primed = NO;
    vc->nextTs = a->timestamp + (uint64_t)n * 1000000000ULL / 48000;
    if (!vc->primed) { memset(vc->out, 0, sizeof(float) * VC_FRAME); vc->outN = VC_FRAME; vc->inN = 0; vc->primed = YES; }

    // La voz es mono: se mezclan los canales, se limpia y se devuelve igual a todos.
    for (size_t i = 0; i < n; i++) {
        float s = 0; for (int c = 0; c < ch; c++) s += p[c][i];
        vc->in[vc->inN + i] = s / ch;
    }
    vc->inN += n;
    size_t used = 0;
    while (vc->inN - used >= VC_FRAME && vc->outN + VC_FRAME <= VC_CAP) {
        df_process_frame(df, vc->in + used, vc->out + vc->outN);
        vc->outN += VC_FRAME; used += VC_FRAME;
    }
    memmove(vc->in, vc->in + used, sizeof(float) * (vc->inN - used)); vc->inN -= used;
    if (vc->outN >= n) {
        for (int c = 0; c < ch; c++) memcpy(p[c], vc->out, sizeof(float) * n);
        memmove(vc->out, vc->out + n, sizeof(float) * (vc->outN - n)); vc->outN -= n;
    } else {
        for (int c = 0; c < ch; c++) memset(p[c], 0, sizeof(float) * n);
    }
    // Lo que sale ahora se dijo 40 ms antes: se adelanta la marca para que voz e imagen sigan a la par.
    if (a->timestamp > VC_DELAY_NS) a->timestamp -= VC_DELAY_NS;
    return a;
}

void BCRegisterVoiceClean(void) {
    NSString *m = [NSBundle.mainBundle pathForResource:@"DeepFilterNet3_onnx" ofType:@"tar.gz"];
    if (m) strlcpy(gModel, m.fileSystemRepresentation, sizeof gModel);
    struct obs_source_info info = {.id = "boig_voice_clean", .type = OBS_SOURCE_TYPE_FILTER, .output_flags = OBS_SOURCE_AUDIO,
        .get_name = vcName, .create = vcCreate, .destroy = vcDestroy, .update = vcUpdate, .get_defaults = vcDefaults, .filter_audio = vcProcess};
    obs_register_source(&info);
}

#pragma mark ¿Micrófono físico o virtual?
static AudioObjectID deviceFor(NSString *uid) {
    AudioObjectID dev = 0; UInt32 sz = sizeof dev;
    if (!uid.length || [uid isEqualToString:@"default"]) {
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, &dev);
        return dev;
    }
    CFStringRef s = (__bridge CFStringRef)uid;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof s, &s, &sz, &dev);
    return dev;
}
static BOOL isPhysical(obs_source_t *audio) {
    obs_data_t *s = obs_source_get_settings(audio);
    NSString *uid = @(obs_data_get_string(s, "device_id") ?: ""); obs_data_release(s);
    AudioObjectID dev = deviceFor(uid); if (!dev) return NO;
    UInt32 t = 0, sz = sizeof t;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &t) != noErr) return NO;
    return t != 0 && t != kAudioDeviceTransportTypeVirtual && t != kAudioDeviceTransportTypeAggregate && t != kAudioDeviceTransportTypeAutoAggregate;
}

obs_source_t *BCVoiceCleanFor(obs_source_t *audio, BOOL create) {
    if (!audio) return NULL;
    obs_source_t *f = obs_source_get_filter_by_name(audio, VC_NAME);
    if (f || !create) return f;
    f = obs_source_create_private("boig_voice_clean", VC_NAME, NULL);
    if (!f) return NULL;
    obs_source_set_enabled(f, false);
    obs_source_filter_add(audio, f);
    obs_source_filter_set_order(audio, f, OBS_ORDER_MOVE_TOP);   // antes del ecualizador y el compresor
    return f;
}

void BCVoiceCleanEnsure(obs_source_t *audio) {
    if (!audio || strcmp(obs_source_get_id(audio) ?: "", "coreaudio_input_capture")) return;
    obs_source_t *f = obs_source_get_filter_by_name(audio, VC_NAME);
    if (f) { obs_source_release(f); return; }                   // ya decidido (lo guarda la sesión)
    f = BCVoiceCleanFor(audio, YES);
    if (f) { obs_source_set_enabled(f, isPhysical(audio)); obs_source_release(f); }
}

#pragma mark Autoprueba
BOOL BCVoiceCleanSelfTest(void) {
    obs_source_t *h = obs_source_create_private("boig_voice_clean", "prueba", NULL);
    VC *vc = h ? obs_obj_get_data(h) : NULL;
    if (!vc) { fprintf(stderr, "VOZIA FAIL crear\n"); return NO; }
    const size_t N = 1024; float L[N], R[N]; uint64_t ts = 10000000000ULL;
    struct obs_audio_data a = {0};
    a.data[0] = (uint8_t *)L; a.data[1] = (uint8_t *)R; a.frames = N; a.timestamp = ts;
    for (int i = 0; i < 300 && !atomic_load(&vc->box->df); i++) {         // espera la carga del modelo
        memset(L, 0, sizeof L); memset(R, 0, sizeof R); vcProcess(vc, &a);
        [NSThread sleepForTimeInterval:0.01];
    }
    BOOL loaded = atomic_load(&vc->box->df) != NULL;
    double inE = 0, outE = 0; srand(7); uint64_t lastTs = 0;
    for (int blk = 0; blk < 200; blk++) {
        double e = 0;
        for (size_t i = 0; i < N; i++) { L[i] = R[i] = 0.1f * ((rand() / (float)RAND_MAX) - 0.5f); e += L[i] * L[i]; }
        a.timestamp = ts; vcProcess(vc, &a); lastTs = a.timestamp;
        if (blk >= 100) { inE += e; for (size_t i = 0; i < N; i++) outE += L[i] * L[i]; }
    }
    double red = 10 * log10(outE / fmax(inE, 1e-12));
    BOOL ok = loaded && red < -20 && ts - lastTs == VC_DELAY_NS;
    fprintf(stderr, "VOZIA modelo %s · ruido blanco %.1f dB · compensación %.0f ms\n", loaded ? "cargado" : "NO", red, (ts - lastTs) / 1e6);
    obs_source_release(h);
    fprintf(stderr, ok ? "VOZIA OK\n" : "VOZIA FAIL\n");
    return ok;
}
