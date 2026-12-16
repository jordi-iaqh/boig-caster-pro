// Reproductor de las listas de música (A y B): fuente de audio propia «boig_deck_player».
// Lee el archivo con AVAudioEngine en modo de render manual y entrega el audio a la mesa con obs_source_output_audio,
// así que pasa por buses, procesado, tarjetas y monitorización como cualquier fuente.
// Ventajas sobre ffmpeg_source: la velocidad cambia en vivo y sin cortes (varispeed = tocadiscos; Key Lock = AVAudioUnitTimePitch,
// misma nota a otra velocidad) y los saltos son instantáneos.
// Ajustes: local_file (texto), speed (1.0 = normal), keylock (bool). Controles de medios de OBS: play/pausa, reiniciar, parar,
// tiempo, duración y estado (obs_source_media_*), igual que un ffmpeg_source.
#import <Foundation/Foundation.h>
#include <obs.h>

void BCRegisterDeckPlayer(void);

// Análisis de una canción para la cabina: BPM y primer golpe (ms). Devuelve NO si no hay ritmo claro.
BOOL BCDeckAnalyzeBPM(NSString *path, double *bpm, double *firstBeatMs);
