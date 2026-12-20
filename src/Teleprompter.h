#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN
// Boig Prompter: biblioteca de guiones, estilo (fuente, colores, espejo, orientación) y avance manual,
// por velocidad, por duración total, por intervalos o siguiendo la voz en tiempo real (Speech de Apple, en el Mac).
typedef NS_ENUM(NSInteger, BCPrompterMode) { BCPrompterManual, BCPrompterSpeed, BCPrompterDuration, BCPrompterInterval, BCPrompterVoice };

@interface BCTeleprompter : NSObject
+ (instancetype)shared;
- (void)showControls;                 // ventana de control (guiones, estilo, modos)
- (void)showDisplay;                  // pantalla del prompter (ventana aparte, para otro monitor o el cristal)
- (void)togglePlay;
- (void)restart;
- (void)nudge:(CGFloat)lines;         // ±líneas (flechas, rueda)
- (BOOL)isPrompterWindow:(NSWindow *)w;
- (BOOL)handleKey:(NSEvent *)e;   // YES si la tecla era del prompter
// Guiones, para el MCP (índices desde 0).
- (NSArray<NSDictionary *> *)scriptSummaries;          // numero (1…), titulo, palabras, minutos, activo
- (nullable NSDictionary *)scriptAt:(NSInteger)index;   // titulo, texto
- (NSInteger)addScriptTitle:(NSString *)title text:(NSString *)text;   // devuelve el índice
- (BOOL)updateScript:(NSInteger)index title:(nullable NSString *)title text:(nullable NSString *)text;
- (BOOL)removeScript:(NSInteger)index;
- (BOOL)selectScript:(NSInteger)index;
- (NSInteger)currentScript;
- (void)setMode:(BCPrompterMode)mode;
- (void)setWordsPerMinute:(double)wpm;
- (void)setDurationSeconds:(double)secs;
- (NSDictionary *)statusInfo;
// Para leerlo en otro dispositivo: posición como carácter del guion (cada pantalla corta las líneas a su manera).
// El texto y el estilo solo se incluyen si `rev` no es la versión actual.
- (NSDictionary *)remoteInfoKnowing:(NSInteger)rev;
+ (NSString *)cleanText:(NSString *)text;   // quita espacios dobles, saltos sobrantes y restos de Word o PDF
@property (nonatomic, readonly) BOOL playing;
@property (nonatomic, readonly) BCPrompterMode mode;
@end
NS_ASSUME_NONNULL_END
