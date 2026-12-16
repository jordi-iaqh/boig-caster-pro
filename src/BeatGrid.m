#import "BeatGrid.h"
#import <AVFoundation/AVFoundation.h>

// Lee [a, a+n) del archivo en mono (media de canales). Devuelve el número de muestras leídas.
static int64_t bgReadMono(AVAudioFile *f, int64_t a, int64_t n, float *out) {
    if (a < 0) { int64_t z = MIN(n, -a); memset(out, 0, z * sizeof(float)); out += z; n -= z; a = 0; if (n <= 0) return z; }
    int64_t got = 0; AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:(AVAudioFrameCount)MIN(n, 1 << 16)];
    f.framePosition = a;
    while (got < n) {
        b.frameLength = 0;
        if (![f readIntoBuffer:b frameCount:(AVAudioFrameCount)MIN(n - got, (int64_t)b.frameCapacity) error:nil] || !b.frameLength) break;
        AVAudioChannelCount nc = b.format.channelCount; float *const *ch = b.floatChannelData;
        for (AVAudioFrameCount i = 0; i < b.frameLength; i++) { float x = 0; for (AVAudioChannelCount c = 0; c < nc; c++) x += ch[c][i]; out[got + i] = x / nc; }
        got += b.frameLength;
    }
    if (got < n) memset(out + got, 0, (n - got) * sizeof(float));
    return got;
}

// Quita la media local (ventana w) y normaliza por la desviación: deja los picos (ataques) en unidades comparables.
static void bgPeaks(float *e, NSInteger n, NSInteger w) {
    float *o = malloc(n * sizeof(float)); memcpy(o, e, n * sizeof(float));
    double run = 0, s2 = 0; NSInteger cnt = 0;
    for (NSInteger i = 0; i < n; i++) { run += o[i]; if (i >= w) run -= o[i - w]; NSInteger m = MIN(i + 1, w); e[i] = MAX(0, o[i] - (float)(run / m)); }
    for (NSInteger i = 0; i < n; i++) { s2 += (double)e[i] * e[i]; cnt++; }
    double sd = sqrt(s2 / MAX(1, cnt)); if (sd > 1e-9) for (NSInteger i = 0; i < n; i++) e[i] /= sd;
    free(o);
}

BOOL BCBeatAnalyze(NSString *path, double *bpmOut, double *firstOut, NSArray<NSNumber *> **beatsOut) {
    if (beatsOut) *beatsOut = nil;
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil]; if (!f) return NO;
    double sr = f.processingFormat.sampleRate; if (sr <= 0) return NO;
    int64_t total = MIN(f.length, (int64_t)(sr * 900));
    NSInteger hop = (NSInteger)llround(sr / 200), n = (NSInteger)(total / hop);   // unos 5 ms por valor
    const double fr = sr / hop;                  // valores por segundo EXACTOS (220 muestras a 44,1 kHz no son 5 ms justos)
    if (n < fr * 8) return NO;
    float *eL = calloc(n, sizeof(float)), *eM = calloc(n, sizeof(float)), *eH = calloc(n, sizeof(float));
    // Tres bandas: graves (<150 Hz: bombo, bajo), medios (congas, bongó, voz) y agudos (>2 kHz: campana, güiro, timbal, clave).
    double aL = exp(-2 * M_PI * 150 / sr), aH = exp(-2 * M_PI * 2000 / sr), lpL = 0, lpH = 0;
    NSInteger chunk = hop * 2000; float *buf = malloc(chunk * sizeof(float));
    for (NSInteger base = 0; base < n; base += 2000) {
        NSInteger frames = MIN((NSInteger)2000, n - base);
        bgReadMono(f, (int64_t)base * hop, frames * hop, buf);
        for (NSInteger k = 0; k < frames; k++) {
            double sL = 0, sM = 0, sH = 0;
            for (NSInteger j = 0; j < hop; j++) {
                double x = buf[k * hop + j];
                lpL = aL * lpL + (1 - aL) * x; lpH = aH * lpH + (1 - aH) * x;
                double lo = lpL, mid = lpH - lpL, hi = x - lpH;
                sL += lo * lo; sM += mid * mid; sH += hi * hi;
            }
            eL[base + k] = (float)log1p(1e4 * sL / hop); eM[base + k] = (float)log1p(1e4 * sM / hop); eH[base + k] = (float)log1p(1e5 * sH / hop);
        }
    }
    free(buf);
    // Ataques: lo que sube la energía respecto a los 10 ms anteriores.
    float *oL = calloc(n, sizeof(float)), *oM = calloc(n, sizeof(float)), *oH = calloc(n, sizeof(float));
    for (NSInteger i = 2; i < n; i++) {
        oL[i] = MAX(0, eL[i] - MAX(eL[i - 1], eL[i - 2]) * .5f - MIN(eL[i - 1], eL[i - 2]) * .5f);
        oM[i] = MAX(0, eM[i] - MAX(eM[i - 1], eM[i - 2]) * .5f - MIN(eM[i - 1], eM[i - 2]) * .5f);
        oH[i] = MAX(0, eH[i] - MAX(eH[i - 1], eH[i - 2]) * .5f - MIN(eH[i - 1], eH[i - 2]) * .5f);
    }
    free(eL); free(eM); free(eH);
    NSInteger w = (NSInteger)(fr * .5);
    bgPeaks(oL, n, w); bgPeaks(oM, n, w); bgPeaks(oH, n, w);
    // Tempo: todas las bandas. Fase: sobre todo agudos y medios (el bajo latino va anticipado y engañaría a la rejilla).
    float *ot = malloc(n * sizeof(float)), *op = malloc(n * sizeof(float));
    for (NSInteger i = 0; i < n; i++) {
        float t = oL[i] + oM[i] + oH[i], p = .25f * oL[i] + .6f * oM[i] + oH[i];
        ot[i] = t; op[i] = p;
    }
    free(oL); free(oM); free(oH);
    // ligero suavizado (±5 ms) para que el peine no dependa de un solo valor
    { float prev = 0; for (NSInteger i = 0; i < n; i++) { float c = op[i], nx = i + 1 < n ? op[i + 1] : 0; op[i] = .25f * prev + .5f * c + .25f * nx; prev = c; } }
    // Autocorrelación entre 70 y 220 BPM. Cada tempo candidato puntúa por su periodo y sus múltiplos (×2, ×3, ×4):
    // el golpe de verdad se repite en todos; un error de 3:2 (contar de tres en tres corcheas, típico en salsa) solo en algunos.
    const double tmin = 70, tmax = 220;
    NSInteger lmin = (NSInteger)floor(60 * fr / tmax), lmax = (NSInteger)ceil(60 * fr / tmin), lcap = lmax * 4 + 4;
    double *ac = calloc(lcap + 1, sizeof(double));
    NSInteger m = MIN(n, (NSInteger)(fr * 240));   // 4 minutos bastan para el tempo
    for (NSInteger L = 1; L <= lcap && L < m; L++) { double s = 0; for (NSInteger i = 0; i + L < m; i++) s += ot[i] * ot[i + L]; ac[L] = s / (m - L); }
    double base = 0; for (NSInteger L = lmin; L <= lcap; L++) base += ac[L]; base /= (lcap - lmin + 1);
    #define ACP(x) ({ double _x = (x), _b = 0; for (NSInteger _k = (NSInteger)floor(_x) - 1; _k <= (NSInteger)ceil(_x) + 1; _k++) if (_k > 0 && _k <= lcap) _b = MAX(_b, ac[_k] - base); _b; })
    double best = -1, bestL = 0, sum = 0; NSInteger cnt = 0;
    const double wc = 125, ws = .8;   // preferencia suave por el tempo habitual (no cambia la octava de un tempo claro)
    for (NSInteger L = lmin; L <= lmax; L++) {
        double sc = ACP(L) + ACP(2 * L) / 2 + ACP(3 * L) / 3 + ACP(4 * L) / 4;
        double bpm = 60 * fr / L, wgt = exp(-pow(log2(bpm / wc), 2) / (2 * ws * ws));
        sc *= .5 + .5 * wgt; sum += MAX(0, sc); cnt++;
        if (sc > best) { best = sc; bestL = L; }
    }
    BOOL ok = cnt && best > 1.15 * sum / cnt;
    double P = bestL;
    if (bestL > lmin && bestL < lmax) { double y0 = ac[(NSInteger)bestL - 1], y1 = ac[(NSInteger)bestL], y2 = ac[(NSInteger)bestL + 1], den = y0 - 2 * y1 + y2; if (fabs(den) > 1e-12) P += .5 * (y0 - y2) / den; }
    #undef ACP
    free(ac); free(ot);
    if (!ok || P <= 0) { free(op); return NO; }
    // Seguimiento por tramos: en cada ventana de 8 s (cada 2 s) se busca el periodo (±4 %) y la fase que mejor caen
    // sobre los ataques; luego los golpes se encadenan siguiendo esos ajustes, así la rejilla acompaña a una orquesta en vivo.
    const double winS = 8;
    NSInteger W = (NSInteger)(fr * winS), H = (NSInteger)(fr * 2);
    NSInteger nw = MAX(1, (n - W) / H + 1);
    double *wP = malloc(nw * sizeof(double)), *wPh = malloc(nw * sizeof(double)), *wS = malloc(nw * sizeof(double));
    for (NSInteger k = 0; k < nw; k++) {
        NSInteger w0 = k * H, w1 = MIN(n, w0 + W); double bs = -1, bP = P, bph = 0;
        for (double q = P * .96; q <= P * 1.04; q += P * .002) for (double ph = 0; ph < q; ph += .5) {
            double sc = 0; for (double t = w0 + ph; t < w1 - 1; t += q) { NSInteger i = (NSInteger)t; double fr2 = t - i; sc += op[i] * (1 - fr2) + op[i + 1] * fr2; }
            if (sc > bs) { bs = sc; bP = q; bph = w0 + ph; }
        }
        // fase fina a ±0,5 valores
        for (double ph = bph - .5; ph <= bph + .5; ph += .1) { double sc = 0; for (double t = ph; t < w1 - 1; t += bP) { if (t < 0) continue; NSInteger i = (NSInteger)t; double fr2 = t - i; sc += op[i] * (1 - fr2) + op[i + 1] * fr2; } if (sc > bs) { bs = sc; bph = ph; } }
        wP[k] = bP; wPh[k] = bph; wS[k] = bs;
    }
    // Encadenar: desde el primer golpe, el siguiente cae donde la ventana más cercana pone su rejilla (si está cerca de lo esperado).
    NSMutableArray<NSNumber *> *rev = [NSMutableArray array];
    double bcur = wPh[0]; while (bcur - wP[0] >= 0) bcur -= wP[0];
    double Pcur = wP[0];
    while (bcur < n - 1) {
        [rev addObject:@(bcur)];
        NSInteger k = MAX(0, MIN(nw - 1, (NSInteger)llround((bcur - W / 2) / H)));
        double q = wP[k], exp = bcur + Pcur, cand = wPh[k] + round((exp - wPh[k]) / q) * q;
        double next = fabs(cand - exp) < q * .2 ? exp + (cand - exp) * .5 : exp;   // se acerca a la ventana sin saltos
        Pcur = Pcur * .7 + q * .3;
        bcur = next;
    }
    free(wP); free(wPh); free(wS);
    rev = [[rev reverseObjectEnumerator].allObjects mutableCopy];   // «rev» queda en orden inverso, como espera el código de abajo
    NSInteger nb = rev.count;
    if (nb < 8) { free(op); return NO; }
    double *bt = malloc(nb * sizeof(double));
    for (NSInteger i = 0; i < nb; i++) bt[i] = [rev[nb - 1 - i] doubleValue];
    // Cada golpe se ajusta al pico de ataque que tenga justo al lado (±10 ms), con precisión de fracción de valor.
    for (NSInteger i = 0; i < nb; i++) {
        NSInteger c = (NSInteger)llround(bt[i]), bi = c; if (c < 2 || c >= n - 2) continue;
        for (NSInteger j = c - 2; j <= c + 2; j++) if (j > 0 && j < n - 1 && op[j] > op[bi]) bi = j;
        if (op[bi] < .5) continue;
        double y0 = op[bi - 1], y1 = op[bi], y2 = op[bi + 1], den = y0 - 2 * y1 + y2, x = bi;
        if (fabs(den) > 1e-9) x += MAX(-.5, MIN(.5, .5 * (y0 - y2) / den));
        bt[i] = x;
    }
    // ¿Golpe o contratiempo? Se compara la percusión justo en los golpes y justo entre ellos; si entre ellos manda de verdad, se corre medio golpe.
    double on = 0, off = 0;
    for (NSInteger i = 0; i + 1 < nb; i++) { NSInteger a = (NSInteger)llround(bt[i]), b = (NSInteger)llround((bt[i] + bt[i + 1]) / 2); if (a < n) on += op[a]; if (b < n) off += op[b]; }
    if (off > on * 1.25) { for (NSInteger i = 0; i + 1 < nb; i++) bt[i] = (bt[i] + bt[i + 1]) / 2; nb--; }
    free(op);
    NSMutableArray<NSNumber *> *beats = [NSMutableArray arrayWithCapacity:nb];
    for (NSInteger i = 0; i < nb; i++) [beats addObject:@(round(bt[i] / fr * 10000) / 10)];   // ms con una décima
    // BPM medio: recta de regresión golpe ↔ tiempo sobre toda la canción (mucho más fina que un intervalo suelto de 5 ms).
    double sx = 0, sy = 0, sxx = 0, sxy = 0;
    for (NSInteger i = 0; i < nb; i++) { sx += i; sy += bt[i]; sxx += (double)i * i; sxy += i * bt[i]; }
    double per = (nb * sxy - sx * sy) / (nb * sxx - sx * sx);
    if (!(per > 0)) per = (bt[nb - 1] - bt[0]) / (nb - 1);
    free(bt);
    if (bpmOut) *bpmOut = 60 * fr / per;
    if (firstOut) *firstOut = [beats.firstObject doubleValue];
    if (beatsOut) *beatsOut = beats;
    return YES;
}

double BCBeatNearestAttack(NSString *path, double ms, double windowMs) {
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil]; if (!f) return -1;
    double sr = f.processingFormat.sampleRate; if (sr <= 0) return -1;
    NSInteger hop = MAX(1, (NSInteger)llround(sr / 1000));               // 1 ms
    double startMs = ms - windowMs - 40;                                  // 40 ms antes para conocer el nivel previo
    NSInteger frames = (NSInteger)ceil(2 * windowMs + 50);
    int64_t a = (int64_t)llround(startMs / 1000 * sr);
    float *x = malloc(frames * hop * sizeof(float)); bgReadMono(f, a, frames * hop, x);
    // Sin graves profundos (un bajo largo no es un ataque): paso alto suave a 100 Hz.
    double al = exp(-2 * M_PI * 100 / sr), lp = 0;
    float *e = malloc(frames * sizeof(float));
    for (NSInteger k = 0; k < frames; k++) { double s = 0; for (NSInteger j = 0; j < hop; j++) { double v = x[k * hop + j]; lp = al * lp + (1 - al) * v; v -= lp; s += v * v; } e[k] = (float)log1p(1e5 * s / hop); }
    NSInteger best = -1; double bestRise = 0;
    for (NSInteger k = 40; k < frames - 3; k++) {
        double t = startMs + k; if (fabs(t - ms) > windowMs) continue;
        double before = 1e9; for (NSInteger j = k - 12; j < k; j++) before = MIN(before, MAX(e[j], e[MAX(0, j - 1)]));
        double peak = MAX(e[k], MAX(e[k + 1], e[k + 2]));
        double rise = peak - before;
        // a igual fuerza, el más cercano al punto pedido
        double score = rise - fabs(t - ms) / windowMs * .3;
        if (rise > 1.2 && (best < 0 || score > bestRise)) { bestRise = score; best = k; }
    }
    double out = -1;
    if (best >= 0) {
        // Comienzo del ataque, a la muestra: donde la señal pasa del 15 % del pico local por primera vez.
        NSInteger s0 = MAX(0, (best - 6) * hop), s1 = MIN(frames * hop, (best + 4) * hop);
        float pk = 0; for (NSInteger i = s0; i < s1; i++) pk = MAX(pk, fabsf(x[i]));
        NSInteger on = best * hop; for (NSInteger i = s0; i < s1; i++) if (fabsf(x[i]) > pk * .15f) { on = i; break; }
        out = MAX(0, (a + on) / sr * 1000 - .5);
    }
    free(x); free(e);
    return out;
}

double BCBeatFirstSound(NSString *path, double approxMs, float threshold) {
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil]; if (!f) return -1;
    double sr = f.processingFormat.sampleRate; if (sr <= 0) return -1;
    int64_t a = MAX(0, (int64_t)llround((approxMs - 60) / 1000 * sr)), len = (int64_t)(sr * .4);
    float *x = malloc(len * sizeof(float)); int64_t got = bgReadMono(f, a, len, x);
    double out = -1;
    for (int64_t i = 0; i < got; i++) if (fabsf(x[i]) > threshold) {
        int64_t j = i; while (j > 0 && i - j < (int64_t)(sr * .005) && fabsf(x[j - 1]) > threshold * .1f) j--;   // arranque de la onda
        out = (a + j) / sr * 1000; break;
    }
    free(x);
    return out;
}

double BCBeatCoord(NSArray<NSNumber *> *beats, double bpm, double firstMs, double ms) {
    NSInteger n = beats.count;
    if (n < 2) { double per = 60000 / (bpm > 0 ? bpm : 120); return (ms - firstMs) / per; }
    double b0 = beats[0].doubleValue, bl = beats[n - 1].doubleValue;
    if (ms <= b0) { double per = beats[1].doubleValue - b0; return (ms - b0) / per; }
    if (ms >= bl) { double per = bl - beats[n - 2].doubleValue; return (n - 1) + (ms - bl) / per; }
    NSInteger lo = 0, hi = n - 1;
    while (hi - lo > 1) { NSInteger md = (lo + hi) / 2; if (beats[md].doubleValue <= ms) lo = md; else hi = md; }
    double a = beats[lo].doubleValue, b = beats[hi].doubleValue;
    return lo + (ms - a) / (b - a);
}

double BCBeatMs(NSArray<NSNumber *> *beats, double bpm, double firstMs, double c) {
    NSInteger n = beats.count;
    if (n < 2) { double per = 60000 / (bpm > 0 ? bpm : 120); return firstMs + c * per; }
    if (c <= 0) return beats[0].doubleValue + c * (beats[1].doubleValue - beats[0].doubleValue);
    if (c >= n - 1) return beats[n - 1].doubleValue + (c - (n - 1)) * (beats[n - 1].doubleValue - beats[n - 2].doubleValue);
    NSInteger i = (NSInteger)floor(c); double a = beats[i].doubleValue, b = beats[i + 1].doubleValue;
    return a + (c - i) * (b - a);
}
