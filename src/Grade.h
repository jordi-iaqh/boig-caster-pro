#import "Engine.h"
void BCRegisterGrade(void);
NSArray<NSString *> *BCCubeNames(MRInput *input);
NSString *BCAppendCube(MRInput *input, NSString *path, NSString **error);
// LUTs de la casa: «Sombra» y «Retoque», siempre presentes en cada entrada de vídeo, apagadas al crearlas.
void BCEnsureHouseLUTs(MRInput *input);
NSString *BCHouseLUTName(NSString *filterName);
BOOL BCSetCube(MRInput *input, NSString *path, NSString **error);
@interface BCGradePanel : NSView
- (instancetype)initWithInput:(MRInput *)input;
@end
