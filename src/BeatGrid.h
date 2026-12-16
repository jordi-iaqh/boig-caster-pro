// Rejilla de golpes para la cabina de DJ (listas A y B): análisis de la canción y ataques precisos.
// Pensado también para música latina en vivo (salsa, son, merengue): el tempo de una orquesta se mueve y el bajo
// va anticipado, así que la rejilla no es un BPM fijo enganchado a los graves, sino una lista de golpes que sigue
// a la percusión aguda (campana, güiro, timbal, clave) a lo largo de toda la canción.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// BPM medio, primer golpe (ms) y todos los golpes (ms, crecientes). NO si no hay ritmo claro.
BOOL BCBeatAnalyze(NSString *path, double *bpm, double *firstBeatMs, NSArray<NSNumber *> *_Nullable *_Nullable beatsMs);

// Ataque (golpe, consonante, nota) más fuerte a menos de «windowMs» de «ms», con precisión de 1 ms. −1 si no hay ninguno claro.
double BCBeatNearestAttack(NSString *path, double ms, double windowMs);

// Primer sonido de verdad a partir de una posición aproximada (ms), a la muestra: la primera que pasa de «threshold» (amplitud 0–1).
double BCBeatFirstSound(NSString *path, double approxMs, float threshold);

// Rejilla: posición en golpes (fraccionaria) ↔ ms. Con lista de golpes sigue el tempo de cada tramo; sin ella, BPM fijo.
double BCBeatCoord(NSArray<NSNumber *> *_Nullable beats, double bpm, double firstMs, double ms);
double BCBeatMs(NSArray<NSNumber *> *_Nullable beats, double bpm, double firstMs, double coord);

NS_ASSUME_NONNULL_END
