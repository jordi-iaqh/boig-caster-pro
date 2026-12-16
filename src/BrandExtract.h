// Saca los datos de una marca de un PDF (Brand Book), una captura o imagen, un logotipo o una web.
// Reúne textos, colores (por peso), tipografías y un posible logotipo; luego la IA local (o reglas, si no hay IA)
// lo convierte en un kit de marca. Todo en segundo plano; los bloques se llaman en el hilo principal.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// info: source (texto para la interfaz), title, description, text (≤4000), colors (#RRGGBB por peso),
//       chroma (los que tienen matiz, por peso), light (BOOL: la fuente es de fondo claro), fonts (nombres),
//       logo (ruta local de una imagen de logotipo, si la hay), web (dominio).
@interface BCBrandExtract : NSObject
+ (void)gatherFromFile:(NSString *)path completion:(void (^)(NSDictionary *_Nullable info, NSString *_Nullable error))done;
+ (void)gatherFromURL:(NSString *)url completion:(void (^)(NSDictionary *_Nullable info, NSString *_Nullable error))done;
// Convierte info en cambios para el kit: @{colors:{…}, fonts:{heading, body}, info:{brand, slogan, web, social, hashtag},
// style:{corners, motion}, logo, note}. Usa la IA local si está disponible; si no, reglas.
+ (void)proposeKitFrom:(NSDictionary *)info completion:(void (^)(NSDictionary *proposal))done;
@end

NS_ASSUME_NONNULL_END
