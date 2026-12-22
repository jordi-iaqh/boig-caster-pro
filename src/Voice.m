#import "BCLanguage.h"
// Órdenes por voz. Ver Voice.h.
#import "Voice.h"
#import "Assistant.h"
#import "AIModels.h"
#import <AVFoundation/AVFoundation.h>

NSString *const BCVoiceChanged = @"BCVoiceChanged";
#define kSharedPort (getenv("BC_DEBUG_SHARED_PORT_VOZ") ? atoi(getenv("BC_DEBUG_SHARED_PORT_VOZ")) : 8178)   // pruebas: usar el servidor de otra copia
static const int kSharedPortUnused __attribute__((unused)) = 8178;   // whisper-server de JB Dictado

@interface BCVoice ()
@property(atomic,strong) NSTask *ownedServer;
@end
@implementation BCVoice {
    AVAudioEngine *_engine; AVAudioConverter *_conv; AVAudioFormat *_target;
    NSMutableData *_pcm; BOOL _listening, _transcribing; float _level;
    int _localPort; BOOL _preparing; CFTimeInterval _nextWarm;
    CFTimeInterval _lastUse; NSTimer *_watch, *_limit, *_vad;
    NSInteger _requests; BOOL _heard, _partialBusy; CFTimeInterval _startedAt, _lastVoice; NSUInteger _partialLen; NSInteger _session;
}
+ (instancetype)shared { static BCVoice *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [BCVoice new]; }); return s; }
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _watch = [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(NSTimer *t) { [self watchdog]; }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) { [self shutdown]; }];
    return self;
}
- (BOOL)listening { return _listening; }
- (BOOL)transcribing { return _transcribing; }
- (float)level { return _level; }
- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:BCVoiceChanged object:self]; }

- (NSString *)unavailableReason {
    if ([BCAssistant productionIsLive]) return BCTr(@"La voz se pausa mientras emites o grabas, para no restar potencia al directo.");
    if (BCAIModels.shared.downloading) return BCTr(@"La IA local se está descargando todavía.");
    if (self.ownedServer.isRunning || (!getenv("BC_AI_NO_SHARED") && [self healthy:kSharedPort])) return nil;
    if (!BCAIModels.whisperPath) return BCTr(@"El modelo de voz no está instalado. Puedes descargarlo desde el menú Asistente ▸ IA local.");
    if (![BCAIModels binary:@"whisper-server"]) return BCTr(@"No se encuentra el motor whisper-server.");
    return nil;
}

static NSData *wavFrom(NSData *pcm);

#pragma mark Micrófono

- (void)startListening:(void (^)(NSString *))started {
    NSString *why = [self unavailableReason];
    if (why) { started(why); return; }
    if (_listening || _transcribing) { started(nil); return; }
    AVAuthorizationStatus st = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (st == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL ok) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (ok) [self startListening:started]; else started(BCTr(@"Sin permiso para usar el micrófono.")); });
        }];
        return;
    }
    if (st != AVAuthorizationStatusAuthorized) { started(BCTr(@"Boig Caster no tiene permiso de micrófono (Ajustes del Sistema ▸ Privacidad ▸ Micrófono).")); return; }
    // Calienta el servidor mientras se habla, así la transcripción es inmediata.
    _lastUse=CACurrentMediaTime();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ NSString *e; [self readyPort:&e]; });
    _engine = [AVAudioEngine new];
    AVAudioInputNode *in = _engine.inputNode;
    AVAudioFormat *fmt = [in outputFormatForBus:0];
    if (fmt.sampleRate <= 0 || fmt.channelCount == 0) { _engine = nil; started(BCTr(@"No hay ningún micrófono disponible.")); return; }
    _target = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:16000 channels:1 interleaved:YES];
    _conv = [[AVAudioConverter alloc] initFromFormat:fmt toFormat:_target];
    _pcm = [NSMutableData data];
    __weak BCVoice *ws = self;
    [in installTapOnBus:0 bufferSize:4096 format:fmt block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) { [ws consume:buf]; }];
    NSError *err = nil;
    if (![_engine startAndReturnError:&err]) { [in removeTapOnBus:0]; _engine = nil; started([NSString stringWithFormat:BCTr(@"No se pudo abrir el micrófono (%@)."), err.localizedDescription]); return; }
    _listening = YES; _level = 0; _heard = NO; _partialBusy = NO; _partialLen = 0; _session++;
    _startedAt = _lastVoice = CACurrentMediaTime(); [self changed];
    _limit = [NSTimer scheduledTimerWithTimeInterval:60 repeats:NO block:^(NSTimer *t) { if (ws.listening && ws.onTimeLimit) ws.onTimeLimit(); }];
    // Manos libres y texto en vivo: cada cuarto de segundo mira si has callado y, cada poco, transcribe lo que llevas dicho.
    _vad = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [ws tick]; }];
    started(nil);
}
- (void)consume:(AVAudioPCMBuffer *)buf {
    AVAudioFrameCount cap = (AVAudioFrameCount)(buf.frameLength * 16000.0 / buf.format.sampleRate) + 64;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_target frameCapacity:cap];
    __block BOOL given = NO;
    [_conv convertToBuffer:out error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount n, AVAudioConverterInputStatus *status) {
        if (given) { *status = AVAudioConverterInputStatus_NoDataNow; return nil; }
        given = YES; *status = AVAudioConverterInputStatus_HaveData; return buf;
    }];
    const int16_t *s = out.int16ChannelData[0]; float peak = 0; double sum = 0;
    for (AVAudioFrameCount i = 0; i < out.frameLength; i++) { float x = s[i] / 32768.f; peak = MAX(peak, fabsf(x)); sum += x * x; }
    float rms = out.frameLength ? sqrtf((float)(sum / out.frameLength)) : 0;
    NSData *chunk = [NSData dataWithBytes:s length:out.frameLength * 2];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_listening) return;
        [self->_pcm appendData:chunk];
        if (rms > 0.018f) { self->_heard = YES; self->_lastVoice = CACurrentMediaTime(); }
        self->_level = MAX(peak, self->_level * 0.8f); [self changed];
    });
}
- (void)tick {
    if (!_listening) return;
    CFTimeInterval now = CACurrentMediaTime();
    // Manos libres: tras hablar, 1,6 s de silencio terminan; si no dices nada en 8 s, también.
    if ((_heard && now - _lastVoice > 1.6) || (!_heard && now - _startedAt > 8)) { if (self.onTimeLimit) self.onTimeLimit(); return; }
    // Texto en vivo: transcribe todo lo dicho hasta ahora si ha crecido al menos 0,7 s desde la última vez.
    if (_partialBusy || !_heard || !self.onPartial || _pcm.length < 16000 || _pcm.length - _partialLen < 22400) return;
    _partialBusy = YES; _partialLen = _pcm.length;
    NSData *wav = wavFrom(_pcm); NSInteger session = _session;
    [self inference:wav done:^(NSString *text, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_partialBusy = NO;
            if (!self->_listening || session != self->_session || !text.length || !self.onPartial) return;
            self.onPartial([BCVoice applyDictionary:text]);
        });
    }];
}
- (void)stopEngine {
    [_limit invalidate]; _limit = nil; [_vad invalidate]; _vad = nil;
    if (_engine) { [_engine.inputNode removeTapOnBus:0]; [_engine stop]; _engine = nil; }
    _listening = NO; _level = 0;
}
- (void)cancel { _session++; [self stopEngine]; _pcm = nil; [self changed]; }

static NSData *wavFrom(NSData *pcm) {  // 16 kHz mono 16 bits
    NSMutableData *d = [NSMutableData data];
    uint32_t len = (uint32_t)pcm.length, riff = 36 + len, fmtLen = 16, rate = 16000, byteRate = 32000;
    uint16_t pcmFmt = 1, ch = 1, align = 2, bits = 16;
    [d appendBytes:"RIFF" length:4]; [d appendBytes:&riff length:4]; [d appendBytes:"WAVEfmt " length:8];
    [d appendBytes:&fmtLen length:4]; [d appendBytes:&pcmFmt length:2]; [d appendBytes:&ch length:2]; [d appendBytes:&rate length:4];
    [d appendBytes:&byteRate length:4]; [d appendBytes:&align length:2]; [d appendBytes:&bits length:2];
    [d appendBytes:"data" length:4]; [d appendBytes:&len length:4]; [d appendData:pcm];
    return d;
}
- (void)stopAndTranscribe:(void (^)(NSString *, NSString *))done {
    if (!_listening) { done(nil, nil); return; }
    NSData *pcm = _pcm; _pcm = nil; BOOL heard = _heard; _session++; [self stopEngine];
    if (pcm.length < 16000 || !heard) { [self changed]; done(nil, BCTr(@"No te he oído: habla un poco más cerca del micrófono y vuelve a pulsar 🎙.")); return; }   // < 0,5 s o silencio
    [self transcribeWAV:wavFrom(pcm) done:^(NSString *t, NSString *e) { done(t ? [BCVoice applyDictionary:t] : nil, e); }];
}

#pragma mark Diccionario

static NSString *const kDictKey = @"BCVoiceDictionary";
+ (NSString *)defaultDictionary {
    return @"# Diccionario de voz. Una línea por corrección: lo que entiende → lo que debe escribir.\n"
           @"# Una palabra o nombre solo en una línea ayuda a que lo reconozca bien.\n"
           @"kiwi → Qwen\nkiwin → Qwen\nquiwen → Qwen\n"
           @"voy caster → Boig Caster\nboy caster → Boig Caster\nvoig caster → Boig Caster\n"
           @"voy titler → Boig Titler\nboy titler → Boig Titler\nvoy taitler → Boig Titler\n"
           @"voy call → Boig Call\nmulti corder → MultiCorder\nmulticorder → MultiCorder\nover lay → overlay\n"
           @"Boig Caster\nBoig Titler\nBoig Call\nMultiCorder\nprevio\nprograma\noverlay\nrótulo\ncomposición\npodcast\nLUT\nMaster\n";
}
+ (NSString *)dictionaryText { return [NSUserDefaults.standardUserDefaults stringForKey:kDictKey] ?: [self defaultDictionary]; }
+ (void)setDictionaryText:(NSString *)text { [NSUserDefaults.standardUserDefaults setObject:text forKey:kDictKey]; }
+ (NSArray<NSArray<NSString *> *> *)rules {
    NSMutableArray *r = [NSMutableArray array];
    for (NSString *line in [self.dictionaryText componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *l = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!l.length || [l hasPrefix:@"#"]) continue;
        NSRange a = [l rangeOfString:@"→"]; if (a.location == NSNotFound) a = [l rangeOfString:@"->"]; if (a.location == NSNotFound) a = [l rangeOfString:@"="];
        if (a.location == NSNotFound) { [r addObject:@[l]]; continue; }
        NSString *from = [[l substringToIndex:a.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *to = [[l substringFromIndex:NSMaxRange(a)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (from.length) [r addObject:@[from, to]];
    }
    return r;
}
+ (NSString *)applyDictionary:(NSString *)text {
    NSMutableString *t = [text mutableCopy];
    for (NSArray *rule in [self rules]) {
        if (rule.count < 2) continue;
        NSString *pat = [NSString stringWithFormat:@"(?<![\\p{L}\\p{N}])%@(?![\\p{L}\\p{N}])", [NSRegularExpression escapedPatternForString:rule[0]]];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:NSRegularExpressionCaseInsensitive error:nil];
        [re replaceMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:[NSRegularExpression escapedTemplateForString:rule[1]]];
    }
    return t;
}
+ (NSString *)vocabularyPrompt {
    NSMutableOrderedSet *w = [NSMutableOrderedSet orderedSetWithArray:@[@"Boig Caster", @"Boig Titler", BCTr(@"entrada"), @"previo", @"programa", @"overlay", @"MultiCorder", @"rótulo", @"cámara", @"LUT", @"bus A", @"Master"]];
    for (NSArray *rule in [self rules]) { NSString *x = rule.lastObject; if (x.length && x.length < 40) [w addObject:x]; }
    [w removeObjectsInArray:@[@"Boig Caster", @"Boig Titler", BCTr(@"entrada"), @"previo", @"programa", @"overlay", @"MultiCorder", @"rótulo", @"cámara", @"LUT", @"bus A", @"Master"]];
    NSArray *all = w.array; if (all.count > 40) all = [all subarrayWithRange:NSMakeRange(0, 40)];
    // Una frase normal, no una lista: con una lista Whisper tiende a escribir palabras sueltas separadas por comas.
    NSString *base = @"Organízame la mesa de Boig Caster: pon la cámara 1 en previo y córtala a programa, saca el rótulo del Boig Titler por el overlay, activa el MultiCorder y manda el audio al Master.";
    return all.count ? [base stringByAppendingFormat:@" También uso %@.", [all componentsJoinedByString:@" y "]] : base;
}

#pragma mark Whisper

- (BOOL)healthy:(int)port {
    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/health", port]];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:0.6];
    __block BOOL ok = NO; dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        ok = !e && [(NSHTTPURLResponse *)resp statusCode] == 200; dispatch_semaphore_signal(sem);
    }] resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)));
    return ok;
}
- (int)readyPort:(NSString **)error {
    @synchronized (self) {
        if (self.ownedServer.isRunning && [self healthy:_localPort]) return _localPort;
        if (!getenv("BC_AI_NO_SHARED") && [self healthy:kSharedPort]) return kSharedPort;
        NSString *model = BCAIModels.whisperPath, *bin = [BCAIModels binary:@"whisper-server"];
        if (!model || !bin) { *error = [self unavailableReason] ?: BCTr(@"Voz no disponible."); return 0; }
        if (!self.ownedServer.isRunning) {
        _localPort=[BCAIModels availablePort];
        if (!_localPort) { *error=BCTr(@"No se pudo reservar un puerto local para la IA."); return 0; }
            NSTask *t = [BCAIModels launchServer:bin arguments:@[@"-m", model, @"--host", @"127.0.0.1", @"--port", @(_localPort).stringValue, @"-t", @"4", @"-l", (BCUsesEnglish()?@"en":@"es")]];
            if (!t) { *error = BCTr(@"No se pudo arrancar whisper-server."); return 0; }
            self.ownedServer = t;
        }
        for (int i = 0; i < 60 && self.ownedServer.isRunning; i++) {   // hasta 30 s
            if ([self healthy:_localPort]) return _localPort;
            [NSThread sleepForTimeInterval:0.5];
        }
        *error = BCTr(@"El reconocimiento de voz no respondió a tiempo."); return 0;
    }
}
- (void)transcribeWAV:(NSData *)wav done:(void (^)(NSString *, NSString *))done {
    if ([BCAssistant productionIsLive]) { done(nil, [self unavailableReason]); return; }
    _transcribing = YES; _lastUse = CACurrentMediaTime(); [self changed];
    [self inference:wav done:^(NSString *t, NSString *e) {
        dispatch_async(dispatch_get_main_queue(), ^{ self->_transcribing = NO; self->_lastUse = CACurrentMediaTime(); [self changed]; done(t, e); });
    }];
}
// Envía el WAV a whisper-server. done se llama en cualquier hilo.
- (void)inference:(NSData *)wav done:(void (^)(NSString *, NSString *))callback {
    _requests++;
    void (^finish)(NSString *,NSString *)=^(NSString *text,NSString *err){
        dispatch_async(dispatch_get_main_queue(),^{self->_requests--;self->_lastUse=CACurrentMediaTime();});
        callback(text,err);
    };
    if ([BCAssistant productionIsLive]) { finish(nil, [self unavailableReason]); return; }
    _lastUse = CACurrentMediaTime();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil; int port = [self readyPort:&err];
        if (!port) { finish(nil, err); return; }
        NSString *boundary = [NSUUID UUID].UUIDString;
        NSMutableData *body = [NSMutableData data];
        void (^field)(NSString *, NSString *) = ^(NSString *k, NSString *v) {
            [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"%@\"\r\n\r\n%@\r\n", boundary, k, v] dataUsingEncoding:NSUTF8StringEncoding]];
        };
        field(@"response_format", @"json"); field(@"language", BCUsesEnglish()?@"en":@"es"); field(@"temperature", @"0");
        // Vocabulario de la mesa: ayuda a Whisper con nombres propios del programa.
        field(@"prompt", BCUsesEnglish()?@"Boig Caster Pro, Boig Titler, Boig Call, MultiCorder, Preview, Program, overlay, lower third, audio bus, LUT.":[BCVoice vocabularyPrompt]);
        [body appendData:[[NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voz.wav\"\r\nContent-Type: audio/wav\r\n\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        [body appendData:wav]; [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/inference", port]]];
        r.HTTPMethod = @"POST"; r.timeoutInterval = 60; r.HTTPBody = body;
        [r setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
        [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            NSString *text = [j isKindOfClass:NSDictionary.class] ? j[@"text"] : nil;
            if (![text isKindOfClass:NSString.class]) { finish(nil, BCTr(@"No se pudo transcribir la voz.")); return; }
            text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            // Whisper a veces «oye» frases típicas de subtítulos en el silencio.
            NSString *low = text.lowercaseString;
            if (!text.length || [low containsString:@"subtítulos"] || [low containsString:@"amara.org"] || [low isEqual:@"gracias."] || [low containsString:@"gracias por ver"] || [low containsString:@"suscríbete"]) { finish(nil, BCTr(@"No te he entendido. Prueba otra vez.")); return; }
            finish(text, nil);
        }] resume];
    });
}
- (void)shutdown { NSTask *task=self.ownedServer; self.ownedServer=nil; if(task.isRunning) [task terminate]; }
- (void)prepareIfPinned {
    if (BCAIModels.idleMinutes || _preparing || self.ownedServer.isRunning || _transcribing || _listening || _partialBusy || _requests ||
        [BCAssistant productionIsLive] || CACurrentMediaTime()<_nextWarm || !BCAIModels.whisperPath)return;
    _preparing=YES; _nextWarm=CACurrentMediaTime()+30;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSString *err=nil;
        if (![BCAssistant productionIsLive] && !BCAIModels.idleMinutes) (void)[self readyPort:&err];
        dispatch_async(dispatch_get_main_queue(),^{self->_preparing=NO;self->_lastUse=CACurrentMediaTime();});
    });
}
- (void)watchdog {
    [self prepareIfPinned];
    NSInteger delay=BCAIModels.idleMinutes;
    if (_listening && [BCAssistant productionIsLive]) [self cancel];
    if (!self.ownedServer.isRunning) return;
    if ([BCAssistant productionIsLive] || (delay && !_preparing && !_requests && !_partialBusy && !_transcribing && !_listening && CACurrentMediaTime() - _lastUse >= delay*60)) [self shutdown];
}
@end

#pragma mark Botón 🎙

@implementation BCVoiceButton
- (instancetype)initWithFrame:(NSRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    self.bezelStyle = NSBezelStyleRounded; self.title = @"";
    self.image = [NSImage imageWithSystemSymbolName:@"mic.fill" accessibilityDescription:BCTr(@"Hablar")];
    self.toolTip = BCTr(@"Hablar: pulsa y di lo que quieres; al callar un momento se para sola y el texto queda en la caja para revisarlo (también ⌥⌘V con el asistente abierto)");
    self.target = self; self.action = @selector(pressed:);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:BCVoiceChanged object:nil];
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)refresh {
    BCVoice *v = BCVoice.shared;
    self.contentTintColor = v.listening ? [NSColor colorWithRed:1 green:.25 blue:.25 alpha:.55 + .45 * MIN(1, v.level * 4)] : nil;
    self.image = [NSImage imageWithSystemSymbolName:v.listening ? @"stop.circle.fill" : v.transcribing ? @"ellipsis.circle" : @"mic.fill" accessibilityDescription:BCTr(@"Hablar")];
    self.enabled = !v.transcribing;
}
- (void)pressed:(id)sender {
    BCVoice *v = BCVoice.shared;
    if (v.listening) {
        if (self.onState) self.onState(BCTr(@"Transcribiendo…"));
        v.onPartial = nil;
        [v stopAndTranscribe:^(NSString *text, NSString *error) {
            if (self.onState) self.onState(nil);
            if (error) { if (self.onError) self.onError(error); return; }
            if (text.length && self.onText) self.onText(text);
        }];
        return;
    }
    __weak BCVoiceButton *ws = self;
    [v startListening:^(NSString *error) {
        if (error) { if (ws.onError) ws.onError(error); return; }
        if (ws.onState) ws.onState(BCTr(@"Escuchando… habla y calla un momento al terminar (o pulsa ■)"));
        v.onTimeLimit = ^{ [ws pressed:nil]; };
        v.onPartial = ^(NSString *t) { if (ws.onPartial) ws.onPartial(t); };
    }];
}
@end
