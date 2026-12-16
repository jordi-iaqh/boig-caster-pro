// Reconocimiento de voz continuo en el Mac (Speech de Apple), con el micrófono elegido.
// Lo usan el teleprompter («Sigue mi voz») y los subtítulos en directo.
#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN
@interface BCSpeechEar : NSObject
@property (nonatomic, copy, nullable) void (^onText)(NSString *text, NSInteger task);      // transcripción provisional de la petición en curso
@property (nonatomic, copy, nullable) void (^onFinal)(NSArray<NSDictionary *> *segments, NSTimeInterval start);   // text, t, d (s desde start, en systemUptime)
@property (nonatomic, copy, nullable) void (^onStatus)(NSString *status, BOOL ok);
@property (nonatomic, readonly) BOOL running;
@property (nonatomic) BOOL punctuation;   // puntos, comas, mayúsculas e interrogaciones (subtítulos); el teleprompter lo quiere sin
- (void)startWithDevice:(nullable NSString *)uid locale:(nullable NSString *)locale;
- (void)stop;
- (void)finishThenStop;
- (void)flush;            // cierra la frase en curso (llega como resultado final) y sigue escuchando   // espera el último resultado final y luego se para
@end
NS_ASSUME_NONNULL_END
