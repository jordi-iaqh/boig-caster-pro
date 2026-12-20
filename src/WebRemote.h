#import <Foundation/Foundation.h>

@interface BCWebRemote : NSObject
+ (instancetype)shared;
+ (NSArray<NSDictionary *> *)interfaces;
@property(nonatomic,copy) NSDictionary *(^snapshot)(void);
@property(nonatomic,copy) BOOL (^command)(NSDictionary *);
@property(nonatomic,readonly) NSString *address;
@property(nonatomic,readonly) NSString *status;
@property(nonatomic,readonly) NSString *invitation;       // enlace con mando
@property(nonatomic,readonly) NSString *viewInvitation;   // enlace solo para ver: guion y Programa
@property(nonatomic,copy) NSDictionary *(^prompter)(NSInteger knownRev);   // guion y posición del teleprompter
@property(nonatomic,readonly) BOOL addressIsCurrent;      // NO si el Mac ha cambiado de red desde que se abrió
- (void)restart;                                          // vuelve a abrir con los mismos ajustes (enlaces nuevos)
- (void)configure:(NSDictionary *)settings;
- (void)rotateKey;
// Códigos de 6 cifras para entrar sin QR. Solo valen mientras `pairing` sea YES (panel abierto); nil si no hay servidor.
@property(nonatomic) BOOL pairing;
@property(nonatomic,readonly) NSString *viewCode, *controlCode;
@end
