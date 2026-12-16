// DJ Caster (antes «Botonera»): sonidos y música para eventos: pestañas de botones (efectos, aplausos, jingles, canciones…) que se
// disparan con un clic, y una lista de canciones con fundido cruzado. Cada botón tiene archivo, color, volumen,
// bucle, trozo exacto (entrada y salida), fundidos y qué hace al volver a pulsarlo. Los efectos bajan la música
// solos (ducking) y la música puede pasar por compresor y limitador («Calidad emisión»).
// Todo suena en el Master de la mesa (directo y grabación) por canales de audio propios (60–63).
// Se guarda en supportDir/Botonera.json.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCSoundboard : NSWindowController <NSWindowDelegate>
+ (instancetype)shared;
// ¿Es la ventana de DJ Caster (o su mapeo)? La mesa de vídeo deja pasar sus teclas para que no se pisen.
+ (BOOL)isDJCasterWindow:(nullable NSWindow *)w;
- (void)show;
// Máster de todo lo que sale de DJ Caster (botones y listas A y B): canal «DJ Caster» del mezclador de la mesa.
@property (nonatomic) double masterDb;        // −60 … +10 dB (−60 = silencio)
@property (nonatomic) BOOL masterMuted;
// App suelta (DJ Caster Boig): UID del aparato por el que ya suena la mezcla Master. Una tarjeta directa al mismo
// aparato haría sonar cada tema dos veces, así que se omite. nil en Boig Caster Pro (el Master va a la emisión).
@property (nonatomic, copy) NSString *soloMasterUID;
- (void)rerouteAll;
- (float)outputPeakDb;                         // nivel de salida, dBFS (−96 si no suena nada)
// Dispara el botón por nombre o por posición («pestaña:número», desde 1). Devuelve NO si no existe o no tiene archivo.
- (BOOL)triggerNamed:(NSString *)name;
- (void)stopAll;
// Lo llama el motor antes de apagar libobs.
- (void)engineWillShutdown;
// Prueba automática del motor (BC_DEBUG_OPEN=botonera): crea un tono, lo dispara, comprueba bucle, trozo y ducking.
- (void)debugSelfTest:(nullable NSString *)outDir;
@end

NS_ASSUME_NONNULL_END
