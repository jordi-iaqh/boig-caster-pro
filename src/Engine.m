#import "RecordingRescue.h"
#import "LoadPlan.h"
#import "Portrait.h"
#include <time.h>
#import "BCLanguage.h"
#import "Soundboard.h"
#import <CoreMediaIO/CMIOHardware.h>
#import "Whiteboard.h"
#import "WebKitSource.h"
#include <graphics/matrix4.h>
#import "RoundLayer.h"
#import "Compositions.h"
#import "Motion.h"
#import "Graphics.h"
#import "ReturnFeed.h"
#import <QuartzCore/QuartzCore.h>
#import "GuestInput.h"
#import "ClipRange.h"
#import "VirtualOutput.h"
// Engine.m — motor de la mesa sobre libobs (OBS 33).
//
// Arquitectura de lienzos (canvas) de libobs:
//  - Lienzo principal (main): asigna un canal de mezcla a cada entrada,
//    así su audio suena aunque no esté en programa (comportamiento vMix). Se renderiza a 64x36
//    para que su coste de vídeo sea despreciable.
//  - Lienzo PROGRAMA (privado, 1920x1080 29,97): canal 0 = transición, 1..4 = overlays,
//    5 = fundido a negro. Grabación y emisión toman el vídeo de aquí.
//  - ISO por entrada: lienzo de vídeo y salida PCM dedicada antes del fader.
#import "ISOAudio.h"
#import "WaveRecorder.h"
#import "RecordingJournal.h"
#import "Highlights.h"
#import "RecordingSequence.h"
#import "AudioMatrix.h"
#import "SoloMonitor.h"
#import "BusOutputs.h"
#import "PresetMedia.h"
void BCRegisterDJFX(void);   // DJFX.m: efectos de DJ por plato
#import "ControlSurface.h"
#import "Grade.h"
#import "AudioFX.h"
#import "VoiceClean.h"
#import "Shortcuts.h"
#import "Engine.h"
#import "DeckPlayer.h"
#import "Captions.h"
#import "NDI.h"
#import "Slides.h"
#import "TransitionRun.h"
#include <obs-audio-controls.h>
#include <util/base.h>
#include <util/platform.h>
#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>
#import <CoreAudio/CoreAudio.h>

static const uint32_t kW = 1920, kH = 1080;   // coordenadas lógicas (capas, posiciones, sets)
// Lienzo físico: 1920 × 1080, o 3840 × 2160 en realización 4K. kS pasa de lógicas a físicas.
static uint32_t pW = 1920, pH = 1080; static float kS = 1;
float BCCanvasScale(void) { return kS; }
// El recorte de una capa se guarda en píxeles de la fuente. Si la fuente cambia de tamaño (cámara de 1080p a 4K,
// o una cámara que tarda en abrir), se reescala para que encuadre lo mismo. Sin tamaño de referencia (sesiones
// anteriores) se deduce: el tamaño 16:9 habitual con el que el recorte deja el aspecto de la caja.
NSDictionary *BCRescaleLayerCrop(NSDictionary *s, double w, double h)
{
    double L=[s[@"left"] doubleValue], R=[s[@"right"] doubleValue], T=[s[@"top"] doubleValue], B=[s[@"bottom"] doubleValue];
    double rw=[s[@"cropRefW"] doubleValue], rh=[s[@"cropRefH"] doubleValue];
    if(L+R+T+B<=0) return s;
    BOOL inferred=NO;
    if(rw<=0 || rh<=0) {
        double a=[s[@"width"] doubleValue]/MAX(1e-6,[s[@"height"] doubleValue]);
        NSArray *candidates=@[@[@(w),@(h)],@[@1920,@1080],@[@1280,@720],@[@3840,@2160],@[@2560,@1440],@[@1440,@1080],@[@640,@480]];
        for(NSArray *c in candidates) {
            double cw=[c[0] doubleValue], ch=[c[1] doubleValue], vw=cw-L-R, vh=ch-T-B;
            if(vw>0 && vh>0 && fabs((vw/vh)/a-1)<0.012) { rw=cw; rh=ch; inferred=YES; break; }
        }
        if(rw<=0 || rh<=0) return s;   // recorte a mano de origen desconocido: se deja como está
    }
    NSMutableDictionary *m=[s mutableCopy];
    if(inferred && !s[@"autoFill"] && fabs(L-R)<=1) m[@"autoFill"]=@YES;   // era un «rellenar caja» de una versión anterior: lo sigue siendo
    if(fabs(rw-w)<0.5 && fabs(rh-h)<0.5) return m;
    double kx=w/rw, ky=h/rh;
    m[@"left"]=@((int)lround(L*kx)); m[@"right"]=@((int)lround(R*kx)); m[@"top"]=@((int)lround(T*ky)); m[@"bottom"]=@((int)lround(B*ky));
    m[@"cropRefW"]=@(w); m[@"cropRefH"]=@(h);
    return m;
}
NSRect BCLayerContentRect(NSDictionary *s, double sw, double sh)
{
    double bw=[s[@"width"] doubleValue], bh=[s[@"height"] doubleValue];
    double cw=sw-[s[@"left"] doubleValue]-[s[@"right"] doubleValue], ch=sh-[s[@"top"] doubleValue]-[s[@"bottom"] doubleValue];
    if(cw<=0 || ch<=0 || bw<=0 || bh<=0) return NSMakeRect(0,0,bw,bh);
    double k=MIN(bw/cw,bh/ch), dw=cw*k, dh=ch*k;
    return NSMakeRect((bw-dw)/2,(bh-dh)/2,dw,dh);
}
static uint32_t outputWidth = 1920, outputHeight = 1080, fpsNum = 30000, fpsDen = 1001;
enum { CH_TRANSITION = 0, CH_STINGER = 1, CH_OVL1 = 2, CH_CAPTIONS = 10, CH_FTB = 11 };   // subtítulos sobre los overlays; el fundido a negro lo tapa todo
static const int kOverlays = 8;

static FILE *gLogFile;
static volatile int32_t broadcastLogging;
// Reconnect is intentionally left to CoreAudio. Avoid a synchronous log
// write every two seconds for the same absent device.
static uint64_t lastMissingDeviceLog;
static uint64_t lastMissingDevice;
static BOOL shouldLogMissingDevice(uint64_t now) {
    __atomic_store_n(&lastMissingDevice,now,__ATOMIC_RELAXED);
    uint64_t prior=__atomic_load_n(&lastMissingDeviceLog,__ATOMIC_RELAXED);
    if (prior && now-prior<60000000000ULL) return NO;
    return __atomic_compare_exchange_n(&lastMissingDeviceLog,&prior,now,NO,__ATOMIC_RELAXED,__ATOMIC_RELAXED);
}
// Los módulos pueden registrar el destino o la clave incluso después de una desconexión.

void MRLog(NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    blog(LOG_INFO, "[mesa] %s", s.UTF8String);
}

static void log_handler(int lvl, const char *fmt, va_list args, void *p)
{
    (void)p;
    if (__atomic_load_n(&broadcastLogging, __ATOMIC_ACQUIRE) &&
        !strstr(fmt,"[coreaudio_get_device_name]")) return;
    char buf[8192];
    vsnprintf(buf, sizeof(buf), fmt, args);
    if (strstr(buf, "://")) return;
    if (!strcmp(buf,"[coreaudio_get_device_name] failed to get name: 560947818") &&
        !shouldLogMissingDevice(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))) return;
    if (__atomic_load_n(&broadcastLogging,__ATOMIC_ACQUIRE)) return;
    const char *tag = lvl <= LOG_ERROR ? "ERR" : lvl <= LOG_WARNING ? "WRN" : lvl <= LOG_INFO ? "INF" : "DBG";
    if (lvl > LOG_INFO)
        return;
    if (gLogFile) {
        fprintf(gLogFile, "%s %s\n", tag, buf);
        fflush(gLogFile);
    }
    fprintf(stderr, "%s %s\n", tag, buf);
}

static NSString *S(const char *c) { return c ? [NSString stringWithUTF8String:c] : @""; }

#pragma mark - MRInput

@interface MRInput ()
@property (nonatomic, readwrite) NSInteger number;
@property (nonatomic, readwrite) MRInputKind kind;
@property (nonatomic, readwrite) obs_scene_t *scene;
@property (nonatomic, readwrite) obs_source_t *sceneSource;
@property (nonatomic, readwrite) obs_source_t *source;
@property (nonatomic, readwrite) obs_volmeter_t *volmeter;
@property (nonatomic, readwrite) obs_sceneitem_t *primaryItem;
@property (nonatomic, weak, readwrite) MRInput *layerInput;
@property (nonatomic) obs_sceneitem_t *layerItem;
@property (nonatomic, readwrite) BOOL layerRight;
@property (nonatomic) uint32_t audioChannel; // canal del mezclador global
@property (nonatomic, copy) NSDictionary *settingsDict;
@property (nonatomic) obs_source_t *externalAudio;
@property (nonatomic,strong) BCSoloMonitor *cue;
@property (nonatomic,readwrite) BOOL soloActive;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *listFiles;
@property (nonatomic) NSMutableDictionary<NSString *,NSDictionary *> *layers;
@property (nonatomic) NSMutableDictionary<NSString *,NSValue *> *layerItems;
@property (nonatomic) NSMutableDictionary<NSString *,NSValue *> *layerBorders;   // marco de color bajo cada capa
@property (nonatomic) NSMutableDictionary<NSString *,NSString *> *layerBorderKeys; // geometría aplicada al marco
@property (nonatomic,readwrite) NSUInteger listIndex;
@property (nonatomic) BOOL repeatList;
@property (nonatomic, readwrite) int64_t markIn, markOut;
@property (nonatomic) NSUInteger rangeGeneration;
@end

@implementation MRInput
- (instancetype)init { if ((self = [super init])) { _headphonesVolume = 1; _buses = 1; } return self; }
- (BOOL)onBus:(NSUInteger)bus { return bus < 6 && (self.buses >> bus) & 1; }
- (void)setBus:(NSUInteger)bus on:(BOOL)on { if (bus < 6) self.buses = on ? (self.buses | (1u << bus)) : (self.buses & ~(1u << bus)); }
- (BOOL)busMaster { return [self onBus:0]; }
- (void)setBusMaster:(BOOL)on { [self setBus:0 on:on]; }
- (BOOL)busA { return [self onBus:1]; }
- (void)setBusA:(BOOL)on { [self setBus:1 on:on]; }
- (BOOL)busB { return [self onBus:2]; }
- (void)setBusB:(BOOL)on { [self setBus:2 on:on]; }
- (BOOL)pauseAfterTransition {
    return self.kind == MRInputKindVideoFile && [(self.pauseOverride ?: MREngine.generalSettings[@"pauseAfterTransition"]) boolValue];
}
- (NSDictionary *)layerAtSlot:(NSInteger)slot
{
    return self.layers[[@(slot) stringValue]] ?: @{@"input":@0,@"x":@0,@"y":@0,@"width":@(kW),@"height":@(kH),@"rotation":@0,@"visible":@YES};
}
- (NSString *)categoryName {
    if(self.groupName.length) return self.groupName;
    if(self.kind==MRInputKindBrowser && ([self.settingsDict[@"mesaVideoCall"] boolValue] || MRIsGuestHost([NSURL URLWithString:self.settingsDict[@"url"] ?: @""].host))) return @"Invitados";
    return @[@"Cámaras",@"Medios",@"Medios",@"Otros",@"Cámaras",@"Otros",@"Audio",@"Títulos",@"Cámaras",@"Otros"][self.kind];
}
- (obs_source_t *)audioSource { return self.externalAudio ?: self.source; }
- (NSDictionary *)position
{
    struct obs_transform_info t; struct obs_sceneitem_crop crop;
    obs_sceneitem_get_info2(self.primaryItem,&t); obs_sceneitem_get_crop(self.primaryItem,&crop);
    return @{@"x":@(t.pos.x/kS),@"y":@(t.pos.y/kS),@"rotation":@(t.rot),@"scaleX":@(t.scale.x/kS),
             @"scaleY":@(t.scale.y/kS),@"width":@(t.bounds.x/kS),@"height":@(t.bounds.y/kS),@"aspect":@(t.bounds_type),
             @"left":@(crop.left),@"top":@(crop.top),@"right":@(crop.right),@"bottom":@(crop.bottom),
             @"alignment":@(t.alignment),@"boundsAlignment":@(t.bounds_alignment)};
}
- (void)applyPosition:(NSDictionary *)settings
{
    struct obs_transform_info t; obs_sceneitem_get_info2(self.primaryItem,&t);
    t.pos.x=[settings[@"x"] floatValue]*kS; t.pos.y=[settings[@"y"] floatValue]*kS;
    t.rot=[settings[@"rotation"] floatValue]; t.scale.x=[settings[@"scaleX"] floatValue]*kS; t.scale.y=[settings[@"scaleY"] floatValue]*kS;
    t.bounds.x=[settings[@"width"] floatValue]*kS; t.bounds.y=[settings[@"height"] floatValue]*kS; t.bounds_type=[settings[@"aspect"] intValue];
    if(settings[@"alignment"]) t.alignment=[settings[@"alignment"] unsignedIntValue];
    if(settings[@"boundsAlignment"]) t.bounds_alignment=[settings[@"boundsAlignment"] unsignedIntValue];
    struct obs_sceneitem_crop c={.left=[settings[@"left"] intValue],.top=[settings[@"top"] intValue],
                                 .right=[settings[@"right"] intValue],.bottom=[settings[@"bottom"] intValue]};
    obs_sceneitem_defer_update_begin(self.primaryItem);
    obs_sceneitem_set_info2(self.primaryItem,&t); obs_sceneitem_set_crop(self.primaryItem,&c);
    obs_sceneitem_defer_update_end(self.primaryItem);
}
- (NSSize)sourceSize { return NSMakeSize(obs_source_get_width(self.source),obs_source_get_height(self.source)); }
- (NSDictionary *)visualPosition
{
    struct obs_transform_info t; struct obs_sceneitem_crop c; struct matrix4 m;
    obs_sceneitem_get_info2(self.primaryItem,&t); obs_sceneitem_get_crop(self.primaryItem,&c);
    if(t.scale.x<0 || t.scale.y<0) return nil;
    obs_sceneitem_force_update_transform(self.primaryItem); obs_sceneitem_get_draw_transform(self.primaryItem,&m);
    double sw=obs_source_get_width(self.source)-c.left-c.right, sh=obs_source_get_height(self.source)-c.top-c.bottom;
    if(sw<=0 || sh<=0) return nil;
    return @{@"x":@(m.t.x/kS),@"y":@(m.t.y/kS),@"width":@(hypot(m.x.x,m.x.y)*sw/kS),@"height":@(hypot(m.y.x,m.y.y)*sh/kS),
             @"rotation":@(atan2(m.x.y,m.x.x)*180/M_PI),@"left":@(c.left),@"top":@(c.top),@"right":@(c.right),@"bottom":@(c.bottom)};
}
- (void)applyVisualPosition:(NSDictionary *)s
{
    // Igual que una capa: la imagen se encaja centrada en la caja, que gira sobre su esquina superior izquierda.
    struct obs_transform_info t={0}; t.alignment=OBS_ALIGN_LEFT|OBS_ALIGN_TOP; t.scale.x=t.scale.y=1; t.bounds_type=OBS_BOUNDS_SCALE_INNER;
    t.bounds.x=[s[@"width"] floatValue]*kS; t.bounds.y=[s[@"height"] floatValue]*kS;
    t.pos.x=[s[@"x"] floatValue]*kS; t.pos.y=[s[@"y"] floatValue]*kS; t.rot=[s[@"rotation"] floatValue];
    struct obs_sceneitem_crop c={.left=[s[@"left"] intValue],.top=[s[@"top"] intValue],.right=[s[@"right"] intValue],.bottom=[s[@"bottom"] intValue]};
    obs_sceneitem_defer_update_begin(self.primaryItem);
    obs_sceneitem_set_info2(self.primaryItem,&t); obs_sceneitem_set_crop(self.primaryItem,&c);
    obs_sceneitem_defer_update_end(self.primaryItem);
}
- (NSDictionary *)settingsSnapshot { return self.settingsDict ?: @{}; }
@end

static void volmeter_cb(void *param, const float magnitude[MAX_AUDIO_CHANNELS], const float peak[MAX_AUDIO_CHANNELS],
                        const float input_peak[MAX_AUDIO_CHANNELS])
{
    (void)magnitude;
    MRInput *inp = (__bridge MRInput *)param;
    inp.peakL = peak[0];
    inp.peakR = peak[1];
    inp.inputPeakL = input_peak[0];
    inp.inputPeakR = input_peak[1];
    inp.peakTime = NSProcessInfo.processInfo.systemUptime;
}

#pragma mark - MREngine

@interface MREngine ()
@property (nonatomic, readwrite) BOOL started;
@property (nonatomic, readwrite) NSMutableArray<MRInput *> *inputs;
@property (nonatomic, readwrite) NSString *supportDir;
@property (atomic) BOOL programFailed, isoFailed;
@property (nonatomic, readwrite) BOOL recording, multicorderActive, ftbActive;
@property (nonatomic, readwrite, nullable) NSString *lastRecordingPath;
@property (nonatomic, readwrite) NSMutableSet<NSNumber *> *multicorderInputs;
- (BOOL)prepareRecording:(NSString **)err;
- (BOOL)startPreparedRecording:(NSString **)err;
- (void)finishRun;
- (void)refreshFollow;
- (void)setBusPeak:(size_t)bus left:(float)l right:(float)r;
@end

static void master_audio_cb(void *param, size_t mix_idx, struct audio_data *data)
{

    MREngine *e = (__bridge MREngine *)param;
    float pk[2] = {0, 0};
    for (int ch = 0; ch < 2; ch++) {
        const float *f = (const float *)data->data[ch];
        if (!f) continue;
        for (uint32_t i = 0; i < data->frames; i++) {
            float a = fabsf(f[i]);
            if (a > pk[ch]) pk[ch] = a;
        }
    }
    [e setBusPeak:mix_idx left:pk[0]>0?20*log10f(pk[0]):-96 right:pk[1]>0?20*log10f(pk[1]):-96];
}

// obs-browser (CEF) en macOS reparte su trabajo con el bucle de eventos de Qt.
// Creamos un QCoreApplication mínimo (Qt va incluido): en macOS su despachador
// usa el mismo CFRunLoop que Cocoa, así que convive con la interfaz nativa.
static void ensure_qt_core_application(void)
{
    static void *app = NULL;
    if (app) return;
    NSString *qt = [[[NSBundle mainBundle] privateFrameworksPath] stringByAppendingPathComponent:@"QtCore.framework/Versions/A/QtCore"];
    void *h = dlopen(qt.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    if (!h) { MRLog(@"Qt no disponible: %s", dlerror()); return; }
    typedef void (*ctor_t)(void *, int *, char **, int);
    typedef const char *(*ver_t)(void);
    ctor_t ctor = (ctor_t)dlsym(h, "_ZN16QCoreApplicationC1ERiPPci");
    ver_t ver = (ver_t)dlsym(h, "qVersion");
    if (!ctor || !ver) { MRLog(@"Qt: símbolos no encontrados"); return; }
    int maj = 0, min = 0, pat = 0;
    sscanf(ver(), "%d.%d.%d", &maj, &min, &pat);
    // Despachador de Qt sobre CFRunLoop (el mismo bucle que usa Cocoa)
    setenv("QT_EVENT_DISPATCHER_CORE_FOUNDATION", "1", 1);
    static int argc = 1;
    static char *argv[] = {"MesaRealizacion", NULL};
    app = calloc(1, 512);
    // Mejor QApplication en modo «offscreen»: el navegador muestra tooltips con QToolTip
    // al pasar el ratón por un enlace, y sin QApplication Qt aborta y cierra la app.
    // Offscreen no abre ventanas ni toca Cocoa; su despachador también es CFRunLoop.
    NSString *qw = [[[NSBundle mainBundle] privateFrameworksPath] stringByAppendingPathComponent:@"QtWidgets.framework/Versions/A/QtWidgets"];
    void *hw = dlopen(qw.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
    ctor_t wctor = hw ? (ctor_t)dlsym(hw, "_ZN12QApplicationC1ERiPPci") : NULL;
    NSString *plugins = [[NSBundle mainBundle] builtInPlugInsPath];
    BOOL offscreen = wctor && dlsym(h, "_ZN30QEventDispatcherCoreFoundationC1EP7QObject") && [NSFileManager.defaultManager fileExistsAtPath:[plugins stringByAppendingPathComponent:@"platforms/libqoffscreen.dylib"]];
    if (offscreen) {
        setenv("QT_QPA_PLATFORM", "offscreen", 1);
        setenv("QT_QPA_PLATFORM_PLUGIN_PATH", [plugins stringByAppendingPathComponent:@"platforms"].fileSystemRepresentation, 1);
        // El plugin offscreen trae un despachador Unix que no gira con Cocoa: ponemos el de CoreFoundation.
        typedef void (*dctor_t)(void *, void *); typedef void (*setd_t)(void *);
        dctor_t dctor = (dctor_t)dlsym(h, "_ZN30QEventDispatcherCoreFoundationC1EP7QObject");
        setd_t setd = (setd_t)dlsym(h, "_ZN16QCoreApplication18setEventDispatcherEP24QAbstractEventDispatcher");
        if (dctor && setd) { void *disp = calloc(1, 1024); dctor(disp, NULL); setd(disp); }
        wctor(app, &argc, argv, (maj << 16) | (min << 8) | pat);
        MRLog(@"Qt %s: QApplication (offscreen) creada para el navegador", ver());
    } else {
        ctor(app, &argc, argv, (maj << 16) | (min << 8) | pat);
        MRLog(@"Qt %s: QCoreApplication creada para el navegador", ver());
    }
}

@implementation MREngine {
    BOOL _multiOwnsProgram;

    MRInput *_tbarTarget, *_tbarFrom;
    obs_canvas_t *_program;
    obs_source_t *_transition;          // fade, en canal 0
    NSMutableDictionary<NSString *, NSValue *> *_transitions;
    NSMutableDictionary *_slotOptions;
    MRTransitionRun *_run;
    NSUInteger _takeGeneration;
    NSMutableSet<MRInput *> *_pendingPauses;
    BOOL _pauseCheckScheduled;
    obs_source_t *_stingerOverlay;
    obs_source_t *_ovlTrans[kOverlays];
    __weak MRInput *_ovlInput[kOverlays], *_staged[kOverlays];
    obs_source_t *_ftbTrans, *_black, *_captions;
    BCRecordingJournal *_recJournal, *_multiJournal;
    obs_encoder_group_t *_syncGroup;
    BCEncoderWatch *_encodingWatch;
    double _nextEncodingSample;
    NSUInteger _recordingGeneration;
    obs_output_t *_recOut;
    obs_encoder_t *_recV, *_recA;
    uint32_t _recSkippedStart;
    BOOL _multiPreparing;
    NSString *_multiStamp;
    NSMutableArray<MRISOAudio *> *_isoAudio;
    NSMutableArray<BCWaveRecorder *> *_waves;
    NSMutableArray<NSValue *> *_isoCanvases, *_isoOutputs, *_isoEncoders;
    id _recordActivity, _multiActivity;
    _Atomic(float) _auxPeaks[5][2];
    uint32_t _mutedBuses, _hpBuses, _soloBuses;          // bits: 0 = Master, 1–5 = A–E
    NSMutableDictionary<NSNumber *, BCBusMonitor *> *_busCues;
}

+ (instancetype)shared
{
    static MREngine *e;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MREngine new]; });
    return e;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _inputs = [NSMutableArray array];
        _streams = @[[[MRStreamOutput alloc] initWithNumber:1], [[MRStreamOutput alloc] initWithNumber:2], [[MRStreamOutput alloc] initWithNumber:3]];
        _multicorderInputs = [NSMutableSet set];
        _transitions = [NSMutableDictionary dictionary];
        _isoAudio = [NSMutableArray array]; _waves=[NSMutableArray array];
        _isoCanvases = [NSMutableArray array];
        _isoOutputs = [NSMutableArray array];
        _isoEncoders = [NSMutableArray array];
        _slotOptions = [NSMutableDictionary dictionary];
        _pendingPauses = [NSMutableSet set];
        _transitionMs = 500;
        NSString *as = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0];
        _supportDir = [as stringByAppendingPathComponent:@"MesaRealizacion"];
    }
    return self;
}

+ (NSArray *)fileFormats { return @[@"ProRes 422 LT", @"ProRes 422", @"ProRes 422 HQ", @"ProRes 422 Proxy", @"H.264 / MP4", @"HEVC / MP4"]; }
+ (NSArray *)isoFormats { return [self.fileFormats arrayByAddingObject:@"WAV · solo audio"]; }
static NSDictionary *cachedGeneral;
+ (NSDictionary *)defaultGeneralSettings {
    NSMutableDictionary *notes=[NSMutableDictionary dictionary];
    [BCControlSurface.actions enumerateObjectsUsingBlock:^(NSString *action,NSUInteger n,BOOL *stop){ notes[action]=@(36+n); }];
    return @{@"pauseAfterTransition":@YES,@"shortcuts":BCDefaultKeys(),@"scaling":@"Bicúbico",@"videoRange":@"Limitado",@"webEnabled":@NO,@"webInterface":@"lo0",@"webPort":@8088,@"webRecording":@NO,@"midiEnabled":@NO,@"midiDevice":@0,@"midiChannel":@1,@"midiNotes":notes,@"height":@1080,@"fps":@"29,97",@"decoder":@YES,@"uiHz":@15,@"autosave":@15,@"audioBuffer":@0,@"audioTiming":@"Fijo",
             @"overlayCount":@8,@"followOverlays":@NO,@"pgmFormat":@"ProRes 422",@"external":@"Programa",@"waveMaster":@NO,@"waveA":@NO,@"waveB":@NO,@"waveC":@NO,@"waveD":@NO,@"waveE":@NO,@"defaultBuses":@1,@"defaultHeadphones":@YES,@"headphonesVolume":@1,@"busOutputs":@{},@"tileSize":@196,@"monitorSize":@52,@"previewColor":@(0xff00f0f6u),@"programColor":@(0xff5aaa2eu),@"diskAlert":@5,@"renderAlert":@YES};
}
+ (NSDictionary *)generalSettings {
    if(!cachedGeneral) {
        NSMutableDictionary *s=[self.defaultGeneralSettings mutableCopy]; [s addEntriesFromDictionary:MRReadOutputSettings(@"studio.options") ?: @{}];
        s[@"shortcuts"]=BCMigrateKeys(s[@"shortcuts"]);
        // El naranja de Previo de versiones anteriores pasa al amarillo IAQH #F6F000.
        if([s[@"previewColor"] unsignedIntValue]==0xff1e96f0u) s[@"previewColor"]=@(0xff00f0f6u);
        cachedGeneral=s.copy;
    }
    return cachedGeneral;
}
+ (BOOL)saveGeneralSettings:(NSDictionary *)settings {
    if(!MRWriteOutputSettings(@"studio.options",settings)) return NO;
    cachedGeneral=nil; return YES;
}

- (NSDictionary *)recordSettings
{
    NSMutableDictionary *options=[@{@"format":@"MOV", @"quality":@"Estándar", @"folder":@"", @"segmentMinutes":@0, @"audioBus":@"Master", @"resolution":@1080,@"fileKbps":@0,@"avcProfile":@"auto"} mutableCopy];
    [options addEntriesFromDictionary:MRReadOutputSettings(@"record.options") ?: @{}];
    return options;
}
- (BOOL)saveRecordSettings:(NSDictionary *)settings
{
    if (self.recording || self.multicorderActive) return NO;
    NSNumber *minutes=settings[@"segmentMinutes"] ?: self.recordSettings[@"segmentMinutes"];
    if (![BCBlockMinutes() containsObject:minutes]) return NO;
    NSMutableDictionary *options=[[settings dictionaryWithValuesForKeys:@[@"folder",@"format",@"quality"]] mutableCopy];
    options[@"segmentMinutes"]=minutes;
    options[@"fileKbps"]=settings[@"fileKbps"] ?: self.recordSettings[@"fileKbps"] ?: @0;
    options[@"avcProfile"]=settings[@"avcProfile"] ?: self.recordSettings[@"avcProfile"] ?: @"auto";
    if(![BCRates() containsObject:options[@"fileKbps"]] || ![BCProfiles() containsObject:options[@"avcProfile"]]) return NO;
    NSString *bus=settings[@"audioBus"] ?: self.recordSettings[@"audioBus"];
    options[@"audioBus"]=[BCBusOutputs.busNames containsObject:bus ?: @""]?bus:@"Master";
    options[@"resolution"]=@([settings[@"resolution"] ?: self.recordSettings[@"resolution"] intValue]==2160?2160:1080);
    return MRWriteOutputSettings(@"record.options",options);
}
- (NSString *)recordDir
{
    NSString *custom = self.recordSettings[@"folder"];
    if (custom.length) return custom;
    NSString *m = [NSSearchPathForDirectoriesInDomains(NSMoviesDirectory, NSUserDomainMask, YES)[0]
        stringByAppendingPathComponent:@"Boig Caster Pro"];
    [[NSFileManager defaultManager] createDirectoryAtPath:m withIntermediateDirectories:YES attributes:nil error:nil];
    return m;
}

static struct obs_video_info make_ovi(uint32_t w, uint32_t h)
{
    struct obs_video_info ovi = {0};
    // Render: Metal por defecto (mucho más rápido con varias vistas); MR_GPU=opengl o ajuste "gpu"="opengl" para volver a OpenGL
    NSString *gpu = NSProcessInfo.processInfo.environment[@"MR_GPU"] ?: [[NSUserDefaults standardUserDefaults] stringForKey:@"gpu"];
    NSString *mod = [gpu isEqualToString:@"opengl"] ? @"libobs-opengl.dylib" : @"libobs-metal.dylib";
    NSString *gl = [[[NSBundle mainBundle] privateFrameworksPath] stringByAppendingPathComponent:mod];
    MRLog(@"Módulo gráfico: %@", mod);
    MRLog(@"Permiso grabación de pantalla: %@ · pid %d · padre %d", CGPreflightScreenCaptureAccess() ? @"SÍ" : @"NO", getpid(), getppid());
    // libobs retains the pointer in the video info. Keep one immutable path per backend.
    static const char *metalPath, *glPath;
    const char **path=[gpu isEqualToString:@"opengl"] ? &glPath : &metalPath;
    if(!*path) *path=strdup(gl.fileSystemRepresentation);
    ovi.graphics_module=*path;
    ovi.fps_num = fpsNum;
    ovi.fps_den = fpsDen;
    ovi.base_width = w;
    ovi.base_height = h;
    ovi.output_width = w == pW ? outputWidth : w;
    ovi.output_height = h == pH ? outputHeight : h;
    ovi.output_format = VIDEO_FORMAT_NV12;
    ovi.gpu_conversion = true;
    ovi.colorspace = VIDEO_CS_709;
    NSDictionary *options=MREngine.generalSettings;
    ovi.range=[options[@"videoRange"] isEqual:@"Completo"]?VIDEO_RANGE_FULL:VIDEO_RANGE_PARTIAL;
    NSDictionary *filters=@{@"Bilineal":@(OBS_SCALE_BILINEAR),@"Bicúbico":@(OBS_SCALE_BICUBIC),@"Lanczos":@(OBS_SCALE_LANCZOS),@"Área":@(OBS_SCALE_AREA)};
    ovi.scale_type=[(filters[options[@"scaling"]] ?: @(OBS_SCALE_BICUBIC)) intValue];
    return ovi;
}

- (BOOL)startWithError:(NSString **)err
{
    if (self.started)
        return YES;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *logs = [self.supportDir stringByAppendingPathComponent:@"logs"];
    [fm createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyy-MM-dd_HH-mm-ss";
    NSString *logPath = [logs stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.log", [df stringFromDate:[NSDate date]]]];
    gLogFile = fopen(logPath.UTF8String, "w");
    base_set_log_handler(log_handler, NULL);

    // Configuración de módulos SOLO en nuestra carpeta (aislado de cualquier OBS instalado).
    NSString *modCfg = [self.supportDir stringByAppendingPathComponent:@"plugin_config"];
    [fm createDirectoryAtPath:modCfg withIntermediateDirectories:YES attributes:nil error:nil];
    ensure_qt_core_application();
    {   // iPhone/iPad conectados por cable aparecen como cámaras (igual que en QuickTime).
        CMIOObjectPropertyAddress prop = { kCMIOHardwarePropertyAllowScreenCaptureDevices, kCMIOObjectPropertyScopeGlobal, kCMIOObjectPropertyElementMain };
        UInt32 allow = 1; CMIOObjectSetPropertyData(kCMIOObjectSystemObject, &prop, 0, NULL, sizeof(allow), &allow);
    }
    {   // El iPad/iPhone por cable tarda unos segundos en aparecer: si una cámara se creó antes (al abrir la app o
        // al enchufarlo después), se vuelve a conectar en cuanto llega. El módulo de captura no lo hace solo cuando
        // falló al iniciar con ese dispositivo.
        __weak typeof(self) ws = self;
        void (^retry)(NSString *) = ^(NSString *uid) { [ws reattachCamerasForDevice:uid]; };
        [NSNotificationCenter.defaultCenter addObserverForName:AVCaptureDeviceWasConnectedNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            AVCaptureDevice *d = n.object; NSString *uid = [d isKindOfClass:AVCaptureDevice.class] ? d.uniqueID : nil;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ retry(uid); });
        }];
        for (int i = 0; i < 3; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((double[]){3, 8, 15}[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ retry(nil); });
    }
    // Solo para diagnóstico: BC_CEF_DEBUG_PORT abre la depuración remota del navegador interno en 127.0.0.1.
    const char *debugPort = getenv("BC_CEF_DEBUG_PORT");
    if (debugPort && atoi(debugPort) > 1024) {
        static char arg0[] = "MesaRealizacion", arg1[64], arg2[] = "--remote-allow-origins=http://127.0.0.1";
        snprintf(arg1, sizeof arg1, "--remote-debugging-port=%d", atoi(debugPort));
        static char *argv[] = {arg0, arg1, arg2, NULL};
        obs_set_cmdline_args(3, (const char *const *)argv);
    }
    if (!obs_startup(BCUsesEnglish() ? "en-US" : "es-ES", modCfg.UTF8String, NULL)) {
        if (err) *err = @"obs_startup falló";
        return NO;
    }
    MRLog(@"libobs %s · soporte en %@", obs_get_version_string(), self.supportDir);

    // Lienzo principal: mezcla de audio, vídeo diminuto.
    NSDictionary *profile=MREngine.generalSettings;
    int wanted=[profile[@"height"] intValue];
    outputHeight=wanted==720 ? 720 : wanted==2160 ? 2160 : 1080;
    outputWidth=outputHeight==720 ? 1280 : outputHeight==2160 ? 3840 : 1920;
    if(outputHeight==2160){ pW=3840; pH=2160; kS=2; MRLog(@"Realización en 4K UHD: lienzo de programa 3840 × 2160"); }
    NSDictionary *rates=@{@"23,98":@[@24000,@1001],@"24":@[@24,@1],@"25":@[@25,@1],@"29,97":@[@30000,@1001],
                          @"30":@[@30,@1],@"50":@[@50,@1],@"59,94":@[@60000,@1001],@"60":@[@60,@1]};
    NSArray *rate=rates[profile[@"fps"]] ?: rates[@"29,97"];
    fpsNum=[rate[0] unsignedIntValue]; fpsDen=[rate[1] unsignedIntValue];
    struct obs_video_info mainOvi = make_ovi(64, 36);
    int r = obs_reset_video(&mainOvi);
    if (r != OBS_VIDEO_SUCCESS) {
        if (err) *err = [NSString stringWithFormat:@"obs_reset_video falló (%d)", r];
        return NO;
    }
    struct obs_audio_info2 ai = {0};
    ai.fixed_buffering=[profile[@"audioTiming"] isEqual:@"Fijo"];
    ai.max_buffering_ms=[profile[@"audioBuffer"] unsignedIntValue];
    if(ai.fixed_buffering && !ai.max_buffering_ms) ai.max_buffering_ms=100;
    ai.samples_per_sec = 48000;
    ai.speakers = SPEAKERS_STEREO;
    if (!obs_reset_audio2(&ai)) {
        if (err) *err = @"obs_reset_audio falló";
        return NO;
    }

    // Solo módulos del propio bundle (Contents/PlugIns). No se cargan plugins de terceros.
    if (!obs_load_core_modules())
        MRLog(@"AVISO: algún módulo base no cargó (ver log)");
    obs_log_loaded_modules();
    obs_post_load_modules();
    BCRegisterGuestInput(); BCRegisterVirtualOutput(); BCRegisterGrade(); BCRegisterAudioFX(); BCRegisterVoiceClean(); BCRegisterDJFX(); BCRegisterDeckPlayer(); BCRegisterGraphics(); BCRegisterTextHD(); BCRegisterCaptions(); BCRegisterNDI();
    extern struct obs_source_info bc_clip_info;
    obs_register_source(&bc_clip_info);
    BCRegisterChannelMatrix(); BCRegisterSoloMonitor(); BCRegisterFileWriters(); BCRegisterRoundLayer(); BCRegisterWhiteboard(); BCRegisterWebKit(); BCRegisterMotion();
    if ([profile[@"monitorDevice"] length]) obs_set_audio_monitoring_device([profile[@"monitorName"] UTF8String], [profile[@"monitorDevice"] UTF8String]);

    // Lienzo de programa
    struct obs_video_info po = make_ovi(pW, pH);
    _program = obs_canvas_create_private("Programa", &po, ACTIVATE | SCENE_REF);
    if (!_program) {
        if (err) *err = BCTr(@"No se pudo crear el lienzo de programa");
        return NO;
    }
    BCProgramFeed.shared.video = obs_canvas_get_video(_program);

    _transition = obs_source_create_private("fade_transition", "Fade", NULL);
    obs_transition_set_size(_transition, pW, pH);
    _transitions[@"fade_transition"] = [NSValue valueWithPointer:_transition];
    for (NSString *tid in @[@"swipe_transition", @"slide_transition", @"wipe_transition"]) {
        obs_source_t *fx = obs_source_create_private(tid.UTF8String, tid.UTF8String, NULL);
        if (!fx) continue;
        obs_transition_set_size(fx, pW, pH);
        _transitions[tid] = [NSValue valueWithPointer:fx];
    }
    obs_transition_set_alignment(_transition, OBS_ALIGN_CENTER);
    _stingerOverlay = obs_source_create_private("cut_transition", "Animación Stinger", NULL);
    obs_transition_set_size(_stingerOverlay, pW, pH);
    obs_transition_set_scale_type(_stingerOverlay, OBS_TRANSITION_SCALE_ASPECT);
    obs_transition_set_alignment(_stingerOverlay, OBS_ALIGN_CENTER);
    obs_canvas_set_channel(_program, CH_STINGER, _stingerOverlay);
    obs_canvas_set_channel(_program, CH_TRANSITION, _transition);

    for (int i = 0; i < kOverlays; i++) {
        _ovlTrans[i] = obs_source_create_private("fade_transition", "Overlay", NULL);
        obs_transition_set_size(_ovlTrans[i], pW, pH);
        obs_canvas_set_channel(_program, CH_OVL1 + i, _ovlTrans[i]);
    }

    obs_data_t *bs = obs_data_create();
    obs_data_set_int(bs, "color", 0xFF000000);
    obs_data_set_int(bs, "width", pW);
    obs_data_set_int(bs, "height", pH);
    _black = obs_source_create_private("color_source_v3", "Negro", bs);
    obs_data_release(bs);
    _ftbTrans = obs_source_create_private("fade_transition", "FTB", NULL);
    obs_transition_set_size(_ftbTrans, pW, pH);
    obs_canvas_set_channel(_program, CH_FTB, _ftbTrans);
    _captions = obs_source_create_private("bc_captions", "Subtítulos en directo", NULL);
    obs_canvas_set_channel(_program, CH_CAPTIONS, _captions);

    // Medidor del master (pista 1)
    self.masterPeakL = self.masterPeakR = -96;
    for(size_t i=0;i<BCBusCount;i++){[self setBusPeak:i left:-96 right:-96]; obs_add_raw_audio_callback(i,NULL,master_audio_cb,(__bridge void *)self);}
    _headphonesVolume = [MREngine.generalSettings[@"headphonesVolume"] floatValue];
    [self applyAudioOutputs];
    self.started = YES;
    [self logEncoders];
    return YES;
}

- (void)logEncoders
{
    const char *id;
    for (size_t i = 0; obs_enum_encoder_types(i, &id); i++)
        MRLog(@"encoder: %s (%s) codec=%s", id, obs_encoder_get_display_name(id), obs_get_encoder_codec(id));
}

- (void)shutdown
{
    if (!self.started)
        return;
    [BCSoundboard.shared engineWillShutdown];
    [BCReturnMixer.shared stop]; [BCProgramFeed.shared stop];
    [self finishRun];
    [self stopMultiCorder];
    [self stopRecording];
    [BCRecordingJournal waitForReports];
    for (MRStreamOutput *stream in self.streams) [stream close];
    [BCBusOutputs.shared stopAll];
    for(size_t i=0;i<BCBusCount;i++) obs_remove_raw_audio_callback(i,master_audio_cb,(__bridge void *)self);
    for (MRInput *i in [self.inputs copy])
        [self removeInput:i];
    obs_canvas_set_channel(_program, CH_TRANSITION, NULL);
    for (int i = 0; i < kOverlays; i++) {
        obs_canvas_set_channel(_program, CH_OVL1 + i, NULL);
        obs_source_release(_ovlTrans[i]);
    }
    obs_canvas_set_channel(_program, CH_FTB, NULL);
    obs_source_release(_ftbTrans);
    obs_canvas_set_channel(_program, CH_CAPTIONS, NULL); obs_source_release(_captions); _captions = NULL;
    obs_source_release(_black);
    obs_canvas_set_channel(_program, CH_STINGER, NULL);
    obs_source_release(_stingerOverlay);
    for (NSValue *v in _transitions.allValues) obs_source_release(v.pointerValue);
    [_transitions removeAllObjects];
    _transition = NULL;
    obs_canvas_remove(_program);
    obs_canvas_release(_program);
    _program = NULL;
    obs_wait_for_destroy_queue();
    obs_shutdown();
    self.started = NO;
    if (gLogFile)
        fclose(gLogFile);
    gLogFile = NULL;
}

#pragma mark Inputs

static obs_data_t *dict_to_data(NSDictionary *d)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject:d ?: @{} options:0 error:nil];
    NSString *text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    return text ? obs_data_create_from_json(text.UTF8String) : obs_data_create();
}

static const char *source_id_for(MRInputKind k)
{
    switch (k) {
    case MRInputKindCamera: return "macos-avcapture";
    case MRInputKindVideoFile: return "bc_local_clip";
    case MRInputKindVirtualSet: return "scene";
    case MRInputKindSRT: return "ffmpeg_source";
    case MRInputKindImage: return "image_source";
    case MRInputKindColour: return "color_source_v3";
    case MRInputKindScreen: return "screen_capture";
    case MRInputKindBrowser: return "browser_source";
    case MRInputKindAudio: return "coreaudio_input_capture";
    case MRInputKindTitle: return kS > 1 ? "bc_text_hd" : "text_ft2_source_v2";   // en 4K, texto rasterizado a resolución real
    }
    return "color_source_v3";
}

// Keep VDO's receiving Web Audio graph active so that CEF never switches
// a silent auxiliary output and retimes its shared loopback during a take.
NSString *MRNinjaStreamID(NSString *value) {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByString:@","]) {
        BOOL screen = [part hasSuffix:@":s"]; // pantalla compartida de un invitado en sala (ID:s)
        NSString *base = screen ? [part substringToIndex:part.length - 2] : part;
        NSString *clean = [base stringByReplacingOccurrencesOfString:@"[^A-Za-z0-9_]+" withString:@"_" options:NSRegularExpressionSearch range:NSMakeRange(0, base.length)];
        if (screen && clean.length) clean = [clean stringByAppendingString:@":s"];
        if (clean.length) [ids addObject:clean];
    }
    return [ids componentsJoinedByString:@","];
}
NSString *const MRGuestHost = @"invitados.iahoraquehago.com";
BOOL MRIsGuestHost(NSString *host) {
    host = host.lowercaseString;
    return [host isEqualToString:MRGuestHost] || [host isEqualToString:@"vdo.ninja"] || [host hasSuffix:@".vdo.ninja"];
}
NSURL *MRGuestURL(NSArray<NSURLQueryItem *> *items) {
    NSURLComponents *c = [NSURLComponents new]; c.scheme = @"https"; c.host = MRGuestHost; c.path = @"/"; c.queryItems = items;
    return c.URL;
}
NSString *MRGuestReceiverFromInvite(NSString *url) {
    NSURLComponents *u = [NSURLComponents componentsWithString:[url stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    NSString *host = u.host.lowercaseString;
    if (!(MRIsGuestHost(host) && [@[@"https", @"http"] containsObject:u.scheme.lowercaseString])) return nil;
    NSString *push = nil; NSMutableArray *keep = [NSMutableArray array];
    for (NSURLQueryItem *q in u.queryItems) {
        NSString *n = q.name.lowercaseString;
        if ([n isEqual:@"push"] || [n isEqual:@"id"]) push = q.value;
        else if ([@[@"room", @"r", @"password", @"pass", @"pw", @"p", @"hash"] containsObject:n] && q.value.length) [keep addObject:q];
    }
    if (!push.length) return nil;
    [keep addObject:[NSURLQueryItem queryItemWithName:@"view" value:MRNinjaStreamID(push)]];
    [keep addObject:[NSURLQueryItem queryItemWithName:@"solo" value:nil]];
    [keep addObject:[NSURLQueryItem queryItemWithName:@"cleanoutput" value:nil]];
    NSURLComponents *out = [NSURLComponents new]; out.scheme = @"https"; out.host = u.host; out.path = u.path.length ? u.path : @"/"; out.queryItems = keep;
    return out.string;
}
BOOL MRIsGuestReceiverURL(NSString *url) {
    NSURLComponents *u=[NSURLComponents componentsWithString:url];
    if(!u.host.length || ![@[@"https",@"http"] containsObject:u.scheme.lowercaseString]) return NO;
    BOOL view=NO;
    for(NSURLQueryItem *q in u.queryItems) {
        if([q.name.lowercaseString isEqual:@"push"]) return NO;
        if([q.name.lowercaseString isEqual:@"view"] && q.value.length) view=YES;
    }
    return view;
}
static NSString *guestPlaybackURL(NSString *url, BOOL callInput)
{
    if (!url.length) return url;
    NSURLComponents *parts = [NSURLComponents componentsWithString:url];
    if (![@[@"https", @"http"] containsObject:parts.scheme.lowercaseString] || !parts.host.length) return url;
    NSString *host = parts.host.lowercaseString;
    BOOL official = MRIsGuestHost(host);
    if (!official && !callInput) return url;

    NSArray<NSURLQueryItem *> *items = parts.queryItems;
    NSSet *names = [NSSet setWithArray:[items valueForKey:@"name"] ?: @[]];
    if (official && [names containsObject:@"push"] && ![names containsObject:@"view"]) {
        NSString *receiver = MRGuestReceiverFromInvite(url); // pegaron el enlace del invitado
        if (receiver) return guestPlaybackURL(receiver, callInput);
    }
    if (![names containsObject:@"view"] || [names containsObject:@"push"]) return url;
    if (official) { // el ID que pide el receptor debe coincidir con el que emite el invitado
        NSMutableArray *raw = [[parts.percentEncodedQuery componentsSeparatedByString:@"&"] mutableCopy];
        for (NSUInteger i = 0; i < raw.count; i++) {
            NSString *pair = raw[i]; NSRange eq = [pair rangeOfString:@"="];
            if (eq.location == NSNotFound || ![[pair substringToIndex:eq.location] isEqual:@"view"]) continue;
            NSString *value = [[pair substringFromIndex:NSMaxRange(eq)] stringByRemovingPercentEncoding] ?: @"";
            raw[i] = [@"view=" stringByAppendingString:MRNinjaStreamID(value)];
        }
        parts.percentEncodedQuery = [raw componentsJoinedByString:@"&"];
        items = parts.queryItems;
    }
    // Only migrate the no-processing flag automatically generated by the
    // old invitation builder. Imported links can explicitly request bypass.
    NSSet *legacy = [NSSet setWithArray:@[@"room", @"view", @"solo", @"cleanoutput", @"noaudioprocessing"]];
    BOOL oldInvitation = official && [names isEqualToSet:legacy];
    if (!oldInvitation && ([names containsObject:@"noap"] || [names containsObject:@"noaudioprocessing"])) return url;

    // Preserve original escaping in passwords, room IDs and other URL options.
    NSMutableArray *query = [[parts.percentEncodedQuery componentsSeparatedByString:@"&"] mutableCopy];
    if (oldInvitation) {
        for (NSInteger i = (NSInteger)items.count - 1; i >= 0; --i)
            if ([items[i].name isEqualToString:@"noaudioprocessing"]) [query removeObjectAtIndex:i];
    }
    if (![names containsObject:@"samplerate"] && ![names containsObject:@"sr"])
        [query addObject:@"samplerate=48000"];
    if (![names containsObject:@"audiodelay"]) [query addObject:@"audiodelay=1"];
    if(![names intersectsSet:[NSSet setWithArray:@[@"buffer",@"buffer2",@"buffer3",@"sync",@"chunkedbuffer"]]])
        [query addObject:@"buffer=150"];
    parts.percentEncodedQuery = [query componentsJoinedByString:@"&"];
    return parts.string ?: url;
}

static void listEnded(void *context, calldata_t *event)
{
    MRInput *input = (__bridge MRInput *)context;
    dispatch_async(dispatch_get_main_queue(), ^{
        MREngine *engine = MREngine.shared;
        if (![engine.inputs containsObject:input] || obs_source_media_get_state(input.source)!=OBS_MEDIA_STATE_ENDED) return;
        BOOL last=!input.listFiles.count || (input.listIndex+1==input.listFiles.count && !input.repeatList);
        if(last){
            if ([input.settingsSnapshot[@"clear_on_media_end"] ?: @YES boolValue]) {
                for (NSInteger ch=1;ch<=kOverlays;ch++) if([engine overlayInput:ch]==input) [engine toggleOverlay:ch input:input];
            }
            return;
        }
        NSUInteger next = input.listIndex + 1;
        input.listIndex = next % input.listFiles.count;
        [engine updateInput:input settings:@{@"local_file":input.listFiles[input.listIndex]}];
        obs_source_media_restart(input.source);
    });
}

- (NSInteger)availableInputNumber
{
    NSSet *used = [NSSet setWithArray:[self.inputs valueForKey:@"number"]];
    NSInteger number = 1;
    while ([used containsObject:@(number)]) ++number;
    return number;
}

- (MRInput *)addInputKind:(MRInputKind)kind title:(NSString *)title settings:(NSDictionary *)settings
{
    return [self addInputKind:kind title:title settings:settings number:self.availableInputNumber];
}

- (MRInput *)addInputKind:(MRInputKind)kind title:(NSString *)title settings:(NSDictionary *)settings number:(NSInteger)number
{
    if (!self.started || number < 1 || kind==MRInputKindVirtualSet || [[self.inputs valueForKey:@"number"] containsObject:@(number)]) return nil;   // los sets virtuales se retiraron en la 0.5.18
    uint32_t channel = 1; // channel 0 is reserved for the stinger.
    BOOL ndiSource = kind == MRInputKindScreen && [settings[@"bcNDI"] length];   // pantalla o NDI comparten página y tipo de entrada
    if ((obs_get_source_output_flags(source_id_for(kind)) & OBS_SOURCE_AUDIO) || ndiSource) {
        NSArray *used = [self.inputs valueForKey:@"audioChannel"];
        while (channel < MAX_CHANNELS && [used containsObject:@(channel)]) ++channel;
        if (channel == MAX_CHANNELS) return nil;
    }
    NSMutableDictionary *d = [settings mutableCopy] ?: [NSMutableDictionary dictionary];
    if (kind == MRInputKindColour) {
        if (!d[@"width"]) d[@"width"] = @(kW);
        if (!d[@"height"]) d[@"height"] = @(kH);
    }
    if (kind == MRInputKindBrowser) {
        if (d[@"url"]) d[@"url"] = guestPlaybackURL(d[@"url"], [d[@"mesaVideoCall"] boolValue]);
        if (!d[@"width"]) d[@"width"] = @(kW);
        if (!d[@"height"]) d[@"height"] = @(kH);
        if(([d[@"mesaVideoCall"] boolValue] || MRIsGuestHost([NSURL URLWithString:d[@"url"] ?: @""].host)) && !d[@"fps_custom"]){
            // Drive the offscreen guest compositor independently of canvas redraws and encoder startup.
            d[@"fps_custom"]=@YES; d[@"fps"]=@60;
        }
        d[@"reroute_audio"] = @YES; // audio al mezclador de la mesa
    }
    if (kind == MRInputKindVideoFile) {
        d[@"is_local_file"] = @YES;
        if (!d[@"looping"]) d[@"looping"] = @NO;
        if (!d[@"bcPlayOnTake"]) d[@"bcPlayOnTake"]=@YES;
        if (!d[@"bcRestartOnTake"]) d[@"bcRestartOnTake"]=@YES;
        d[@"restart_on_activate"] = @NO;
        d[@"close_when_inactive"] = @NO;
        if (!d[@"hw_decode"]) d[@"hw_decode"] = MREngine.generalSettings[@"decoder"];
    }
    if (kind == MRInputKindSRT) {
        d[@"is_local_file"] = @NO;
        d[@"restart_on_activate"] = @NO;
        if(!d[@"reconnect_delay_sec"]) d[@"reconnect_delay_sec"] = @2;
        if(!d[@"buffering_mb"]) d[@"buffering_mb"] = @1;
    }
    if (kind == MRInputKindScreen && !d[@"type"] && !ndiSource)
        d[@"type"] = @0; // pantalla completa

    MRInput *inp = [MRInput new];
    inp.number = number;
    inp.listFiles = d[@"mesaList"];
    inp.repeatList = [d[@"mesaRepeat"] boolValue];
    if (inp.listFiles.count) d[@"local_file"] = inp.listFiles.firstObject;
    [d removeObjectsForKeys:@[@"mesaList", @"mesaRepeat"]];
    inp.title = title.length ? title : [NSString stringWithFormat:@"Input %ld", (long)inp.number];
    inp.kind = kind;
    inp.settingsDict = d;
    NSDictionary *general = MREngine.generalSettings;
    inp.buses = [general[@"defaultBuses"] unsignedIntValue] & 63;
    inp.monitorWhenIdle = [general[@"defaultHeadphones"] boolValue];
    // Invitados: su voz entra como canal propio, fuera del Master (directo/grabación)
    // hasta que el realizador la suba; sí se escucha en auriculares.
    if (kind == MRInputKindBrowser && ([d[@"mesaVideoCall"] boolValue] || MRIsGuestHost([NSURL URLWithString:d[@"url"] ?: @""].host))) {
        inp.busMaster = NO;
        inp.monitorWhenIdle = YES;
    }

    obs_data_t *s = dict_to_data(d);
    BOOL motion = kind == MRInputKindTitle && [d[@"bcMotion"] length];   // rótulo animado por capas
    BOOL graphic = kind == MRInputKindTitle && ([d[@"bcGraphic"] length] || motion);
    if (kind == MRInputKindTitle && !graphic && !d[@"font"]) {
        obs_data_t *font = obs_data_create();
        obs_data_set_string(font, "face", "Helvetica Neue");
        obs_data_set_string(font, "style", "Bold");
        obs_data_set_int(font, "size", [d[@"size"] intValue] ?: 96);
        obs_data_set_obj(s, "font", font);
        obs_data_release(font);
        obs_data_set_bool(s, "outline", true);
        obs_data_set_bool(s, "drop_shadow", true);
    }
    NSString *srcName = [NSString stringWithFormat:@"in%ld:%@", (long)inp.number, inp.title];
    BOOL safari = kind == MRInputKindBrowser && [d[@"mesaWebKit"] boolValue];
    const char *type=safari ? "bc_webkit" : (kind==MRInputKindBrowser && BCIsDirectGuest(d)) ? "boig_vdo_guest" : motion ? "bc_motion" : graphic ? "bc_graphic" : ndiSource ? "bc_ndi_source" : source_id_for(kind);
    inp.source = obs_source_create(type, srcName.UTF8String, s, NULL);
    obs_data_release(s);
    if (!inp.source) {
        MRLog(@"No se pudo crear la fuente %s", type);
        return nil;
    }

    if (kind == MRInputKindCamera && d[@"enable_audio"] && ![d[@"enable_audio"] boolValue])
        obs_source_set_muted(inp.source, true);
    if (kind == MRInputKindCamera && [d[@"mesaAudioDevice"] length]) {
        obs_data_t *audio = dict_to_data(@{@"device_id":d[@"mesaAudioDevice"]});
        inp.externalAudio = obs_source_create_private("coreaudio_input_capture", "Audio de cámara", audio);
        obs_data_release(audio);
        if (!inp.externalAudio) {
            obs_source_remove(inp.source);
            obs_source_release(inp.source);
            return nil;
        }
    }
    // Escena contenedora (capas) en el lienzo de programa
    NSString *scName = [NSString stringWithFormat:@"scene%ld", (long)inp.number];
    // Tamaño propio 1920x1080: si no, la escena hereda el lienzo principal (64x36, solo audio)
    obs_data_t *scs = obs_data_create();
    obs_data_set_bool(scs, "custom_size", true);
    obs_data_set_int(scs, "cx", pW);
    obs_data_set_int(scs, "cy", pH);
    obs_source_t *scsrc = obs_source_create_private("scene", scName.UTF8String, scs);
    obs_source_load(scsrc);
    obs_data_release(scs);
    inp.scene = obs_scene_from_source(scsrc);
    inp.sceneSource = obs_scene_get_source(inp.scene);
    obs_sceneitem_t *item = obs_scene_add(inp.scene, inp.source);
    inp.triggers=@{}; inp.layers=[NSMutableDictionary dictionary]; inp.layerItems=[NSMutableDictionary dictionary]; inp.layerBorders=[NSMutableDictionary dictionary]; inp.layerBorderKeys=[NSMutableDictionary dictionary];
    inp.primaryItem = item; inp.isoFormat = @"H.264 / MP4"; inp.isoOptions=BCIsoOptions(nil);
    // Encajar a 1920x1080 manteniendo proporción
    struct obs_transform_info ti;
    obs_sceneitem_get_info2(item, &ti);
    ti.bounds_type = (kind == MRInputKindTitle && !graphic) ? OBS_BOUNDS_NONE : OBS_BOUNDS_SCALE_INNER;
    ti.bounds.x = pW;
    ti.bounds.y = pH;
    ti.alignment = OBS_ALIGN_LEFT | OBS_ALIGN_TOP;
    ti.bounds_alignment = OBS_ALIGN_CENTER;
    if (kind == MRInputKindTitle && !graphic) {
        ti.pos.x = 120 * kS;
        ti.pos.y = (kH - 220) * kS;
        ti.scale.x = ti.scale.y = kS;
    } else {
        ti.pos.x = 0;
        ti.pos.y = 0;
    }
    obs_sceneitem_set_info2(item, &ti);
    obs_source_inc_showing(inp.sceneSource); // miniaturas siempre vivas

    // Audio: canal propio en el lienzo de audio (independiente del programa)
    uint32_t flags = obs_source_get_output_flags(inp.source);
    if (flags & OBS_SOURCE_AUDIO) {
        inp.audioChannel = channel;
        // A raw source placed at the root AND inside an ISO scene is summed
        // twice by libobs 33. Route its containing scene so the audio renderer
        // deduplicates the shared child. An external mic has no visual parent.
        obs_set_output_source(channel, inp.externalAudio ?: inp.sceneSource);
        inp.volmeter = obs_volmeter_create(OBS_FADER_LOG);
        obs_volmeter_attach_source(inp.volmeter, inp.externalAudio ?: inp.source);
        obs_volmeter_add_callback(inp.volmeter, volmeter_cb, (__bridge void *)inp);
        [BCReturnMixer.shared tapSource:inp.externalAudio ?: inp.source];
        BCVoiceCleanEnsure(inp.externalAudio ?: inp.source);   // limpieza de voz IA en micrófonos físicos
        inp.peakL = inp.peakR = -96;
        [self updateMixersFor:inp];
    }

    if (inp.kind==MRInputKindVideoFile)
        signal_handler_connect(obs_source_get_signal_handler(inp.source), "media_ended", listEnded, (__bridge void *)inp);
    [self.inputs addObject:inp];
    BCEnsureHouseLUTs(inp);
    // Thumbnails and mixer channels are already active off air. Wait for a transport command.
    if(kind==MRInputKindVideoFile) obs_source_media_stop(inp.source);
    MRLog(@"Entrada %ld '%@' (%s) creada", (long)inp.number, inp.title, type);
    return inp;
}

static NSString *kindName(MRInputKind k);
- (BOOL)renumberInputsByPosition
{
    NSMutableDictionary<NSNumber*,NSNumber*> *map=[NSMutableDictionary dictionary];
    NSInteger n=1;
    for(MRInput *i in self.inputs){ if(i.number!=n) map[@(i.number)]=@(n); n++; }
    if(!map.count) return NO;
    NSNumber *(^remap)(id)=^NSNumber*(id v){ if(![v respondsToSelector:@selector(integerValue)]) return nil; return map[@([v integerValue])]; };
    // Capas (por número de entrada): sólo cambia la referencia guardada, la fuente ya está en la escena.
    for(MRInput *i in self.inputs) for(NSString *slot in i.layers.allKeys){
        NSNumber *to=remap(i.layers[slot][@"input"]);
        if(to){ NSMutableDictionary *d=[i.layers[slot] mutableCopy]; d[@"input"]=to; i.layers[slot]=d; }
    }
    // Composiciones: quién va en cada hueco (A–F).
    for(MRInput *i in self.inputs) { NSDictionary *info=BCCompositionInfo(i); if(!info) continue;
        NSMutableDictionary *slots=[info[@"slots"] mutableCopy]; BOOL ch=NO;
        for(NSString *k in [slots allKeys]){ NSNumber *to=remap(slots[k]); if(to){ slots[k]=to; ch=YES; } }
        if(ch) BCCompositionStore(i,@{@"slots":slots});
    }
    NSSet *iso=[self.multicorderInputs copy]; [self.multicorderInputs removeAllObjects];
    for(NSNumber *k in iso) [self.multicorderInputs addObject:map[k]?:k];
    n=1; for(MRInput *i in self.inputs) i.number=n++;
    MRLog(@"Entradas renumeradas según su posición");
    return YES;
}

- (MRInput *)replaceInput:(MRInput *)old kind:(MRInputKind)kind title:(NSString *)title settings:(NSDictionary *)settings
{
    if(!old || ![self.inputs containsObject:old]) return nil;
    if(self.multicorderActive && [self.multicorderInputs containsObject:@(old.number)]) return nil;
    NSInteger number=old.number, index=[self.inputs indexOfObjectIdenticalTo:old];
    MRInput *n=[self addInputKind:kind title:title.length?title:old.title settings:settings number:[self availableInputNumber]];
    if(!n) return nil;
    // Audio: la entrada mantiene su mezcla (fader, mute, buses, auriculares).
    n.buses=old.buses; n.monitorWhenIdle=old.monitorWhenIdle; n.headphonesVolume=old.headphonesVolume; n.followProgram=old.followProgram;
    n.groupName=old.groupName; n.triggers=old.triggers;
    if(n.volmeter){ [self setVolume:[self volumeOf:old] input:n]; [self setMuted:[self isMuted:old] input:n]; [self updateMixersFor:n]; }
    // Quién la usa: capas de otras entradas, sets virtuales, overlays, Preview y Programa.
    NSMutableArray *refs=[NSMutableArray array];
    for(MRInput *other in self.inputs) if(other!=old && other!=n)
        for(NSString *slot in other.layers.allKeys) if([other.layers[slot][@"input"] integerValue]==number) [refs addObject:@[other,@(slot.integerValue)]];
    NSMutableArray *overlays=[NSMutableArray array];
    for(int i=0;i<kOverlays;i++) if(_ovlInput[i]==old) [overlays addObject:@(i)];
    BOOL wasPreview=self.previewInput==old, wasProgram=self.programInput==old;
    NSDictionary *ownLayers=old.layers;
    if(wasProgram) [self cutTo:n];
    [self removeInput:old];
    n.number=number;
    [self.inputs removeObjectIdenticalTo:n]; [self.inputs insertObject:n atIndex:MIN((NSUInteger)index,self.inputs.count)];
    for(NSString *slot in ownLayers) if([ownLayers[slot][@"input"] integerValue]) [self configureLayer:slot.integerValue onInput:n settings:ownLayers[slot]];
    for(NSArray *r in refs) [self configureLayer:[r[1] integerValue] onInput:r[0] settings:@{@"input":@(number)}];
    for(NSNumber *ch in overlays){ int i=ch.intValue; _ovlInput[i]=n; obs_transition_set(_ovlTrans[i],n.sceneSource); }
    if(wasPreview) [self setPreview:n];
    MRLog(@"Entrada %ld: fuente cambiada a %@ '%@'",(long)number,kindName(kind),n.title);
    return n;
}
- (void)removeInput:(MRInput *)inp
{
    if(self.multicorderActive && [self.multicorderInputs containsObject:@(inp.number)]) return;
    [self finishRun];
    [_pendingPauses removeObject:inp];
    // Composiciones: el hueco que ocupaba queda sin asignar.
    for(MRInput *c in self.inputs) { NSDictionary *info=BCCompositionInfo(c); if(!info || c==inp) continue;
        NSMutableDictionary *slots=[info[@"slots"] mutableCopy]; NSArray *keys=[slots allKeysForObject:@(inp.number)];
        if(keys.count){ [slots removeObjectsForKeys:keys]; BCCompositionStore(c,@{@"slots":slots}); }
    }
    for (MRInput *other in self.inputs)
        for (NSString *slot in other.layers.allKeys)
            if ([other.layers[slot][@"input"] integerValue]==inp.number)
                [self configureLayer:slot.integerValue onInput:other settings:@{@"input":@0}];
    for(int j=0;j<kOverlays;j++)if(_staged[j]==inp)_staged[j]=nil;
    obs_enter_graphics();obs_leave_graphics(); // finish outstanding preview draws before releasing scenes
    if (self.previewInput == inp) self.previewInput = nil;
    if (self.programInput == inp) {
        obs_transition_set(_transition, NULL);
        self.programInput = nil;
    }
    for (int i = 0; i < kOverlays; i++)
        if (_ovlInput[i] == inp) {
            obs_transition_set(_ovlTrans[i], NULL);
            _ovlInput[i] = nil;
        }
    inp.cue=nil;
    if (inp.volmeter) {
        [BCReturnMixer.shared untapSource:inp.externalAudio ?: inp.source];
        obs_volmeter_remove_callback(inp.volmeter, volmeter_cb, (__bridge void *)inp);
        obs_volmeter_detach_source(inp.volmeter);
        obs_volmeter_destroy(inp.volmeter);
        inp.volmeter = NULL;
    }
    if (inp.audioChannel) obs_set_output_source(inp.audioChannel, NULL);
    if (inp.kind==MRInputKindVideoFile)
        signal_handler_disconnect(obs_source_get_signal_handler(inp.source), "media_ended", listEnded, (__bridge void *)inp);
    obs_source_release(inp.externalAudio);
    inp.externalAudio = NULL;
    [self.multicorderInputs removeObject:@(inp.number)];
    obs_source_dec_showing(inp.sceneSource);
    obs_enter_graphics();
    inp.sceneSource = NULL;
    obs_leave_graphics();
    obs_scene_release(inp.scene);
    obs_source_remove(inp.source);
    obs_source_release(inp.source);
    inp.source=NULL;inp.scene=NULL;inp.primaryItem=NULL;
    [self.inputs removeObject:inp];
    [self refreshMonitoring]; [self refreshFollow];
}

// Vuelve a aplicar el dispositivo a las cámaras que lo usan (uid nil: todas las que están sin imagen).
- (void)reattachCamerasForDevice:(nullable NSString *)uid
{
    for (MRInput *inp in self.inputs.copy) {
        if (inp.kind != MRInputKindCamera || !inp.source) continue;
        obs_data_t *st = obs_source_get_settings(inp.source);
        NSString *dev = [NSString stringWithUTF8String:obs_data_get_string(st, "device") ?: ""];
        obs_data_release(st);
        if (!dev.length || (uid && ![dev isEqual:uid])) continue;
        if (obs_source_get_width(inp.source) > 0) continue;                    // ya tiene imagen
        if (![AVCaptureDevice deviceWithUniqueID:dev]) continue;               // aún no está conectado
        blog(LOG_INFO, "[mesa] Reconectando la cámara de la entrada %ld (%s)", (long)inp.number, dev.UTF8String);
        obs_data_t *blank = obs_data_create(); obs_data_set_string(blank, "device", "");
        obs_source_update(inp.source, blank); obs_data_release(blank);
        obs_data_t *back = obs_data_create(); obs_data_set_string(back, "device", dev.UTF8String);
        obs_source_update(inp.source, back); obs_data_release(back);
    }
}

- (NSArray<NSDictionary *> *)availableDevicesForKind:(MRInputKind)kind
{
    // Se enumeran con APIs nativas: obs_get_source_properties() sin fuente
    // hace fallar a algunos plugins (mac-capture) que esperan datos.
    NSMutableArray *out = [NSMutableArray array];
    if (kind == MRInputKindCamera) {
        NSMutableArray *types = [NSMutableArray arrayWithObjects:AVCaptureDeviceTypeBuiltInWideAngleCamera, nil];
        if (@available(macOS 14.0, *)) {
            [types addObject:AVCaptureDeviceTypeExternal];
            [types addObject:AVCaptureDeviceTypeContinuityCamera];
        } else {
            [types addObject:AVCaptureDeviceTypeExternalUnknown];
        }
        AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession
            discoverySessionWithDeviceTypes:types mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
        for (AVCaptureDevice *d in ds.devices)
            [out addObject:@{@"name": d.localizedName ?: @"Cámara", @"id": d.uniqueID}];
        // iPhone/iPad por cable: llegan como dispositivo «muxed» (imagen y sonido juntos).
        if (@available(macOS 14.0, *)) {
            AVCaptureDeviceDiscoverySession *ios = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeExternal]
                                                                                                          mediaType:AVMediaTypeMuxed position:AVCaptureDevicePositionUnspecified];
            for (AVCaptureDevice *d in ios.devices)
                if (![[out valueForKey:@"id"] containsObject:d.uniqueID])
                    [out addObject:@{@"name": [NSString stringWithFormat:BCTr(@"📱 %@ (pantalla por cable)"), d.localizedName ?: @"iPad"], @"id": d.uniqueID}];
        }
    } else if (kind == MRInputKindAudio) {
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        UInt32 size = 0;
        if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr) return out;
        UInt32 n = size / sizeof(AudioDeviceID);
        AudioDeviceID *ids = calloc(n, sizeof(AudioDeviceID));
        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids) == noErr) {
            for (UInt32 i = 0; i < n; i++) {
                AudioObjectPropertyAddress sa = {kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput, kAudioObjectPropertyElementMain};
                UInt32 bs = 0;
                if (AudioObjectGetPropertyDataSize(ids[i], &sa, 0, NULL, &bs) != noErr || !bs) continue;
                AudioBufferList *bl = malloc(bs);
                UInt32 ch = 0;
                if (AudioObjectGetPropertyData(ids[i], &sa, 0, NULL, &bs, bl) == noErr)
                    for (UInt32 b = 0; b < bl->mNumberBuffers; b++) ch += bl->mBuffers[b].mNumberChannels;
                free(bl);
                if (!ch) continue;
                CFStringRef uid = NULL, name = NULL;
                UInt32 cs = sizeof(CFStringRef);
                AudioObjectPropertyAddress ua = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                AudioObjectPropertyAddress na = {kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                AudioObjectGetPropertyData(ids[i], &ua, 0, NULL, &cs, &uid);
                cs = sizeof(CFStringRef);
                AudioObjectGetPropertyData(ids[i], &na, 0, NULL, &cs, &name);
                if (uid)
                    [out addObject:@{@"name": name ? (__bridge NSString *)name : @"Audio", @"id": (__bridge NSString *)uid}];
                if (uid) CFRelease(uid);
                if (name) CFRelease(name);
            }
        }
        free(ids);
        // Dos tarjetas iguales (dos Sound Blaster…) se llaman igual: se numeran por su identificador para que salgan las dos.
        NSCountedSet *seen = [NSCountedSet setWithArray:[out valueForKey:@"name"]];
        for (NSString *nm in seen.allObjects) {
            if ([seen countForObject:nm] < 2) continue;
            NSMutableArray *same = [NSMutableArray array];
            for (NSDictionary *d in out) if ([d[@"name"] isEqual:nm]) [same addObject:d];
            [same sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [x[@"id"] compare:y[@"id"]]; }];
            for (NSUInteger k = 0; k < same.count; k++) {
                NSMutableDictionary *m = [same[k] mutableCopy]; m[@"name"] = [NSString stringWithFormat:@"%@ · %lu", nm, (unsigned long)k + 1];
                out[[out indexOfObjectIdenticalTo:same[k]]] = m;
            }
        }
    } else if (kind == MRInputKindScreen) {
        for (NSScreen *sc in NSScreen.screens) {
            CGDirectDisplayID did = [sc.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            CFUUIDRef u = CGDisplayCreateUUIDFromDisplayID(did);
            if (!u) continue;
            CFStringRef us = CFUUIDCreateString(NULL, u);
            CFRelease(u);
            [out addObject:@{@"name": sc.localizedName ?: @"Pantalla", @"id": (__bridge_transfer NSString *)us}];
        }
    }
    return out;
}

#pragma mark Realización

- (void)setPreview:(MRInput *)input { self.previewInput = input; }

// Una capa referencia la fuente original sin abrir de nuevo la cámara ni duplicar el audio.
- (void)setMergeLayer:(MRInput *)layer onInput:(MRInput *)base right:(BOOL)right
{
    [self configureLayer:1 onInput:base settings:@{@"input":@(layer.number),@"x":@(right?kW-832:64),
        @"y":@(kH-496),@"width":@768,@"height":@432,@"rotation":@0,@"visible":@YES}];
}

- (BOOL)configureLayer:(NSInteger)slot onInput:(MRInput *)base settings:(NSDictionary *)s
{
    if (!base || slot<1 || slot>10) return NO;
    NSDictionary *previous=[base layerAtSlot:slot], *incoming=s;
    NSMutableDictionary *layout=[previous mutableCopy];
    [layout addEntriesFromDictionary:s];
    // Un recorte retocado a mano deja de ser «rellenar la caja» automático.
    if(![incoming[@"fill"] boolValue]) for(NSString *k in @[@"left",@"top",@"right",@"bottom"])
        if(incoming[k] && previous[k] && [incoming[k] doubleValue]!=[previous[k] doubleValue]) { layout[@"autoFill"]=@NO; break; }
    s=layout;
    NSString *key=[@(slot) stringValue]; MRInput *layer=nil;
    NSInteger number=[s[@"input"] integerValue];
    if (number) {
        for(MRInput *i in self.inputs) if(i.number==number) layer=i;
        if(!layer || layer==base || [s[@"width"] doubleValue]<=0 || [s[@"height"] doubleValue]<=0) return NO;
        int w=obs_source_get_width(layer.source),h=obs_source_get_height(layer.source);
        if(w>0 && h>0) s=BCRescaleLayerCrop(s,w,h);
        if(([s[@"fill"] boolValue] || [s[@"autoFill"] boolValue]) && w>0 && h>0) {
            // Rellenar la caja: recorte centrado (en vertical se quita más de abajo, para no cortar cabezas).
            double a=[s[@"width"] doubleValue]/[s[@"height"] doubleValue], W=w, H=h;
            NSMutableDictionary *f=[s mutableCopy]; [f removeObjectForKey:@"fill"]; f[@"autoFill"]=@YES;   // se recalcula si la fuente cambia de tamaño
            if(W/H>a){ double cut=W-H*a; f[@"left"]=@((int)floor(cut/2)); f[@"right"]=@((int)floor(cut/2)); f[@"top"]=@0; f[@"bottom"]=@0; }
            else { double cut=H-W/a; f[@"left"]=@0; f[@"right"]=@0; f[@"top"]=@((int)floor(cut*.3)); f[@"bottom"]=@((int)floor(cut*.7)); }
            s=f;
        }
        if((w && [s[@"left"] intValue]+[s[@"right"] intValue]>=w) || (h && [s[@"top"] intValue]+[s[@"bottom"] intValue]>=h)) return NO;
        if(w>0 && h>0) { NSMutableDictionary *m=[s mutableCopy]; m[@"cropRefW"]=@(w); m[@"cropRefH"]=@(h); s=m; }   // el recorte está en píxeles de este tamaño
    }
    [self finishRun];
    obs_sceneitem_t *item=base.layerItems[key].pointerValue;
    // Con esquinas redondeadas la capa pasa por un envoltorio que recorta y redondea; sin ellas va directa.
    BOOL round=layer && [s[@"radius"] doubleValue]>0;
    if(item && (!layer || (round ? !BCRoundWraps(obs_sceneitem_get_source(item),layer.source) : obs_sceneitem_get_source(item)!=layer.source))) {
        obs_sceneitem_remove(item); item=NULL;
    }
    if(!layer) { [base.layers removeObjectForKey:key]; [base.layerItems removeObjectForKey:key]; [self updateLayerBorder:base slot:key]; }
    else {
        if(!item && round) { obs_source_t *wrap=BCRoundCreateWrap(layer.source); if(wrap){ item=obs_scene_add(base.scene,wrap); obs_source_release(wrap); } }
        else if(!item) item=obs_scene_add(base.scene,layer.source);
        if(!item) return NO;
        struct obs_transform_info ti={0}; ti.alignment=OBS_ALIGN_LEFT|OBS_ALIGN_TOP;
        ti.scale.x=ti.scale.y=1; ti.bounds_type=OBS_BOUNDS_SCALE_INNER;
        ti.bounds.x=[s[@"width"] floatValue]*kS; ti.bounds.y=[s[@"height"] floatValue]*kS;
        ti.pos.x=[s[@"x"] floatValue]*kS; ti.pos.y=[s[@"y"] floatValue]*kS; ti.rot=[s[@"rotation"] floatValue];
        struct obs_sceneitem_crop crop={.left=[s[@"left"] intValue],.right=[s[@"right"] intValue],.top=[s[@"top"] intValue],.bottom=[s[@"bottom"] intValue]};
        if(round) {
            // El recorte lo hace el envoltorio; el radio pasa de px del lienzo a px de la fuente.
            int w=obs_source_get_width(layer.source),h=obs_source_get_height(layer.source);
            NSRect c=BCLayerContentRect(s,w,h); double cw=w-crop.left-crop.right, k=cw>0?NSWidth(c)/cw:1;
            BCRoundSetWrap(obs_sceneitem_get_source(item),crop.left,crop.top,crop.right,crop.bottom,(float)([s[@"radius"] doubleValue]/MAX(k,1e-6)));
            crop=(struct obs_sceneitem_crop){0};
        }
        obs_sceneitem_set_info2(item,&ti); obs_sceneitem_set_crop(item,&crop); obs_sceneitem_set_visible(item,[s[@"visible"] boolValue]);
        base.layers[key]=s.copy; base.layerItems[key]=[NSValue valueWithPointer:item];
        [self updateLayerBorder:base slot:key];
    }
    [self orderLayers:base];
    [self refreshFollow];
    if(slot==1) { base.layerInput=layer; base.layerItem=item; base.layerRight=[s[@"x"] floatValue]>kW/2; }
    return YES;
}

// Orden en la escena: fuente principal, y por cada capa (1 la más baja) su marco y encima la capa.
- (void)orderLayers:(MRInput *)base
{
    int index=1;
    for(NSInteger n=1;n<=10;n++) {
        NSString *key=[@(n) stringValue];
        obs_sceneitem_t *border=base.layerBorders[key].pointerValue, *item=base.layerItems[key].pointerValue;
        if(border) obs_sceneitem_set_order_position(border,index++);
        if(item) obs_sceneitem_set_order_position(item,index++);
    }
}
- (NSSize)layerSourceSize:(NSInteger)slot onInput:(MRInput *)base
{
    obs_sceneitem_t *item=base.layerItems[[@(slot) stringValue]].pointerValue;
    obs_source_t *src=item?obs_sceneitem_get_source(item):NULL;
    if(src && BCRoundIsWrap(src)) return BCRoundTargetSize(src);
    return src?NSMakeSize(obs_source_get_width(src),obs_source_get_height(src)):NSZeroSize;
}
// Marco: un rectángulo de color (redondeado si la capa lo está) bajo la capa, del tamaño de la parte visible más el grosor, con el mismo giro.
- (void)updateLayerBorder:(MRInput *)base slot:(NSString *)key
{
    NSDictionary *s=base.layers[key]; obs_sceneitem_t *item=base.layerItems[key].pointerValue, *border=base.layerBorders[key].pointerValue;
    double b=[s[@"borderWidth"] doubleValue];
    if(!item || ![s[@"border"] boolValue] || b<=0) {
        if(border) obs_sceneitem_remove(border);
        [base.layerBorders removeObjectForKey:key]; [base.layerBorderKeys removeObjectForKey:key]; return;
    }
    NSSize size=[self layerSourceSize:key.integerValue onInput:base];
    uint32_t color=s[@"borderColor"]?[s[@"borderColor"] unsignedIntValue]:0xFF00F0F6u;
    if(!border) {
        obs_source_t *src=BCRoundCreateColor();
        if(!src) return;
        border=obs_scene_add(base.scene,src); obs_source_release(src);
        if(!border) return;
        base.layerBorders[key]=[NSValue valueWithPointer:border];
    }
    NSString *geometry=[NSString stringWithFormat:@"%@|%.0fx%.0f|%u|%g|%d",s,size.width,size.height,color,b,(int)kS];
    if([base.layerBorderKeys[key] isEqual:geometry]) return;
    base.layerBorderKeys[key]=geometry;
    NSRect c=BCLayerContentRect(s,size.width,size.height);
    double radius=[s[@"radius"] doubleValue];
    BCRoundSetColor(obs_sceneitem_get_source(border),color,(uint32_t)lround((NSWidth(c)+2*b)*kS),(uint32_t)lround((NSHeight(c)+2*b)*kS),(float)(radius>0?(radius+b)*kS:0));
    double th=[s[@"rotation"] doubleValue]*M_PI/180, lx=NSMinX(c)-b, ly=NSMinY(c)-b;
    struct obs_transform_info ti={0}; ti.alignment=OBS_ALIGN_LEFT|OBS_ALIGN_TOP; ti.scale.x=ti.scale.y=1;
    ti.bounds_type=OBS_BOUNDS_STRETCH; ti.bounds.x=(NSWidth(c)+2*b)*kS; ti.bounds.y=(NSHeight(c)+2*b)*kS;
    ti.pos.x=([s[@"x"] doubleValue]+lx*cos(th)-ly*sin(th))*kS; ti.pos.y=([s[@"y"] doubleValue]+lx*sin(th)+ly*cos(th))*kS;
    ti.rot=[s[@"rotation"] floatValue];
    obs_sceneitem_set_info2(border,&ti);
    obs_sceneitem_set_visible(border,[s[@"visible"] boolValue] && size.width>0 && size.height>0);
}
- (void)refreshLayerBorders
{
    for(MRInput *base in self.inputs) for(NSString *key in base.layerBorders.allKeys) [self updateLayerBorder:base slot:key];
    // Capas que esperaban el tamaño de su fuente para rellenar la caja (composiciones).
    for(MRInput *base in [self.inputs copy]) for(NSString *key in [base.layers.allKeys copy]) {
        NSDictionary *l=base.layers[key]; NSInteger number=[l[@"input"] integerValue]; if(!number) continue;
        MRInput *layer=nil; for(MRInput *i in self.inputs) if(i.number==number) layer=i;
        double w=layer.source?obs_source_get_width(layer.source):0, h=layer.source?obs_source_get_height(layer.source):0;
        if(w<=0 || h<=0) continue;
        // Recalcula si espera su tamaño para rellenar, o si la fuente cambió de resolución desde que se encuadró.
        BOOL resized=[l[@"cropRefW"] doubleValue]!=w || [l[@"cropRefH"] doubleValue]!=h;
        if([l[@"fill"] boolValue] || resized) [self configureLayer:key.integerValue onInput:base settings:@{}];
    }
}

- (BOOL)setCameraAudio:(NSString *)device input:(MRInput *)input
{
    if(input.kind!=MRInputKindCamera || self.multicorderActive || !input.volmeter) return NO;
    BOOL external=device.length && ![device isEqual:@"integrado"] && ![device isEqual:@"silencio"];
    obs_source_t *replacement=NULL;
    if(external && input.externalAudio) {
        obs_data_t *settings=dict_to_data(@{@"device_id":device});
        obs_source_update(input.externalAudio,settings); obs_data_release(settings);
        [self updateInput:input settings:@{@"mesaAudioDevice":device}]; return YES;
    }
    BOOL wasSilent=!input.externalAudio && [input.settingsDict[@"enable_audio"] isEqual:@NO];
    if(external) {
        obs_data_t *s=dict_to_data(@{@"device_id":device});
        replacement=obs_source_create_private("coreaudio_input_capture","Audio de cámara",s);
        obs_data_release(s); if(!replacement) return NO;
    }
    obs_source_t *previous=input.externalAudio;
    float volume=[self volumeOf:input],balance=obs_source_get_balance_value(input.audioSource);
    int64_t delay=obs_source_get_sync_offset(input.audioSource);
    BOOL mute=[self isMuted:input];
    NSUInteger channelMask=BCChannelMask(input.audioSource);
    if (!BCSetChannelMask(replacement ?: input.source,channelMask)) {obs_source_release(replacement);return NO;}
    if(input.audioSource!=(replacement ?: input.source)) BCSetChannelMask(input.audioSource,9);
    obs_volmeter_detach_source(input.volmeter);
    input.cue=nil; obs_source_set_monitoring_enabled(input.audioSource,false);
    input.externalAudio=replacement;
    [self updateInput:input settings:@{@"enable_audio":@([device isEqual:@"integrado"]),@"mesaAudioDevice":external?device:@""}];
    obs_set_output_source(input.audioChannel,replacement ?: input.sceneSource);
    obs_source_set_muted(input.source,![device isEqual:@"integrado"]);
    [self setVolume:volume input:input]; [self setMuted:mute && !wasSilent input:input];
    obs_source_set_balance_value(input.audioSource,balance); obs_source_set_sync_offset(input.audioSource,delay);
    [self refreshMonitoring];
    [self updateMixersFor:input];
    obs_volmeter_attach_source(input.volmeter,input.audioSource); obs_source_release(previous);
    BCVoiceCleanEnsure(input.audioSource);
    return YES;
}
- (BOOL)playListItem:(NSUInteger)index input:(MRInput *)input {
    if(![self.inputs containsObject:input] || index>=input.listFiles.count)return NO;
    input.listIndex=index;
    [self updateInput:input settings:@{@"local_file":input.listFiles[index],@"looping":@NO}];
    obs_source_media_restart(input.source);return YES;
}
- (void)changeList:(NSArray *)files repeat:(BOOL)repeat input:(MRInput *)input
{
    if(!files.count || input.kind!=MRInputKindVideoFile) return;
    input.listFiles=files.copy; input.repeatList=repeat; input.listIndex=0;
    [self updateInput:input settings:@{@"local_file":files[0],@"looping":@NO}];
    obs_source_media_restart(input.source);
}

+ (NSArray *)transitionSlots
{
    return @[@"Quick Play", @"Cut", @"Fade", @"Merge", @"Swipe", @"Slide", @"Luma Wipe", @"Stinger 1", @"Stinger 2", @"FTB"];
}

+ (NSArray *)effectsForSlot:(NSString *)slot
{
    if ([slot isEqual:@"FTB"]) return @[@"Cut", @"Fade", @"Swipe", @"Slide", @"Luma Wipe"];
    return @[@"Cut", @"Fade", @"Merge", @"Swipe", @"Slide", @"Luma Wipe", @"Stinger"];
}

- (NSDictionary *)optionsForSlot:(NSString *)slot
{
    NSDictionary *saved = _slotOptions[slot];
    if (saved) return saved;
    BOOL second = [slot isEqual:@"Stinger 2"];
    BOOL stinger = [slot hasPrefix:@"Stinger"];
    NSString *effect = stinger ? @"Stinger" : ([@[@"Quick Play", @"FTB"] containsObject:slot] ? @"Fade" : slot);
    return @{@"effect":effect, @"duration":stinger ? (second ? @2200 : @1600) : @(self.transitionMs),
             @"builtin":second ? @"Bandas cobre" : @"Barrido azul", @"cut":second ? @1100 : @800};
}

- (NSString *)stingerPath:(NSDictionary *)options
{
    if ([options[@"file"] isKindOfClass:NSString.class] && [options[@"file"] length]) return options[@"file"];
    NSString *name = [options[@"builtin"] isEqual:@"Bandas cobre"] ? @"Bandas cobre" : @"Barrido azul";
    return [NSBundle.mainBundle pathForResource:name ofType:@"mov" inDirectory:@"Stingers"] ?: @"";
}

- (void)setOptions:(NSDictionary *)options forSlot:(NSString *)slot
{
    if (![MREngine.transitionSlots containsObject:slot] ||
        ![[MREngine effectsForSlot:slot] containsObject:options[@"effect"]]) return;
    NSMutableDictionary *c = [options mutableCopy];
    NSInteger duration = [c[@"duration"] respondsToSelector:@selector(integerValue)] ? [c[@"duration"] integerValue] : 500;
    c[@"duration"] = @(MAX(1, MIN(120000, duration)));
    NSInteger cut = [c[@"cut"] respondsToSelector:@selector(integerValue)] ? [c[@"cut"] integerValue] : 0;
    c[@"cut"] = @(MAX(0, MIN([c[@"duration"] integerValue]-1, cut)));
    _slotOptions[slot] = [c copy];
}

- (void)resetTransitionOptions { [_slotOptions removeAllObjects]; self.transitionMs = 500; }

- (void)finishRun
{
    [_run finish];
    _run = nil;
}

static NSString *transitionID(NSString *effect)
{
    return @{@"Swipe":@"swipe_transition", @"Slide":@"slide_transition", @"Luma Wipe":@"wipe_transition"}[effect] ?: @"fade_transition";
}

- (BOOL)selectTransition:(NSString *)tid
{
    obs_source_t *next = [_transitions[tid] pointerValue];
    if (!next) {
        next = obs_source_create_private(tid.UTF8String, tid.UTF8String, NULL);
        if (!next) return NO;
        obs_transition_set_size(next, pW, pH);
        _transitions[tid] = [NSValue valueWithPointer:next];
    }
    if (next != _transition) {
        obs_transition_swap_begin(next, _transition);
        obs_canvas_set_channel(_program, CH_TRANSITION, next);
        obs_transition_swap_end(next, _transition);
        _transition = next;
    }
    return YES;
}

// A visible thumbnail keeps the decoder active even when the clip is off air.
static void fireClip(MRInput *input)
{
    if (input.kind != MRInputKindVideoFile) return;
    obs_source_media_restart(input.source);
    obs_source_media_play_pause(input.source, false);
}

static void playLocalVideo(MRInput *input, BOOL cueFromStart)
{
    switch (obs_source_media_get_state(input.source)) {
        case OBS_MEDIA_STATE_PLAYING:
            if (cueFromStart) obs_source_media_restart(input.source);
            break;
        case OBS_MEDIA_STATE_PAUSED:
            obs_source_media_play_pause(input.source, false);
            break;
        case OBS_MEDIA_STATE_NONE:
        case OBS_MEDIA_STATE_STOPPED:
        case OBS_MEDIA_STATE_ENDED:
        case OBS_MEDIA_STATE_ERROR:
            obs_source_media_restart(input.source);
            break;
        case OBS_MEDIA_STATE_OPENING:
        case OBS_MEDIA_STATE_BUFFERING:
            break;
    }
}

// Shared clips may still be visible as a layer or through an overlay.
struct BCVisibleClip { obs_source_t *source; bool visible; };
static void findVisibleClip(obs_source_t *parent, obs_source_t *child, void *context)
{
    struct BCVisibleClip *clip = context;
    if (child == clip->source) clip->visible = true;
}

- (void)finishPendingPauses
{
    if (!_pendingPauses.count) return;
    for (MRInput *input in _pendingPauses.copy) {
        struct BCVisibleClip destination={input.source, false};
        if(self.programInput) obs_source_enum_active_tree(self.programInput.sceneSource,findVisibleClip,&destination);
        for(int i=0;i<kOverlays && !destination.visible;i++) if(_ovlInput[i])
            obs_source_enum_active_tree(_ovlInput[i].sceneSource,findVisibleClip,&destination);
        if(destination.visible) {[_pendingPauses removeObject:input];continue;}
        struct BCVisibleClip visible={input.source,false};
        obs_source_enum_active_tree(_transition,findVisibleClip,&visible);
        for(int i=0;i<kOverlays && !visible.visible;i++) obs_source_enum_active_tree(_ovlTrans[i],findVisibleClip,&visible);
        if(_run || visible.visible) continue;
        [_pendingPauses removeObject:input];
        if ((input.pauseAfterTransition || [input.triggers[@"out"] isEqual:@"Pausar"]) && obs_source_media_get_state(input.source)==OBS_MEDIA_STATE_PLAYING)
            obs_source_media_play_pause(input.source,true);
    }
    if (_pendingPauses.count && !_pauseCheckScheduled) {
        _pauseCheckScheduled=YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/60),dispatch_get_main_queue(),^{
            self->_pauseCheckScheduled=NO;[self finishPendingPauses];
        });
    }
}

- (void)activateInput:(MRInput *)input repeat:(BOOL)repeat
{
    if (!input) return;
    [_pendingPauses removeObject:input];
    NSString *action=input.triggers[@"in"];
    BOOL manual=[@[@"Reproducir",@"Reiniciar",@"Pausar",@"Stop"] containsObject:action ?: @""];
    if(input.kind==MRInputKindVideoFile && !manual && [input.settingsSnapshot[@"bcPlayOnTake"] boolValue]){
        if([input.settingsSnapshot[@"bcRestartOnTake"] boolValue]) fireClip(input);
        else playLocalVideo(input,NO);
    }
    if(!repeat || manual) [self runTrigger:@"in" input:input];
}

- (void)deactivateInput:(MRInput *)input
{
    if(!input || input==self.programInput)return;
    for(int i=0;i<kOverlays;i++) if(_ovlInput[i]==input)return;
    NSString *action=input.triggers[@"out"];
    BOOL pause=input.kind==MRInputKindVideoFile && [action isEqual:@"Pausar"];
    if(!pause)[self runTrigger:@"out" input:input];
    if(pause || (input.pauseAfterTransition && ![@[@"Reproducir",@"Reiniciar",@"Stop"] containsObject:action ?: @""]))
        [_pendingPauses addObject:input];
    [self finishPendingPauses];
}

- (NSUInteger)takeGeneration {return _takeGeneration;}
- (BOOL)podcastBusy {
    if(!_transition || _run || self.ftbActive || self.tbarActive)return YES;
    float t=obs_transition_get_time(_transition);
    return t>0 && t<1;
}
- (BOOL)performTake:(NSDictionary *)c input:(MRInput *)input
{
    if (!input) return NO;
    NSString *effect = c[@"effect"];
    uint32_t ms = [c[@"duration"] unsignedIntValue];
    BOOL stinger = [effect isEqual:@"Stinger"];
    NSString *path = stinger ? [self stingerPath:c] : nil;
    if (stinger && ![NSFileManager.defaultManager isReadableFileAtPath:path]) return NO;
    _takeGeneration++;
    [self finishRun];
    _tbarTarget = nil; _tbarFrom = nil;
    MRInput *old = self.programInput;
    if ([effect isEqual:@"Cut"] || !ms) obs_transition_set(_transition, input.sceneSource);
    else {
        if (![self selectTransition:transitionID(effect)]) return NO;
        if (stinger || ([effect isEqual:@"Merge"] && old && old != input)) {
            _run = [MRTransitionRun new];
            __weak MREngine *weakEngine = self;
            _run.finished = ^{ [weakEngine finishRun]; };
            BOOL ok = stinger ? [_run stinger:path to:input.sceneSource transition:_transition overlay:_stingerOverlay duration:ms cut:[c[@"cut"] unsignedIntValue]]
                              : [_run mergeFrom:old.scene to:input.scene transition:_transition duration:ms];
            if (!ok) {
                [self finishRun];
                if (stinger) return NO;
            }
        }
        if (!_run) obs_transition_start(_transition, OBS_TRANSITION_MODE_AUTO, ms, input.sceneSource);
    }
    self.programInput = input;
    if(old!=input)[self deactivateInput:old];
    if(old!=input || [c[@"fire"] boolValue])[self activateInput:input repeat:old==input];
    [self refreshFollow];
    if (self.previewInput == input) self.previewInput = old ?: input;
    return YES;
}

- (void)runTrigger:(NSString *)event input:(MRInput *)input
{
    NSString *action=input.triggers[event];
    if([action isEqual:@"Reproducir"]) {
        if (input.kind == MRInputKindVideoFile) playLocalVideo(input, NO);
        else obs_source_media_play_pause(input.source,false);
    }
    else if([action isEqual:@"Pausar"]) obs_source_media_play_pause(input.source,true);
    else if([action isEqual:@"Reiniciar"]) [self mediaRestart:input];
    else if([action isEqual:@"Stop"]) [self mediaStop:input];
    else if([action isEqual:@"Activar audio"]) [self setMuted:NO input:input];
    else if([action isEqual:@"Silenciar"]) [self setMuted:YES input:input];
}
- (BOOL)takeSlot:(NSString *)slot input:(MRInput *)input
{
    if ([slot isEqual:@"FTB"]) { [self fadeToBlack]; return YES; }
    NSMutableDictionary *options=[[self optionsForSlot:slot] mutableCopy];
    options[@"fire"]=@([slot isEqual:@"Cut"] || [slot isEqual:@"Quick Play"]);
    BOOL transfer=input && input==self.previewInput && [MREngine.generalSettings[@"followOverlays"] boolValue]
        && ([slot isEqual:@"Cut"] || [slot isEqual:@"Fade"]);
    if(![self performTake:options input:input])return NO;
    if(transfer)for(NSInteger ch=1;ch<=kOverlays;ch++){
        MRInput *prepared=[self previewOverlay:ch];
        if(!prepared)continue;
        // Only armed channels participate. Never toggle off a matching live overlay.
        if([self overlayInput:ch]!=prepared || [self overlayLeaving:ch])
            [self toggleOverlay:ch input:prepared transition:@{@"effect":slot,@"duration":options[@"duration"] ?: @(self.transitionMs)}];
        if([self overlayInput:ch]==prepared)_staged[ch-1]=nil;
    }
    return YES;
}
- (BOOL)tbarActive { return _tbarTarget != nil; }
- (BOOL)tbarSet:(float)t
{
    t = MAX(0, MIN(1, t));
    if (!_tbarTarget) {
        MRInput *target = self.previewInput;
        if (t <= 0 || !target || target == self.programInput) return NO;
        NSDictionary *c = [self optionsForSlot:@"Quick Play"];
        NSString *effect = c[@"effect"];
        if ([@[@"Cut", @"Stinger", @"Merge"] containsObject:effect ?: @"Cut"]) effect = @"Fade";
        [self finishRun];
        if (![self selectTransition:transitionID(effect)]) return NO;
        uint32_t ms = [c[@"duration"] unsignedIntValue] ?: self.transitionMs ?: 500;
        obs_transition_start(_transition, OBS_TRANSITION_MODE_MANUAL, ms, target.sceneSource);
        _tbarTarget = target; _tbarFrom = self.programInput;
    }
    obs_transition_set_manual_time(_transition, t);
    if (t >= 1) [self tbarComplete];
    return YES;
}
- (void)tbarComplete
{
    MRInput *input = _tbarTarget, *old = _tbarFrom;
    _tbarTarget = nil; _tbarFrom = nil;
    if (![self.inputs containsObject:input]) return;
    obs_transition_set(_transition, input.sceneSource);
    self.programInput = input;
    if (old != input) [self deactivateInput:old];
    [self activateInput:input repeat:old == input];
    [self refreshFollow];
    if (self.previewInput == input) self.previewInput = old ?: input;
}
- (void)tbarRelease:(float)t
{
    if (!_tbarTarget) return;
    if (t >= 1) { [self tbarSet:1]; return; }
    if (t <= 0) {   // vuelta al principio: se cancela y Programa sigue igual
        MRInput *old = _tbarFrom;
        _tbarTarget = nil; _tbarFrom = nil;
        obs_transition_set(_transition, [self.inputs containsObject:old] ? old.sceneSource : NULL);
    }
    // Entre 0 y 1 la mezcla se queda a medias, como una T-bar física.
}
- (void)cut { [self takeSlot:@"Cut" input:self.previewInput]; }
- (void)fade { [self takeSlot:@"Fade" input:self.previewInput]; }
- (void)transition:(NSString *)tid {
    [self performTake:@{@"effect":@{@"swipe_transition":@"Swipe", @"slide_transition":@"Slide", @"wipe_transition":@"Luma Wipe"}[tid] ?: @"Fade", @"duration":@(self.transitionMs)} input:self.previewInput];
}
- (void)quickPlay:(MRInput *)input { [self takeSlot:@"Quick Play" input:input]; }
- (void)cutTo:(MRInput *)input { [self performTake:@{@"effect":@"Cut",@"fire":@YES} input:input]; }

- (void)fadeToBlack
{
    NSDictionary *c = [self optionsForSlot:@"FTB"];
    NSString *tid = transitionID(c[@"effect"]);
    if (![tid isEqual:S(obs_source_get_id(_ftbTrans))]) {
        obs_source_t *next = obs_source_create_private(tid.UTF8String, "FTB", NULL);
        if (!next) return;
        obs_transition_set_size(next, pW, pH);
        obs_transition_set(next, self.ftbActive ? _black : NULL);
        obs_canvas_set_channel(_program, CH_FTB, next);
        obs_source_release(_ftbTrans);
        _ftbTrans = next;
    }
    self.ftbActive = !self.ftbActive;
    obs_source_t *target = self.ftbActive ? _black : NULL;
    if ([c[@"effect"] isEqual:@"Cut"]) obs_transition_set(_ftbTrans, target);
    else obs_transition_start(_ftbTrans, OBS_TRANSITION_MODE_AUTO, [c[@"duration"] unsignedIntValue], target);
}

// Overlays con rótulos animados (bc_motion): la primera pulsación lanza la entrada animada y la segunda la salida;
// la entrada se quita del overlay cuando termina su salida. Cada canal recuerda la última entrada que tuvo.
static NSInteger gOvlOutToken[kOverlays]; static BOOL gOvlLeaving[kOverlays];
static NSMapTable<NSNumber *, MRInput *> *gOvlMemory;
- (MRInput *)overlayMemory:(NSInteger)ch {
    MRInput *m = [gOvlMemory objectForKey:@(ch)];
    return [self.inputs containsObject:m] ? m : nil;
}
- (void)setOverlayMemory:(NSInteger)ch input:(MRInput *)input {
    if (!gOvlMemory) gOvlMemory = [NSMapTable strongToWeakObjectsMapTable];
    if (input) [gOvlMemory setObject:input forKey:@(ch)]; else [gOvlMemory removeObjectForKey:@(ch)];
}
- (BOOL)overlayLeaving:(NSInteger)ch { return ch >= 1 && ch <= kOverlays && gOvlLeaving[ch - 1]; }
- (void)renderPreview {
    obs_source_t *base=self.previewInput.sceneSource;
    if(base)obs_source_video_render(base);
    for(int i=0;i<kOverlays;i++){
        obs_source_t *layer=_staged[i].sceneSource;
        if(layer && layer!=base)obs_source_video_render(layer);
    }
}
- (MRInput *)previewOverlay:(NSInteger)ch {
    return ch>=1 && ch<=kOverlays ? _staged[ch-1] : nil;
}
- (void)stageOverlay:(NSInteger)ch input:(MRInput *)input {
    if(ch<1 || ch>kOverlays || (input && ![self.inputs containsObject:input]))return;
    _staged[ch-1]=(_staged[ch-1]==input)?nil:input;
}
- (BOOL)compactOverlays {
    if([MREngine.generalSettings[@"overlayCount"] intValue]!=4)return NO;
    for(int i=4;i<kOverlays;i++)if(_staged[i] || _ovlInput[i])return NO;
    return YES;
}
// Botones centrales 1–8: si el canal está en el aire, lo saca; si no, pone la última entrada que tuvo (o la de Previo).
- (void)pressOverlay:(NSInteger)ch
{
    if (ch < 1 || ch > kOverlays) return;
    MRInput *cur = [self overlayInput:ch];
    if (cur) { [self toggleOverlay:ch input:cur]; return; }
    MRInput *use = [self overlayMemory:ch] ?: self.previewInput;
    if (use) [self toggleOverlay:ch input:use];
}
- (void)toggleOverlay:(NSInteger)ch input:(MRInput *)input {
    [self toggleOverlay:ch input:input transition:nil];
}
- (void)toggleOverlay:(NSInteger)ch input:(MRInput *)input transition:(NSDictionary *)linked
{
    if (ch < 1 || ch > kOverlays || !input) return;
    int i = (int)ch - 1;
    MRInput *cur = _ovlInput[i];
    BOOL motionCur = cur && BCIsMotion(cur.source), motionNew = BCIsMotion(input.source);
    if (cur == input && motionCur) {
        if (gOvlLeaving[i]) { gOvlLeaving[i] = NO; gOvlOutToken[i]++; BCMotionCommand(cur.source, @"in"); return; }   // pulsado durante la salida: vuelve a entrar
        double d = BCMotionOutDuration(cur.source);
        if (d > 0.01) {
            gOvlLeaving[i] = YES; NSInteger token = ++gOvlOutToken[i]; BCMotionCommand(cur.source, @"out");
            __weak MRInput *weakCur = cur;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((d + .06) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (gOvlOutToken[i] != token || !gOvlLeaving[i]) return;
                gOvlLeaving[i] = NO;
                if (self->_ovlInput[i] == weakCur && weakCur) [self applyOverlay:ch input:weakCur cut:YES];
            });
            return;
        }
    }
    if (gOvlLeaving[i]) { gOvlLeaving[i] = NO; gOvlOutToken[i]++; }
    BOOL putting = cur != input;
    [self applyOverlay:ch input:input cut:motionNew || motionCur transition:linked];   // el rótulo anima solo: sin fundido del overlay
    if (putting) { [self setOverlayMemory:ch input:input]; if (motionNew) BCMotionCommand(input.source, @"in"); }
}
- (void)applyOverlay:(NSInteger)ch input:(MRInput *)input cut:(BOOL)forceCut {
    [self applyOverlay:ch input:input cut:forceCut transition:nil];
}
- (void)applyOverlay:(NSInteger)ch input:(MRInput *)input cut:(BOOL)forceCut transition:(NSDictionary *)linked
{
    int i = (int)ch - 1;
    BOOL on = _ovlInput[i] == input;
    NSDictionary *settings=linked ?: MREngine.generalSettings[[NSString stringWithFormat:@"overlay%ld",(long)ch]];
    NSString *effect=settings[@"effect"] ?: @"Fade";
    NSString *tid=transitionID(effect);
    if(![S(obs_source_get_id(_ovlTrans[i])) isEqual:tid]) {
        obs_source_t *next=obs_source_create_private(tid.UTF8String,"Overlay",NULL);
        if(!next) return;
        obs_transition_set_size(next,pW,pH); obs_transition_set(next,_ovlInput[i].sceneSource);
        obs_canvas_set_channel(_program,CH_OVL1+i,next); obs_source_release(_ovlTrans[i]); _ovlTrans[i]=next;
    }
    MRInput *previous=_ovlInput[i];
    _ovlInput[i]=on ? nil : input;
    [self refreshFollow];
    if([effect isEqual:@"Cut"] || forceCut) obs_transition_set(_ovlTrans[i],_ovlInput[i].sceneSource);
    else obs_transition_start(_ovlTrans[i],OBS_TRANSITION_MODE_AUTO,[settings[@"duration"] unsignedIntValue] ?: 300,_ovlInput[i].sceneSource);
    if(previous.kind==MRInputKindVideoFile) [self deactivateInput:previous];
    if(!on && input.kind==MRInputKindVideoFile) [self activateInput:input repeat:NO];
}

- (MRInput *)overlayInput:(NSInteger)ch { return (ch >= 1 && ch <= kOverlays) ? _ovlInput[ch - 1] : nil; }

#pragma mark Audio

- (void)setVolume:(float)mul input:(MRInput *)input { obs_source_set_volume(input.externalAudio ?: input.source, mul); [self refreshHeadphones]; }
- (float)volumeOf:(MRInput *)input { return obs_source_get_volume(input.externalAudio ?: input.source); }
- (void)setMuted:(BOOL)m input:(MRInput *)input
{
    BOOL silentCamera = input.kind == MRInputKindCamera && !input.externalAudio &&
        input.settingsDict[@"enable_audio"] && ![input.settingsDict[@"enable_audio"] boolValue];
    obs_source_set_muted(input.externalAudio ?: input.source, m || silentCamera);
    [self refreshHeadphones];
}
- (BOOL)isMuted:(MRInput *)input { return obs_source_muted(input.externalAudio ?: input.source); }

- (void)setBusPeak:(size_t)bus left:(float)l right:(float)r {
    if(!bus) {self.masterPeakL=l;self.masterPeakR=r;}
    else if(bus<BCBusCount){_auxPeaks[bus-1][0]=l;_auxPeaks[bus-1][1]=r;}
}
- (float)busPeak:(NSUInteger)bus right:(BOOL)right {
    if(!bus) return right?self.masterPeakR:self.masterPeakL;
    return bus<BCBusCount?_auxPeaks[bus-1][right?1:0]:-96;
}
// Auriculares (como en vMix): sin Solo suenan las entradas marcadas para auriculares,
// con su fader, su volumen propio de auriculares, Mute y Follow. Con Solo activo
// solo suenan las entradas en Solo (AFL tras el fader, PFL antes), aunque estén silenciadas.
- (BOOL)anySolo { if(_soloBuses) return YES; for(MRInput *i in self.inputs) if(i.soloActive) return YES; return NO; }
- (float)headphoneGain:(MRInput *)i solo:(BOOL)solo {
    float g;
    if(solo) g=i.soloPFL?1:[self volumeOf:i];
    else g=([self isMuted:i] || ![self followAllows:i])?0:[self volumeOf:i]*i.headphonesVolume;
    return g*self.headphonesVolume;
}
- (void)refreshMonitoring {
    BOOL solo=[self anySolo];
    for(MRInput *i in self.inputs) if(i.volmeter) {
        BOOL listen=solo?i.soloActive:i.monitorWhenIdle;
        float gain=[self headphoneGain:i solo:solo];
        if(!listen) i.cue=nil;
        else if(i.cue) [i.cue setGain:gain];
        else i.cue=[[BCSoloMonitor alloc] initWithSource:i.audioSource gain:gain];
    }
    // Máster y buses en auriculares: con Solo activo solo los que están en AFL.
    if(!_busCues) _busCues=[NSMutableDictionary dictionary];
    for(NSUInteger bus=0;bus<BCBusCount;bus++){
        BOOL listen=solo?(_soloBuses>>bus)&1:(_hpBuses>>bus)&1;
        if(!listen) [_busCues removeObjectForKey:@(bus)];
        else if(_busCues[@(bus)]) [_busCues[@(bus)] setGain:self.headphonesVolume];
        else { BCBusMonitor *m=[[BCBusMonitor alloc] initWithMix:bus gain:self.headphonesVolume]; if(m) _busCues[@(bus)]=m; }
    }
}
- (void)discardStaleCues {
    for(MRInput *i in self.inputs)[i.cue discardBacklog];
    for(BCBusMonitor *m in _busCues.allValues)[m discardBacklog];
}
- (void)refreshHeadphones {
    BOOL solo=[self anySolo];
    for(MRInput *i in self.inputs) if(i.cue) [i.cue setGain:[self headphoneGain:i solo:solo]];
    for(BCBusMonitor *m in _busCues.allValues) [m setGain:self.headphonesVolume];
}
- (BOOL)isBusMuted:(NSUInteger)bus { return bus<BCBusCount && (_mutedBuses>>bus)&1; }
- (BOOL)busInHeadphones:(NSUInteger)bus { return bus<BCBusCount && (_hpBuses>>bus)&1; }
- (BOOL)busSoloActive:(NSUInteger)bus { return bus<BCBusCount && (_soloBuses>>bus)&1; }
- (uint32_t)audibleBuses:(uint32_t)mixers { return mixers & ~_mutedBuses; }
- (void)setBus:(NSUInteger)bus muted:(BOOL)muted {
    if(bus>=BCBusCount) return;
    if(muted) _mutedBuses|=1u<<bus; else _mutedBuses&=~(1u<<bus);
    // Un bus silenciado deja de recibir a todas las entradas (sus envíos se conservan).
    for(MRInput *i in self.inputs) if(i.volmeter) [self updateMixersFor:i];
    [BCSoundboard.shared rerouteAll];
}
- (void)toggleBusHeadphones:(NSUInteger)bus {
    if(bus>=BCBusCount) return;
    _hpBuses^=1u<<bus; [self refreshMonitoring];
}
- (void)toggleBusSolo:(NSUInteger)bus additive:(BOOL)additive {
    if(bus>=BCBusCount) return;
    BOOL enable=!((_soloBuses>>bus)&1);
    if(!additive){
        // Solo exclusivo: se apagan los demás solos (de buses y de entradas).
        if(_soloBuses&~(1u<<bus)) enable=YES;
        for(MRInput *i in self.inputs) if(i.soloActive){ i.soloActive=NO; enable=YES; }
        _soloBuses=0;
    }
    if(enable) _soloBuses|=1u<<bus; else _soloBuses&=~(1u<<bus);
    [self refreshMonitoring];
}
- (void)setHeadphonesVolume:(float)v {
    _headphonesVolume=MAX(0,MIN(1.4f,v));
    [self refreshHeadphones];
}
- (void)applyAudioOutputs { [BCBusOutputs.shared apply:MREngine.generalSettings]; }
- (void)toggleSolo:(MRInput *)input additive:(BOOL)additive {
    if(!input.volmeter) return;
    BOOL enable=!input.soloActive;
    if(!additive) {
        for(MRInput *i in self.inputs) if(i!=input && i.soloActive){enable=YES;i.soloActive=NO;}
        if(_soloBuses){ enable=YES; _soloBuses=0; }
    }
    input.soloActive=enable;
    [self refreshMonitoring];
}
- (void)refreshFollow {
    for(MRInput *i in self.inputs) if(i.followProgram && i.volmeter) [self updateMixersFor:i];
    [self refreshHeadphones];
}
static BOOL audibleIn(MRInput *scene,MRInput *input) {
    if(scene==input) return YES;
    for(NSDictionary *slot in scene.layers.allValues)
        if([slot[@"visible"] boolValue] && [slot[@"input"] integerValue]==input.number)return YES;
    return NO;
}
// Follow (mezcla automática): la entrada solo abre sus envíos si está en Programa, como capa visible u overlay.
- (BOOL)followAllows:(MRInput *)input {
    if(!input.followProgram || audibleIn(self.programInput,input)) return YES;
    for(int i=0;i<kOverlays;i++) if(audibleIn(_ovlInput[i],input)) return YES;
    return NO;
}
// Pista 1 = Master, 2 = Bus A, 3 = Bus B, 4 = Bus C, 5 = Bus D, 6 = Bus E.
- (void)updateMixersFor:(MRInput *)input
{
    uint32_t m = input.buses & 63 & ~_mutedBuses;
    if(![self followAllows:input]) m=0;
    obs_source_set_audio_mixers(input.externalAudio ?: input.source, m);
}

#pragma mark Encoders helpers

static const char *find_encoder(const char *codec, bool preferHW)
{
    const char *id, *best = NULL;
    for (size_t i = 0; obs_enum_encoder_types(i, &id); i++) {
        const char *c = obs_get_encoder_codec(id);
        if (!c || strcmp(c, codec) != 0 || obs_get_encoder_type(id) != OBS_ENCODER_VIDEO)
            continue;
        const char *dn = obs_encoder_get_display_name(id);
        // Por id (los nombres visibles van traducidos): appleproreshw / .ave. = hardware de Apple Silicon
        bool hw = strstr(id, "hw.") || strstr(id, ".ave.") ||
                  (dn && (strcasestr(dn, "hardware") || strcasestr(dn, "por hardware")));
        if (!best || (preferHW && hw))
            best = id;
        if (preferHW && hw)
            break;
    }
    return best;
}

- (BOOL)hardwareAVC {
    const char *encoder=find_encoder("h264",true);
    if(!encoder)return NO;
    const char *label=obs_encoder_get_display_name(encoder);
    return strstr(encoder,".ave.") || strstr(encoder,"hw.") || (label && strcasestr(label,"hardware"));
}
static obs_encoder_t *make_prores(NSString *name, int fourcc, video_t *video)
{
    const char *id = find_encoder("prores", true);
    if (!id) return NULL;
    MRLog(@"ProRes %@ con %s", name, id);
    obs_data_t *s = obs_data_create();
    obs_data_set_int(s, "codec_type", fourcc);
    obs_encoder_t *e = obs_video_encoder_create(id, name.UTF8String, s, NULL);
    obs_data_release(s);
    if (!e) return NULL;
    obs_encoder_set_preferred_video_format(e, VIDEO_FORMAT_P216);
    obs_encoder_set_video(e, video);
    return e;
}

static obs_encoder_t *make_pcm(NSString *name, audio_t *audio, size_t mix)
{
    obs_encoder_t *a = obs_audio_encoder_create("ffmpeg_pcm_s24le", name.UTF8String, NULL, mix, NULL);
    if (a) obs_encoder_set_audio(a, audio);
    return a;
}

static const int kProRes422 = 'apcn', kProRes422LT = 'apcs';

static obs_encoder_t *fileVideo(NSString *profile, NSString *name, video_t *video, BOOL high, NSInteger rate, NSString *avc, BOOL paired, NSUInteger seconds)
{
    if (![profile hasSuffix:@"/ MP4"]) {
        int type=[profile isEqual:@"ProRes 422 LT"] ? kProRes422LT : [profile isEqual:@"ProRes 422 HQ"] ? 'apch' : [profile isEqual:@"ProRes 422 Proxy"] ? 'apco' : kProRes422;
        return make_prores(name,type,video);
    }
    const char *id=find_encoder([profile isEqual:@"HEVC / MP4"]?"hevc":"h264",true);
    if (!id) return NULL;
    obs_data_t *s=obs_data_create();
    obs_data_set_string(s,"rate_control","CBR"); obs_data_set_int(s,"bitrate",rate>0 ? rate : (high ? 20000 : 10000));
    // The two crops can choose different B-frame patterns. In dual mode
    // encode in presentation order so draining one never extends its tail.
    obs_data_set_int(s,"bc_block_seconds",seconds);
    if(paired || seconds) obs_data_set_bool(s,"bframes",false);
    if([profile isEqual:@"H.264 / MP4"] && [BCProfiles() containsObject:avc] && ![avc isEqual:@"auto"])
        obs_data_set_string(s,"profile",avc.UTF8String);
    obs_data_set_int(s,"keyint_sec",2);
    obs_encoder_t *v=obs_video_encoder_create(id,name.UTF8String,s,NULL);
    obs_data_release(s); if(v) obs_encoder_set_video(v,video); return v;
}

static obs_encoder_t *fileAudio(BOOL mp4, NSString *name, audio_t *audio, size_t mix)
{
    if (!mp4) return make_pcm(name,audio,mix);
    obs_data_t *s=obs_data_create(); obs_data_set_int(s,"bitrate",192);
    obs_encoder_t *a=obs_audio_encoder_create("ffmpeg_aac",name.UTF8String,s,mix,NULL);
    obs_data_release(s); if(a) obs_encoder_set_audio(a,audio); return a;
}


// Separate, temporary video and audio encoders. Never touches REC, ISO, presets or lastRecordingPath.
- (obs_output_t *)newStudioSampleAt:(NSString *)path bus:(NSUInteger)bus
{
    if (!self.started || !_program || bus>=BCBusCount || self.recording || self.multicorderActive || self.streaming) return NULL;
    obs_output_t *out=BCCreateFileOutput(path,0,"studio_sample");
    if(!out) return NULL;
    obs_encoder_t *v=fileVideo(@"H.264 / MP4",@"studio_video",obs_canvas_get_video(_program),NO,0,nil,NO,0);
    obs_encoder_t *a=fileAudio(YES,@"studio_audio",obs_get_audio(),bus);
    if(v && a){
        // The rehearsal is for monitoring, not a second UHD master.
        if(video_output_get_height(obs_canvas_get_video(_program))>1080) {
            obs_encoder_set_scaled_size(v,1920,1080);
            obs_encoder_set_gpu_scale_type(v,OBS_SCALE_BICUBIC);
        }
        obs_output_set_video_encoder(out,v);
        obs_output_set_audio_encoder(out,a,0);
    }
    BOOL ok=v && a && obs_output_start(out);
    if(v) obs_encoder_release(v);
    if(a) obs_encoder_release(a);
    if(!ok){obs_output_release(out);return NULL;}
    return out;
}

- (NSString *)stampedPath:(NSString *)suffix
{
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyyMMdd_HHmmss_SSS";
    return [self.recordDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_%@.mov", (_multiStamp ?: [df stringFromDate:[NSDate date]]), suffix]];
}

#pragma mark Grabación de programa

static BOOL BCRecordingDirectoryReady(NSString *dir) {
    BOOL folder=NO;
    return dir.isAbsolutePath && [NSFileManager.defaultManager fileExistsAtPath:dir isDirectory:&folder]
        && folder && [NSFileManager.defaultManager isWritableFileAtPath:dir];
}

- (BOOL)startRecording:(NSString **)err
{
    if(_closingRecording){if(err)*err=BCTr(@"Guardando los archivos de grabación…");return NO;}
    if (self.recording) return YES;
    if (![self prepareRecording:err]) return NO;
    _recJournal=[BCRecordingJournal begin:@[self.lastRecordingPath] blocks:[self.recordSettings[@"segmentMinutes"] integerValue]>0 reference:_recOut];
    if([self startPreparedRecording:err])return YES;
    [_recJournal cancel]; _recJournal=nil; return NO;
}

- (BOOL)prepareRecording:(NSString **)err
{
    if (_recOut) return YES;
    if (!BCRecordingDirectoryReady(self.recordDir)) {
        if (err) *err=BCTr(@"La carpeta de grabación no está disponible para escritura.");
        return NO;
    }
    video_t *pv = obs_canvas_get_video(_program);
    NSDictionary *options = self.recordSettings;
    BOOL high=[options[@"quality"] isEqual:@"Alta"];
    NSString *profile=_multiPreparing ? MREngine.generalSettings[@"pgmFormat"] :
        [MREngine.fileFormats containsObject:options[@"format"]] ? options[@"format"] : [options[@"format"] isEqual:@"MP4"] ? @"H.264 / MP4" : high ? @"ProRes 422 HQ" : @"ProRes 422";
    BOOL mp4=[profile hasSuffix:@"/ MP4"];
    NSString *path=[self stampedPath:@"PGM"];
    if (mp4) path=[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"mp4"];
    BOOL uhd=!_multiPreparing && [options[@"resolution"] intValue]==2160 && outputHeight<2160;
    NSUInteger seconds=BCBlockSeconds([options[@"segmentMinutes"] unsignedIntegerValue]*60);
    _recV=fileVideo(profile,@"rec_video",pv,high,[options[@"fileKbps"] integerValue],options[@"avcProfile"],NO,seconds);
    if(_recV && uhd){
        // 4K UHD: el Programa se escala en la GPU (Lanczos) y se graba a 3840 × 2160.
        obs_encoder_set_scaled_size(_recV,3840,2160); obs_encoder_set_gpu_scale_type(_recV,OBS_SCALE_LANCZOS);
        if(mp4 && ![options[@"fileKbps"] integerValue]){ obs_data_t *vs=obs_encoder_get_settings(_recV); obs_data_set_int(vs,"bitrate",high?80000:45000); obs_encoder_update(_recV,vs); obs_data_release(vs); }
        MRLog(@"Grabación de Programa en 4K UHD (3840 × 2160, %@)",profile);
    }
    NSUInteger recBus=[BCBusOutputs.busNames indexOfObject:options[@"audioBus"] ?: @"Master"];
    _recA=fileAudio(mp4,@"rec_audio",obs_get_audio(),recBus==NSNotFound?0:recBus);
    
    path=BCSequenceStart(path,seconds);
    _recOut=BCCreateFileOutput(path,seconds,"rec_pgm");
    if (!_recV || !_recA || !_recOut) {
        if (err) *err = BCTr(@"No se pudo preparar el formato de grabación.");
        [self releaseRecording];
        return NO;
    }
    obs_output_set_video_encoder(_recOut, _recV);
    obs_output_set_audio_encoder(_recOut, _recA, 0);
    self.lastRecordingPath = path;
    return YES;
}

- (BOOL)missingAudioDevice {
    uint64_t last=__atomic_load_n(&lastMissingDevice,__ATOMIC_RELAXED);
    return last && clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-last<6000000000ULL;
}

- (BOOL)recordFailed { return self.programFailed || self.isoFailed; }
static void recordingStopped(void *ctx, calldata_t *data)
{
    if (calldata_int(data,"code") != OBS_OUTPUT_SUCCESS) ((__bridge MREngine *)ctx).programFailed=YES;
}
static void isoStopped(void *ctx, calldata_t *data)
{
    if (calldata_int(data,"code") != OBS_OUTPUT_SUCCESS) ((__bridge MREngine *)ctx).isoFailed=YES;
}
- (void)refreshRecordingState
{
    if(_closingRecording)return;
    for(BCWaveRecorder *wave in _waves) if(wave.failed) self.isoFailed=YES;
    // An independently started program recording must survive a bad ISO, and vice versa.
    if (self.multicorderActive && (self.isoFailed || (_multiOwnsProgram && self.programFailed)))
        [self stopMultiCorder];
    if (self.programFailed && self.recording) [self stopRecording];
}
- (BOOL)startPreparedRecording:(NSString **)err
{
    self.programFailed=NO;
    if (!self.multicorderActive) self.isoFailed=NO;
    _recSkippedStart=video_output_get_skipped_frames(obs_canvas_get_video(_program));
    signal_handler_connect(obs_output_get_signal_handler(_recOut),"stop",recordingStopped,(__bridge void *)self);
    NSString *path = self.lastRecordingPath;
    if (!obs_output_start(_recOut)) {
        if (err) *err = [NSString stringWithFormat:BCTr(@"La grabación no arrancó: %s"), obs_output_get_last_error(_recOut) ?: "?"];
        [self releaseRecording];
        return NO;
    }
    _recordStart = NSProcessInfo.processInfo.systemUptime;
    _recordActivity=[NSProcessInfo.processInfo beginActivityWithOptions:(NSActivityUserInitiated|NSActivityLatencyCritical) reason:@"Boig Caster Pro · REC"];
    _recordingGeneration++;
    self.recording = YES;
    MRLog(@"REC programa -> %@", path);
    return YES;
}

- (void)stopRecording
{
    if (!_recOut || _closingRecording) return;
    obs_output_stop(_recOut);
    for (int i = 0; i < 200 && obs_output_active(_recOut); i++)
        usleep(20000);
    if(obs_output_active(_recOut)) {
        self.programFailed=YES;
        obs_output_force_stop(_recOut);
    }
    [_recJournal finishWithDrops:[self programDrops] failed:self.programFailed];
    _recJournal=nil;
    [self releaseRecording];
    MRLog(@"REC programa detenido");
}

- (void)releaseRecording
{
    if (_recOut) signal_handler_disconnect(obs_output_get_signal_handler(_recOut),"stop",recordingStopped,(__bridge void *)self);
    obs_output_release(_recOut);
    obs_encoder_release(_recV);
    obs_encoder_release(_recA);
    _recOut = NULL;
    _recV = _recA = NULL;
    if(_recordActivity){ [NSProcessInfo.processInfo endActivity:_recordActivity]; _recordActivity=nil; }
    self.recording = NO;
    _recordStart = 0;
}

#pragma mark Emisión

- (BOOL)streaming
{
    for (MRStreamOutput *out in self.streams) if (out.busy) return YES;
    return NO;
}
- (BOOL)startStream:(NSInteger)index server:(NSString *)server key:(NSString *)key settings:(NSDictionary *)settings error:(NSString **)err
{
    if (index < 0 || index >= (NSInteger)self.streams.count || !_program) return NO;
    if ([settings[@"encoder"] isEqual:@"auto"])
        settings=[[BCLoadPlan forEngine:self target:BCLoadStream stream:settings] resolve:settings];
    [BCRecordingRescue interrupt];
    [BCHighlights interrupt];
    __atomic_store_n(&broadcastLogging, 1, __ATOMIC_RELEASE);
    return [self.streams[index] startOn:obs_canvas_get_video(_program) server:server key:key settings:settings error:err];
}
- (BOOL)startStreamingServer:(NSString *)server key:(NSString *)key error:(NSString **)err
{
    return [self startStream:0 server:server key:key settings:self.streams[0].settings error:err];
}
- (void)stopStreaming { for (MRStreamOutput *out in self.streams) [out stop]; }
- (NSUInteger)recordingGeneration { return _recordingGeneration; }
- (NSArray<NSNumber *> *)recordByteCounts {
    NSMutableArray *a=[NSMutableArray array];
    if(self.recording && _recOut)[a addObject:@(obs_output_get_total_bytes(_recOut))];
    if(self.multicorderActive){
        for(NSValue *o in _isoOutputs)[a addObject:@(obs_output_get_total_bytes(o.pointerValue))];
        for(BCWaveRecorder *w in _waves)[a addObject:@(w.payloadBytes)];
    }
    return a;
}
- (BCEncoderWatch *)encodingWatch {
    if (!_encodingWatch) _encodingWatch=[BCEncoderWatch new];
    double now=NSProcessInfo.processInfo.systemUptime;
    if (now<_nextEncodingSample) return _encodingWatch;
    _nextEncodingSample=now+.23;
    [_encodingWatch beginFrame:obs_get_total_frames() late:obs_get_lagged_frames() fps:(double)fpsNum/fpsDen time:now];
    if (self.recording && !_closingRecording) [_encodingWatch observe:_recV group:self.streaming?BCTr(@"Programa y emisión"):BCTr(@"Programa")];
    if (self.multicorderActive && !_closingRecording) for (NSValue *v in _isoOutputs)
        [_encodingWatch observe:obs_output_get_video_encoder(v.pointerValue) group:@"MultiCorder"];
    for (MRStreamOutput *stream in self.streams) [stream observeEncoding:_encodingWatch recording:self.recording];
    [_encodingWatch finish];
    return _encodingWatch;
}
- (NSInteger)recordDrops
{
    NSInteger isoDrops=0;
    for (NSValue *v in _isoOutputs) isoDrops+=obs_output_get_frames_dropped(v.pointerValue);
    // Each ISO owns a fresh canvas. Count encoding lag per output, as for Program.
    if (self.multicorderActive) for (NSValue *v in _isoCanvases) {
        video_t *video=obs_canvas_get_video(v.pointerValue);
        if (video) isoDrops+=video_output_get_skipped_frames(video);
    }
    return isoDrops+[self programDrops];
}
- (NSInteger)programDrops {
    if (!_recOut) return 0;
    uint32_t skipped=video_output_get_skipped_frames(obs_canvas_get_video(_program));
    return obs_output_get_frames_dropped(_recOut) + (skipped>=_recSkippedStart ? skipped-_recSkippedStart : skipped);
}

#pragma mark MultiCorder

- (BOOL)startMultiCorder:(NSString **)err
{
    if(_closingRecording){if(err)*err=BCTr(@"Guardando los archivos de grabación…");return NO;}
    if (self.multicorderActive) return YES;
    self.isoFailed=NO;
    if (!self.recording) self.programFailed=NO;
    NSDictionary *options=MREngine.generalSettings;
    NSUInteger seconds=BCBlockSeconds([self.recordSettings[@"segmentMinutes"] unsignedIntegerValue]*60);
    BOOL audioBuses=NO;
    for(NSString *bus in BCBusOutputs.busNames) audioBuses|=[options[[@"wave" stringByAppendingString:bus]] boolValue];
    if (![self.multicorderInputs isSubsetOfSet:[NSSet setWithArray:[self.inputs valueForKey:@"number"]]]) {
        if(err) *err=BCTr(@"Faltan entradas de MultiCorder. Revisa la selección antes de grabar.");
        return NO;
    }
    if (!self.multicorderInputs.count && !audioBuses) {
        if (err) *err = BCTr(@"Marca al menos una entrada para el MultiCorder");
        return NO;
    }
    if (!BCRecordingDirectoryReady(self.recordDir)) {
        if (err) *err=BCTr(@"La carpeta de MultiCorder no está disponible para escritura.");
        return NO;
    }
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyyMMdd_HHmmss_SSS";
    NSString *stamp = [df stringFromDate:[NSDate date]];
    NSMutableArray *toStart = [NSMutableArray array], *paths=[NSMutableArray array];
    for (MRInput *inp in self.inputs) {
        if (![self.multicorderInputs containsObject:@(inp.number)])
            continue;
        NSString *cn=[NSString stringWithFormat:@"ISO%ld",(long)inp.number];
        // Camera with external sound: tap the selected CoreAudio source.
        // Browser/VDO.Ninja: tap this particular browser source. Never fall
        // back to Master, even for an input that has no audio device.
        obs_source_t *source = inp.externalAudio ?: inp.source;
        BOOL silentCamera = inp.kind == MRInputKindCamera && !inp.externalAudio &&
            inp.settingsDict[@"enable_audio"] && ![inp.settingsDict[@"enable_audio"] boolValue];
        if (silentCamera || !(obs_source_get_output_flags(source) & OBS_SOURCE_AUDIO)) source = NULL;
        MRISOAudio *audio = [[MRISOAudio alloc] initWithSource:source name:cn];
        NSString *safe = [[inp.title componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\\"]] componentsJoinedByString:@"-"];
        NSString *path = [self.recordDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_ISO%02ld_%@.mov", stamp, (long)inp.number, safe]];
        if([inp.isoFormat isEqual:@"WAV · solo audio"]) {
            NSString *wavePath=[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"wav"];
            BCWaveRecorder *wave=audio?[[BCWaveRecorder alloc] initWithAudio:audio.output mix:0 path:wavePath segmentSeconds:seconds]:nil;
            if(!wave) { if(err) *err=BCTr(@"No se pudo preparar la pista WAV."); [self releaseISOs]; return NO; }
            [_isoAudio addObject:audio]; [_waves addObject:wave]; continue;
        }
        NSDictionary *opts=BCIsoOptions(inp.isoOptions);
        NSString *mode=BCVerticalInput(inp)?opts[@"mode"]:@"wide";
        NSString *baseName=cn,*basePath=path;
        for(int vertical=0;vertical<2;vertical++){
            if([mode isEqual:vertical?@"wide":@"portrait"])continue;
            if(vertical){
                cn=[baseName stringByAppendingString:@"_9x16"];
                path=[basePath.stringByDeletingPathExtension stringByAppendingString:@"_9x16.mov"];
            }
            struct obs_video_info o = make_ovi(vertical?1080:pW,vertical?1920:pH);
            obs_canvas_t *c = obs_canvas_create_private(cn.UTF8String, &o, ACTIVATE);
            if (!c) {
                if (err) *err=BCTr(@"No se pudo preparar el lienzo de una ISO.");
                [self releaseISOs]; return NO;
            }
            obs_source_t *crop=vertical?BCPortraitSource(inp,opts):NULL;
            if(vertical&&!crop){
                obs_canvas_remove(c);obs_canvas_release(c);
                if(err)*err=BCTr(@"Espera a que haya imagen para grabar en vertical.");
                [self releaseISOs];return NO;
            }
            obs_canvas_set_channel(c, 0, vertical?crop:inp.sceneSource);
            if(crop)obs_source_release(crop);
            video_t *v = obs_canvas_get_video(c);
            obs_encoder_t *ve = fileVideo(inp.isoFormat,[cn stringByAppendingString:@"_v"],v,NO,[opts[vertical?@"verticalRate":@"rate"] integerValue],opts[@"profile"],[mode isEqual:@"dual"],seconds);
            BOOL mp4=[inp.isoFormat hasSuffix:@"/ MP4"];
            obs_encoder_t *ae = audio ? fileAudio(mp4,[cn stringByAppendingString:@"_a"], audio.output, 0) : NULL;
            if (mp4) path=[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"mp4"];
            path=BCSequenceStart(path,seconds);
            obs_output_t *out=BCCreateFileOutput(path,seconds,cn.UTF8String);
            if (!out || !ve || !ae) {
                obs_output_release(out); obs_encoder_release(ve); obs_encoder_release(ae);
                obs_canvas_set_channel(c,0,NULL); obs_canvas_remove(c); obs_canvas_release(c);
                if (err) *err=BCTr(@"No se pudo preparar la grabación de una ISO.");
                [self releaseISOs]; return NO;
            }
            obs_output_set_video_encoder(out, ve);
            obs_output_set_audio_encoder(out, ae, 0);
            signal_handler_connect(obs_output_get_signal_handler(out), "stop", isoStopped, (__bridge void *)self);
            if(_isoAudio.lastObject!=audio)[_isoAudio addObject:audio];
            [_isoCanvases addObject:[NSValue valueWithPointer:c]];
            [_isoOutputs addObject:[NSValue valueWithPointer:out]];
            [_isoEncoders addObject:[NSValue valueWithPointer:ve]];
            [_isoEncoders addObject:[NSValue valueWithPointer:ae]];
            [paths addObject:path];
            [toStart addObject:[NSValue valueWithPointer:out]];
            MRLog(@"MultiCorder: %@ -> %@", inp.title, path);
        }
    }
    NSArray *buses=BCBusOutputs.busNames;
    for(NSUInteger i=0;i<buses.count;i++) if([options[[@"wave" stringByAppendingString:buses[i]]] boolValue]) {
        NSString *path=[self.recordDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_Bus-%@.wav",stamp,buses[i]]];
        BCWaveRecorder *wave=[[BCWaveRecorder alloc] initWithAudio:obs_get_audio() mix:i path:path segmentSeconds:seconds];
        if(!wave) { if(err) *err=BCTr(@"No se pudo abrir la grabación WAV del bus."); [self releaseISOs]; return NO; } [_waves addObject:wave];
    }
    if (!toStart.count && !_waves.count) {
        if (err) *err = BCTr(@"Las entradas marcadas ya no están en la mesa.");
        return NO;
    }
    // El programa se graba también (si no está ya), para tener PGM + ISO con el mismo reloj.
    // Todo se prepara antes y se arranca seguido para que empiecen en el mismo fotograma.
    _multiStamp = stamp;
    _multiPreparing = YES;
    BOOL wasRecording = self.recording;
    BOOL includeProgram=![MREngine.generalSettings[@"pgmFormat"] isEqual:@"Desactivado"];
    _multiOwnsProgram=includeProgram && !wasRecording;
    BOOL pgm = !_multiOwnsProgram || [self prepareRecording:err];
    obs_encoder_group_t *group=NULL;
    if (pgm && toStart.count + _multiOwnsProgram > 1) {
        group=obs_encoder_group_create();
        pgm=group && (!_multiOwnsProgram || obs_encoder_set_group(_recV,group));
        for (NSValue *item in toStart)
            pgm=pgm && obs_encoder_set_group(obs_output_get_video_encoder(item.pointerValue),group);
        if (!pgm) {
            if (err) *err=BCTr(@"No se pudo preparar la grabación de una ISO.");
            if (_multiOwnsProgram) [self releaseRecording];
        }
    }
    _syncGroup=group;
    _multiPreparing = NO;
    _multiStamp = nil;
    if (!pgm) {
        [self releaseISOs];
        return NO;
    }
    obs_output_t *reference=_multiOwnsProgram ? _recOut : [toStart.firstObject pointerValue];
    if(_multiOwnsProgram)[paths insertObject:self.lastRecordingPath atIndex:0];
    for(BCWaveRecorder *wave in _waves) {
        [paths addObject:wave.firstPath];
        [wave synchronizeWith:reference];
    }
    _multiJournal=[BCRecordingJournal begin:paths blocks:seconds>0 reference:reference];
    for(BCWaveRecorder *wave in _waves) if(![wave start]) {
        if(err) *err=BCTr(@"No se pudo conectar una pista WAV."); [self releaseISOs]; if(_multiOwnsProgram) [self releaseRecording]; return NO;
    }
    if (_multiOwnsProgram && ![self startPreparedRecording:err]) {
        [self releaseISOs]; return NO;
    }
    for (NSValue *v in toStart)
        if (!obs_output_start(v.pointerValue)) {
            if (err) *err = [NSString stringWithFormat:BCTr(@"Una ISO no arrancó: %s"), obs_output_get_last_error(v.pointerValue) ?: "?"];
            [self releaseISOs];
            if (!wasRecording) [self stopRecording];
            return NO;
        }
    _multiActivity=[NSProcessInfo.processInfo beginActivityWithOptions:(NSActivityUserInitiated|NSActivityLatencyCritical) reason:@"Boig Caster Pro · MultiCorder"];
    _recordingGeneration++;
    self.multicorderActive = YES;
    return YES;
}

- (BOOL)multiOwnsProgram { return _multiOwnsProgram && self.multicorderActive; }

// The UI keeps ownership and the sources stay pinned until all writers finish.
// Polling, WAV draining and the muxer barrier must never run on the main queue.
- (void)finishCaptureInBackground:(BOOL)multi
{
    if (_closingRecording || (multi ? !self.multicorderActive : (!self.recording || self.multiOwnsProgram))) return;
    BOOL program=multi ? self.multiOwnsProgram : YES;
    NSArray *isos=multi ? _isoOutputs.copy : @[];
    NSArray *waves=multi ? _waves.copy : @[];
    obs_output_t *pg=program ? _recOut : NULL;
    NSInteger drops=multi ? self.recordDrops-(program?0:self.programDrops) : self.programDrops;
    _closingRecording=YES;
    _recordingGeneration++;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        if(pg) obs_output_stop(pg);
        for(NSValue *v in isos) obs_output_stop(v.pointerValue);
        for(BCWaveRecorder *wave in waves){[wave stop];if(wave.failed)self.isoFailed=YES;}
        NSArray *all=pg ? [isos arrayByAddingObject:[NSValue valueWithPointer:pg]] : isos;
        for(NSValue *v in all){
            obs_output_t *o=v.pointerValue;
            for(int n=0;n<1500 && obs_output_active(o);n++)usleep(20000);
            if(obs_output_active(o)){
                if(o==pg) self.programFailed=YES; else self.isoFailed=YES;
                obs_output_force_stop(o);
            }
            const char *idstr=obs_output_get_id(o);
            if(idstr && !strncmp(idstr,"boig_sequence_",14)){
                calldata_t cd={0};
                proc_handler_call(obs_output_get_proc_handler(o),"bc_wait_writer",&cd);
                calldata_free(&cd);
            }
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if(multi){
                [self->_waves removeAllObjects];
                [self releaseFinishedISOs];
                if(self->_multiActivity){ [NSProcessInfo.processInfo endActivity:self->_multiActivity];self->_multiActivity=nil; }
                self.multicorderActive=NO;
            }
            if(program){
                [self->_recJournal finishWithDrops:MAX(0,drops) failed:self.programFailed];
                self->_recJournal=nil;
                [self releaseRecording];
            }
            if(multi){
                [self->_multiJournal finishWithDrops:MAX(0,drops) failed:self.isoFailed||(program&&self.programFailed)];
                self->_multiJournal=nil; self->_multiOwnsProgram=NO;
            }
            self->_closingRecording=NO;
            [self discardStaleCues];
            MRLog(@"Finished recording writers");
        });
    });
}

- (void)stopMultiCorder
{
    if (!self.multicorderActive || _closingRecording) return;
    // Parar programa e ISO a la vez para que terminen en el mismo fotograma
    if (_multiOwnsProgram && _recOut) obs_output_stop(_recOut);
    NSInteger drops=self.recordDrops-(_multiOwnsProgram?0:self.programDrops);
    [self releaseISOs];
    if(_multiActivity){[NSProcessInfo.processInfo endActivity:_multiActivity];_multiActivity=nil;}
    self.multicorderActive = NO;
    if (_multiOwnsProgram) [self stopRecording];
    [_multiJournal finishWithDrops:MAX(0,drops) failed:self.isoFailed || (_multiOwnsProgram && self.programFailed)];
    _multiJournal=nil;
    _multiOwnsProgram=NO;
}

- (void)releaseISOs
{
    if(!self.multicorderActive){ [_multiJournal cancel]; _multiJournal=nil; }
    for (NSValue *v in _isoOutputs)
        obs_output_stop(v.pointerValue);
    for(BCWaveRecorder *wave in _waves) { [wave stop]; if(wave.failed) self.isoFailed=YES; } [_waves removeAllObjects];
    for (NSValue *v in _isoOutputs) {
        for (int i = 0; i < 200 && obs_output_active(v.pointerValue); i++)
            usleep(20000);
        if (obs_output_active(v.pointerValue)) {
            self.isoFailed=YES;
            obs_output_force_stop(v.pointerValue);
            // obs_output_destroy waits for encoder disconnection and muxer finalization.
        }
    }
    [self releaseFinishedISOs];
}
- (void)releaseFinishedISOs
{
    for (NSValue *v in _isoOutputs) {
        signal_handler_disconnect(obs_output_get_signal_handler(v.pointerValue), "stop", isoStopped, (__bridge void *)self);
        obs_output_release(v.pointerValue);
    }
    obs_encoder_group_destroy(_syncGroup); _syncGroup=NULL;
    for (NSValue *v in _isoEncoders)
        obs_encoder_release(v.pointerValue);
    for (NSValue *v in _isoCanvases) {
        obs_canvas_t *c = v.pointerValue;
        obs_canvas_set_channel(c, 0, NULL);
        obs_canvas_remove(c);
        obs_canvas_release(c);
    }
    [_isoOutputs removeAllObjects];
    [_isoEncoders removeAllObjects];
    [_isoCanvases removeAllObjects];
    [_isoAudio removeAllObjects];
}

- (obs_canvas_t *)programCanvas { return _program; }

#pragma mark Estado

- (NSString *)statusLine
{
    double fps = obs_get_active_fps();
    double rt = obs_get_average_frame_time_ns() / 1e6;
    uint32_t tot = obs_get_total_frames(), lag = obs_get_lagged_frames();
    int dropped = 0;
    dropped += (int)self.recordDrops;
    NSString *sdrop = @"";
    if (self.streaming) {
        NSInteger total = 0;
        for (MRStreamOutput *out in self.streams) total += out.dropped;
        sdrop = [NSString stringWithFormat:BCTr(@"  Stream perdidos: %ld"), (long)total];
    }
    return [NSString stringWithFormat:BCTr(@"%up%.2f   FPS: %.2f   Render: %.1f ms   Retrasados: %u/%u   Rec perdidos: %d%@"), outputHeight,(double)fpsNum/fpsDen,fps, rt,
                                      lag, tot, dropped, sdrop];
}

#pragma mark Presets

static NSString *saveFilters(obs_source_t *source)
{
    obs_data_array_t *filters=obs_source_backup_filters(source);
    obs_data_t *data=obs_data_create(); obs_data_set_array(data,"filters",filters);
    NSString *json=S(obs_data_get_json(data)); obs_data_array_release(filters); obs_data_release(data); return json;
}
static void loadFilters(obs_source_t *source, NSString *json)
{
    if (!json.length) return;
    obs_data_t *data=obs_data_create_from_json(json.UTF8String);
    obs_data_array_t *filters=obs_data_get_array(data,"filters");
    // libobs no añade un filtro si ya hay otro con el mismo nombre. Al recrear la entrada se crean de nuevo
    // las LUT de la casa (Sombra y Retoque, desactivadas), así que la versión guardada se perdía al abrir:
    // se quita antes la que ya exista para que mande lo guardado (activada, intensidad, orden).
    for (size_t k=0; filters && k<obs_data_array_count(filters); k++) {
        obs_data_t *item=obs_data_array_item(filters,k);
        obs_source_t *old=obs_source_get_filter_by_name(source,obs_data_get_string(item,"name"));
        if (old) { obs_source_filter_remove(source,old); obs_source_release(old); }
        obs_data_release(item);
    }
    if (filters) obs_source_restore_filters(source,filters);
    obs_data_array_release(filters); obs_data_release(data);
}
static void collectVisual(obs_source_t *parent,obs_source_t *filter,void *context) {
    if((obs_source_get_output_flags(filter)&OBS_SOURCE_VIDEO) && [@(obs_source_get_name(filter)) hasPrefix:@"BC "])
        [(__bridge NSMutableArray *)context addObject:@(obs_source_get_name(filter))];
}
- (void)copyAppearance:(MRInput *)from to:(MRInput *)target
{
    if(!from || !target || from==target) return;
    [target applyPosition:from.position];obs_source_set_deinterlace_mode(target.source,obs_source_get_deinterlace_mode(from.source));
    NSMutableArray *old=[NSMutableArray array],*ordered=[NSMutableArray array];
    obs_source_enum_filters(target.source,collectVisual,(__bridge void *)old);
    obs_source_enum_filters(from.source,collectVisual,(__bridge void *)ordered);
    for(NSString *key in old){
        obs_source_t *filter=obs_source_get_filter_by_name(target.source,key.UTF8String);
        if(filter)obs_source_filter_remove(target.source,filter);
        obs_source_release(filter);
    }
    for(NSString *key in ordered){
        obs_source_t *filter=obs_source_get_filter_by_name(from.source,key.UTF8String);
        obs_data_t *props=obs_source_get_settings(filter);
        obs_source_t *copy=obs_source_create_private(obs_source_get_id(filter),key.UTF8String,props);
        if(copy){obs_source_set_enabled(copy,obs_source_enabled(filter));obs_source_filter_add(target.source,copy);}
        obs_source_release(copy);obs_data_release(props);obs_source_release(filter);
    }
}
static NSString *kindName(MRInputKind k)
{
    return @[@"camera", @"video", @"image", @"colour", @"screen", @"browser", @"audio", @"title", @"srt", @"virtualSet"][k];
}

- (NSDictionary *)presetForPath:(NSString *)path
{
    NSMutableArray *ins = [NSMutableArray array];
    for (MRInput *i in self.inputs) {
        obs_data_t *s = obs_source_get_settings(i.source);
        obs_data_t *saved = obs_data_create();
        obs_data_apply(saved,s);
        if (i.markIn || i.markOut) obs_data_set_string(saved,"local_file",[i.settingsDict[@"local_file"] fileSystemRepresentation]);
        NSString *json = S(obs_data_get_json(saved));
        obs_data_release(saved);
        obs_data_release(s);
        [ins addObject:@{@"number": @(i.number), @"title": i.title, @"kind": kindName(i.kind), @"group":i.groupName ?: @"", @"markIn":@(i.markIn), @"markOut":@(i.markOut), @"obs_settings": json, @"layers":i.layers, @"triggers":i.triggers ?: @{}, @"pauseAfterTransition":i.pauseOverride ?: @(-1), @"position":i.position, @"isoFormat":i.isoFormat, @"isoOptions":i.isoOptions ?: @{},
                         @"filters":saveFilters(i.source), @"micFilters":i.externalAudio ? saveFilters(i.externalAudio) : @"",
                         @"mono":@((obs_source_get_flags(i.audioSource)&OBS_SOURCE_FLAG_FORCE_MONO)!=0), @"balance":@(obs_source_get_balance_value(i.audioSource)), @"sync":@(obs_source_get_sync_offset(i.audioSource)),
                         @"monitor":@(i.monitorWhenIdle), @"headphonesVolume":@(i.headphonesVolume), @"buses":@(i.buses), @"soloPFL":@(i.soloPFL), @"followProgram":@(i.followProgram), @"deinterlace":@(obs_source_get_deinterlace_mode(i.source)), @"listFiles": i.listFiles ?: @[], @"repeatList": @(i.repeatList), @"listIndex":@(i.listIndex),
                         @"volume": @([self volumeOf:i]), @"muted": @([self isMuted:i]),
                         @"busM": @(i.busMaster), @"busA": @(i.busA), @"busB": @(i.busB),
                         @"layer":@(i.layerInput.number), @"layerRight":@(i.layerRight),
                         @"multicorder": @([self.multicorderInputs containsObject:@(i.number)])}];
    }
    NSMutableDictionary *buttons = [_slotOptions mutableCopy];
    NSString *directory = [path.stringByDeletingLastPathComponent stringByAppendingString:@"/"];
    for (NSString *slot in _slotOptions) {
        NSMutableDictionary *options = [_slotOptions[slot] mutableCopy];
        NSString *file = options[@"file"];
        if ([file isKindOfClass:NSString.class] && [file hasPrefix:directory]) {
            options[@"file"] = [file substringFromIndex:directory.length];
            buttons[slot] = options;
        }
    }
    NSMutableDictionary *overlays=[NSMutableDictionary new];
    for(int channel=1;channel<=kOverlays;channel++)if([self overlayInput:channel])overlays[@(channel).stringValue]=@([self overlayInput:channel].number);
    NSMutableDictionary *memory=[NSMutableDictionary new];   // última entrada de cada overlay (botones centrales)
    for(int channel=1;channel<=kOverlays;channel++)if([self overlayMemory:channel])memory[@(channel).stringValue]=@([self overlayMemory:channel].number);
    NSDictionary *preset = @{@"overlays":overlays,@"overlayMemory":memory,@"ftb":@(self.ftbActive),@"busMute":@(_mutedBuses & ~1u),@"busHeadphones":@(_hpBuses),@"format": @"mesa-realizacion-preset", @"version": @1, @"inputs": ins,
                             @"preview": @(self.previewInput.number), @"program": @(self.programInput.number),
                             @"transitionMs": @(self.transitionMs), @"transitionButtons": buttons};
    return [BCPresetMedia relativeIfNeeded:preset directory:path.stringByDeletingLastPathComponent];
}

- (BOOL)savePresetTo:(NSString *)path {
    NSDictionary *preset=[self presetForPath:path];
    NSData *d = [NSJSONSerialization dataWithJSONObject:preset options:NSJSONWritingPrettyPrinted error:nil];
    return [d writeToFile:path atomically:YES];
}

- (nullable MRInput *)createInputFromEntry:(NSDictionary *)e
{
    NSArray *kinds = @[@"camera", @"video", @"image", @"colour", @"screen", @"browser", @"audio", @"title", @"srt", @"virtualSet"];
    NSUInteger k = [kinds indexOfObject:e[@"kind"]];
    if (k == NSNotFound) return nil;
    // Los sets virtuales se retiraron en la 0.5.18: las sesiones antiguas se abren sin ellos.
    if (k == MRInputKindVirtualSet) { MRLog(@"Entrada %@ '%@': set virtual retirado, se omite", e[@"number"], e[@"title"]); return nil; }
    NSData *sj = [e[@"obs_settings"] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *sd = sj ? [NSJSONSerialization JSONObjectWithData:sj options:0 error:nil] : nil;
    NSMutableDictionary *settings = [sd mutableCopy] ?: [NSMutableDictionary dictionary];
    if ([e[@"listFiles"] count]) {
        settings[@"mesaList"] = e[@"listFiles"];
        settings[@"mesaRepeat"] = e[@"repeatList"] ?: @NO;
    }
    NSInteger number = [e[@"number"] integerValue] ?: self.availableInputNumber;
    BOOL trimmed = k==MRInputKindVideoFile && ![e[@"listFiles"] count] && ([e[@"markIn"] longLongValue] || [e[@"markOut"] longLongValue]);
    NSString *original=settings[@"local_file"];
    if(trimmed)settings[@"local_file"]=@"";
    MRInput *i = [self addInputKind:(MRInputKind)k title:e[@"title"] settings:settings number:number];
    if (!i) return nil;
    if(trimmed && original.length) {
        NSMutableDictionary *snapshot=[i.settingsDict mutableCopy]; snapshot[@"local_file"]=original; i.settingsDict=snapshot;
        i.markIn=[e[@"markIn"] longLongValue];i.markOut=[e[@"markOut"] longLongValue];
        [self setRangeFor:i start:i.markIn end:i.markOut completion:^(NSString *error){if(error) MRLog(@"Recorte de %@: %@",i.title,error);}];
    }
    NSUInteger index=[e[@"listIndex"] unsignedIntegerValue];
    if(index && index<i.listFiles.count)[self playListItem:index input:i];
    i.groupName=e[@"group"] ?: @"";
    i.triggers=e[@"triggers"] ?: @{};
    NSNumber *pause = e[@"pauseAfterTransition"];
    if ([pause isEqual:@YES] || [pause isEqual:@NO]) i.pauseOverride = pause;
    if (e[@"position"]) [i applyPosition:e[@"position"]];
    i.isoOptions=BCIsoOptions(e[@"isoOptions"]);
    if ([MREngine.isoFormats containsObject:e[@"isoFormat"] ?: @""]) i.isoFormat=e[@"isoFormat"];
    loadFilters(i.source,e[@"filters"]); BCEnsureHouseLUTs(i); if (i.externalAudio) loadFilters(i.externalAudio,e[@"micFilters"]);
    BCVoiceCleanEnsure(i.audioSource);
    if ([e[@"mono"] boolValue]) obs_source_set_flags(i.audioSource,obs_source_get_flags(i.audioSource)|OBS_SOURCE_FLAG_FORCE_MONO);
    if (e[@"balance"]) obs_source_set_balance_value(i.audioSource,[e[@"balance"] floatValue]);
    obs_source_set_sync_offset(i.audioSource,[e[@"sync"] longLongValue]);
    i.soloPFL=[e[@"soloPFL"] boolValue]; i.followProgram=[e[@"followProgram"] boolValue];
    i.monitorWhenIdle=[e[@"monitor"] boolValue];
    obs_source_set_deinterlace_mode(i.source,[e[@"deinterlace"] intValue]);
    [self setVolume:[e[@"volume"] floatValue] input:i];
    [self setMuted:[e[@"muted"] boolValue] input:i];
    if (e[@"buses"]) i.buses = [e[@"buses"] unsignedIntValue] & 63;
    else { i.buses = 0; i.busMaster = [e[@"busM"] boolValue]; i.busA = [e[@"busA"] boolValue]; i.busB = [e[@"busB"] boolValue]; }
    i.headphonesVolume = e[@"headphonesVolume"] ? [e[@"headphonesVolume"] floatValue] : 1;
    if (i.volmeter) [self updateMixersFor:i];
    if ([e[@"multicorder"] boolValue]) [self.multicorderInputs addObject:@(i.number)];
    return i;
}

- (BOOL)loadPresetFrom:(NSString *)path
{
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) return NO;
    NSDictionary *p = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![p isKindOfClass:NSDictionary.class] || ![p[@"format"] isEqual:@"mesa-realizacion-preset"] || ![p[@"inputs"] isKindOfClass:NSArray.class]) return NO;
    if(self.multicorderActive) return NO;
    p=[BCPresetMedia resolve:p directory:path.stringByDeletingLastPathComponent]; if(!p) return NO;
    for (MRInput *i in [self.inputs copy]) [self removeInput:i];
    NSMutableDictionary *byOld = [NSMutableDictionary dictionary];
    for (NSDictionary *e in p[@"inputs"]) {
        MRInput *i = [self createInputFromEntry:e];
        if (!i) continue;
        byOld[@(i.number)] = i;
    }
    [self refreshMonitoring];
    for (NSDictionary *entry in p[@"inputs"]) {
        if ([entry[@"layers"] isKindOfClass:NSDictionary.class]) {
            MRInput *base=byOld[entry[@"number"]];
            for(NSString *slot in entry[@"layers"]) [self configureLayer:slot.integerValue onInput:base settings:entry[@"layers"][slot]];
            continue;
        }
        MRInput *layer = entry[@"layer"] ? byOld[entry[@"layer"]] : nil;
        if (layer) [self setMergeLayer:layer onInput:byOld[entry[@"number"]] right:[entry[@"layerRight"] boolValue]];
    }
    [self resetTransitionOptions];
    NSDictionary *buttons = p[@"transitionButtons"];
    if ([buttons isKindOfClass:NSDictionary.class])
        for (NSString *slot in buttons)
            if ([buttons[slot] isKindOfClass:NSDictionary.class]) {
                NSMutableDictionary *options = [buttons[slot] mutableCopy];
                NSString *file = options[@"file"];
                if ([file isKindOfClass:NSString.class] && file.length && !file.isAbsolutePath)
                    options[@"file"] = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:file];
                [self setOptions:options forSlot:slot];
            }
    self.transitionMs = [p[@"transitionMs"] unsignedIntValue] ?: 500;
    MRInput *pg = byOld[p[@"program"]];
    if (pg) [self performTake:@{@"effect":@"Cut"} input:pg];
    self.previewInput = byOld[p[@"preview"]];
    for(int channel=1;channel<=kOverlays;channel++){
        MRInput *item=byOld[p[@"overlays"][@(channel).stringValue] ?: @0];
        if(item)[self toggleOverlay:channel input:item];
    }
    for(int channel=1;channel<=kOverlays;channel++){
        MRInput *item=byOld[p[@"overlayMemory"][@(channel).stringValue] ?: @0];
        if(item)[self setOverlayMemory:channel input:item];
    }
    if(self.ftbActive!=[p[@"ftb"] boolValue])[self fadeToBlack];
    // Silencio de buses A–E y escucha de buses (el Master nunca se abre silenciado: no se corta una emisión por sorpresa).
    _mutedBuses=[p[@"busMute"] unsignedIntValue] & 62; _hpBuses=[p[@"busHeadphones"] unsignedIntValue] & 63; _soloBuses=0;
    for(MRInput *i in self.inputs) if(i.volmeter) [self updateMixersFor:i];
    [self refreshMonitoring];
    [self renumberInputsByPosition];   // el número de cada caja es su posición: 1, 2, 3…
    return YES;
}

@end

#pragma mark - MRVideoView

@interface MRVideoView ()
- (obs_source_t *)customSourceForDraw;
@end
@implementation MRVideoView {
    obs_source_t *_custom;
    obs_display_t *_display;
    uint64_t _previousFrame;
    NSInteger _presentationDrops;
}

- (instancetype)initWithFrame:(NSRect)frameRect
{
    return [super initWithFrame:frameRect];
}

- (void)drawRect:(NSRect)r
{
    [NSColor.blackColor setFill];
    NSRectFill(r);
}

- (NSInteger)presentationDrops { return __atomic_load_n(&_presentationDrops,__ATOMIC_RELAXED); }
- (void)countPresentation
{
    uint64_t frame=obs_get_video_frame_time(), interval=obs_get_frame_interval_ns();
    if (_previousFrame && frame>_previousFrame && interval) {
        uint64_t steps=(frame-_previousFrame+interval/2)/interval;
        if (steps>1) __atomic_add_fetch(&_presentationDrops,(NSInteger)(steps-1),__ATOMIC_RELAXED);
    }
    _previousFrame=frame;
}

static void draw_cb(void *param, uint32_t cx, uint32_t cy)
{
    MRVideoView *v = (__bridge MRVideoView *)param;
    MREngine *e = [MREngine shared];
    obs_source_t *src = NULL;
    if (v.mode == MRVideoViewInput) src = v.input.sceneSource;
    else if (v.mode == MRVideoViewCustom) src = [v customSourceForDraw];

    float vw=v.portrait?1080:kW,vh=v.portrait?1920:kH;
    float sx = (float)cx / vw, sy = (float)cy / vh, sc = MIN(sx, sy);
    int w = (int)(vw * sc), h = (int)(vh * sc);
    int x = ((int)cx - w) / 2, y = ((int)cy - h) / 2;

    gs_projection_push();
    gs_viewport_push();
    NSInteger rot = v.rotation; BOOL mh = v.mirrorH, mv = v.mirrorV, transformed = rot != 0 || mh || mv;
    if (transformed) {   // la imagen se gira y se refleja dentro de toda la vista
        BOOL turned = rot != 0; float rw = turned ? pH : pW, rh = turned ? pW : pH, fit = MIN((float)cx / rw, (float)cy / rh);
        gs_ortho(0.0f, (float)cx, 0.0f, (float)cy, -100.0f, 100.0f);
        gs_set_viewport(0, 0, (int)cx, (int)cy);
        gs_matrix_push();
        gs_matrix_translate3f(cx / 2.0f, cy / 2.0f, 0);
        if (turned) gs_matrix_rotaa4f(0, 0, 1, rot > 0 ? (float)M_PI_2 : -(float)M_PI_2);
        gs_matrix_scale3f(fit * (mh ? -1 : 1), fit * (mv ? -1 : 1), 1);
        gs_matrix_translate3f(-(float)pW / 2, -(float)pH / 2, 0);
    } else {
        gs_ortho(0.0f, v.portrait?1080:(float)pW, 0.0f, v.portrait?1920:(float)pH, -100.0f, 100.0f);
        gs_set_viewport(x, y, w, h);
    }
    if (v.measurePresentation) [v countPresentation];
#ifdef BC_STRESS_TEST
    if((v.portrait || v.mode==MRVideoViewInput) && src)v.previewFrames++;
#endif
    if (v.mode == MRVideoViewProgram) {
        obs_canvas_t *pc = [e programCanvas];
        if (pc) obs_render_canvas_texture(pc);
    } else if (src) {
        obs_source_video_render(src);
    }
    if(v.mode==MRVideoViewPreview)[e renderPreview];
    if (transformed) gs_matrix_pop();
    gs_viewport_pop();
    gs_projection_pop();
}

- (void)syncTileVisibility
{
    if(!_display || _mode!=MRVideoViewInput)return;
    // AppKit visibility must be read on the main thread. Leave the source
    // and audio routing active, changing only this thumbnail's OBS display.
    NSWindow *w=self.window;
    BOOL draw=w && w.isVisible && !w.isMiniaturized &&
        !self.isHiddenOrHasHiddenAncestor && !NSIsEmptyRect(self.visibleRect);
    // Layer-backed subviews can report their full visibleRect outside the clip view.
    NSClipView *clip=self.enclosingScrollView.contentView;
    if(draw && clip)draw=NSIntersectsRect([self convertRect:self.bounds toView:clip],clip.bounds);
    if(obs_display_enabled(_display)!=draw)obs_display_set_enabled(_display,draw);
}

- (void)createDisplayIfNeeded
{
    if (_display || !self.window || ![MREngine shared].started)
        return;
    NSSize sz = [self convertSizeToBacking:self.bounds.size];
    struct gs_init_data info = {0};
    info.window.view = self;
    info.cx = MAX(1, (uint32_t)sz.width);
    info.cy = MAX(1, (uint32_t)sz.height);
    info.format = GS_BGRA;
    info.zsformat = GS_ZS_NONE;
    _display = obs_display_create(&info, 0xFF101010);
    obs_display_add_draw_callback(_display, draw_cb, (__bridge void *)self);
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    if (self.window)
        dispatch_async(dispatch_get_main_queue(), ^{ [self createDisplayIfNeeded]; });
    else
        [self destroyDisplay];
}

- (void)destroyDisplay
{
    if (_display) {
        obs_display_remove_draw_callback(_display, draw_cb, (__bridge void *)self);
        obs_display_destroy(_display);
        _display = NULL;
    }
}

- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    if (_display) {
        NSSize sz = [self convertSizeToBacking:newSize];
        obs_display_resize(_display, MAX(1, (uint32_t)sz.width), MAX(1, (uint32_t)sz.height));
    }
}

- (void)dealloc { [self destroyDisplay]; obs_source_release(_custom); }
- (void)setCustomSource:(obs_source_t *)source {
    obs_source_t *old=_custom; _custom=source?obs_source_get_ref(source):NULL; _mode=MRVideoViewCustom;
    if(old){ obs_enter_graphics(); obs_leave_graphics(); obs_source_release(old); }
}
- (obs_source_t *)customSourceForDraw { return _custom; }
@end


@implementation MREngine (Media)
- (void)setRangeFor:(MRInput *)input start:(int64_t)start end:(int64_t)end completion:(void (^)(NSString *))done
{
    NSString *file=input.settingsDict[@"local_file"];
    if (!file.length || input.kind!=MRInputKindVideoFile || input.listFiles.count) {done(BCTr(@"Selecciona una entrada de archivo individual."));return;}
    NSUInteger generation=++input.rangeGeneration;
    void (^apply)(NSString *,NSString *)=^(NSString *path,NSString *error){
        if (![self.inputs containsObject:input] || generation!=input.rangeGeneration) {done(BCTr(@"La entrada ha cambiado."));return;}
        if (!path) {done(error);return;}
        input.markIn=start;input.markOut=end;
        obs_data_t *s=dict_to_data(@{@"local_file":path});
        enum obs_media_state state=obs_source_media_get_state(input.source);
        obs_source_update(input.source,s);obs_data_release(s);
        if(state==OBS_MEDIA_STATE_STOPPED || state==OBS_MEDIA_STATE_ENDED)
            obs_source_media_stop(input.source);
        else if(state==OBS_MEDIA_STATE_PAUSED) obs_source_media_play_pause(input.source,true);
        done(nil);
    };
    if (!start && !end) apply(file,nil);
    else {
        NSString *cache=NSSearchPathForDirectoriesInDomains(NSCachesDirectory,NSUserDomainMask,YES).firstObject;
        BCPrepareClip(file,start,end,[cache stringByAppendingPathComponent:@"com.iahoraquehago.mesa/Recortes"],apply);
    }
}

- (BOOL)slideGo:(NSInteger)index input:(MRInput *)input
{
    NSArray *slides = BCSlidePaths(input.settingsSnapshot);
    if (!slides.count) return NO;
    index = MAX(0, MIN((NSInteger)slides.count - 1, index));
    [self updateInput:input settings:@{@"file":slides[index], @"mesaSlideIndex":@(index)}];
    [NSNotificationCenter.defaultCenter postNotificationName:@"BCSlideChanged" object:input];
    return YES;
}
- (BOOL)slideStep:(NSInteger)delta input:(MRInput *)input
{
    return [self slideGo:[input.settingsSnapshot[@"mesaSlideIndex"] integerValue] + delta input:input];
}
- (MRInput *)activeSlidesInput
{
    BOOL (^isSlides)(MRInput *) = ^BOOL(MRInput *i){ return i && BCIsSlidesInput(i.settingsSnapshot); };
    if (isSlides(self.programInput)) return self.programInput;
    if (isSlides(self.previewInput)) return self.previewInput;
    // En Programa hay una composición o capas: la primera entrada de diapositivas que esté dentro.
    for (MRInput *i in self.inputs) if (isSlides(i)) {
        for (NSString *slot in self.programInput.layers) if ([self.programInput.layers[slot][@"input"] integerValue] == i.number) return i;
    }
    for (MRInput *i in self.inputs) if (isSlides(i)) return i;
    return nil;
}
- (void)mediaPlayPause:(MRInput *)input
{
    enum obs_media_state st = obs_source_media_get_state(input.source);
    if(st==OBS_MEDIA_STATE_PLAYING) obs_source_media_play_pause(input.source,true);
    else playLocalVideo(input,NO);
}
- (void)mediaRestart:(MRInput *)input {
    if(input.kind==MRInputKindVideoFile) fireClip(input);
    else obs_source_media_restart(input.source);
}
- (void)mediaStop:(MRInput *)input {
    if (!input.source || input.kind!=MRInputKindVideoFile) return;
    [_pendingPauses removeObject:input];
    for(int i=0;i<kOverlays;i++) if(_ovlInput[i]==input) {
        obs_transition_set(_ovlTrans[i],NULL);_ovlInput[i]=nil;
    }
    obs_source_media_stop(input.source);[self refreshFollow];
}
- (void)setLoop:(BOOL)loop input:(MRInput *)input
{
    if (input.listFiles.count) { input.repeatList = loop; return; }
    obs_data_t *s = obs_data_create();
    obs_data_set_bool(s, "looping", loop);
    obs_source_update(input.source, s);
    obs_data_release(s);
}
- (void)rememberSettings:(NSDictionary *)settings forSource:(obs_source_t *)source
{
    for (MRInput *i in self.inputs) if (i.source == source) {
        NSMutableDictionary *d = [i.settingsDict mutableCopy] ?: [NSMutableDictionary dictionary];
        [d addEntriesFromDictionary:settings]; i.settingsDict = d; return;
    }
}
- (BOOL)isLoop:(MRInput *)input
{
    if (input.listFiles.count) return input.repeatList;
    obs_data_t *s = obs_source_get_settings(input.source);
    BOOL l = obs_data_get_bool(s, "looping");
    obs_data_release(s);
    return l;
}
- (void)updateInput:(MRInput *)input settings:(NSDictionary *)settings
{
    if (settings[@"local_file"]) { input.rangeGeneration++; input.markIn=0; input.markOut=0; }
    if (input.kind == MRInputKindBrowser && settings[@"url"]) {
        NSMutableDictionary *edited = [settings mutableCopy];
        edited[@"url"] = guestPlaybackURL(settings[@"url"], [input.settingsDict[@"mesaVideoCall"] boolValue]);
        settings = edited;
    }
    NSMutableDictionary *snapshot = [input.settingsDict mutableCopy];
    [snapshot addEntriesFromDictionary:settings];
    input.settingsDict=snapshot;
    obs_data_t *s = dict_to_data(settings);
    obs_source_update(input.source, s);
    obs_data_release(s);
}
- (void)setInput:(MRInput *)input collapsed:(BOOL)collapsed
{
    if (!input.source) return;
    obs_data_t *s = obs_source_get_settings(input.source);
    obs_data_set_bool(s, "mesaCollapsed", collapsed); obs_data_release(s);
    NSMutableDictionary *d = [input.settingsDict mutableCopy] ?: [NSMutableDictionary dictionary];
    d[@"mesaCollapsed"] = @(collapsed); input.settingsDict = d;
}
- (void)seekInput:(MRInput *)input fraction:(double)fraction
{
    if (!input || input.kind != MRInputKindVideoFile || !input.source) return;
    int64_t duration = obs_source_media_get_duration(input.source);
    if (duration <= 0) return;
    int64_t ms = (int64_t)llround(MIN(1, MAX(0, fraction)) * duration);
    ms = MIN(ms, MAX(0, duration - 40)); // no saltar justo al final (el clip terminaría)
    obs_source_t *src = input.source;
    enum obs_media_state state = obs_source_media_get_state(src);
    if (state == OBS_MEDIA_STATE_STOPPED || state == OBS_MEDIA_STATE_ENDED || state == OBS_MEDIA_STATE_NONE) {
        obs_source_media_restart(src); // el decodificador debe estar abierto para buscar
        obs_source_t *ref = obs_source_get_ref(src);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            obs_source_media_set_time(ref, ms); obs_source_media_play_pause(ref, true); obs_source_release(ref); // queda preparado en pausa
        });
        return;
    }
    obs_source_media_set_time(src, ms);
}
- (MRMediaTime)mediaTimeForInput:(MRInput *)input
{
    if (!input || input.kind != MRInputKindVideoFile || !input.source) return (MRMediaTime){0};
    enum obs_media_state state = obs_source_media_get_state(input.source);
    if (state == OBS_MEDIA_STATE_ERROR || state == OBS_MEDIA_STATE_OPENING) return (MRMediaTime){0};
    int64_t duration = obs_source_media_get_duration(input.source);
    if (duration <= 0) return (MRMediaTime){0};
    int64_t position = state == OBS_MEDIA_STATE_STOPPED ? 0 : (state == OBS_MEDIA_STATE_ENDED ? duration : obs_source_media_get_time(input.source));
    return (MRMediaTime){MIN(MAX(position, 0), duration), duration};
}
@end

#pragma mark - Deshacer (Comando+Z)
// Cada vez que la sesión cambia (entradas, capas, ajustes, filtros, transiciones…) se guarda la foto anterior.
// Los cambios seguidos (menos de ~0,8 s entre ellos, p. ej. arrastrar una capa) cuentan como un solo paso.
// Deshacer solo toca las entradas que cambiaron: las demás siguen igual y sus fuentes no se reinician.
// No se guarda lo que es operación en directo: Programa, Previo, overlays, FTB, volumen, mute ni el clip de la lista.

@interface BCUndoManager : NSUndoManager
@end
static NSDictionary *gUndoBase, *gUndoLatest;
static NSTimeInterval gUndoChanged;
static BOOL gUndoRestoring;
static BCUndoManager *gUndo;

@implementation BCUndoManager
// Si el último cambio aún no se ha anotado (pasó hace un instante), se anota antes de deshacer.
- (BOOL)canUndo { [MREngine.shared commitPendingUndo]; return [super canUndo]; }
- (void)undo { [MREngine.shared commitPendingUndo]; [super undo]; }
- (NSString *)undoMenuItemTitle { return BCTr(@"Deshacer"); }
- (NSString *)redoMenuItemTitle { return BCTr(@"Rehacer"); }
- (NSString *)undoMenuTitleForUndoActionName:(NSString *)name { return BCTr(@"Deshacer"); }
- (NSString *)redoMenuTitleForUndoActionName:(NSString *)name { return BCTr(@"Rehacer"); }
@end

#import <objc/runtime.h>
// Mientras se escribe en un campo de texto, Comando+Z deshace lo escrito (deshacer propio de esa ventana);
// en cualquier otro momento deshace el último cambio de la sesión.
NSUndoManager *BCUndoManagerForWindow(NSWindow *window)
{
    if ([window.firstResponder isKindOfClass:NSTextView.class]) {
        static char key; NSUndoManager *text = objc_getAssociatedObject(window, &key);
        if (!text) { text = [NSUndoManager new]; objc_setAssociatedObject(window, &key, text, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        return text;
    }
    return MREngine.shared.undoManager;
}
@implementation MREngine (Undo)
- (NSUndoManager *)undoManager
{
    if (!gUndo) {
        gUndo = [BCUndoManager new]; gUndo.levelsOfUndo = 60;
        gUndo.groupsByEvent = NO;   // cada cambio anotado abre y cierra su propio grupo
        NSTimer *t = [NSTimer timerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *timer){ [MREngine.shared undoTick]; }];
        [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    }
    return gUndo;
}
- (NSDictionary *)undoState
{
    if (!self.started) return nil;
    NSDictionary *p = [self presetForPath:@"/dev/null/deshacer.json"];
    NSMutableArray *ins = [NSMutableArray array];
    for (NSDictionary *e in p[@"inputs"]) {
        NSMutableDictionary *m = [e mutableCopy];
        [m removeObjectsForKeys:@[@"listIndex", @"volume", @"muted", @"multicorder"]];
        // Las capas llegan como el diccionario vivo de la entrada: la foto necesita su propia copia.
        for (NSString *k in m.allKeys) if ([m[k] isKindOfClass:NSDictionary.class] || [m[k] isKindOfClass:NSArray.class])
            m[k] = [NSPropertyListSerialization propertyListWithData:[NSPropertyListSerialization dataWithPropertyList:m[k] format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] options:NSPropertyListImmutable format:NULL error:nil] ?: [m[k] copy];
        [ins addObject:m];
    }
    return @{@"inputs": ins, @"transitionMs": p[@"transitionMs"] ?: @0, @"transitionButtons": p[@"transitionButtons"] ?: @{}};
}
- (void)undoTick
{
    if (gUndoRestoring || !self.started) return;
    NSDictionary *now = [self undoState]; if (!now) return;
    if (!gUndoBase) { gUndoBase = gUndoLatest = now; return; }
    if (![now isEqual:gUndoLatest]) { gUndoLatest = now; gUndoChanged = NSProcessInfo.processInfo.systemUptime; return; }
    if (NSProcessInfo.processInfo.systemUptime - gUndoChanged > 0.8) [self commitPendingUndo];
}
- (void)commitPendingUndo
{
    if (gUndoRestoring || !gUndoBase) return;
    NSDictionary *now = [self undoState];
    if (!now || [now isEqual:gUndoBase]) { gUndoLatest = now ?: gUndoLatest; return; }
    NSDictionary *before = gUndoBase;
    gUndoBase = gUndoLatest = now;
    [self registerUndoTo:before];
}
- (void)registerUndoTo:(NSDictionary *)state
{
    __weak MREngine *weakSelf = self;
    NSUndoManager *u = self.undoManager;
    BOOL own = !u.isUndoing && !u.isRedoing;   // cada cambio anotado es un paso propio de Comando+Z
    if (own) [u beginUndoGrouping];
    [self.undoManager registerUndoWithTarget:self handler:^(MREngine *e){
        NSDictionary *current = [e undoState];
        [e restoreUndoState:state];
        if (current) [weakSelf registerUndoTo:current];   // así Rehacer (Mayús+Comando+Z) vuelve a donde estaba
    }];
    [u setActionName:@"cambio"];
    if (own) [u endUndoGrouping];
}
static NSDictionary *jsonDict(NSString *json)
{
    NSData *d = [json dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *r = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [r isKindOfClass:NSDictionary.class] ? r : @{};
}
static void collectFilter(obs_source_t *parent, obs_source_t *filter, void *ctx) { [(__bridge NSMutableArray *)ctx addObject:@(obs_source_get_name(filter))]; }
static void bcRemoveAllFilters(obs_source_t *source)
{
    if (!source) return;
    NSMutableArray *names = [NSMutableArray array];
    obs_source_enum_filters(source, collectFilter, (__bridge void *)names);
    for (NSString *n in names) {
        obs_source_t *f = obs_source_get_filter_by_name(source, n.UTF8String);
        if (f) { obs_source_filter_remove(source, f); obs_source_release(f); }
    }
}
- (void)restoreUndoState:(NSDictionary *)target
{
    if (!target) return;
    gUndoRestoring = YES;
    NSDictionary *current = [self undoState];
    NSMutableDictionary *cur = [NSMutableDictionary dictionary], *tgt = [NSMutableDictionary dictionary];
    for (NSDictionary *e in current[@"inputs"]) cur[e[@"number"]] = e;
    for (NSDictionary *e in target[@"inputs"]) tgt[e[@"number"]] = e;
    // 1. Fuera lo que no estaba (o cambió de tipo).
    for (MRInput *i in [self.inputs copy]) {
        NSDictionary *e = tgt[@(i.number)];
        if (!e || ![e[@"kind"] isEqual:kindName(i.kind)]) { [self removeInput:i]; [cur removeObjectForKey:@(i.number)]; }
    }
    // 2. Vuelve lo que se borró.
    NSMutableSet *created = [NSMutableSet set];
    for (NSDictionary *e in target[@"inputs"]) if (!cur[e[@"number"]]) {
        MRInput *i = [self createInputFromEntry:e]; if (i) [created addObject:@(i.number)];
    }
    NSMutableDictionary *byNumber = [NSMutableDictionary dictionary];
    for (MRInput *i in self.inputs) byNumber[@(i.number)] = i;
    // 3. Lo que sigue, solo donde cambió.
    for (NSDictionary *e in target[@"inputs"]) {
        MRInput *i = byNumber[e[@"number"]]; NSDictionary *c = cur[e[@"number"]];
        if (!i || !c || [created containsObject:e[@"number"]] || [c isEqual:e]) continue;
        i.title = e[@"title"] ?: i.title; i.groupName = e[@"group"] ?: @"";
        i.triggers = e[@"triggers"] ?: @{};
        NSNumber *pause = e[@"pauseAfterTransition"]; i.pauseOverride = ([pause isEqual:@YES] || [pause isEqual:@NO]) ? pause : nil;
        if (![c[@"position"] isEqual:e[@"position"]] && e[@"position"]) [i applyPosition:e[@"position"]];
        i.isoOptions=BCIsoOptions(e[@"isoOptions"]);
        if ([MREngine.isoFormats containsObject:e[@"isoFormat"] ?: @""]) i.isoFormat = e[@"isoFormat"];
        if (![c[@"obs_settings"] isEqual:e[@"obs_settings"]]) {
            NSDictionary *a = jsonDict(c[@"obs_settings"]), *b = jsonDict(e[@"obs_settings"]);
            NSMutableDictionary *changed = [NSMutableDictionary dictionary];
            for (NSString *k in b) if (![a[k] isEqual:b[k]]) changed[k] = b[k];
            if (changed.count) [self updateInput:i settings:changed];
        }
        if (![c[@"listFiles"] isEqual:e[@"listFiles"]] || ![c[@"repeatList"] isEqual:e[@"repeatList"]])
            [self changeList:e[@"listFiles"] ?: @[] repeat:[e[@"repeatList"] boolValue] input:i];
        if (![c[@"filters"] isEqual:e[@"filters"]]) { bcRemoveAllFilters(i.source); loadFilters(i.source, e[@"filters"]); BCEnsureHouseLUTs(i); BCVoiceCleanEnsure(i.audioSource); }
        if (i.externalAudio && ![c[@"micFilters"] isEqual:e[@"micFilters"]]) { bcRemoveAllFilters(i.externalAudio); loadFilters(i.externalAudio, e[@"micFilters"]); BCVoiceCleanEnsure(i.externalAudio); }
        uint32_t flags = obs_source_get_flags(i.audioSource);
        obs_source_set_flags(i.audioSource, [e[@"mono"] boolValue] ? (flags | OBS_SOURCE_FLAG_FORCE_MONO) : (flags & ~OBS_SOURCE_FLAG_FORCE_MONO));
        if (e[@"balance"]) obs_source_set_balance_value(i.audioSource, [e[@"balance"] floatValue]);
        obs_source_set_sync_offset(i.audioSource, [e[@"sync"] longLongValue]);
        i.soloPFL = [e[@"soloPFL"] boolValue]; i.followProgram = [e[@"followProgram"] boolValue]; i.monitorWhenIdle = [e[@"monitor"] boolValue];
        obs_source_set_deinterlace_mode(i.source, [e[@"deinterlace"] intValue]);
        if (e[@"buses"]) i.buses = [e[@"buses"] unsignedIntValue] & 63;
        i.headphonesVolume = e[@"headphonesVolume"] ? [e[@"headphonesVolume"] floatValue] : 1;
        if (i.volmeter) [self updateMixersFor:i];
        if (([c[@"markIn"] longLongValue] != [e[@"markIn"] longLongValue] || [c[@"markOut"] longLongValue] != [e[@"markOut"] longLongValue]) && i.kind == MRInputKindVideoFile)
            [self setRangeFor:i start:[e[@"markIn"] longLongValue] end:[e[@"markOut"] longLongValue] completion:^(NSString *error){ if (error) MRLog(@"Deshacer recorte de %@: %@", i.title, error); }];
    }
    [self refreshMonitoring];
    // 4. Capas: se rehacen las que cambiaron (y las de las entradas recreadas).
    for (NSDictionary *e in target[@"inputs"]) {
        MRInput *base = byNumber[e[@"number"]]; if (!base) continue;
        NSDictionary *want = [e[@"layers"] isKindOfClass:NSDictionary.class] ? e[@"layers"] : @{};
        NSDictionary *had = [created containsObject:e[@"number"]] ? @{} : ([cur[e[@"number"]][@"layers"] isKindOfClass:NSDictionary.class] ? cur[e[@"number"]][@"layers"] : @{});
        NSMutableSet *slots = [NSMutableSet setWithArray:want.allKeys]; [slots addObjectsFromArray:had.allKeys];
        for (NSString *slot in [slots.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
            if ([want[slot] isEqual:had[slot]]) continue;
            if (had[slot]) [self configureLayer:slot.integerValue onInput:base settings:@{@"input": @0}];
            if (want[slot]) [self configureLayer:slot.integerValue onInput:base settings:want[slot]];
        }
    }
    // 5. Transiciones.
    self.transitionMs = [target[@"transitionMs"] unsignedIntValue] ?: self.transitionMs;
    NSDictionary *buttons = target[@"transitionButtons"];
    for (NSString *slot in buttons) if (![current[@"transitionButtons"][slot] isEqual:buttons[slot]] && [buttons[slot] isKindOfClass:NSDictionary.class])
        [self setOptions:buttons[slot] forSlot:slot];
    gUndoBase = gUndoLatest = [self undoState];
    gUndoRestoring = NO;
    [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:@"BCStateRestored" object:nil];
}
@end
