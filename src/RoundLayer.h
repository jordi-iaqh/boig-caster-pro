// Capas con esquinas redondeadas: envoltorio que dibuja otra fuente recortada y con las esquinas
// redondeadas, y rectángulo de color redondeado para el marco.
#import <Foundation/Foundation.h>
#include <obs.h>

void BCRegisterRoundLayer(void);
// Envoltorio de `target` (referencia débil). Devuelve una fuente privada con una referencia propia.
obs_source_t *BCRoundCreateWrap(obs_source_t *target);
// Rectángulo de color redondeado (para el marco).
obs_source_t *BCRoundCreateColor(void);
BOOL BCRoundIsWrap(obs_source_t *source);
BOOL BCRoundIsColor(obs_source_t *source);
// Fuente que dibuja el envoltorio (sin referencia; solo para comparar), o la propia fuente si no es envoltorio.
obs_source_t *BCRoundIdentity(obs_source_t *source);
// YES si el envoltorio dibuja `target`.
BOOL BCRoundWraps(obs_source_t *wrap, obs_source_t *target);
// Recorte (px de la fuente) y radio (px de la fuente).
void BCRoundSetWrap(obs_source_t *wrap, int left, int top, int right, int bottom, float radius);
// Color ABGR empaquetado, tamaño y radio en px.
void BCRoundSetColor(obs_source_t *source, uint32_t color, uint32_t width, uint32_t height, float radius);
// Copia privada de un envoltorio o de un marco (mismos ajustes), para animarla sin tocar el original.
obs_source_t *BCRoundCopy(obs_source_t *source);
// Radio actual (px propios) y, para el marco, color.
float BCRoundRadius(obs_source_t *source);
uint32_t BCRoundColor(obs_source_t *source);
// Tamaño sin recortar de la fuente envuelta.
NSSize BCRoundTargetSize(obs_source_t *wrap);
// Recorte actual del envoltorio (px de la fuente): izquierda, arriba, derecha, abajo.
void BCRoundGetWrap(obs_source_t *wrap, double crop[4]);
// Como BCRoundSetWrap, con recorte fraccionario (para animaciones suaves).
void BCRoundSetWrapf(obs_source_t *wrap, float left, float top, float right, float bottom, float radius);
