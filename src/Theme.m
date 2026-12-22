#import "BCLanguage.h"
#import "Theme.h"
#import <objc/runtime.h>

static NSColor *thRGB(int hex) { return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:1]; }
NSColor *BCThemeBg(void)     { return thRGB(0x090A0D); }
NSColor *BCThemePanel(void)  { return thRGB(0x0E0F12); }
NSColor *BCThemeCard(void)   { return thRGB(0x111215); }
NSColor *BCThemeBorder(void) { return thRGB(0x2A2C31); }
NSColor *BCThemeText(void)   { return thRGB(0xE9ECF1); }
NSColor *BCThemeDim(void)    { return thRGB(0x8B919C); }

void BCThemeStyleCard(NSView *v) {
    v.wantsLayer = YES;
    v.layer.backgroundColor = BCThemeCard().CGColor;
    v.layer.cornerRadius = 12; v.layer.borderWidth = 1; v.layer.borderColor = BCThemeBorder().CGColor;
}

void BCThemeTitle(NSTextField *label, CGFloat size) {
    label.font = BCLitFont(size); label.textColor = BCLitYellow();
}

BCLitButton *BCThemeKey(NSString *title, NSColor *color, id target, SEL action) {
    BCLitButton *b = [BCLitButton keyWithTitle:title color:color target:target action:action];
    return b;
}

static const void *kThSkip = &kThSkip;
void BCThemeSkipWindow(NSWindow *w) { objc_setAssociatedObject(w, kThSkip, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }

static BOOL thSystemColor(NSColor *c) { return !c || c.type == NSColorTypeCatalog; }
static BOOL thBold(NSFont *f) {
    NSNumber *w = [f.fontDescriptor objectForKey:NSFontTraitsAttribute][NSFontWeightTrait];
    return w ? w.doubleValue >= .3 : (f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0;
}

// Botón normal de los paneles convertido en tecla (misma clase sin variables nuevas: solo cambia el dibujo).
// El botón por defecto (Intro) va encendido en amarillo Boig; los demás, teclas apagadas.
@interface BCThemePushKey : NSButton @end
@implementation BCThemePushKey
- (BOOL)wantsUpdateLayer { return NO; }
- (BOOL)allowsVibrancy { return NO; }
- (void)drawRect:(NSRect)dirty {
    BOOL def = [self.keyEquivalent isEqual:@"\r"];
    BOOL on = self.state == NSControlStateValueOn && ([(NSButtonCell *)self.cell showsStateBy] & (NSChangeBackgroundCellMask|NSChangeGrayCellMask));
    // Color por función, como en la mesa: reproducir verde, parar/grabar rojo, Intro amarillo Boig.
    NSString *t = self.title.lowercaseString; NSColor *c = BCLitWhite(); CGFloat idle = .12;
    if (def) { c = BCLitYellow(); idle = .9; }
    else if ([t hasPrefix:@"▶"] || [t hasPrefix:@"reproducir"]) { c = BCLitGreen(); idle = .22; }
    else if ([t hasPrefix:@"■"] || [t hasPrefix:@"parar"] || [t hasPrefix:@"detener"] || [t hasPrefix:@"●"] || [t hasPrefix:@"grabar"]) { c = BCLitRed(); idle = .22; }
    CGFloat lit = !self.enabled ? 0 : on ? .85 : idle;
    NSRect r = NSInsetRect(self.bounds, 2, MAX(0, (self.bounds.size.height - 30) / 2));
    NSRect cap = BCLitKeyDraw(r, c, lit, self.cell.isHighlighted, self.isFlipped);
    BCLitKeyLabel(NSInsetRect(cap, -3, -3), self.title.uppercaseString, c, lit < .5 && self.enabled ? MAX(lit, .42) : lit, 12, self.isFlipped);
}
@end

static NSInteger thCount, thButtons;
static void thWalk(NSView *v) {
    thCount++; if ([v isKindOfClass:NSButton.class]) thButtons++;
    if (v.class == NSButton.class) {
        NSButton *b = (NSButton *)v;
        if ((b.bezelStyle == NSBezelStylePush || b.bezelStyle == 0) && b.isBordered && !b.image && b.title.length && b.bounds.size.height >= 18 && b.bounds.size.height <= 40) {
            b.focusRingType = NSFocusRingTypeNone; object_setClass(b, BCThemePushKey.class); b.needsDisplay = YES;
        }
        return;
    }
    if ([v isKindOfClass:NSVisualEffectView.class]) {    // barras laterales: el negro de la mesa en vez del gris translúcido
        NSVisualEffectView *e = (NSVisualEffectView *)v;
        NSVisualEffectMaterial m = e.material;
        if (m == NSVisualEffectMaterialSidebar || m == NSVisualEffectMaterialHeaderView || m == NSVisualEffectMaterialTitlebar || m == NSVisualEffectMaterialContentBackground || m == NSVisualEffectMaterialWindowBackground) {
            e.blendingMode = NSVisualEffectBlendingModeWithinWindow; e.material = NSVisualEffectMaterialUnderWindowBackground; e.state = NSVisualEffectStateInactive;
        }
    }
    if ([v isKindOfClass:NSSegmentedControl.class]) {
        NSSegmentedControl *sc = (NSSegmentedControl *)v;
        if (!sc.selectedSegmentBezelColor) sc.selectedSegmentBezelColor = [BCLitYellow() blendedColorWithFraction:.55 ofColor:NSColor.blackColor];
        return;
    }
    if ([v isKindOfClass:NSTableView.class]) {           // listas: fondo hundido; las celdas se quedan como están
        NSTableView *t = (NSTableView *)v;
        if (thSystemColor(t.backgroundColor)) t.backgroundColor = BCThemePanel();
        return;
    }
    if ([v isKindOfClass:NSScrollView.class]) {
        NSScrollView *s = (NSScrollView *)v;
        if (s.drawsBackground && thSystemColor(s.backgroundColor)) s.backgroundColor = BCThemePanel();
    } else if ([v isKindOfClass:NSTextView.class]) {
        NSTextView *t = (NSTextView *)v;
        if (t.drawsBackground && thSystemColor(t.backgroundColor)) t.backgroundColor = BCThemePanel();
    } else if ([v isKindOfClass:NSBox.class]) {
        NSBox *b = (NSBox *)v;
        if (b.boxType == NSBoxCustom && b.fillColor.alphaComponent < .99 && b.borderWidth <= 1) {
            if (!objc_getAssociatedObject(b, kThSkip)) {
                b.fillColor = BCThemeCard(); b.borderColor = BCThemeBorder(); b.cornerRadius = 12; b.borderWidth = 1;
                objc_setAssociatedObject(b, kThSkip, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    } else if ([v isKindOfClass:NSSlider.class]) {
        NSSlider *s = (NSSlider *)v;
        if (!s.trackFillColor) s.trackFillColor = BCLitYellow();
        return;
    } else if ([v isKindOfClass:NSTextField.class]) {
        NSTextField *l = (NSTextField *)v;
        // Títulos de sección: etiquetas fijas, gruesas y grandes con el color del sistema.
        if (!l.editable && !l.bezeled && !l.drawsBackground && l.font.pointSize >= 13 && l.font.pointSize <= 22
            && thBold(l.font) && thSystemColor(l.textColor) && ![l.font.fontName isEqual:BCLitFont(13).fontName])
            BCThemeTitle(l, l.font.pointSize + 1);
        return;
    }
    for (NSView *s in v.subviews) thWalk(s);
}

void BCThemeApplyWindow(NSWindow *w) {
    if (!w || objc_getAssociatedObject(w, kThSkip)) return;
    if (!(w.styleMask & NSWindowStyleMaskTitled)) return;               // salidas, pantallas completas, flotantes sin marco
    if ([w isKindOfClass:NSSavePanel.class] || [w isKindOfClass:NSColorPanel.class] || [w isKindOfClass:NSFontPanel.class]) return;
    if ([w.title containsString:@"DJ Caster"]) return;                // ya tiene su propio diseño
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    if (thSystemColor(w.backgroundColor)) w.backgroundColor = BCThemeBg();
    thCount = thButtons = 0;
    if (w.contentView) thWalk(w.contentView);
#ifndef BC_RELEASE
    if (getenv("BC_THEME_LOG")) NSLog(@"[tema] %@ %@ vistas %ld botones %ld", w.title, w.className, (long)thCount, (long)thButtons);
#endif
}

void BCThemeMenu(NSMenu *menu) {
    if (!menu) return;
    for (NSMenuItem *it in menu.itemArray) {
        if (it.isSeparatorItem) continue;
        if (it.submenu) { BCThemeMenu(it.submenu); continue; }
        NSString *t = it.title;
        if ([t hasPrefix:@"● "]) t = [t substringFromIndex:2];
        // Piloto de color delante del texto: verde para iniciar, rojo para detener (sigue al texto si cambia).
        NSColor *led = nil;
        if ([t hasPrefix:@"Stop"] || [t containsString:@" · Stop"] || [t hasPrefix:@"Detener"] || [t hasPrefix:@"Parar"] || [t containsString:@" · Detener"]) led = BCLitRed();
        else if ([t hasPrefix:@"Start"] || [t hasPrefix:@"Go Live"] || [t containsString:@" · Start"] || [t hasPrefix:@"Iniciar"] || [t hasPrefix:@"Emitir"] || [t containsString:@" · Iniciar"]) led = BCLitGreen();
        if (led && !it.image) {
            NSMutableAttributedString *a = [[NSMutableAttributedString alloc] initWithString:@"● " attributes:@{NSForegroundColorAttributeName: led, NSFontAttributeName: [NSFont menuFontOfSize:0]}];
            [a appendAttributedString:[[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: [NSFont menuFontOfSize:0], NSForegroundColorAttributeName: NSColor.labelColor}]];
            it.attributedTitle = a;
        } else if (!led && ![t isEqual:it.title]) it.title = t;
        BOOL header = NO;
        if (@available(macOS 14.0, *)) header = it.isSectionHeader;
        if (header && t.length && !objc_getAssociatedObject(it, kThSkip)) {
            it.attributedTitle = [[NSAttributedString alloc] initWithString:t.uppercaseString attributes:@{NSFontAttributeName: BCLitFont(11), NSForegroundColorAttributeName: BCLitYellow(), NSKernAttributeName: @(.4)}];
            objc_setAssociatedObject(it, kThSkip, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

void BCThemeInstall(void) {
    NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        NSWindow *w = n.object; BCThemeApplyWindow(w);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ BCThemeApplyWindow(w); });
    }];
    // Ventanas que se abren sin ser la principal o que cambian de contenido (páginas de ajustes, editores): repaso ligero cada 0,8 s.
    NSTimer *t = [NSTimer timerWithTimeInterval:.8 repeats:YES block:^(NSTimer *x) {
        for (NSWindow *w in NSApp.windows) if (w.isVisible) BCThemeApplyWindow(w);
    }];
    t.tolerance = .3; [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    // Los menús se visten al construirse (BCThemeMenu): los de los desplegables no se tocan, su texto es su valor.
}
