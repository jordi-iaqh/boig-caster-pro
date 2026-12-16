#import "ColorWell.h"

static __weak BCColorWell *gCurrent;   // el recuadro al que va la paleta ahora mismo

@implementation BCColorWell
- (void)mouseDown:(NSEvent *)event {
    if (!self.enabled) return;
    NSColorPanel *p = NSColorPanel.sharedColorPanel;
    p.showsAlpha = NO; p.continuous = YES;
    gCurrent = nil;                       // que poner el color de abajo no cambie el recuadro anterior
    [p setTarget:nil]; [p setAction:NULL];
    p.color = self.color;
    gCurrent = self;
    [p setTarget:self]; [p setAction:@selector(bc_panelChanged:)];
    [p orderFront:nil];
}
- (void)bc_panelChanged:(NSColorPanel *)p {
    if (gCurrent != self || !self.window) return;
    self.color = p.color;
    [self sendAction:self.action to:self.target];
}
- (void)activate:(BOOL)exclusive { }     // nunca se «activa»: la paleta le habla por target/action
- (void)bc_release {
    if (gCurrent == self || !gCurrent) { gCurrent = nil; if (NSColorPanel.sharedColorPanelExists) { [NSColorPanel.sharedColorPanel setTarget:nil]; [NSColorPanel.sharedColorPanel setAction:NULL]; } }
}
- (void)viewWillMoveToWindow:(NSWindow *)w { if (!w && gCurrent == self) [self bc_release]; [super viewWillMoveToWindow:w]; }
- (void)dealloc { if (gCurrent == self || !gCurrent) [self bc_release]; }
@end
