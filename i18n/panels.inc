#import "../src/AudioMatrix.h"
#import "../src/StudioCheck.h"
// Include only in a dedicated test build. Never log user input, secrets or device IDs.
#import "../src/StudioSettings.h"
#import "../src/TransitionEditor.h"
#import "../src/OutputEditor.h"
#include "../tools/PlansQA.inc"
static void uiLabel(NSString *s) {
    if (s.length) fprintf(stderr, "UI %s\n", [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
}
static void uiView(NSView *v) {
    if ([v isKindOfClass:NSSecureTextField.class]) return;
    if ([v isKindOfClass:NSSegmentedControl.class]) { NSSegmentedControl *sc=(id)v; for (NSInteger j=0;j<sc.segmentCount;j++) uiLabel([sc labelForSegment:j]); }
    if ([v isKindOfClass:NSTableView.class]) for (NSTableColumn *c in [(NSTableView *)v tableColumns]) uiLabel(c.title);
    if ([v isKindOfClass:NSTextField.class]) uiLabel([(NSTextField *)v placeholderString]);
    if ([NSStringFromClass(v.class) isEqual:@"MRButton"]) uiLabel([v valueForKey:@"title"]);
    if ([v isKindOfClass:NSButton.class]) uiLabel([(NSButton *)v title]);
    if ([v isKindOfClass:NSTextField.class] && ![(NSTextField *)v isEditable]) uiLabel([(NSTextField *)v stringValue]);
    if ([v isKindOfClass:NSPopUpButton.class]) for (NSMenuItem *i in [(NSPopUpButton *)v itemArray]) uiLabel(i.title);
    uiLabel(v.toolTip);
    for (NSView *child in v.subviews) uiView(child);
}
static void uiPanel(NSString *name, NSWindow *w) {
    fprintf(stderr,"PANEL %s\n",name.UTF8String);
    uiLabel(w.title); uiView(w.contentView);
}
static void testPanels(void) {
    if (![NSHomeDirectory() hasSuffix:@"/isolated-ui"]) exit(3);
    MREngine *e=MREngine.shared; 
    NSWindowController *switcher=[NSClassFromString(@"MRMainWindowController") new]; if (!switcher.window) exit(4);
    uiPanel(@"Switcher", switcher.window);
    BCStudioCheck *check=[[BCStudioCheck alloc] initWithEngine:e recovery:nil];
    uiPanel(@"Studio",check.window);
    for (NSMenuItem *menu in NSApp.mainMenu.itemArray) { uiLabel(menu.title); for (NSMenuItem *item in menu.submenu.itemArray) uiLabel(item.title); }
    MRInput *src=[e addInputKind:MRInputKindColour title:@"QA" settings:@{@"color":@(0xff222222)}];
    NSString *clipPath=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Stingers/Barrido azul.mov"];
    MRInput *clip=[e addInputKind:MRInputKindVideoFile title:@"Test Clip" settings:@{@"local_file":clipPath}];
    if (!clip) exit(5);
    uiPanel(@"Clip",[[MRStudioSettings alloc] initWithInput:clip page:@"Recorte"].window);
    uiPanel(@"Playback",[[MRStudioSettings alloc] initWithInput:clip page:@"Fuente"].window);
    [BCAudioFXWindow showForInput:clip];
    [BCWhiteboard showForInput:src near:nil];
    NSArray *made=BCCompositionCreate(@"podcast2",@"Noche",@{@"A":@(src.number),@"B":@(clip.number)},@[],nil);
    if (!made.count) exit(6);
    uiPanel(@"Layout",[[MRStudioSettings alloc] initWithInput:made.firstObject page:@"Composición"].window);
    ((void(*)(id,SEL))objc_msgSend)(switcher,NSSelectorFromString(@"rebuildInputs"));
    uiPanel(@"Switcher inputs",switcher.window);
    MRInputSelector *sel=[[MRInputSelector alloc] initWithEngine:e added:^(MRInput *i){}];
    for (int n=0;n<16;n++) {
        ((void(*)(id,SEL,NSInteger))objc_msgSend)(sel,NSSelectorFromString(@"selectPage:"),n);
        uiPanel([NSString stringWithFormat:@"Input-%d",n],sel.window);
    }
    for (int j=0;j<2;j++) {
        MRStudioSettings *st=[[MRStudioSettings alloc] initWithInput:j?src:nil page:j?@"Fuente":@"Producción"];
        for (NSButton *b in [st valueForKey:@"nav"]) {
            [st setValue:b.identifier forKey:@"page"];
            ((void(*)(id,SEL))objc_msgSend)(st,NSSelectorFromString(@"reload"));
            uiPanel(b.identifier,st.window);
            NSDictionary *fields=[st valueForKey:@"fields"];
            if ([b.identifier isEqual:@"Overlays"] && !fields[@"overlay1Ms"]) exit(7);
            if ([b.identifier isEqual:@"Automatización"] && ![[[(NSPopUpButton *)fields[@"in"] itemAtIndex:0] representedObject] isEqual:@"Ninguna"]) exit(8);
            if ([b.identifier isEqual:@"Producción"] && ![[[(NSPopUpButton *)fields[@"scaling"] itemAtIndex:1] representedObject] isEqual:@"Bicúbico"]) exit(9);
        }
    }
    for(int n=0;n<4;n++) uiPanel(@"Output",[[MROutputEditor alloc] initWithIndex:n].window);
    fprintf(stderr,"PANEL Transitions\n");
    uiView([[MRTransitionEditor alloc] initWithSlot:@"Fade"].view);
    uiPanel(@"Brand",BCBrandKitWindow.shared.window);
    [BCTitleDesigner.shared showGallery];
    uiPanel(@"Titles",BCTitleDesigner.shared.window);
    uiPanel(@"Assistant",BCAssistantPanel.shared.window);
    uiPanel(@"Matrix",[BCAudioMatrix new].window);
    [BCSoundboard.shared show];
    uiPanel(@"DJ",BCSoundboard.shared.window);
    [BCTeleprompter.shared showControls]; [BCCaptions.shared showPanel];
    for (NSWindow *w in NSApp.windows.copy) if (w.visible) {uiPanel(@"Tools",w);[w orderOut:nil];}
    planVerify(switcher,src,clip);
    fprintf(stderr,"PANELS OK\n"); exit(0);
}
