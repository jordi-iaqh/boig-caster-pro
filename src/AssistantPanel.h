// Asistente Boig: ventana de conversación con la IA local para organizar entradas (fase 2) y para ayuda,
// diagnóstico y ajustes de configuración (fase 3), por texto o por voz (fase 4).
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface BCAssistantPanel : NSWindowController
+ (instancetype)shared;
- (void)show;
- (void)send:(NSString *)request;          // como si se escribiera en el campo y se pulsara Intro
- (void)review;                            // «Revisar configuración»: diagnóstico al momento + explicación de la IA
- (void)toggleVoice;                       // ⌥⌘V: empieza o termina de escuchar
@end

// Diagnóstico sin IA: avisos concretos sobre la sesión actual (señal, audio, disco, rendimiento…).
NSArray<NSString *> *BCDiagnosticWarnings(void);
// Resumen de la configuración para el asistente (nunca incluye claves de emisión ni servidores).
NSString *BCConfigurationSummary(void);

NS_ASSUME_NONNULL_END
