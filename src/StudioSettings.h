#import <Cocoa/Cocoa.h>
@class MRInput;
@interface MRStudioSettings : NSWindowController
- (instancetype)initWithInput:(MRInput *)input page:(NSString *)page;
@property (nonatomic, copy) void (^openOutput)(NSInteger index);
@property (nonatomic, copy) void (^openMatrix)(void);
- (void)captureAction:(NSString *)action;
- (void)presentFor:(NSWindow *)window;
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^changeSource)(MRInput *input);   // «Cambiar…»: reabre Añadir entrada rellenada
@property (nonatomic, readonly) MRInput *input;
- (void)showPage:(NSString *)page;
@end
