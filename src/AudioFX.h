// Procesador de audio por entrada: ecualizador paramétrico de 16 bandas, compresor multibanda (3 bandas),
// autoganancia y limitador de seguridad. Es un filtro de audio propio ("boig_audio_fx") que se guarda con la sesión.
#import "Engine.h"

#define BC_EQ_BANDS 16
#define BC_MBC_BANDS 3

typedef NS_ENUM(NSInteger, BCEQType) { BCEQPeak, BCEQLowShelf, BCEQHighShelf, BCEQHighPass, BCEQLowPass, BCEQNotch };

void BCRegisterAudioFX(void);
// Devuelve (creándolo si hace falta) el procesador de la entrada. El llamador libera con obs_source_release.
obs_source_t *BCAudioFXFor(MRInput *input, BOOL create);
// Respuesta del EQ en dB a una frecuencia, para dibujar la curva.
double BCEQResponse(obs_data_t *settings, double hz);
NSArray<NSString *> *BCEQTypeNames(void);

typedef struct { float gr[BC_MBC_BANDS]; float agcGain, inDb, outDb, limiter; } BCAudioFXStats;
BOOL BCAudioFXReadStats(obs_source_t *filter, BCAudioFXStats *out);

BOOL BCAudioFXSelfTest(void);

@interface BCAudioFXWindow : NSWindowController
+ (void)showForInput:(MRInput *)input;
// La misma ventana para un procesador que no es de una entrada (salidas de la botonera, listas de música).
// changed se llama tras cada cambio; stats devuelve el procesador que está sonando para los medidores.
+ (void)showForFilter:(obs_source_t *)filter key:(NSString *)key title:(NSString *)title
              changed:(void (^)(void))changed stats:(obs_source_t * (^)(void))stats;
@end
