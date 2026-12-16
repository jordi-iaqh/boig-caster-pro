// Diseñador de capas: mover, escalar, girar y recortar capas con el ratón sobre una vista del lienzo.
#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, BCLayerTool) { BCLayerToolMove, BCLayerToolCrop };

@interface BCLayerDesigner : NSView
// Cada elemento: @{@"slot":@N, @"settings":dict de capa, @"size":NSValue(NSSize) de la fuente}.
@property (nonatomic, copy) NSArray<NSDictionary *> *layers;
@property (nonatomic) NSInteger selectedSlot;
@property (nonatomic) BCLayerTool tool;
@property (nonatomic, strong) NSColor *accent;
// final=NO durante el arrastre, YES al soltar.
@property (nonatomic, copy) void (^onChange)(NSInteger slot, NSDictionary *settings, BOOL final);
@property (nonatomic, copy) void (^onSelect)(NSInteger slot);
// Ajusta la caja a la parte visible (sin bandas), para que marco, recorte y giro trabajen sobre la imagen real.
+ (NSDictionary *)tightLayout:(NSDictionary *)settings size:(NSSize)size;
+ (NSDictionary *)rotate:(NSDictionary *)settings by:(double)degrees size:(NSSize)size;
+ (NSDictionary *)uncrop:(NSDictionary *)settings size:(NSSize)size;
@end
