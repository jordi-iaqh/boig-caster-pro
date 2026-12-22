// Órdenes por voz: graba del micrófono del Mac mientras se pulsa el botón 🎙 y lo transcribe con Whisper en local.
// Usa el servidor de JB Dictado (127.0.0.1:8178) si está en marcha o arranca uno propio en un puerto libre con el mismo modelo.
// Como el resto de la IA, no funciona mientras se emite o se graba.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const BCVoiceChanged;   // notificación: empezó/terminó de escuchar o transcribir, o cambió el nivel

@interface BCVoice : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL listening, transcribing;
@property (nonatomic, readonly) float level;            // 0…1, nivel del micrófono mientras escucha
- (nullable NSString *)unavailableReason;
// Empieza a escuchar (pide permiso de micrófono la primera vez). Se para sola a los 60 s o al callar (manos libres).
- (void)startListening:(void (^)(NSString *_Nullable error))started;
// Termina y devuelve el texto (en el hilo principal).
- (void)stopAndTranscribe:(void (^)(NSString *_Nullable text, NSString *_Nullable error))done;
- (void)cancel;
// Se llama si se alcanzan los 60 s escuchando o, en manos libres, cuando callas un momento después de hablar
// (el botón lo usa para terminar como si se hubiera pulsado).
@property (nonatomic, copy, nullable) void (^onTimeLimit)(void);
// Texto provisional mientras hablas (cada segundo y poco), ya pasado por el diccionario.
@property (nonatomic, copy, nullable) void (^onPartial)(NSString *text);
// Diccionario de voz: una línea por corrección «lo que entiende → lo que debe escribir»; una palabra sola se añade al vocabulario.
+ (NSString *)dictionaryText;
+ (void)setDictionaryText:(NSString *)text;
+ (NSString *)applyDictionary:(NSString *)text;
- (void)prepareIfPinned;
- (void)shutdown;
// Transcribe un WAV ya grabado (pruebas).
- (void)transcribeWAV:(NSData *)wav done:(void (^)(NSString *_Nullable text, NSString *_Nullable error))done;
@end

// Botón 🎙 reutilizable: un clic empieza a escuchar, otro clic termina y entrega el texto.
@interface BCVoiceButton : NSButton
@property (nonatomic, copy, nullable) void (^onText)(NSString *text);      // texto final (ya con el diccionario)
@property (nonatomic, copy, nullable) void (^onPartial)(NSString *text);   // texto provisional mientras hablas
@property (nonatomic, copy, nullable) void (^onError)(NSString *error);
@property (nonatomic, copy, nullable) void (^onState)(NSString *_Nullable state);   // «Escuchando…», «Transcribiendo…», nil
@end

NS_ASSUME_NONNULL_END
