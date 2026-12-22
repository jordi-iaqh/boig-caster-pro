// Asistente de IA local (Qwen3 4B en llama.cpp), sin conexión a internet.
// Usa el servidor que ya tenga JB Dictado en marcha (127.0.0.1:8179) o arranca uno propio en un puerto libre con el mismo
// modelo. Nunca funciona mientras se emite o se graba: en ese caso no atiende y libera su servidor propio.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCAssistant : NSObject
+ (instancetype)shared;
// Texto corto para la interfaz: «Listo · Qwen3 4B (compartido con JB Dictado)», «Arrancando…», motivo si no hay IA.
@property (nonatomic, readonly) NSString *statusText;
@property (nonatomic, readonly) BOOL busy;
// nil si se puede usar; si no, el motivo (falta el modelo, se está emitiendo…).
- (nullable NSString *)unavailableReason;
+ (BOOL)productionIsLive;
// Pide una respuesta JSON que cumpla schema. El bloque se llama en el hilo principal.
// keyOrder: claves que van primero en cada objeto del esquema (el modelo genera en ese orden); el resto, alfabético.
- (void)askSystem:(NSString *)system user:(NSString *)user schema:(NSDictionary *)schema keyOrder:(NSArray<NSString *> *)keyOrder maxTokens:(NSInteger)maxTokens
       completion:(void (^)(NSDictionary *_Nullable json, NSString *_Nullable error))done;
// Detiene el servidor propio (al salir o al emitir).
- (void)prepareIfPinned;
- (void)shutdown;
@end

NS_ASSUME_NONNULL_END
