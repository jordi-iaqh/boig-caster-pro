// Engine: envoltorio de libobs para la mesa de realización.
// Modelo tipo vMix: cada "Input" es una escena privada de libobs (admite capas).
// Programa = transición en el canal 0. Preview = un Input seleccionado.
#import <Cocoa/Cocoa.h>
#include <obs.h>
#import "StreamOutput.h"
#import "EncoderWatch.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MRInputKind) {
    MRInputKindCamera,
    MRInputKindVideoFile,
    MRInputKindImage,
    MRInputKindColour,
    MRInputKindScreen,
    MRInputKindBrowser,      // web / VDO.Ninja
    MRInputKindAudio,        // solo audio (micro / interfaz)
    MRInputKindTitle,        // texto
    MRInputKindSRT,          // srt:// (media source)
    MRInputKindVirtualSet,   // retirado en la 0.5.18: se conserva el valor para leer sesiones antiguas
};

// 1 en 1080p, 2 en realización 4K (lienzo físico = coordenadas lógicas 1920 × 1080 × escala).
float BCCanvasScale(void);
// Capas: parte visible de la fuente dentro de su caja (encajada y centrada), en coordenadas
// lógicas 1920 × 1080 relativas a la esquina superior izquierda de la caja, antes del giro.
NSRect BCLayerContentRect(NSDictionary *layer, double sourceW, double sourceH);

@interface MRInput : NSObject
@property (nonatomic, readonly) NSInteger number;            // 1..N, como vMix
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *groupName;
- (NSString *)categoryName;
@property (nonatomic, readonly) MRInputKind kind;
@property (nonatomic, readonly) obs_scene_t *scene;          // contenedor (capas)
@property (nonatomic, readonly) obs_source_t *sceneSource;   // fuente de la escena
@property (nonatomic, readonly) obs_source_t *source;        // fuente principal (cámara, vídeo...)
@property (nonatomic, readonly) obs_volmeter_t *volmeter;
@property (atomic) float peakL, peakR;                        // dBFS
@property (atomic) float inputPeakL, inputPeakR;              // dBFS antes del fader: ¿llega señal?
@property (atomic) double peakTime;                           // último dato del medidor (s, systemUptime)
// Envíos a buses: bit 0 = Master, 1 = A, 2 = B, 3 = C, 4 = D, 5 = E (pistas 1–6 de libobs).
@property (nonatomic) uint32_t buses;
@property (nonatomic) BOOL busMaster, busA, busB;
- (BOOL)onBus:(NSUInteger)bus;
- (void)setBus:(NSUInteger)bus on:(BOOL)on;
// monitorWhenIdle = la entrada suena en Auriculares (sin Solo). headphonesVolume = nivel propio en auriculares.
@property (nonatomic) BOOL soloPFL, monitorWhenIdle, followProgram;
@property (nonatomic) float headphonesVolume;
@property (nonatomic,readonly) BOOL soloActive;
@property (nonatomic, readonly) NSDictionary *settingsSnapshot;
@property (nonatomic, readonly) obs_sceneitem_t *primaryItem;
@property (nonatomic, readonly) obs_source_t *audioSource;
@property (nonatomic, copy) NSString *isoFormat;
@property (nonatomic, copy) NSDictionary *isoOptions;
@property (nonatomic, copy) NSDictionary *triggers;
@property (nonatomic, readonly) int64_t markIn, markOut;
@property (nonatomic, copy, nullable) NSNumber *pauseOverride;
@property (nonatomic, readonly) BOOL pauseAfterTransition;
@property (nonatomic, readonly) NSArray<NSString *> *listFiles;
@property (nonatomic, readonly) NSUInteger listIndex;
- (NSDictionary *)layerAtSlot:(NSInteger)slot;
@property (nonatomic, readonly, weak, nullable) MRInput *layerInput;
@property (nonatomic, readonly) BOOL layerRight;
- (NSDictionary *)position;
- (void)applyPosition:(NSDictionary *)settings;
// Imagen de la entrada como caja del lienzo 1920 × 1080 (x, y = esquina sup. izq. de la parte visible, ancho, alto,
// rotation y recorte), para el editor visual; nil si está en espejo. sourceSize: tamaño sin recortar de la fuente.
- (nullable NSDictionary *)visualPosition;
- (void)applyVisualPosition:(NSDictionary *)settings;
- (NSSize)sourceSize;
@end

@interface MREngine : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL started;
@property (nonatomic, readonly) NSMutableArray<MRInput *> *inputs;
@property (nonatomic, weak, nullable) MRInput *previewInput;
@property (nonatomic, weak, nullable) MRInput *programInput;
@property (nonatomic, readonly) NSString *supportDir;   // ~/Library/Application Support/MesaRealizacion
@property (nonatomic, readonly) NSString *recordDir;
@property (nonatomic) uint32_t transitionMs;

- (BOOL)startWithError:(NSString *_Nullable *_Nullable)err;
- (void)shutdown;

// Entradas
- (nullable MRInput *)addInputKind:(MRInputKind)kind title:(NSString *)title settings:(nullable NSDictionary *)settings;
- (NSInteger)availableInputNumber;
- (nullable MRInput *)addInputKind:(MRInputKind)kind title:(NSString *)title settings:(nullable NSDictionary *)settings number:(NSInteger)number;
- (void)removeInput:(MRInput *)input;
- (void)reattachCamerasForDevice:(nullable NSString *)uid;
/// Cambia la fuente de una entrada (como «Change Input» de vMix): conserva número, nombre, posición en la
/// matriz, audio y su sitio en Preview, Programa, overlays y capas. Devuelve la entrada nueva.
// Las entradas pasan a numerarse 1, 2, 3… según su orden; capas, composiciones e ISO siguen a su entrada.
- (BOOL)renumberInputsByPosition;
- (nullable MRInput *)replaceInput:(MRInput *)old kind:(MRInputKind)kind title:(nullable NSString *)title settings:(nullable NSDictionary *)settings;
- (BOOL)configureLayer:(NSInteger)slot onInput:(MRInput *)base settings:(NSDictionary *)settings;
- (NSSize)layerSourceSize:(NSInteger)slot onInput:(MRInput *)base;   // tamaño de la fuente de la capa, 0 si aún no hay imagen
- (void)refreshLayerBorders;                                          // recoloca marcos si cambió el tamaño de alguna fuente
- (void)copyAppearance:(MRInput *)from to:(MRInput *)target;
- (BOOL)setCameraAudio:(NSString *)device input:(MRInput *)input;
- (BOOL)playListItem:(NSUInteger)index input:(MRInput *)input;
- (void)changeList:(NSArray<NSString *> *)files repeat:(BOOL)repeat input:(MRInput *)input;
- (NSArray<NSDictionary *> *)availableDevicesForKind:(MRInputKind)kind; // [{name,id}]

// Botonera de realización
+ (NSArray<NSString *> *)transitionSlots;
+ (NSArray<NSString *> *)effectsForSlot:(NSString *)slot;
- (NSDictionary *)optionsForSlot:(NSString *)slot;
- (void)setOptions:(NSDictionary *)options forSlot:(NSString *)slot;
- (void)resetTransitionOptions;
- (NSString *)stingerPath:(NSDictionary *)options;
- (BOOL)takeSlot:(NSString *)slot input:(nullable MRInput *)input;
/// T-bar: transición manual de Preview a Programa con el efecto de Quick Play. t va de 0 a 1;
/// al llegar a 1 la transición termina; si se suelta en 0 se cancela.
- (BOOL)tbarSet:(float)t;
- (void)tbarRelease:(float)t;
@property (nonatomic, readonly) BOOL tbarActive;
- (void)setMergeLayer:(nullable MRInput *)layer onInput:(MRInput *)base right:(BOOL)right;

// Realización
- (void)setPreview:(MRInput *)input;
@property(nonatomic,readonly) NSUInteger takeGeneration;
@property(nonatomic,readonly) BOOL podcastBusy;
- (void)cut;
- (void)fade;
- (void)transition:(NSString *)transitionId;     // fade_transition, swipe_transition, slide_transition...
- (void)quickPlay:(MRInput *)input;              // GO: preview->programa con fundido
- (void)cutTo:(MRInput *)input;                  // corte directo a programa
- (void)fadeToBlack;
@property (nonatomic, readonly) BOOL ftbActive;

// Overlays (1..4): capa superior sobre el programa
- (void)toggleOverlay:(NSInteger)channel input:(MRInput *)input;
// Called by the display callback while the graphics context is held.
- (void)renderPreview;
- (nullable MRInput *)previewOverlay:(NSInteger)channel;
- (void)stageOverlay:(NSInteger)channel input:(nullable MRInput *)input;
- (BOOL)compactOverlays;
- (nullable MRInput *)overlayInput:(NSInteger)channel;
// Botón central de overlay: saca lo que esté en el aire o pone la última entrada de ese canal (si no hay, la de Previo).
- (void)pressOverlay:(NSInteger)channel;
- (nullable MRInput *)overlayMemory:(NSInteger)channel;
- (BOOL)overlayLeaving:(NSInteger)channel;   // rótulo animado haciendo su salida

// Audio
- (void)setVolume:(float)mul input:(MRInput *)input;    // 0..1 lineal
- (float)volumeOf:(MRInput *)input;
- (void)setMuted:(BOOL)muted input:(MRInput *)input;
- (BOOL)isMuted:(MRInput *)input;
- (void)toggleSolo:(MRInput *)input additive:(BOOL)additive;
- (void)refreshMonitoring;
- (float)busPeak:(NSUInteger)bus right:(BOOL)right;
// Máster y buses (0 = Master, 1–5 = A–E): silencio, escucha en auriculares y AFL (solo tras el fader).
- (BOOL)isBusMuted:(NSUInteger)bus;
- (void)setBus:(NSUInteger)bus muted:(BOOL)muted;
- (BOOL)busInHeadphones:(NSUInteger)bus;
- (void)toggleBusHeadphones:(NSUInteger)bus;
- (BOOL)busSoloActive:(NSUInteger)bus;
- (void)toggleBusSolo:(NSUInteger)bus additive:(BOOL)additive;
- (uint32_t)audibleBuses:(uint32_t)mixers;               // quita los buses silenciados de una máscara de pistas
- (void)updateMixersFor:(MRInput *)input;                // aplica los envíos M/A–E a las pistas
- (void)refreshHeadphones;                               // recalcula la mezcla de auriculares
@property (nonatomic) float headphonesVolume;            // volumen general de auriculares (0..1,4)
- (void)applyAudioOutputs;                               // abre/cierra las salidas físicas de los buses
@property (atomic) float masterPeakL, masterPeakR;

// Grabación / emisión
@property (nonatomic, readonly) BOOL recording;
// Read on main thread. Ordered cumulative muxer counters plus WAV payloads.
- (NSArray<NSNumber *> *)recordByteCounts;
- (BOOL)hardwareAVC;
@property (nonatomic, readonly) NSUInteger recordingGeneration;
@property (nonatomic, readonly) BOOL streaming;
@property (nonatomic, readonly) NSArray<MRStreamOutput *> *streams;
@property (nonatomic, readonly) NSInteger recordDrops;
@property (nonatomic, readonly) NSTimeInterval recordStart;
@property (nonatomic, readonly) NSDictionary *recordSettings;
@property (atomic, readonly) BOOL recordFailed;
@property (nonatomic, readonly) BOOL missingAudioDevice;
- (void)refreshRecordingState;
- (nullable obs_output_t *)newStudioSampleAt:(NSString *)path bus:(NSUInteger)bus;
- (BOOL)saveRecordSettings:(NSDictionary *)settings;
- (BOOL)startStream:(NSInteger)index server:(NSString *)server key:(NSString *)key settings:(NSDictionary *)settings error:(NSString *_Nullable *_Nullable)err;
- (BOOL)startRecording:(NSString *_Nullable *_Nullable)err;
- (void)stopRecording;
@property(nonatomic,readonly) BOOL closingRecording;
- (void)finishCaptureInBackground:(BOOL)multi;
- (BOOL)startStreamingServer:(NSString *)server key:(NSString *)key error:(NSString *_Nullable *_Nullable)err;
- (void)stopStreaming;
@property (nonatomic, readonly, nullable) NSString *lastRecordingPath;

+ (NSArray<NSString *> *)fileFormats;
+ (NSArray<NSString *> *)isoFormats;
+ (NSDictionary *)defaultGeneralSettings;
+ (NSDictionary *)generalSettings;
+ (BOOL)saveGeneralSettings:(NSDictionary *)settings;
// MultiCorder: ISO por entrada, sincronizado con el programa
@property (nonatomic, readonly) BOOL multicorderActive;
@property (nonatomic, readonly) BOOL multiOwnsProgram;
@property (nonatomic, readonly) NSMutableSet<NSNumber *> *multicorderInputs; // números de input
- (BOOL)startMultiCorder:(NSString *_Nullable *_Nullable)err;
- (void)stopMultiCorder;

// Estadísticas
- (BCEncoderWatch *)encodingWatch;
- (NSString *)statusLine;
- (nullable obs_canvas_t *)programCanvas;

// Presets
- (NSDictionary *)presetForPath:(NSString *)path;
- (BOOL)savePresetTo:(NSString *)path;
- (BOOL)loadPresetFrom:(NSString *)path;
- (nullable MRInput *)createInputFromEntry:(NSDictionary *)entry;
@end

typedef struct {
    int64_t elapsedMs;
    int64_t durationMs;
} MRMediaTime;

@interface MREngine (Media)
- (void)mediaPlayPause:(MRInput *)input;
// Diapositivas (entradas con mesaSlides): ir a una o avanzar/retroceder. NO si la entrada no es de diapositivas.
- (BOOL)slideGo:(NSInteger)index input:(MRInput *)input;
- (BOOL)slideStep:(NSInteger)delta input:(MRInput *)input;
- (nullable MRInput *)activeSlidesInput;   // la de Programa, la de Preview o la primera de la mesa
- (void)setRangeFor:(MRInput *)input start:(int64_t)start end:(int64_t)end completion:(void (^)(NSString *_Nullable error))done;
- (void)mediaStop:(MRInput *)input;
- (void)mediaRestart:(MRInput *)input;
- (void)setLoop:(BOOL)loop input:(MRInput *)input;
- (BOOL)isLoop:(MRInput *)input;
- (void)rememberSettings:(NSDictionary *)settings forSource:(obs_source_t *)source;   // guarda en la sesión sin tocar la fuente
- (void)updateInput:(MRInput *)input settings:(NSDictionary *)settings;
// Caja plegada en la matriz (se guarda con la sesión, sin reconfigurar la fuente).
- (void)setInput:(MRInput *)input collapsed:(BOOL)collapsed;
- (MRMediaTime)mediaTimeForInput:(nullable MRInput *)input;
// Salta a una posición del clip (0…1 de su duración).
- (void)seekInput:(nullable MRInput *)input fraction:(double)fraction;
@end

// Vista de vídeo: muestra programa, una entrada, o se vacía
typedef NS_ENUM(NSInteger, MRVideoViewMode) { MRVideoViewProgram, MRVideoViewInput, MRVideoViewPreview, MRVideoViewCustom };
@interface MRVideoView : NSView
@property (nonatomic) MRVideoViewMode mode;
@property (nonatomic) BOOL portrait;
// Grid-only. Never suspend Program, Preview, external monitors or recording canvases.
- (void)syncTileVisibility;
#ifdef BC_STRESS_TEST
@property (atomic) NSInteger previewFrames;
#endif
@property (nonatomic) BOOL measurePresentation;
@property (atomic, readonly) NSInteger presentationDrops;
@property (nonatomic, weak, nullable) MRInput *input;
// Giro (0, 90, -90) y espejo de la imagen, para verla como en un teleprompter de cristal.
@property (atomic) NSInteger rotation;
@property (atomic) BOOL mirrorH, mirrorV;
// Modo personalizado: dibuja esta fuente (la vista guarda su propia referencia).
- (void)setCustomSource:(nullable obs_source_t *)source;
@end

BOOL MRIsGuestReceiverURL(NSString *url);
// Invitados: dominio propio (página y servidores en Cloudflare). Los enlaces antiguos de vdo.ninja siguen valiendo.
extern NSString *const MRGuestHost;
BOOL MRIsGuestHost(NSString *host);
NSURL *MRGuestURL(NSArray<NSURLQueryItem *> *items);
// VDO.Ninja convierte los IDs de emisión a [A-Za-z0-9_] ("-" pasa a "_"); el receptor debe pedir el mismo ID.
NSString *MRNinjaStreamID(NSString *value);
// Convierte un enlace de invitación (push) en su enlace de recepción (view). nil si no es de VDO.Ninja.
NSString *_Nullable MRGuestReceiverFromInvite(NSString *url);
void MRLog(NSString *fmt, ...);

// Deshacer y Rehacer de toda la sesión (Comando+Z / Mayús+Comando+Z). Las ventanas lo devuelven en windowWillReturnUndoManager.
NSUndoManager *BCUndoManagerForWindow(NSWindow *window);
@interface MREngine (Undo)
- (NSUndoManager *)undoManager;
- (void)commitPendingUndo;
@end

NS_ASSUME_NONNULL_END
