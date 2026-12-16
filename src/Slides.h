#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN
// Diapositivas: PDF, PowerPoint/Keynote (vía Keynote) e imágenes sueltas o carpetas → PNG 1920×1080 numerados.
// La entrada es una imagen con settings mesaSlides (rutas), mesaSlideIndex y mesaSlideSources (originales).
NSArray<NSString *> *BCSlideFileTypes(void);
BOOL BCIsSlidesInput(NSDictionary *settings);
// Rutas de las diapositivas. Las listas no sobreviven al guardar la sesión (obs_data no guarda listas de texto),
// así que si falta mesaSlides se leen los PNG de la carpeta de la diapositiva actual (…/Diapositivas/<nombre>/).
NSArray<NSString *> *BCSlidePaths(NSDictionary *settings);
NSArray<NSString *> *BCSlideSources(NSDictionary *settings);
void BCSlidesImport(NSArray<NSString *> *paths, NSString *name,
                    void (^progress)(NSString *message),
                    void (^done)(NSArray<NSString *> *_Nullable slides, NSString *_Nullable error));
NS_ASSUME_NONNULL_END
