// Salidas físicas de los buses de audio (como Ajustes → Salidas de audio en vMix).
// Cada bus (Master y A–E) puede enviarse a un dispositivo CoreAudio y a un par de
// canales concreto. Los auriculares usan la salida de monitorización del motor.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

enum { BCBusCount = 6 };   // Master + A–E: las seis mezclas que admite libobs 33

@interface BCBusOutputs : NSObject
+ (instancetype)shared;
+ (NSArray<NSString *> *)busNames;     // @"Master", @"A" … @"E"
+ (NSArray<NSString *> *)busLetters;   // @"M", @"A" … @"E"
// Dispositivos con salida: @{name, uid, channels}
+ (NSArray<NSDictionary *> *)devices;
// Ajustes generales → clave "busOutputs" = { "Master": {uid, pair, db}, "A": … }
- (void)apply:(NSDictionary *)generalSettings;
- (void)stopAll;
- (nullable NSString *)deviceNameForBus:(NSUInteger)bus;   // nil si el bus no sale por ningún dispositivo
- (nullable NSString *)errorForBus:(NSUInteger)bus;
@end

NS_ASSUME_NONNULL_END
