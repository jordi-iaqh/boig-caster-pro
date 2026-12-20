// Salidas directas a tarjetas de sonido para la botonera.
// Cada tarjeta (dispositivo CoreAudio + par de canales) es una cola de audio propia que
// suma las fuentes que se le conectan. Una fuente puede ir a varias tarjetas a la vez y
// también a la mezcla de la mesa: son caminos independientes.
#import <Foundation/Foundation.h>
#include <obs.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct BCSBFeed BCSBFeed;

@interface BCSBCards : NSObject
+ (instancetype)shared;
// Salidas estéreo disponibles: @{key: "uid#par", name: "Tarjeta · 3+4"}
+ (NSArray<NSDictionary *> *)outputs;
+ (nullable NSString *)nameForKey:(NSString *)key;
// Conecta el audio de una fuente a una tarjeta. Devuelve NULL si la tarjeta no está.
- (nullable BCSBFeed *)attach:(obs_source_t *)source toCard:(NSString *)key;
- (void)detach:(BCSBFeed *)feed;
- (void)keepCardOpen:(NSString *)key;   // no la cierra al quedarse sin uso (salida de escucha: abrirla cada vez da un golpe)
- (void)shutdown;
@end

void BCSBFeedSetGain(BCSBFeed *feed, float gain);
uint64_t BCSBFeedFramesPlayed(BCSBFeed *feed);
// Lo que tarda en oírse por la tarjeta el audio que la fuente entrega ahora (ms, medido en marcha). −1 si aún no se sabe.
double BCSBFeedDelayMs(BCSBFeed *feed);

NS_ASSUME_NONNULL_END
