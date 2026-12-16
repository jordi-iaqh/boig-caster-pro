// Limpieza de voz con IA (DeepFilterNet 3, licencia MIT/Apache): filtro de audio propio
// ("boig_voice_clean", nombre "BC Limpieza de voz") que va el primero en la cadena de la entrada.
// Añade 40 ms de retardo, que se compensan adelantando la marca de tiempo del audio.
#import "Engine.h"

void BCRegisterVoiceClean(void);
// Si la fuente es un micrófono (coreaudio_input_capture) y no tiene limpieza, se la añade:
// activada si el dispositivo es físico (USB, integrado, Bluetooth…), desactivada si es virtual
// (mezclas de Wave Link, Voz Boig, Zoom…), para no limpiar dos veces una voz ya procesada.
void BCVoiceCleanEnsure(obs_source_t *audio);
// Devuelve (creándolo si create y hace falta, desactivado) el filtro. El llamador libera con obs_source_release.
obs_source_t *BCVoiceCleanFor(obs_source_t *audio, BOOL create);
BOOL BCVoiceCleanSelfTest(void);
