#import "BCLanguage.h"
#import "BusOutputs.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#include <obs.h>
#include <stdatomic.h>
#import "Engine.h"

enum { BusRing = 32768, BusQueue = 512 };

@interface BCBusPlayer : NSObject {
@public
    float ring[BusRing * 2];
    _Atomic(uint64_t) readFrame, writeFrame;
    _Atomic(float) gain;
}
@property (nonatomic, readonly) size_t mix;
@property (nonatomic, readonly, copy) NSString *uid, *name;
@property (nonatomic, readonly) NSUInteger pair;
- (nullable instancetype)initWithMix:(size_t)mix device:(NSDictionary *)device pair:(NSUInteger)pair gain:(float)gain error:(NSString **)error;
- (void)stop;
@end

static void busAudio(void *opaque, size_t mix, struct audio_data *data)
{
    BCBusPlayer *p = (__bridge BCBusPlayer *)opaque;
    uint64_t w = atomic_load(&p->writeFrame), r = atomic_load(&p->readFrame);
    if (!data->data[0] || data->frames > BusRing - (w - r)) return;
    size_t off = w % BusRing, first = MIN(data->frames, BusRing - off);
    const float *s = (const float *)data->data[0];
    memcpy(p->ring + 2 * off, s, first * 2 * sizeof(float));
    memcpy(p->ring, s + 2 * first, (data->frames - first) * 2 * sizeof(float));
    atomic_store(&p->writeFrame, w + data->frames);
}

static void busPlay(void *opaque, AudioQueueRef queue, AudioQueueBufferRef buffer)
{
    BCBusPlayer *p = (__bridge BCBusPlayer *)opaque;
    uint64_t r = atomic_load(&p->readFrame), w = atomic_load(&p->writeFrame);
    // Si la cola se ha quedado muy atrás (reloj del dispositivo más lento), recupera la latencia.
    if (w - r > 8192) r = w - 2048;
    size_t n = MIN(w - r, BusQueue), off = r % BusRing, first = MIN(n, BusRing - off);
    float *out = buffer->mAudioData, g = atomic_load(&p->gain);
    memcpy(out, p->ring + 2 * off, first * 2 * sizeof(float));
    memcpy(out + 2 * first, p->ring, (n - first) * 2 * sizeof(float));
    memset(out + 2 * n, 0, (BusQueue - n) * 2 * sizeof(float));
    if (g != 1) for (size_t i = 0; i < 2 * n; i++) out[i] *= g;
    atomic_store(&p->readFrame, r + n);
    buffer->mAudioDataByteSize = BusQueue * 2 * sizeof(float);
    AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
}

@implementation BCBusPlayer {
    AudioQueueRef _queue;
    BOOL _connected;
}
- (instancetype)initWithMix:(size_t)mix device:(NSDictionary *)device pair:(NSUInteger)pair gain:(float)initialGain error:(NSString **)error
{
    if (!(self = [super init]) || !obs_get_audio()) return nil;
    _mix = mix; _uid = [device[@"uid"] copy]; _name = [device[@"name"] copy]; _pair = pair;
    atomic_init(&readFrame, 0); atomic_init(&writeFrame, 0); atomic_init(&self->gain, initialGain);
    AudioStreamBasicDescription fmt = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    OSStatus st = AudioQueueNewOutput(&fmt, busPlay, (__bridge void *)self, NULL, NULL, 0, &_queue);
    CFStringRef uid = (__bridge CFStringRef)_uid;
    if (!st) st = AudioQueueSetProperty(_queue, kAudioQueueProperty_CurrentDevice, &uid, sizeof(uid));
    if (!st && pair > 0) {
        // Par de canales del dispositivo (1+2, 3+4…) para interfaces con varias salidas.
        AudioQueueChannelAssignment map[2] = {{uid, (UInt32)(pair * 2 + 1)}, {uid, (UInt32)(pair * 2 + 2)}};
        st = AudioQueueSetProperty(_queue, kAudioQueueProperty_ChannelAssignments, map, sizeof(map));
    }
    for (int k = 0; k < 4 && !st; k++) {
        AudioQueueBufferRef b = NULL;
        st = AudioQueueAllocateBuffer(_queue, BusQueue * 8, &b);
        if (!st) { memset(b->mAudioData, 0, BusQueue * 8); b->mAudioDataByteSize = BusQueue * 8; st = AudioQueueEnqueueBuffer(_queue, b, 0, NULL); }
    }
    memset(ring, 0, sizeof(ring));
    atomic_store(&writeFrame, 2048);   // colchón inicial de ~43 ms
    struct audio_convert_info conv = {.samples_per_sec = 48000, .speakers = SPEAKERS_STEREO, .format = AUDIO_FORMAT_FLOAT};
    if (!st) { _connected = audio_output_connect(obs_get_audio(), mix, &conv, busAudio, (__bridge void *)self); if (!_connected) st = -1; }
    if (!st) st = AudioQueueStart(_queue, NULL);
    if (st) {
        if (error) *error = [NSString stringWithFormat:BCTr(@"No se pudo abrir «%@» (CoreAudio %d)."), _name ?: _uid, (int)st];
        [self stop];
        return nil;
    }
    MRLog(@"Salida de audio: bus %zu -> %@ (canales %lu+%lu)", mix, _name, (unsigned long)pair * 2 + 1, (unsigned long)pair * 2 + 2);
    return self;
}
- (void)stop
{
    if (_connected) { audio_output_disconnect(obs_get_audio(), _mix, busAudio, (__bridge void *)self); _connected = NO; }
    if (_queue) { AudioQueueDispose(_queue, true); _queue = NULL; }
}
- (void)dealloc { [self stop]; }
@end

static NSString *propString(AudioObjectID dev, AudioObjectPropertySelector key)
{
    AudioObjectPropertyAddress a = {key, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef v = NULL; UInt32 size = sizeof(v);
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, &v) || !v) return nil;
    return CFBridgingRelease(v);
}

@implementation BCBusOutputs {
    NSMutableDictionary<NSNumber *, BCBusPlayer *> *_players;
    NSMutableDictionary<NSNumber *, NSString *> *_errors;
}
+ (instancetype)shared
{
    static BCBusOutputs *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [BCBusOutputs new]; s->_players = [NSMutableDictionary dictionary]; s->_errors = [NSMutableDictionary dictionary]; });
    return s;
}
+ (NSArray<NSString *> *)busNames { return @[@"Master", @"A", @"B", @"C", @"D", @"E"]; }
+ (NSArray<NSString *> *)busLetters { return @[@"M", @"A", @"B", @"C", @"D", @"E"]; }
+ (NSArray<NSDictionary *> *)devices
{
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size)) return @[];
    NSMutableData *ids = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids.mutableBytes)) return @[];
    NSMutableArray *out = [NSMutableArray array];
    const AudioDeviceID *dev = ids.bytes;
    for (NSUInteger i = 0; i < ids.length / sizeof(AudioDeviceID); i++) {
        AudioObjectPropertyAddress sc = {kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain};
        UInt32 bytes = 0;
        if (AudioObjectGetPropertyDataSize(dev[i], &sc, 0, NULL, &bytes) || !bytes) continue;
        AudioBufferList *list = malloc(bytes);
        UInt32 channels = 0;
        if (!AudioObjectGetPropertyData(dev[i], &sc, 0, NULL, &bytes, list))
            for (UInt32 b = 0; b < list->mNumberBuffers; b++) channels += list->mBuffers[b].mNumberChannels;
        free(list);
        NSString *name = propString(dev[i], kAudioObjectPropertyName), *uid = propString(dev[i], kAudioDevicePropertyDeviceUID);
        if (channels && name && uid) [out addObject:@{@"name": name, @"uid": uid, @"channels": @(channels)}];
    }
    // Dos tarjetas iguales (p. ej. dos Sound Blaster Play! 3) tienen el mismo nombre: los menús solo mostraban una.
    // Se numeran («· 1», «· 2») por su identificador, que no cambia de un día a otro.
    NSCountedSet *seen = [NSCountedSet setWithArray:[out valueForKey:@"name"]];
    for (NSString *n in seen.allObjects) {
        if ([seen countForObject:n] < 2) continue;
        NSMutableArray *same = [NSMutableArray array];
        for (NSDictionary *d in out) if ([d[@"name"] isEqual:n]) [same addObject:d];
        [same sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [x[@"uid"] compare:y[@"uid"]]; }];
        for (NSUInteger k = 0; k < same.count; k++) {
            NSMutableDictionary *m = [same[k] mutableCopy]; m[@"name"] = [NSString stringWithFormat:@"%@ · %lu", n, (unsigned long)k + 1];
            out[[out indexOfObjectIdenticalTo:same[k]]] = m;
        }
    }
    return out;
}
- (void)apply:(NSDictionary *)general
{
    NSDictionary *cfg = [general[@"busOutputs"] isKindOfClass:NSDictionary.class] ? general[@"busOutputs"] : @{};
    NSArray *devices = BCBusOutputs.devices;
    NSArray *names = BCBusOutputs.busNames;
    for (NSUInteger bus = 0; bus < BCBusCount; bus++) {
        NSDictionary *c = cfg[names[bus]];
        NSString *uid = [c[@"uid"] isKindOfClass:NSString.class] ? c[@"uid"] : @"";
        NSUInteger pair = [c[@"pair"] unsignedIntegerValue];
        double db = [c[@"db"] doubleValue];
        float gain = db <= -60 ? 0 : (float)pow(10, db / 20);
        BCBusPlayer *cur = _players[@(bus)];
        if (cur && [cur.uid isEqual:uid] && cur.pair == pair) { atomic_store(&cur->gain, gain); continue; }
        [cur stop]; [_players removeObjectForKey:@(bus)]; [_errors removeObjectForKey:@(bus)];
        if (!uid.length) continue;
        NSDictionary *device = nil;
        for (NSDictionary *d in devices) if ([d[@"uid"] isEqual:uid]) { device = d; break; }
        if (!device) { _errors[@(bus)] = [NSString stringWithFormat:BCTr(@"«%@» no está conectado."), c[@"name"] ?: uid]; continue; }
        if ((pair + 1) * 2 > [device[@"channels"] unsignedIntegerValue]) pair = 0;
        NSString *why = nil;
        BCBusPlayer *p = [[BCBusPlayer alloc] initWithMix:bus device:device pair:pair gain:gain error:&why];
        if (p) _players[@(bus)] = p; else _errors[@(bus)] = why ?: BCTr(@"No se pudo abrir la salida.");
    }
}
- (void)stopAll
{
    for (BCBusPlayer *p in _players.allValues) [p stop];
    [_players removeAllObjects];
}
- (NSString *)deviceNameForBus:(NSUInteger)bus
{
    BCBusPlayer *p = _players[@(bus)];
    if (!p) return nil;
    return [NSString stringWithFormat:@"%@ · %lu+%lu", p.name, (unsigned long)p.pair * 2 + 1, (unsigned long)p.pair * 2 + 2];
}
- (NSString *)errorForBus:(NSUInteger)bus { return _errors[@(bus)]; }
@end
