#import "SoundCards.h"
#import "BusOutputs.h"
#import "Engine.h"
#import <AudioToolbox/AudioToolbox.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <util/platform.h>

enum { FeedRing = 16384, CardQueue = 512, CardQueueBuffers = 4, CardMaxFeeds = 160, FeedPrime = 2048, FeedTooFar = 9600 };

struct BCSBFeed {
    float ring[FeedRing * 2];
    _Atomic(uint64_t) readFrame, writeFrame, played;
    _Atomic(float) gain;
    bool primed;                 // solo lo toca la cola de la tarjeta
    float curGain;               // ganancia que sonó al final del último bloque (la cola de la tarjeta la lleva suave hacia «gain», sin golpes)
    // Retardo real hasta la tarjeta: hora (os_gettime_ns) prevista de cada bloque recibido y dónde empezó en el anillo.
    uint64_t chunkFrame[64], chunkTs[64];
    _Atomic(uint32_t) chunkHead;
    _Atomic(double) delayMs;     // −1 = aún sin medir
    obs_source_t *source;
    bool fading;                 // quitándose: ya va a cero
    void *card;                  // BCSBCard (sin retener)
};

void BCSBFeedSetGain(BCSBFeed *f, float g) { if (f) atomic_store_explicit(&f->gain, g, memory_order_relaxed); }
uint64_t BCSBFeedFramesPlayed(BCSBFeed *f) { return f ? atomic_load(&f->played) : 0; }
double BCSBFeedDelayMs(BCSBFeed *f) { return f ? atomic_load(&f->delayMs) : -1; }

// Retardo propio de un dispositivo de salida (latencia + margen de seguridad + búfer + latencia del flujo), en muestras.
static double deviceOutputFrames(NSString *uid) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 sz = 0; if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &sz)) return 0;
    UInt32 n = sz / sizeof(AudioObjectID); AudioObjectID ids[n > 0 ? n : 1];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, ids)) return 0;
    for (UInt32 i = 0; i < n; i++) {
        CFStringRef u = NULL; UInt32 us = sizeof(u); AudioObjectPropertyAddress ua = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        if (AudioObjectGetPropertyData(ids[i], &ua, 0, NULL, &us, &u) || !u) continue;
        BOOL match = [(__bridge NSString *)u isEqualToString:uid]; CFRelease(u); if (!match) continue;
        double total = 0; UInt32 v = 0, vs = sizeof(v);
        AudioObjectPropertySelector sel[] = {kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize};
        for (int k = 0; k < 3; k++) { AudioObjectPropertyAddress pa = {sel[k], kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain}; vs = sizeof(v); if (!AudioObjectGetPropertyData(ids[i], &pa, 0, NULL, &vs, &v)) total += v; }
        AudioObjectPropertyAddress sa = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
        UInt32 ss = 0; if (!AudioObjectGetPropertyDataSize(ids[i], &sa, 0, NULL, &ss) && ss >= sizeof(AudioStreamID)) {
            AudioStreamID st[ss / sizeof(AudioStreamID)]; if (!AudioObjectGetPropertyData(ids[i], &sa, 0, NULL, &ss, st)) {
                AudioObjectPropertyAddress la = {kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain}; vs = sizeof(v);
                if (!AudioObjectGetPropertyData(st[0], &la, 0, NULL, &vs, &v)) total += v; } }
        return total;
    }
    return 0;
}

// Hilo del reproductor de la fuente: copia el audio (antes del volumen de la mesa) al anillo.
static void feedCapture(void *ctx, obs_source_t *src, const struct audio_data *d, bool muted)
{
    BCSBFeed *f = ctx;
    if (!d->data[0] || !d->frames) return;
    uint64_t w = atomic_load(&f->writeFrame), r = atomic_load(&f->readFrame);
    if (d->frames > FeedRing - (w - r)) return;   // la tarjeta no lee: se descarta
    const float *L = (const float *)d->data[0], *R = (const float *)(d->data[1] ?: d->data[0]);
    for (uint32_t i = 0; i < d->frames; i++) { size_t k = (size_t)((w + i) % FeedRing) * 2; f->ring[k] = L[i]; f->ring[k + 1] = R[i]; }
    uint32_t h = atomic_load(&f->chunkHead); f->chunkFrame[h % 64] = w; f->chunkTs[h % 64] = d->timestamp; atomic_store(&f->chunkHead, h + 1);
    atomic_store(&f->writeFrame, w + d->frames);
}

@interface BCSBCard : NSObject {
@public
    AudioQueueRef queue;
    os_unfair_lock lock;
    BCSBFeed *feeds[CardMaxFeeds];
    int count;
    NSString *key;
    double rate, hwFrames;       // muestras por segundo · retardo de la propia tarjeta (latencia + margen + búfer)
}
@end

static void cardPlay(void *opaque, AudioQueueRef q, AudioQueueBufferRef b)
{
    BCSBCard *c = (__bridge BCSBCard *)opaque;
    float *out = b->mAudioData;
    memset(out, 0, CardQueue * 2 * sizeof(float));
    os_unfair_lock_lock(&c->lock);
    for (int i = 0; i < c->count; i++) {
        BCSBFeed *f = c->feeds[i];
        uint64_t w = atomic_load(&f->writeFrame), r = atomic_load(&f->readFrame), avail = w - r;
        if (!avail) { f->primed = false; continue; }
        if (!f->primed) { if (avail < FeedPrime) continue; f->primed = true; f->curGain = 0; }   // entra desde silencio: sin golpe
        if (avail > FeedTooFar) { r = w - FeedPrime; avail = FeedPrime; }   // recupera latencia
        // Cuánto tarda en oírse lo que sale ahora: lo que falta para su hora prevista + las colas que van delante + la tarjeta.
        { uint32_t h = atomic_load(&f->chunkHead);
          for (uint32_t j = 1; j <= 64 && j <= h; j++) { uint32_t k = (h - j) % 64; if (f->chunkFrame[k] <= r) {
              double ts = f->chunkTs[k] + (r - f->chunkFrame[k]) * 1e9 / c->rate;
              double heard = os_gettime_ns() + ((CardQueueBuffers - 1) * CardQueue + c->hwFrames) * 1e9 / c->rate;
              double ms = (heard - ts) / 1e6, old = atomic_load(&f->delayMs);
              if (ms > -50 && ms < 2000) atomic_store(&f->delayMs, old < 0 ? ms : old * .97 + ms * .03);
              break; } } }
        uint64_t n = MIN(avail, (uint64_t)CardQueue);
        float g = atomic_load_explicit(&f->gain, memory_order_relaxed), g0 = f->curGain;
        // Rampa dentro del bloque (≈10 ms): encender el PFL, subir/bajar o cortar nunca da un chasquido.
        if (g > 0 || g0 > 0) for (uint64_t k = 0; k < n; k++) { float gk = g0 + (g - g0) * (float)(k + 1) / (float)n; size_t s = (size_t)((r + k) % FeedRing) * 2; out[2 * k] += f->ring[s] * gk; out[2 * k + 1] += f->ring[s + 1] * gk; }
        f->curGain = g;
        atomic_store(&f->readFrame, r + n);
        atomic_fetch_add(&f->played, n);
    }
    os_unfair_lock_unlock(&c->lock);
    for (int k = 0; k < CardQueue * 2; k++) out[k] = out[k] > 1 ? 1 : (out[k] < -1 ? -1 : out[k]);   // nunca satura la tarjeta
    b->mAudioDataByteSize = CardQueue * 2 * sizeof(float);
    AudioQueueEnqueueBuffer(q, b, 0, NULL);
}

@implementation BCSBCard
@end

static dispatch_queue_t cardsQueue(void)
{
    static dispatch_queue_t q; static dispatch_once_t o;
    dispatch_once(&o, ^{ q = dispatch_queue_create("com.iahoraquehago.mesa.botonera-tarjetas", DISPATCH_QUEUE_SERIAL); });
    return q;
}

@implementation BCSBCards {
    NSMutableDictionary<NSString *, BCSBCard *> *_cards;
    NSMutableSet<NSString *> *_keep;   // tarjetas que no se cierran al quedarse sin uso (la de escucha / PFL)
}
+ (instancetype)shared
{
    static BCSBCards *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [BCSBCards new]; s->_cards = [NSMutableDictionary dictionary]; });
    return s;
}
+ (NSArray<NSDictionary *> *)outputs
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *d in BCBusOutputs.devices) {
        NSUInteger pairs = MAX(1, [d[@"channels"] unsignedIntegerValue] / 2);
        for (NSUInteger p = 0; p < pairs; p++)
            [out addObject:@{@"key": [NSString stringWithFormat:@"%@#%lu", d[@"uid"], (unsigned long)p],
                             @"name": pairs > 1 ? [NSString stringWithFormat:@"%@ · %lu+%lu", d[@"name"], (unsigned long)p * 2 + 1, (unsigned long)p * 2 + 2] : d[@"name"]}];
    }
    return out;
}
+ (NSString *)nameForKey:(NSString *)key
{
    for (NSDictionary *o in self.outputs) if ([o[@"key"] isEqual:key]) return o[@"name"];
    return nil;
}
- (BCSBCard *)cardFor:(NSString *)key
{
    BCSBCard *c = _cards[key];
    if (c) return c;
    NSRange hash = [key rangeOfString:@"#" options:NSBackwardsSearch];
    if (hash.location == NSNotFound) return nil;
    NSString *uid = [key substringToIndex:hash.location];
    NSUInteger pair = [[key substringFromIndex:hash.location + 1] integerValue];
    NSDictionary *device = nil;
    for (NSDictionary *d in BCBusOutputs.devices) if ([d[@"uid"] isEqual:uid]) device = d;
    if (!device) return nil;
    c = [BCSBCard new]; c->lock = OS_UNFAIR_LOCK_INIT; c->key = key;
    double rate = 48000; struct obs_audio_info ai; if (obs_get_audio_info(&ai)) rate = ai.samples_per_sec;
    c->rate = rate; c->hwFrames = deviceOutputFrames(uid);
    AudioStreamBasicDescription fmt = {rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    OSStatus st = AudioQueueNewOutput(&fmt, cardPlay, (__bridge void *)c, NULL, NULL, 0, &c->queue);
    CFStringRef cfuid = (__bridge CFStringRef)uid;
    if (!st) st = AudioQueueSetProperty(c->queue, kAudioQueueProperty_CurrentDevice, &cfuid, sizeof(cfuid));
    if (!st && pair > 0) {
        AudioQueueChannelAssignment map[2] = {{cfuid, (UInt32)(pair * 2 + 1)}, {cfuid, (UInt32)(pair * 2 + 2)}};
        st = AudioQueueSetProperty(c->queue, kAudioQueueProperty_ChannelAssignments, map, sizeof(map));
    }
    for (int k = 0; k < CardQueueBuffers && !st; k++) {
        AudioQueueBufferRef b = NULL;
        st = AudioQueueAllocateBuffer(c->queue, CardQueue * 8, &b);
        if (!st) { memset(b->mAudioData, 0, CardQueue * 8); b->mAudioDataByteSize = CardQueue * 8; st = AudioQueueEnqueueBuffer(c->queue, b, 0, NULL); }
    }
    if (st) { if (c->queue) AudioQueueDispose(c->queue, true); MRLog(@"Botonera: no se pudo abrir %@ (CoreAudio %d)", device[@"name"], (int)st); return nil; }
    // Arrancar la cola puede tardar si otra app tiene la tarjeta: nunca en el hilo principal.
    AudioQueueRef q = c->queue;
    dispatch_async(cardsQueue(), ^{ OSStatus s = AudioQueueStart(q, NULL); if (s) MRLog(@"Botonera: la tarjeta %@ no arranca (CoreAudio %d)", key, (int)s); });
    _cards[key] = c;
    MRLog(@"Botonera: salida directa a %@", [BCSBCards nameForKey:key] ?: key);
    return c;
}
- (BCSBFeed *)attach:(obs_source_t *)source toCard:(NSString *)key
{
    if (!source || !key.length) return NULL;
    BCSBCard *c = [self cardFor:key];
    if (!c) return NULL;
    BCSBFeed *f = calloc(1, sizeof(BCSBFeed));
    f->source = obs_source_get_ref(source); f->card = (__bridge void *)c; atomic_store(&f->delayMs, -1.0);
    os_unfair_lock_lock(&c->lock);
    BOOL room = c->count < CardMaxFeeds;
    if (room) c->feeds[c->count++] = f;
    os_unfair_lock_unlock(&c->lock);
    if (!room) { obs_source_release(f->source); free(f); return NULL; }
    obs_source_add_audio_capture_callback(f->source, feedCapture, f);
    return f;
}
- (void)keepCardOpen:(NSString *)key { if (!key.length) return; if (!_keep) _keep = [NSMutableSet set]; [_keep addObject:key]; [self cardFor:key]; }
- (void)detach:(BCSBFeed *)f
{
    if (!f) return;
    // Primero baja a cero con su rampa y se quita un poco después (si no, se corta en seco: chasquido).
    if (!f->fading) { f->fading = true; atomic_store(&f->gain, 0.f); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{ [self detach:f]; }); return; }
    obs_source_remove_audio_capture_callback(f->source, feedCapture, f);   // tras esto ya no escribe nadie
    BCSBCard *c = (__bridge BCSBCard *)f->card;
    os_unfair_lock_lock(&c->lock);
    for (int i = 0; i < c->count; i++) if (c->feeds[i] == f) { c->feeds[i] = c->feeds[--c->count]; break; }
    BOOL empty = c->count == 0;
    os_unfair_lock_unlock(&c->lock);
    obs_source_release(f->source); free(f);
    if (empty && ![_keep containsObject:c->key]) {   // tarjeta sin uso: se cierra para no tenerla ocupada (la de escucha se queda abierta: abrirla cada vez da un golpe)
        AudioQueueRef q = c->queue; c->queue = NULL; [_cards removeObjectForKey:c->key];
        if (q) dispatch_async(cardsQueue(), ^{ AudioQueueDispose(q, true); (void)c; });
    }
}
- (void)shutdown
{
    for (BCSBCard *c in _cards.allValues) if (c->queue) { AudioQueueDispose(c->queue, true); c->queue = NULL; }
    [_cards removeAllObjects];
}
@end
