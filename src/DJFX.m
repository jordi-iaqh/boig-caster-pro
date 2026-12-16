// Efectos de DJ por plato: FILTRO (paso bajo a la izquierda, paso alto a la derecha),
// ECO cuadrado con el BPM, FLANGER y REVERB. Un filtro de audio por reproductor de lista.
// Al apagar ECO o REVERB la cola se apaga sola (no se corta de golpe).
#import <Foundation/Foundation.h>
#import <obs.h>
#import <pthread.h>
#import <math.h>

#define DJ_CH 8
#define DJ_ECHO_MAX (192000 * 2)   // 2 s a 192 kHz
#define DJ_FL_MAX 2048             // ~10 ms
static const int kComb[4] = {1116, 1188, 1277, 1356}, kAll[2] = {556, 441};

typedef struct { double b0, b1, b2, a1, a2; } DJCoef;
typedef struct { double z1, z2; } DJState;
static inline double djRun(const DJCoef *c, DJState *s, double x) {
    double y = c->b0 * x + s->z1; s->z1 = c->b1 * x - c->a1 * y + s->z2; s->z2 = c->b2 * x - c->a2 * y; return y;
}
static DJCoef djPass(BOOL high, double f, double q, double fs) {
    f = fmin(fmax(f, 15), fs * 0.45);
    double w = 2 * M_PI * f / fs, cw = cos(w), al = sin(w) / (2 * q), a0 = 1 + al;
    DJCoef c;
    if (high) { c.b0 = (1 + cw) / 2; c.b1 = -(1 + cw); c.b2 = (1 + cw) / 2; }
    else { c.b0 = (1 - cw) / 2; c.b1 = 1 - cw; c.b2 = (1 - cw) / 2; }
    c.a1 = -2 * cw; c.a2 = 1 - al;
    c.b0 /= a0; c.b1 /= a0; c.b2 /= a0; c.a1 /= a0; c.a2 /= a0; return c;
}

typedef struct {
    obs_source_t *src; pthread_mutex_t lock; double fs;
    // Ajustes
    double filter, amount, bpm; BOOL echoOn, flOn, revOn;
    // Rampas (0–1) para que nada chasque al encender o apagar
    double echoIn, flMix, revIn;
    // Filtro
    DJCoef fc; DJState fst[2][DJ_CH]; double fcFor;
    // Eco
    float *echo[DJ_CH]; int echoLen, echoPos, echoDelay; double echoEnergy;
    // Flanger
    float *fl[DJ_CH]; int flPos; double lfo;
    // Reverb (Freeverb reducido)
    float *comb[DJ_CH][4]; int combLen[4], combPos[DJ_CH][4]; double combLp[DJ_CH][4];
    float *all[DJ_CH][2]; int allLen[2], allPos[DJ_CH][2]; double revEnergy;
} DJFX;

static const char *djName(void *u) { return "Efectos DJ del plato"; }
static void djUpdate(void *d, obs_data_t *s) {
    DJFX *fx = d; pthread_mutex_lock(&fx->lock);
    fx->filter = fmax(-1, fmin(1, obs_data_get_double(s, "filter")));
    fx->amount = fmax(0, fmin(1, obs_data_get_double(s, "amount")));
    fx->bpm = obs_data_get_double(s, "bpm");
    fx->echoOn = obs_data_get_bool(s, "echo"); fx->flOn = obs_data_get_bool(s, "flanger"); fx->revOn = obs_data_get_bool(s, "reverb");
    double beat = fx->bpm >= 40 && fx->bpm <= 250 ? 60.0 / fx->bpm : 0.5;   // sin BPM: 120
    double sec = beat * 0.75;                                              // eco de ¾ de golpe
    while (sec > 1.9) sec /= 2;
    fx->echoDelay = MAX(1, MIN(fx->echoLen - 1, (int)(sec * fx->fs)));
    pthread_mutex_unlock(&fx->lock);
}
static void djDefaults(obs_data_t *s) { obs_data_set_default_double(s, "amount", 0.5); }
static void *djCreate(obs_data_t *s, obs_source_t *src) {
    DJFX *fx = calloc(1, sizeof(DJFX)); fx->src = src; pthread_mutex_init(&fx->lock, NULL);
    fx->fs = audio_output_get_sample_rate(obs_get_audio()) ?: 48000;
    fx->echoLen = MIN(DJ_ECHO_MAX, (int)(fx->fs * 2));
    double k = fx->fs / 44100.0;
    for (int j = 0; j < 4; j++) fx->combLen[j] = (int)(kComb[j] * k);
    for (int j = 0; j < 2; j++) fx->allLen[j] = (int)(kAll[j] * k);
    for (int c = 0; c < DJ_CH; c++) {
        fx->echo[c] = calloc(fx->echoLen, sizeof(float)); fx->fl[c] = calloc(DJ_FL_MAX, sizeof(float));
        int spread = (c & 1) ? (int)(23 * k) : 0;   // estéreo: el canal derecho, algo más largo
        for (int j = 0; j < 4; j++) fx->comb[c][j] = calloc(fx->combLen[j] + spread + 1, sizeof(float));
        for (int j = 0; j < 2; j++) fx->all[c][j] = calloc(fx->allLen[j] + spread + 1, sizeof(float));
    }
    fx->fcFor = NAN;
    djUpdate(fx, s); return fx;
}
static void djDestroy(void *d) {
    DJFX *fx = d;
    for (int c = 0; c < DJ_CH; c++) {
        free(fx->echo[c]); free(fx->fl[c]);
        for (int j = 0; j < 4; j++) free(fx->comb[c][j]);
        for (int j = 0; j < 2; j++) free(fx->all[c][j]);
    }
    pthread_mutex_destroy(&fx->lock); free(fx);
}
static struct obs_audio_data *djProcess(void *d, struct obs_audio_data *a) {
    DJFX *fx = d; if (!a || !a->frames) return a;
    int ch = (int)audio_output_get_channels(obs_get_audio()); if (ch > DJ_CH) ch = DJ_CH; if (ch < 1) return a;
    float *p[DJ_CH]; for (int c = 0; c < ch; c++) { p[c] = (float *)a->data[c]; if (!p[c]) return a; }
    pthread_mutex_lock(&fx->lock);
    double fs = fx->fs, ramp = 1.0 / (0.03 * fs);   // rampas de 30 ms
    double f = fx->filter; BOOL filt = fabs(f) > 0.02;
    BOOL busy = filt || fx->echoOn || fx->flOn || fx->revOn || fx->echoIn > 0 || fx->flMix > 0 || fx->revIn > 0 || fx->echoEnergy > 1e-6 || fx->revEnergy > 1e-6;
    if (!busy) { pthread_mutex_unlock(&fx->lock); return a; }
    if (filt && f != fx->fcFor) {   // izquierda: paso bajo de 20 kHz a 150 Hz · derecha: paso alto de 20 Hz a 6 kHz
        double t = fabs(f);
        fx->fc = f < 0 ? djPass(NO, 20000 * pow(150 / 20000.0, t), 0.707 + 0.5 * t, fs) : djPass(YES, 20 * pow(6000 / 20.0, t), 0.707 + 0.5 * t, fs);
        fx->fcFor = f;
    }
    if (!filt) { memset(fx->fst, 0, sizeof fx->fst); fx->fcFor = NAN; }
    double amt = fx->amount, wet = 0.25 + 0.75 * amt;
    double echoFb = 0.30 + 0.25 * amt, revRoom = 0.78 + 0.12 * amt, damp = 0.35;
    double lfoInc = (fx->bpm >= 40 && fx->bpm <= 250 ? fx->bpm / 60.0 / 8 : 0.25) / fs;   // flanger: una vuelta cada 8 golpes
    double eE = 0, rE = 0;
    for (uint32_t i = 0; i < a->frames; i++) {
        fx->echoIn += fx->echoOn ? ramp : -ramp; fx->echoIn = fmax(0, fmin(1, fx->echoIn));
        fx->flMix += fx->flOn ? ramp : -ramp; fx->flMix = fmax(0, fmin(1, fx->flMix));
        fx->revIn += fx->revOn ? ramp : -ramp; fx->revIn = fmax(0, fmin(1, fx->revIn));
        fx->lfo += lfoInc; if (fx->lfo >= 1) fx->lfo -= 1;
        double flDelay = (0.0008 + 0.0042 * (0.5 - 0.5 * cos(2 * M_PI * fx->lfo))) * fs;   // 0,8–5 ms
        for (int c = 0; c < ch; c++) {
            double x = p[c][i];
            if (filt) x = djRun(&fx->fc, &fx->fst[1][c], djRun(&fx->fc, &fx->fst[0][c], x));   // 24 dB/oct
            // Flanger
            if (fx->flMix > 0) {
                double rp = fx->flPos - flDelay; while (rp < 0) rp += DJ_FL_MAX;
                int i0 = (int)rp, i1 = (i0 + 1) % DJ_FL_MAX; double fr = rp - i0;
                double dl = fx->fl[c][i0] * (1 - fr) + fx->fl[c][i1] * fr;
                fx->fl[c][fx->flPos] = (float)(x + dl * (0.3 + 0.3 * amt));
                x = x * (1 - 0.3 * fx->flMix) + dl * (0.35 + 0.35 * amt) * fx->flMix;
            } else fx->fl[c][fx->flPos] = (float)x;
            // Eco
            double ed = fx->echo[c][(fx->echoPos - fx->echoDelay + fx->echoLen) % fx->echoLen];
            fx->echo[c][fx->echoPos] = (float)(x * fx->echoIn + ed * echoFb);
            x += ed * wet * 0.55; eE = fmax(eE, fabs(ed));
            // Reverb
            if (fx->revIn > 0 || fx->revEnergy > 1e-6) {
                int spread = (c & 1) ? 1 : 0; double in = x * 0.03 * fx->revIn, out = 0;
                for (int j = 0; j < 4; j++) {
                    int len = fx->combLen[j] + (spread ? (int)(23 * fs / 44100.0) : 0);
                    int *pos = &fx->combPos[c][j]; float *buf = fx->comb[c][j];
                    double y = buf[*pos]; fx->combLp[c][j] = y * (1 - damp) + fx->combLp[c][j] * damp;
                    buf[*pos] = (float)(in + fx->combLp[c][j] * revRoom); *pos = (*pos + 1) % len; out += y;
                }
                for (int j = 0; j < 2; j++) {
                    int len = fx->allLen[j] + (spread ? (int)(23 * fs / 44100.0) : 0);
                    int *pos = &fx->allPos[c][j]; float *buf = fx->all[c][j];
                    double b = buf[*pos]; double y = -out + b; buf[*pos] = (float)(out + b * 0.5); *pos = (*pos + 1) % len; out = y;
                }
                x += out * wet * 0.65; rE = fmax(rE, fabs(out));
            }
            if (x > 1) x = 1; else if (x < -1) x = -1;
            p[c][i] = (float)x;
        }
        fx->flPos = (fx->flPos + 1) % DJ_FL_MAX; fx->echoPos = (fx->echoPos + 1) % fx->echoLen;
    }
    fx->echoEnergy = eE; fx->revEnergy = rE;
    pthread_mutex_unlock(&fx->lock);
    return a;
}

void BCRegisterDJFX(void) {
    struct obs_source_info info = {.id = "boig_dj_fx", .type = OBS_SOURCE_TYPE_FILTER, .output_flags = OBS_SOURCE_AUDIO,
        .get_name = djName, .create = djCreate, .destroy = djDestroy, .update = djUpdate, .get_defaults = djDefaults, .filter_audio = djProcess};
    obs_register_source(&info);
}
