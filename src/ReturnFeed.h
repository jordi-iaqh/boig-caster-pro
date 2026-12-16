// Retorno para invitados (mix-minus): cada invitado recibe el Master menos su propia señal.
#import <Foundation/Foundation.h>
#include <obs.h>

@interface BCReturnConsumer : NSObject
// Audio estéreo intercalado float32 a 48 kHz; nil si no llega nada en `timeout`.
- (NSData *)waitForAudio:(NSTimeInterval)timeout;
@property (readonly) double level; // pico reciente del retorno (dBFS)
@end

@interface BCReturnMixer : NSObject
+ (instancetype)shared;
// Cada entrada con audio se registra; el retorno suma las que están en Master, con su fader y mute.
- (void)tapSource:(obs_source_t *)source;
- (void)untapSource:(obs_source_t *)source;
- (BCReturnConsumer *)addConsumerExcluding:(obs_source_t *)own;
- (void)removeConsumer:(BCReturnConsumer *)consumer;
- (void)stop;
@end

// Vídeo del Programa para el retorno: JPEG pequeños, solo mientras alguien los pide.
@interface BCProgramFeed : NSObject
+ (instancetype)shared;
@property (nonatomic) video_t *video;      // vídeo del lienzo de programa (lo asigna el motor)
// Espera un fotograma más nuevo que *seq (JPEG); nil si no llega en `timeout`.
- (NSData *)waitForFrameAfter:(uint64_t *)seq timeout:(NSTimeInterval)timeout;
- (void)addViewer;
- (void)removeViewer;
- (void)stop;
@end
