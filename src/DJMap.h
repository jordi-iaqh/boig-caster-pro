// Mapeo de DJ Caster: teclado y mando MIDI propios, separados de los de la mesa de vídeo.
// · Teclado: las teclas de DJ Caster solo actúan con la ventana de DJ Caster delante; las de la mesa de vídeo, con la mesa
//   (o sus otras ventanas) delante. La mesa deja pasar las teclas cuando DJ Caster está delante, así que nunca se pisan.
// · MIDI: puerto virtual propio («DJ Caster · Control») y dispositivo y canal propios. Al aprender, no deja usar una nota que
//   la mesa de vídeo ya usa en el mismo dispositivo y canal.
// Se guarda dentro de Botonera.json como map = {keys: {acción: atajo}, midi: {enabled, device, channel, notes: {acción: nota}, ccs: {acción: cc}}}.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCDJMidi : NSObject
@property (nonatomic, copy, nullable) void (^note)(UInt8 note, BOOL on);    // nota pulsada / soltada
@property (nonatomic, copy, nullable) void (^cc)(UInt8 number, UInt8 value);
@property (nonatomic, readonly) NSString *status;
- (void)configureEnabled:(BOOL)on device:(SInt32)uid channel:(int)channel;   // canal 1–16
@end

@interface BCDJMapWindow : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>
// actions: acciones con tecla o nota · continuous: acciones de deslizador (solo CC MIDI).
- (instancetype)initWithActions:(NSArray<NSString *> *)actions continuous:(NSArray<NSString *> *)continuous
                            map:(NSMutableDictionary *)map defaults:(NSDictionary *)defaults
                        changed:(void (^)(void))changed;
@property (nonatomic, readonly) BOOL capturing;            // esperando una tecla
- (BOOL)learnNote:(UInt8)note;                              // modo aprender: asigna y devuelve YES
- (BOOL)learnCC:(UInt8)number;
- (void)setMidiStatus:(NSString *)status;
- (void)reload;
@end

NS_ASSUME_NONNULL_END
