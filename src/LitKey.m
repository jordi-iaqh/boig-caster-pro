#import "LitKey.h"
#import <QuartzCore/QuartzCore.h>

static NSColor *lkRGB(int hex) { return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:1]; }
NSColor *BCLitRed(void)    { return lkRGB(0xFF2D2D); }
NSColor *BCLitGreen(void)  { return lkRGB(0x22E06B); }
NSColor *BCLitBlue(void)   { return lkRGB(0x2F8CFF); }
NSColor *BCLitAmber(void)  { return lkRGB(0xFFA414); }
NSColor *BCLitYellow(void) { return lkRGB(0xF6FF00); }
NSColor *BCLitWhite(void)  { return lkRGB(0xF3F3ED); }

NSFont *BCLitFont(CGFloat size) {
    if (@available(macOS 13.0, *)) return [NSFont systemFontOfSize:size weight:NSFontWeightHeavy width:NSFontWidthCondensed];
    return [NSFont systemFontOfSize:size weight:NSFontWeightHeavy];
}

static CGFloat lkLuma(NSColor *c) {
    NSColor *s = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.grayColor;
    return .2126 * s.redComponent + .7152 * s.greenComponent + .0722 * s.blueComponent;
}

NSRect BCLitKeyDraw(NSRect r, NSColor *color, CGFloat lit, BOOL pressed, BOOL flipped) {
    lit = MAX(0, MIN(1, lit));
    color = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.grayColor;
    CGFloat down = flipped ? 90 : -90;               // ángulo de degradado «de arriba abajo» en pantalla
    CGFloat rad = MAX(3, MIN(7, r.size.height * .11));
    // Pozo del panel donde va encajada la tecla.
    NSBezierPath *well = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad + 2 yRadius:rad + 2];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:.012 green:.014 blue:.018 alpha:1]
                                   endingColor:[NSColor colorWithSRGBRed:.10 green:.105 blue:.115 alpha:1]] drawInBezierPath:well angle:down];
    [[NSColor colorWithWhite:0 alpha:.9] setStroke]; well.lineWidth = 1; [well stroke];

    NSRect cap = NSInsetRect(r, 3.5, 3.5);
    if (pressed) cap = NSOffsetRect(NSInsetRect(cap, .5, .5), 0, flipped ? 1 : -1);
    NSBezierPath *capPath = [NSBezierPath bezierPathWithRoundedRect:cap xRadius:rad yRadius:rad];

    // Halo de luz alrededor de la tecla encendida.
    if (lit > .05) {
        [NSGraphicsContext saveGraphicsState];
        NSShadow *glow = [NSShadow new]; glow.shadowColor = [color colorWithAlphaComponent:.9 * lit];
        glow.shadowBlurRadius = 4 + 12 * lit; glow.shadowOffset = NSZeroSize; [glow set];
        [color setFill]; [capPath fill];
        [NSGraphicsContext restoreGraphicsState];
    }
    // Cuerpo de plástico: tintado oscuro apagada, color pleno encendida.
    NSColor *base = [color blendedColorWithFraction:(1 - lit) * .80 ofColor:NSColor.blackColor];
    NSColor *top = [base blendedColorWithFraction:.10 + .22 * lit ofColor:NSColor.whiteColor];
    NSColor *bottom = [base blendedColorWithFraction:.30 - .12 * lit ofColor:NSColor.blackColor];
    [[[NSGradient alloc] initWithStartingColor:top endingColor:bottom] drawInBezierPath:capPath angle:down];

    [NSGraphicsContext saveGraphicsState]; [capPath addClip];
    // Difusor: la luz sale más fuerte por el centro de la tapa.
    if (lit > .05) {
        NSGradient *core = [[NSGradient alloc] initWithColorsAndLocations:
            [NSColor colorWithWhite:1 alpha:.50 * lit], 0.0, [color colorWithAlphaComponent:.0], 1.0, nil];
        [core drawInBezierPath:capPath relativeCenterPosition:NSMakePoint(0, flipped ? .25 : -.25)];
    }
    // Brillo especular en la mitad de arriba.
    NSRect gloss = cap; gloss.size.height *= .46; if (!flipped) gloss.origin.y = NSMaxY(cap) - gloss.size.height;
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:.16 + .10 * lit] endingColor:[NSColor colorWithWhite:1 alpha:0]]
        drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:gloss xRadius:rad yRadius:rad] angle:down];
    [NSGraphicsContext restoreGraphicsState];
    // Cantos: luz fina arriba y filo oscuro.
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cap, .5, .5) xRadius:rad - .5 yRadius:rad - .5];
    rim.lineWidth = 1; [[NSColor colorWithWhite:1 alpha:.08 + .30 * lit] setStroke]; [rim stroke];
    capPath.lineWidth = 1; [[NSColor colorWithWhite:0 alpha:.65] setStroke]; [capPath stroke];
    return cap;
}

void BCLitKeyLabel(NSRect cap, NSString *text, NSColor *color, CGFloat lit, CGFloat fontSize, BOOL flipped) {
    if (!text.length) return;
    BOOL dark = lit > .5 && lkLuma(color) > .45;
    NSColor *ink = dark ? [NSColor colorWithSRGBRed:.04 green:.045 blue:.05 alpha:.92]
                        : (lit > .5 ? [NSColor colorWithWhite:1 alpha:.98] : [NSColor colorWithWhite:.92 alpha:.62 + .25 * lit]);
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter; ps.lineBreakMode = NSLineBreakByWordWrapping;
    NSMutableDictionary *a = [@{NSForegroundColorAttributeName: ink, NSFontAttributeName: BCLitFont(fontSize), NSParagraphStyleAttributeName: ps, NSKernAttributeName: @(.3)} mutableCopy];
    if (!dark) { NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:.6]; sh.shadowBlurRadius = 2; sh.shadowOffset = NSMakeSize(0, flipped ? 1 : -1); a[NSShadowAttributeName] = sh; }
    NSRect box = NSInsetRect(cap, 5, 3);
    NSStringDrawingOptions o = NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine;
    NSRect need = [text boundingRectWithSize:NSMakeSize(box.size.width, box.size.height) options:o attributes:a];
    CGFloat h = MIN(box.size.height, ceil(need.size.height));
    [text drawWithRect:NSMakeRect(box.origin.x, NSMidY(box) - h / 2, box.size.width, h) options:o attributes:a];
}

@implementation BCLitButton
+ (instancetype)keyWithTitle:(NSString *)title color:(NSColor *)color target:(id)target action:(SEL)action {
    BCLitButton *b = [self buttonWithTitle:title target:target action:action];
    b.bordered = NO; b.litColor = color; b.litLevel = .12; b.fontSize = 12; b.focusRingType = NSFocusRingTypeNone;
    return b;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)setState:(NSControlStateValue)s { [super setState:s]; self.needsDisplay = YES; }
- (void)setForceLit:(BOOL)f { if (_forceLit != f) { _forceLit = f; self.needsDisplay = YES; } }
- (void)setTitle:(NSString *)t { [super setTitle:t]; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
    BOOL on = self.forceLit || self.state == NSControlStateValueOn;
    CGFloat lit = on ? 1 : self.litLevel;
    if (on && self.blink) lit = .55 + .45 * (sin(CACurrentMediaTime() * 6) + 1) / 2;
    if (!self.enabled) lit = 0;
    NSColor *c = self.litColor ?: BCLitYellow();
    NSRect cap = BCLitKeyDraw(self.bounds, c, lit, self.cell.isHighlighted, self.isFlipped);
    CGFloat fs = self.fontSize > 0 ? self.fontSize : 12;
    BCLitKeyLabel(cap, self.title.uppercaseString, c, self.enabled ? lit : 0, fs, self.isFlipped);
}
@end
