#import "BCLanguage.h"
#import "SpeechEar.h"
#import <Speech/Speech.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioToolbox.h>

// Un solo micrófono y un solo reconocimiento para toda la app: el teleprompter («Sigue mi voz») y los subtítulos
// en directo escuchan a la vez del mismo oído. Antes cada uno abría el suyo y el segundo dejaba sin voz al primero.
@interface BCSpeechCore : NSObject
@property (nonatomic, readonly) BOOL running;
@property (nonatomic) BOOL punctuation;
@property (nonatomic, copy) NSString *device, *locale;
@property (nonatomic, strong) NSHashTable *clients;
+ (instancetype)shared;
- (void)startWithDevice:(NSString *)uid locale:(NSString *)locale;
- (void)stop;
- (void)finishThenStop;
- (void)newTask;
@end
@interface BCSpeechEar ()
- (void)coreText:(NSString *)t task:(NSInteger)task;
- (void)coreFinal:(NSArray *)segs start:(NSTimeInterval)start;
- (void)coreStatus:(NSString *)s ok:(BOOL)ok;
@end

@implementation BCSpeechCore {
    AVAudioEngine *_engine; SFSpeechRecognizer *_rec; SFSpeechAudioBufferRecognitionRequest *_req; SFSpeechRecognitionTask *_task;
    NSTimer *_cycle; NSInteger _generation, _taskID;
}
static AudioDeviceID deviceForUID(NSString *uid) {
    if (!uid.length) return kAudioObjectUnknown;
    AudioDeviceID dev = kAudioObjectUnknown; CFStringRef u = (__bridge CFStringRef)uid;
    AudioValueTranslation t = {&u, sizeof(CFStringRef), &dev, sizeof(AudioDeviceID)}; UInt32 size = sizeof(t);
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDeviceForUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &t);
    return dev;
}
+ (instancetype)shared { static BCSpeechCore *c; static dispatch_once_t o; dispatch_once(&o, ^{ c = [BCSpeechCore new]; c.clients = [NSHashTable weakObjectsHashTable]; }); return c; }
- (void)status:(NSString *)s ok:(BOOL)ok { dispatch_async(dispatch_get_main_queue(), ^{ for (BCSpeechEar *e in self.clients.allObjects) [e coreStatus:s ok:ok]; }); }
- (void)startWithDevice:(NSString *)uid locale:(NSString *)locale {
    [self stop]; self.device = uid; self.locale = locale;
    NSInteger gen = ++_generation;
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus st) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_generation) return;
            if (st != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                [self status:BCTr(@"Sin permiso de reconocimiento de voz: actívalo en Ajustes del Sistema → Privacidad y seguridad → Reconocimiento de voz.") ok:NO]; return;
            }
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gen != self->_generation) return;
                    if (!granted) { [self status:BCTr(@"Sin permiso de micrófono para Boig Caster Pro.") ok:NO]; return; }
                    [self begin:uid locale:locale];
                });
            }];
        });
    }];
}
// El micrófono se abre y se cierra en una cola propia, nunca en el hilo principal: si otra app (Google Meet, Zoom…)
// tiene el dispositivo ocupado, Core Audio puede tardar segundos en responder y antes congelaba toda la ventana.
static dispatch_queue_t earAudioQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t o;
    dispatch_once(&o, ^{ q = dispatch_queue_create("com.iahoraquehago.mesa.speech-mic", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static void earStopEngine(AVAudioEngine *e) {
    if (!e) return;
    dispatch_async(earAudioQueue(), ^{ [e.inputNode removeTapOnBus:0]; [e stop]; });
}
- (void)begin:(NSString *)uid locale:(NSString *)locale {
    _rec = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:locale ?: @"es-ES"]];
    if (!_rec.isAvailable) { [self status:BCTr(@"El reconocimiento de voz no está disponible para ese idioma.") ok:NO]; return; }
    [self status:BCTr(@"Abriendo el micrófono…") ok:YES];
    NSInteger gen = _generation; __weak BCSpeechCore *ws = self;
    __block BOOL settled = NO;   // solo se toca en el hilo principal
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BCSpeechCore *me = ws; if (settled || !me || gen != me->_generation) return;
        settled = YES;
        [me status:BCTr(@"El micrófono no responde: puede que otra app (Meet, Zoom…) lo esté usando. Sigue a mano o elige otro micrófono.") ok:NO];
    });
    dispatch_async(earAudioQueue(), ^{
        AVAudioEngine *engine = [AVAudioEngine new];
        AudioDeviceID dev = deviceForUID(uid);
        if (dev != kAudioObjectUnknown) {
            AudioUnit au = engine.inputNode.audioUnit;
            if (au) AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, sizeof(dev));
        }
        AVAudioFormat *fmt = [engine.inputNode outputFormatForBus:0];
        NSString *problem = nil;
        if (fmt.sampleRate <= 0 || fmt.channelCount == 0) problem = BCTr(@"El micrófono elegido no da sonido.");
        else {
            [engine.inputNode installTapOnBus:0 bufferSize:1024 format:fmt block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) {
                BCSpeechCore *me = ws; SFSpeechAudioBufferRecognitionRequest *r = me ? me->_req : nil; [r appendAudioPCMBuffer:buf];
            }];
            NSError *err = nil; [engine prepare];
            if (![engine startAndReturnError:&err]) {
                [engine.inputNode removeTapOnBus:0];
                problem = [BCTr(@"No se pudo abrir el micrófono: ") stringByAppendingString:err.localizedDescription ?: @""];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            BCSpeechCore *me = ws;
            BOOL late = settled || !me || gen != me->_generation;
            settled = YES;
            if (problem) { if (!late) [me status:problem ok:NO]; return; }
            if (late) { earStopEngine(engine); return; }   // llegó tarde o ya se paró: se cierra sin molestar
            me->_engine = engine; me->_running = YES;
            [me newTask];
            // Cada petición de Speech tiene un límite de duración: se encadena una nueva cada 50 s sin cortar el audio.
            me->_cycle = [NSTimer scheduledTimerWithTimeInterval:50 repeats:YES block:^(NSTimer *t) { [ws newTask]; }];
            [me status:me->_rec.supportsOnDeviceRecognition ? BCTr(@"Escuchando (en este Mac)") : @"Escuchando" ok:YES];
        });
    });
}
- (void)newTask {
    if (!_running) return;
    [_req endAudio]; [_task finish];
    SFSpeechAudioBufferRecognitionRequest *req = [SFSpeechAudioBufferRecognitionRequest new];
    req.shouldReportPartialResults = YES;
    if (_rec.supportsOnDeviceRecognition) req.requiresOnDeviceRecognition = YES;
    if (@available(macOS 13.0, *)) req.addsPunctuation = _punctuation;
    _req = req; NSInteger tid = ++_taskID; NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    __weak BCSpeechCore *ws = self; NSInteger gen = _generation;
    _task = [_rec recognitionTaskWithRequest:req resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        NSString *text = result.bestTranscription.formattedString;
        dispatch_async(dispatch_get_main_queue(), ^{
            BCSpeechCore *me = ws; if (!me || gen != me->_generation) return;
            NSArray *clients = me.clients.allObjects;
            if (text.length) for (BCSpeechEar *e in clients) [e coreText:text task:tid];
            if (result.isFinal) {
                NSMutableArray *segs = [NSMutableArray array];
                for (SFTranscriptionSegment *sg in result.bestTranscription.segments)
                    [segs addObject:@{@"text":sg.substring ?: @"", @"t":@(sg.timestamp), @"d":@(sg.duration)}];
                for (BCSpeechEar *e in clients) [e coreFinal:segs start:start];
            }
            if ((result.isFinal || error) && req == me->_req) [me newTask];   // silencio largo o fin: sigue escuchando
        });
    }];
}
- (void)finishThenStop {
    if (!_running) return;
    _running = NO; [_cycle invalidate]; _cycle = nil;
    [_req endAudio]; [_task finish];   // deja llegar el resultado final (con tiempos) antes de cerrar
    NSInteger gen = _generation; __weak BCSpeechCore *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ BCSpeechCore *me = ws; if (me && gen == me->_generation) [me stop]; });
}
- (void)stop {
    _generation++; _running = NO;
    [_cycle invalidate]; _cycle = nil;
    [_req endAudio]; [_task cancel]; _req = nil; _task = nil;
    earStopEngine(_engine); _engine = nil;
}
@end

// Cliente: lo que usan el teleprompter y los subtítulos. Se apunta al oído común y recibe su texto.
@implementation BCSpeechEar {
    BOOL _listening; NSString *_lastStatus; BOOL _lastOK; NSTimeInterval _finalUntil;
}
- (BOOL)running { return _listening && BCSpeechCore.shared.running; }
- (void)coreText:(NSString *)t task:(NSInteger)task { if (_listening && self.onText) self.onText(t, task); }
- (void)coreFinal:(NSArray *)segs start:(NSTimeInterval)start { if ((_listening || NSProcessInfo.processInfo.systemUptime < _finalUntil) && self.onFinal) self.onFinal(segs, start); }
- (void)coreStatus:(NSString *)s ok:(BOOL)ok { _lastStatus = s; _lastOK = ok; if (_listening && self.onStatus) self.onStatus(s, ok); }
static void earSyncPunctuation(void) {
    BCSpeechCore *c = BCSpeechCore.shared; BOOL p = NO;
    for (BCSpeechEar *e in c.clients.allObjects) p |= e.punctuation;
    if (p != c.punctuation) { c.punctuation = p; [c newTask]; }   // vale desde la frase siguiente
}
- (void)startWithDevice:(NSString *)uid locale:(NSString *)locale {
    BCSpeechCore *c = BCSpeechCore.shared;
    NSMutableArray *others = [c.clients.allObjects mutableCopy]; [others removeObject:self];
    BOOL othersListening = NO; for (BCSpeechEar *e in others) othersListening |= e->_listening;
    _listening = YES; [c.clients addObject:self];
    BOOL same = [(c.device ?: @"") isEqual:uid ?: @""] && [(c.locale ?: @"es-ES") isEqual:locale ?: @"es-ES"];
    if (othersListening && c.running && !same) {
        // El otro ya escucha con otro micrófono o idioma: se comparte el que hay para no dejarlo sin voz.
        if (self.onStatus) self.onStatus(BCTr(@"Escuchando (micrófono compartido con el otro panel de voz)"), YES);
        earSyncPunctuation(); return;
    }
    if (othersListening && (c.running || same)) {
        earSyncPunctuation();
        if (c.running && self.onStatus) self.onStatus(_lastStatus.length && _lastOK ? _lastStatus : @"Escuchando", YES);
        return;
    }
    c.punctuation = self.punctuation; earSyncPunctuation();
    [c startWithDevice:uid locale:locale];
}
- (BOOL)othersListening {
    for (BCSpeechEar *e in BCSpeechCore.shared.clients.allObjects) if (e != self && e->_listening) return YES;
    return NO;
}
- (void)stop {
    _finalUntil = 0;
    if (!_listening) return;
    _listening = NO;
    if (![self othersListening]) [BCSpeechCore.shared stop]; else earSyncPunctuation();
}
- (void)finishThenStop {
    if (!_listening) return;
    _listening = NO;   // ya no recibe texto provisional, pero sí el último resultado final (2,5 s)
    _finalUntil = NSProcessInfo.processInfo.systemUptime + 2.5;
    BCSpeechCore *c = BCSpeechCore.shared;
    if (![self othersListening]) [c finishThenStop];
    else { [c newTask]; earSyncPunctuation(); }
}
- (void)flush { if (_listening) [BCSpeechCore.shared newTask]; }
@end
