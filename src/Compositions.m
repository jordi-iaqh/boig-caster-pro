#import "BCLanguage.h"
#import "Compositions.h"
#import "BrandKit.h"

// Lienzo lógico 1920 × 1080; márgenes de 72 px y separación de 24 px.
static NSDictionary *box(NSString *slot, double x, double y, double w, double h) {
    return @{@"slot":slot, @"x":@(x), @"y":@(y), @"w":@(w), @"h":@(h)};
}
static NSDictionary *shot(NSString *name, NSArray *boxes) { return @{@"name":name, @"boxes":boxes}; }
// Misma toma vista en espejo (izquierda ↔ derecha), con otro nombre.
static NSDictionary *mirrored(NSString *name, NSDictionary *src) {
    NSMutableArray *boxes = [NSMutableArray array];
    for (NSDictionary *b in src[@"boxes"]) {
        double x = [b[@"x"] doubleValue], w = [b[@"w"] doubleValue];
        [boxes addObject:box(b[@"slot"], 1920 - x - w, [b[@"y"] doubleValue], w, [b[@"h"] doubleValue])];
    }
    return shot(name, boxes);
}
// Plantilla espejo de otra: mismos huecos, tomas al lado contrario.
static NSDictionary *mirroredTemplate(NSDictionary *t, NSString *tid, NSString *name, NSString *about, NSArray<NSString *> *names) {
    NSMutableArray *shots = [NSMutableArray array];
    for (NSUInteger k = 0; k < [t[@"shots"] count]; k++) [shots addObject:mirrored(names[k], t[@"shots"][k])];
    return @{@"id":tid, @"name":name, @"slots":t[@"slots"], @"about":about, @"shots":shots};
}

NSArray<NSDictionary *> *BCCompositionScreenChoices(void) {
    NSMutableArray *out = [NSMutableArray array]; NSInteger k = 0;
    for (NSDictionary *d in [MREngine.shared availableDevicesForKind:MRInputKindScreen])
        [out addObject:@{@"name":[NSString stringWithFormat:BCTr(@"🖥 Capturar pantalla · %@"), d[@"name"]], @"value":@(-(++k)), @"id":d[@"id"], @"screen":d[@"name"]}];
    return out;
}
NSInteger BCCompositionResolveSlot(NSInteger value) {
    if (value >= 0) return value;
    MREngine *e = MREngine.shared;
    for (NSDictionary *c in BCCompositionScreenChoices()) if ([c[@"value"] integerValue] == value) {
        for (MRInput *i in e.inputs)
            if (i.kind == MRInputKindScreen && [i.settingsSnapshot[@"display_uuid"] isEqual:c[@"id"]]) return i.number;
        if (!CGPreflightScreenCaptureAccess()) CGRequestScreenCaptureAccess();
        MRInput *n = [e addInputKind:MRInputKindScreen title:[NSString stringWithFormat:BCTr(@"Escritorio · %@"), c[@"screen"]]
                            settings:@{@"display_uuid":c[@"id"], @"show_cursor":@YES}];
        if (n) [NSNotificationCenter.defaultCenter postNotificationName:@"BCInputsChanged" object:nil];
        return n ? n.number : 0;
    }
    return 0;
}
NSArray<NSString *> *BCCompositionLetters(void) { return @[@"A",@"B",@"C",@"D",@"E",@"F"]; }
NSArray<NSString *> *BCCompositionStyles(void) { return @[@"Noche",@"Cálido",@"Grafito",@"Claro",@"Marca",@"Color liso",@"Degradado",@"Imagen"]; }
static BOOL builtIn(NSString *style) { return [@[@"Noche",@"Cálido",@"Grafito",@"Claro"] containsObject:style ?: @""]; }
// Aspecto con sus valores por defecto: estilo, colores del fondo (ABGR), imagen, tarjetas, borde y esquinas.
NSDictionary *BCCompositionLook(NSDictionary *info) {
    NSMutableDictionary *l = [@{@"style":@"Noche", @"bgColor":@(0xFF3A2210u), @"bgColor2":@(0xFF7A3A1Au), @"bgImage":@"",
                                @"cards":@YES, @"borderWidth":@0, @"radius":@18, @"rounded":@YES} mutableCopy];
    for (NSString *k in @[@"style",@"bgColor",@"bgColor2",@"bgImage",@"cards",@"borderWidth",@"borderColor",@"radius",@"rounded"]) if (info[k]) l[k] = info[k];
    if ([l[@"style"] isEqual:@"Marca"]) {
        // Colores del kit de marca (el de la composición o, si no hay, el activo). Borde, grosor y esquinas: los
        // que haya elegido el usuario o, si no, los de la marca.
        NSDictionary *kit = [BCBrandKit kitWithId:[info[@"brandKit"] isKindOfClass:NSString.class] ? info[@"brandKit"] : @""] ?: BCBrandKit.activeKit;
        NSDictionary *brand = kit ? [BCBrandKit compositionLookForKit:kit] : @{};
        if (brand[@"bgColor"]) { l[@"bgColor"] = brand[@"bgColor"]; l[@"bgColor2"] = brand[@"bgColor2"]; }
        for (NSString *k in @[@"borderColor",@"borderWidth",@"radius",@"rounded"]) if (!info[k] && brand[k]) l[k] = brand[k];
        // Imagen de fondo 16:9 del kit, si la tiene.
        NSString *bgPic = kit ? [BCBrandKit logoPath:kit slot:@"background" fallback:NO] : nil;
        l[@"bgImage"] = bgPic ?: @"";
    }
    return l;
}
static double effectiveRadius(NSDictionary *look) { return [look[@"rounded"] boolValue] ? MAX(0, [look[@"radius"] doubleValue]) : 0; }
static void abgr(uint32_t v, CGFloat out[3]) { out[0] = (v & 255) / 255.0; out[1] = ((v >> 8) & 255) / 255.0; out[2] = ((v >> 16) & 255) / 255.0; }

NSArray<NSDictionary *> *BCCompositionTemplates(void) {
    static NSArray *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        all = @[
            @{@"id":@"podcast2", @"name":BCTr(@"Podcast a dos"), @"slots":@2, @"about":BCTr(@"Conductor (A) e invitado (B)."),
              @"shots":@[shot(BCTr(@"Los dos"), @[box(@"A",72,72,876,936), box(@"B",972,72,876,936)]),
                         shot(BCTr(@"A destacado"), @[box(@"A",72,72,1200,936), box(@"B",1320,188,528,704)]),
                         shot(BCTr(@"B destacado"), @[box(@"A",72,188,528,704), box(@"B",648,72,1200,936)]),
                         shot(BCTr(@"Lado a lado 16:9"), @[box(@"A",72,294,876,493), box(@"B",972,294,876,493)])]},
            @{@"id":@"podcast3", @"name":BCTr(@"Podcast a tres"), @"slots":@3, @"about":BCTr(@"Conductor (A) y dos invitados (B, C)."),
              @"shots":@[shot(BCTr(@"Los tres"), @[box(@"A",72,72,576,936), box(@"B",672,72,576,936), box(@"C",1272,72,576,936)]),
                         shot(BCTr(@"A al centro"), @[box(@"B",72,188,408,704), box(@"A",504,72,912,936), box(@"C",1440,188,408,704)]),
                         shot(BCTr(@"A grande + B y C"), @[box(@"A",72,72,1200,936), box(@"B",1296,72,552,456), box(@"C",1296,552,552,456)]),
                         shot(BCTr(@"Pirámide 16:9"), @[box(@"B",137,72,811,456), box(@"C",972,72,811,456), box(@"A",554,552,811,456)])]},
            @{@"id":@"mesa4", @"name":BCTr(@"Mesa de cuatro"), @"slots":@4, @"about":BCTr(@"Cuatro personas: tertulia o mesa redonda."),
              @"shots":@[shot(BCTr(@"Cuadrícula"), @[box(@"A",72,72,876,456), box(@"B",972,72,876,456), box(@"C",72,552,876,456), box(@"D",972,552,876,456)]),
                         shot(BCTr(@"Fila de cuatro"), @[box(@"A",72,160,426,760), box(@"B",522,160,426,760), box(@"C",972,160,426,760), box(@"D",1422,160,426,760)]),
                         shot(BCTr(@"A destacado + 3"), @[box(@"A",72,72,1200,936), box(@"B",1296,72,552,296), box(@"C",1296,392,552,296), box(@"D",1296,712,552,296)])]},
            @{@"id":@"panel5", @"name":BCTr(@"Panel de cinco"), @"slots":@5, @"about":BCTr(@"Moderador (A) y cuatro ponentes."),
              @"shots":@[shot(BCTr(@"Moderador + 4"), @[box(@"A",72,72,864,936), box(@"B",960,72,432,456), box(@"C",1416,72,432,456), box(@"D",960,552,432,456), box(@"E",1416,552,432,456)]),
                         shot(BCTr(@"Dos arriba, tres abajo"), @[box(@"A",72,72,876,456), box(@"B",972,72,876,456), box(@"C",72,552,576,456), box(@"D",672,552,576,456), box(@"E",1272,552,576,456)]),
                         shot(BCTr(@"Fila de cinco"), @[box(@"A",72,160,336,760), box(@"B",432,160,336,760), box(@"C",792,160,336,760), box(@"D",1152,160,336,760), box(@"E",1512,160,336,760)])]},
            @{@"id":@"panel6", @"name":BCTr(@"Panel de seis"), @"slots":@6, @"about":BCTr(@"Hasta seis personas: A modera."),
              @"shots":@[shot(BCTr(@"Cuadrícula 3 × 2"), @[box(@"A",72,72,576,456), box(@"B",672,72,576,456), box(@"C",1272,72,576,456),
                                                      box(@"D",72,552,576,456), box(@"E",672,552,576,456), box(@"F",1272,552,576,456)]),
                         shot(BCTr(@"Moderador + 5"), @[box(@"A",432,72,1056,594), box(@"B",72,690,336,318), box(@"C",432,690,336,318),
                                                  box(@"D",792,690,336,318), box(@"E",1152,690,336,318), box(@"F",1512,690,336,318)]),
                         shot(BCTr(@"Dos filas 16:9"), @[box(@"A",24,187,613,345), box(@"B",653,187,613,345), box(@"C",1282,187,613,345),
                                                   box(@"D",24,548,613,345), box(@"E",653,548,613,345), box(@"F",1282,548,613,345)])]},
            @{@"id":@"pantalla", @"name":BCTr(@"Presentador y pantalla"), @"slots":@2, @"about":BCTr(@"Presentador (A) y pantalla compartida o diapositivas (B)."),
              @"shots":@[shot(BCTr(@"Pantalla + A"), @[box(@"B",72,162,1344,756), box(@"A",1440,268,408,544)]),
                         shot(BCTr(@"Pantalla completa + A"), @[box(@"B",0,0,1920,1080), box(@"A",1488,744,360,264)]),
                         shot(BCTr(@"A + pantalla"), @[box(@"A",72,72,876,936), box(@"B",972,294,876,493)])]},
            @{@"id":@"diapos", @"name":BCTr(@"Presentación · cámara a la derecha"), @"slots":@2, @"about":BCTr(@"Tu cámara (A) a la derecha y las diapositivas (B) a la izquierda. Hay versión con la cámara a la izquierda."),
              @"shots":@[shot(BCTr(@"Diapositivas + cámara"), @[box(@"B",72,162,1344,756), box(@"A",1440,268,408,544)]),
                         shot(BCTr(@"Diapositivas + cámara grande"), @[box(@"B",72,250,1032,581), box(@"A",1128,72,720,936)]),
                         shot(BCTr(@"Mitad y mitad"), @[box(@"B",72,294,876,493), box(@"A",972,72,876,936)]),
                         shot(BCTr(@"Diapositivas completas + cámara"), @[box(@"B",0,0,1920,1080), box(@"A",1488,744,360,264)]),
                         shot(BCTr(@"Solo diapositivas"), @[box(@"B",0,0,1920,1080)])]},
            @{@"id":@"diapos2", @"name":BCTr(@"Presentación a dos · cámaras a la derecha"), @"slots":@3, @"about":BCTr(@"Tú (A), invitado (B) y diapositivas (C), con las cámaras a la derecha. Hay versión con las cámaras a la izquierda."),
              @"shots":@[shot(BCTr(@"Diapositivas + dos cámaras"), @[box(@"C",72,162,1344,756), box(@"A",1440,72,408,456), box(@"B",1440,552,408,456)]),
                         shot(BCTr(@"Dos cámaras grandes + diapositivas"), @[box(@"C",72,294,876,493), box(@"A",972,72,876,456), box(@"B",972,552,876,456)]),
                         shot(BCTr(@"Tú · diapositivas · invitado"), @[box(@"A",72,268,408,544), box(@"C",504,282,912,513), box(@"B",1440,268,408,544)]),
                         shot(BCTr(@"Diapositivas completas + dos cámaras"), @[box(@"C",0,0,1920,1080), box(@"A",1488,560,360,216), box(@"B",1488,800,360,216)])]},
            @{@"id":@"camweb", @"name":BCTr(@"Cámara y navegador"), @"slots":@2, @"about":BCTr(@"Cámara (A) y navegador web (B): se navega y se dibuja desde ⤢."),
              @"shots":@[shot(BCTr(@"Navegador + cámara"), @[box(@"B",72,162,1344,756), box(@"A",1440,268,408,544)]),
                         shot(BCTr(@"Navegador completo + cámara"), @[box(@"B",0,0,1920,1080), box(@"A",1488,744,360,264)]),
                         shot(BCTr(@"Cámara + navegador"), @[box(@"A",72,72,876,936), box(@"B",972,294,876,493)]),
                         shot(BCTr(@"Cámara grande + navegador"), @[box(@"A",0,0,1920,1080), box(@"B",1224,72,624,351)])]},
            @{@"id":@"camdesk", @"name":BCTr(@"Cámara y escritorio"), @"slots":@2, @"about":BCTr(@"Cámara (A) y captura del escritorio o de una ventana (B)."),
              @"shots":@[shot(BCTr(@"Escritorio + cámara"), @[box(@"B",72,162,1344,756), box(@"A",1440,268,408,544)]),
                         shot(BCTr(@"Escritorio completo + cámara"), @[box(@"B",0,0,1920,1080), box(@"A",1488,744,360,264)]),
                         shot(BCTr(@"Cámara + escritorio"), @[box(@"A",72,72,876,936), box(@"B",972,294,876,493)]),
                         shot(BCTr(@"Cámara grande + escritorio"), @[box(@"A",0,0,1920,1080), box(@"B",1224,72,624,351)]),
                         shot(BCTr(@"Cámara principal + escritorio"), @[box(@"A",72,72,1128,936), box(@"B",1224,337,624,351)])]},
            @{@"id":@"camipad", @"name":BCTr(@"Cámara e iPad"), @"slots":@2, @"about":BCTr(@"Cámara (A) e iPad por cable o AirPlay (B), en horizontal o en vertical."),
              @"shots":@[shot(BCTr(@"iPad horizontal + cámara"), @[box(@"B",72,72,1248,936), box(@"A",1344,236,504,608)]),
                         shot(BCTr(@"iPad vertical + cámara"), @[box(@"A",72,72,1060,936), box(@"B",1156,72,692,936)]),
                         shot(BCTr(@"iPad completo + cámara"), @[box(@"B",0,0,1920,1080), box(@"A",1488,744,360,264)]),
                         shot(BCTr(@"Cámara + iPad horizontal"), @[box(@"A",72,72,876,936), box(@"B",972,215,876,650)])]},
            @{@"id":@"evento", @"name":BCTr(@"Evento en directo"), @"slots":@3, @"about":BCTr(@"Plano general (A), ponente (B) y diapositivas (C)."),
              @"shots":@[shot(BCTr(@"Ponente + diapositivas"), @[box(@"B",72,72,576,936), box(@"C",672,209,1176,662)]),
                         shot(BCTr(@"Diapositivas + ponente"), @[box(@"C",0,0,1920,1080), box(@"B",1488,560,360,448)]),
                         shot(BCTr(@"General + ponente"), @[box(@"A",0,0,1920,1080), box(@"B",1368,738,480,270)]),
                         shot(BCTr(@"General y diapositivas"), @[box(@"A",72,294,876,493), box(@"C",972,294,876,493)])]},
        ];
        // Versiones con la cámara al lado contrario, para cuando el monitor de referencia queda al otro lado.
        NSMutableArray *more = [all mutableCopy]; NSUInteger at = 0;
        for (NSUInteger k = 0; k < all.count; k++) if ([@[@"camweb",@"camdesk",@"camipad"] containsObject:all[k][@"id"]]) at = k + 1;
        NSDictionary *(^byId)(NSString *) = ^NSDictionary *(NSString *i) { for (NSDictionary *t in all) if ([t[@"id"] isEqual:i]) return t; return nil; };
        NSArray *extra = @[
            mirroredTemplate(byId(@"diapos"), @"diapos_l", BCTr(@"Presentación · cámara a la izquierda"), BCTr(@"Tu cámara (A) a la izquierda y las diapositivas (B) a la derecha."),
                             @[BCTr(@"Cámara + diapositivas"), BCTr(@"Cámara grande + diapositivas"), BCTr(@"Mitad y mitad"), BCTr(@"Cámara + diapositivas completas"), BCTr(@"Solo diapositivas")]),
            mirroredTemplate(byId(@"diapos2"), @"diapos2_l", BCTr(@"Presentación a dos · cámaras a la izquierda"), BCTr(@"Tú (A), invitado (B) y diapositivas (C), con las cámaras a la izquierda."),
                             @[BCTr(@"Dos cámaras + diapositivas"), BCTr(@"Dos cámaras grandes + diapositivas"), BCTr(@"Invitado · diapositivas · tú"), BCTr(@"Dos cámaras + diapositivas completas")]),
            mirroredTemplate(byId(@"camweb"), @"camweb_l", BCTr(@"Cámara y navegador · cámara a la izquierda"), BCTr(@"Como «Cámara y navegador», pero en espejo: la cámara (A) a la izquierda y el navegador (B) a la derecha."),
                             @[BCTr(@"Cámara izq. + navegador"), BCTr(@"Navegador completo + cámara izq."), BCTr(@"Navegador + cámara dcha."), BCTr(@"Cámara grande + navegador izq.")]),
            mirroredTemplate(byId(@"camdesk"), @"camdesk_l", BCTr(@"Cámara y escritorio · cámara a la izquierda"), BCTr(@"Como «Cámara y escritorio», pero en espejo: la cámara (A) a la izquierda y el escritorio (B) a la derecha."),
                             @[BCTr(@"Cámara izq. + escritorio"), BCTr(@"Escritorio completo + cámara izq."), BCTr(@"Escritorio + cámara dcha."), BCTr(@"Cámara grande + escritorio izq."), BCTr(@"Escritorio + cámara principal dcha.")]),
            mirroredTemplate(byId(@"camipad"), @"camipad_l", BCTr(@"Cámara e iPad · cámara a la izquierda"), BCTr(@"Como «Cámara e iPad», pero en espejo: la cámara (A) a la izquierda y el iPad (B) a la derecha."),
                             @[BCTr(@"Cámara izq. + iPad horizontal"), BCTr(@"iPad vertical + cámara dcha."), BCTr(@"iPad completo + cámara izq."), BCTr(@"iPad horizontal + cámara dcha.")]),
        ];
        [more insertObjects:extra atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(at, extra.count)]];
        all = more;
    });
    return all;
}
NSDictionary *BCCompositionTemplate(NSString *templateId) {
    for (NSDictionary *t in BCCompositionTemplates()) if ([t[@"id"] isEqual:templateId]) return t;
    return nil;
}

#pragma mark - Fondos

typedef struct { CGFloat base0[3], base1[3], glow0[4], glow1[4], card[4], edge[4]; BOOL light; } BCStyle;
static BCStyle styleNamed(NSString *name) {
    if ([name isEqual:@"Cálido"]) return (BCStyle){{.10,.055,.04},{.23,.12,.07},{.98,.62,.25,.30},{.80,.25,.18,.22},{1,1,1,.06},{1,.72,.38,.55},NO};
    if ([name isEqual:@"Grafito"]) return (BCStyle){{.07,.075,.08},{.15,.155,.17},{1,1,1,.10},{.55,.60,.70,.10},{1,1,1,.05},{1,1,1,.28},NO};
    if ([name isEqual:@"Claro"]) return (BCStyle){{.92,.93,.95},{.78,.81,.86},{1,1,1,.70},{.55,.70,.95,.25},{0,0,0,.10},{.20,.40,.85,.55},YES};
    return (BCStyle){{.035,.05,.11},{.10,.13,.26},{.12,.72,.72,.28},{.48,.30,.90,.24},{1,1,1,.06},{.25,.85,.85,.60},NO};
}
static void glow(CGContextRef c, CGPoint p, CGFloat r, const CGFloat rgba[4]) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat comps[8] = {rgba[0],rgba[1],rgba[2],rgba[3], rgba[0],rgba[1],rgba[2],0};
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, (CGFloat[]){0,1}, 2);
    CGContextDrawRadialGradient(c, g, p, 0, p, r, 0);
    CGGradientRelease(g); CGColorSpaceRelease(cs);
}
// Dibuja la toma en un contexto con el origen arriba a la izquierda y escala k (lienzo 1920 × 1080 → píxeles).
static void drawShot(CGContextRef c, NSDictionary *shotDef, NSDictionary *look, CGFloat k, NSSet *chroma, BOOL labels) {
    NSString *styleName = look[@"style"];
    BCStyle st = styleNamed(styleName);
    CGFloat c1[3], c2[3]; abgr([look[@"bgColor"] unsignedIntValue], c1); abgr([look[@"bgColor2"] unsignedIntValue], c2);
    if (!builtIn(styleName)) {
        // Fondo propio: las tarjetas toman el color del fondo; el texto de las miniaturas se adapta a su luminosidad.
        BOOL grad = [styleName isEqual:@"Degradado"] || [styleName isEqual:@"Marca"];
        for (int i = 0; i < 3; i++) { st.base0[i] = c1[i]; st.base1[i] = grad ? c2[i] : c1[i]; }
        st.light = .2126 * c1[0] + .7152 * c1[1] + .0722 * c1[2] > .6;
        CGFloat ink = st.light ? 0 : 1;
        st.card[0] = st.card[1] = st.card[2] = ink; st.card[3] = st.light ? .08 : .06;
        st.edge[0] = st.edge[1] = st.edge[2] = ink; st.edge[3] = .30;
    }
    if (look[@"borderColor"]) { CGFloat e[3]; abgr([look[@"borderColor"] unsignedIntValue], e); for (int i = 0; i < 3; i++) st.edge[i] = e[i]; st.edge[3] = 1; }
    CGFloat radius = effectiveRadius(look); BOOL cards = [look[@"cards"] boolValue];
    CGContextSaveGState(c);
    CGContextScaleCTM(c, k, k);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat comps[8] = {st.base0[0],st.base0[1],st.base0[2],1, st.base1[0],st.base1[1],st.base1[2],1};
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, (CGFloat[]){0,1}, 2);
    CGContextDrawLinearGradient(c, g, CGPointMake(0,0), CGPointMake(1920,1080), 0);
    CGGradientRelease(g);
    BOOL brandPic = [styleName isEqual:@"Marca"];
    NSImage *picture = ([styleName isEqual:@"Imagen"] || brandPic) && [look[@"bgImage"] length] ? [[NSImage alloc] initWithContentsOfFile:look[@"bgImage"]] : nil;
    if (picture.size.width > 0 && picture.size.height > 0) {
        // Imagen propia a pantalla completa, recortada para rellenar sin deformar.
        CGImageRef pi = [picture CGImageForProposedRect:NULL context:nil hints:nil];
        double sc = MAX(1920 / picture.size.width, 1080 / picture.size.height), w = picture.size.width * sc, h = picture.size.height * sc;
        CGContextSaveGState(c); CGContextTranslateCTM(c, (1920 - w) / 2, (1080 + h) / 2); CGContextScaleCTM(c, 1, -1);
        if (pi) CGContextDrawImage(c, CGRectMake(0, 0, w, h), pi);
        CGContextRestoreGState(c);
        if (brandPic) {   // velo con el degradado de la marca para que las tarjetas y el texto se lean
            CGFloat vc[8] = {c1[0],c1[1],c1[2],.55, c2[0],c2[1],c2[2],.35};
            CGGradientRef vg = CGGradientCreateWithColorComponents(cs, vc, (CGFloat[]){0,1}, 2);
            CGContextDrawLinearGradient(c, vg, CGPointMake(0,0), CGPointMake(1920,1080), 0); CGGradientRelease(vg);
        }
        st.light = NO; st.card[0] = st.card[1] = st.card[2] = 0; st.card[3] = .25;
        st.base0[0] = st.base0[1] = st.base0[2] = 0;
    } else if (builtIn(styleName)) {
        glow(c, CGPointMake(260,140), 900, st.glow0);
        glow(c, CGPointMake(1720,980), 1000, st.glow1);
        // Líneas diagonales muy suaves que dan textura sin distraer.
        CGContextSetRGBStrokeColor(c, st.light?0:1, st.light?0:1, st.light?0:1, st.light?.035:.025);
        CGContextSetLineWidth(c, 2);
        for (CGFloat x = -1080; x < 1920; x += 64) { CGContextMoveToPoint(c, x, 1080); CGContextAddLineToPoint(c, x+1080, 0); }
        CGContextStrokePath(c);
    }
    // Tarjetas bajo cada hueco (sombra, panel y filo de color); los huecos con croma quedan sobre el fondo.
    for (NSDictionary *b in shotDef[@"boxes"]) {
        CGRect r = CGRectMake([b[@"x"] doubleValue], [b[@"y"] doubleValue], [b[@"w"] doubleValue], [b[@"h"] doubleValue]);
        BOOL full = r.size.width >= 1920 && r.size.height >= 1080;
        if (cards && !full && ![chroma containsObject:b[@"slot"]]) {
            CGRect card = CGRectInset(r, -10, -10);
            CGFloat cr = radius > 0 ? MIN(radius + 8, MIN(card.size.width, card.size.height) / 2) : 0;
            CGPathRef path = CGPathCreateWithRoundedRect(card, cr, cr, NULL);
            CGContextSaveGState(c);
            CGColorRef shadow = CGColorCreateSRGB(0, 0, 0, st.light ? .25 : .55);
            CGContextSetShadowWithColor(c, CGSizeMake(0, 14), 40, shadow); CGColorRelease(shadow);
            CGContextSetRGBFillColor(c, st.base0[0], st.base0[1], st.base0[2], 1);
            CGContextAddPath(c, path); CGContextFillPath(c);
            CGContextRestoreGState(c);
            CGContextSetRGBFillColor(c, st.card[0], st.card[1], st.card[2], st.card[3] + .04);
            CGContextAddPath(c, path); CGContextFillPath(c);
            CGContextSetRGBStrokeColor(c, st.edge[0], st.edge[1], st.edge[2], st.edge[3]);
            CGContextSetLineWidth(c, 3);
            CGContextAddPath(c, path); CGContextStrokePath(c);
            CGPathRelease(path);
        }
        if (labels) {
            CGFloat lr = MIN(radius, MIN(r.size.width, r.size.height) / 2 - 6);
            CGPathRef path = CGPathCreateWithRoundedRect(CGRectInset(r, 6, 6), MAX(0, lr), MAX(0, lr), NULL);
            CGContextSetRGBFillColor(c, st.light?.2:1, st.light?.2:1, st.light?.25:1, full ? .10 : .16);
            CGContextAddPath(c, path); CGContextFillPath(c); CGPathRelease(path);
            NSGraphicsContext *prev = NSGraphicsContext.currentContext;
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
            CGFloat size = MIN(MIN(r.size.width, r.size.height) * .42, 260);
            NSDictionary *a = @{NSFontAttributeName:[NSFont systemFontOfSize:size weight:NSFontWeightBold],
                                NSForegroundColorAttributeName:[NSColor colorWithWhite:st.light ? .15 : 1 alpha:.85]};
            NSString *letter = b[@"slot"]; NSSize ls = [letter sizeWithAttributes:a];
            [letter drawAtPoint:NSMakePoint(CGRectGetMidX(r) - ls.width/2, CGRectGetMidY(r) - ls.height/2) withAttributes:a];
            NSGraphicsContext.currentContext = prev;
        }
    }
    CGColorSpaceRelease(cs);
    CGContextRestoreGState(c);
}
static CGContextRef flippedContext(size_t w, size_t h) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextTranslateCTM(c, 0, h); CGContextScaleCTM(c, 1, -1);
    return c;
}
NSImage *BCCompositionThumbnail(NSString *templateId, NSUInteger shotIndex, NSString *style, NSSize size) {
    NSArray *shots = BCCompositionTemplate(templateId)[@"shots"];
    if (shotIndex >= shots.count) return [[NSImage alloc] initWithSize:size];
    CGFloat scale = NSScreen.mainScreen.backingScaleFactor ?: 2;
    size_t w = (size_t)(size.width * scale), h = (size_t)(size.height * scale);
    CGContextRef c = flippedContext(w, h);
    drawShot(c, shots[shotIndex], BCCompositionLook(@{@"style":style}), w / 1920.0, [NSSet set], YES);
    CGImageRef img = CGBitmapContextCreateImage(c); CGContextRelease(c);
    NSImage *out = [[NSImage alloc] initWithCGImage:img size:size]; CGImageRelease(img);
    return out;
}
static NSString *json(NSDictionary *d);
static NSString *renderBackground(NSString *compId, NSString *templateId, NSUInteger shotIndex, NSDictionary *look, NSArray *chroma) {
    NSString *style = look[@"style"];
    NSArray *shots = BCCompositionTemplate(templateId)[@"shots"]; if (shotIndex >= shots.count) return nil;
    NSString *dir = [MREngine.shared.supportDir stringByAppendingPathComponent:[@"Composiciones" stringByAppendingPathComponent:compId]];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tag = [[chroma sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@""];
    // El nombre cambia con el aspecto, así la entrada de imagen recarga el fondo al cambiarlo.
    NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"toma%lu-%@-%08lx%@%@.png", (unsigned long)shotIndex + 1,
                                                           style, (unsigned long)(json(look).hash & 0xffffffff), tag.length ? @"-croma" : @"", tag]];
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    CGContextRef c = flippedContext(1920, 1080);
    drawShot(c, shots[shotIndex], look, 1, [NSSet setWithArray:chroma], NO);
    CGImageRef img = CGBitmapContextCreateImage(c); CGContextRelease(c);
    NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CGImageRelease(img);
    return [png writeToFile:path atomically:YES] ? path : nil;
}

#pragma mark - Entradas

NSDictionary *BCCompositionInfo(MRInput *input) {
    id raw = input.settingsSnapshot[@"mesaComposition"];
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[raw dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return [d isKindOfClass:NSDictionary.class] && BCCompositionTemplate(d[@"template"]) ? d : nil;
}
NSArray<MRInput *> *BCCompositionMembers(MRInput *input) {
    NSString *compId = BCCompositionInfo(input)[@"id"]; if (!compId) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (MRInput *i in MREngine.shared.inputs) if ([BCCompositionInfo(i)[@"id"] isEqual:compId]) [out addObject:i];
    [out sortUsingComparator:^NSComparisonResult(MRInput *a, MRInput *b) {
        return [BCCompositionInfo(a)[@"shot"] compare:BCCompositionInfo(b)[@"shot"]];
    }];
    return out;
}
static NSString *json(NSDictionary *d) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];
}

// Croma propio de la composición en la fuente de la entrada asignada (se quita al desmarcar).
static const char *kChromaName = "Croma · Composición";
static void setChroma(MRInput *input, BOOL on) {
    if (!input.source) return;
    obs_source_t *f = obs_source_get_filter_by_name(input.source, kChromaName);
    if (on && !f) {
        obs_source_t *nf = obs_source_create_private("chroma_key_filter_v2", kChromaName, NULL);
        if (nf) { obs_source_filter_add(input.source, nf); obs_source_release(nf); }
    } else if (!on && f) obs_source_filter_remove(input.source, f);
    obs_source_release(f);
}
static MRInput *inputNumber(NSNumber *n) {
    for (MRInput *i in MREngine.shared.inputs) if (i.number == n.integerValue) return i;
    return nil;
}
// Capa de la plantilla: la imagen rellena la caja (recorte calculado por el motor en cuanto conoce el tamaño).
static BOOL isFull(NSDictionary *b) { return [b[@"w"] doubleValue] >= 1920 && [b[@"h"] doubleValue] >= 1080; }
// Borde y esquinas de una capa según el aspecto. Sobre una imagen a pantalla completa no hay tarjeta: si no hay
// borde elegido, un filo blanco fino la despega del fondo.
static void styleLayer(NSMutableDictionary *s, NSDictionary *b, NSDictionary *look, BOOL chroma, BOOL overFull) {
    BOOL full = isFull(b); double width = [look[@"borderWidth"] doubleValue];
    s[@"radius"] = @(chroma || full ? 0 : effectiveRadius(look));
    if (chroma || full || (width <= 0 && !overFull)) { s[@"border"] = @NO; return; }
    s[@"border"] = @YES; s[@"borderWidth"] = @(width > 0 ? width : 4);
    s[@"borderColor"] = look[@"borderColor"] ?: @(0xFFFFFFFFu);
}
static NSMutableDictionary *layerFor(NSDictionary *b, NSNumber *input, BOOL chroma, BOOL overFull, NSDictionary *look) {
    NSMutableDictionary *s = [@{@"input":input ?: @0, @"visible":@YES, @"x":b[@"x"], @"y":b[@"y"], @"width":b[@"w"], @"height":b[@"h"], @"rotation":@0,
             @"left":@0, @"top":@0, @"right":@0, @"bottom":@0, @"fill":@YES} mutableCopy];
    styleLayer(s, b, look, chroma, overFull);
    return s;
}
static void placeShot(MRInput *member, NSDictionary *info, BOOL reset) {
    NSDictionary *shotDef = BCCompositionTemplate(info[@"template"])[@"shots"][[info[@"shot"] unsignedIntegerValue]];
    NSDictionary *slots = info[@"slots"] ?: @{}; NSArray *chroma = info[@"chroma"] ?: @[];
    // La capa sigue el orden de la plantilla (las últimas, encima): una ventana pequeña nunca queda bajo una grande.
    NSArray *boxes = shotDef[@"boxes"];
    for (NSUInteger i = 0; i < boxes.count; i++) {
        NSDictionary *b = boxes[i];
        NSInteger slot = (NSInteger)i + 1; NSNumber *n = slots[b[@"slot"]];
        BOOL ck = [chroma containsObject:b[@"slot"]];
        NSDictionary *current = [member layerAtSlot:slot];
        NSMutableDictionary *s;
        BOOL overFull = NO; for (NSUInteger j = 0; j < i; j++) if (isFull(boxes[j])) overFull = YES;
        if (reset || ![current[@"input"] integerValue]) s = layerFor(b, n, ck, overFull, BCCompositionLook(info));
        else {
            // Conserva el sitio que haya retocado el usuario; solo cambia quién va y vuelve a rellenar la caja.
            s = [current mutableCopy];
            if (![s[@"input"] isEqual:n ?: @0]) { s[@"input"] = n ?: @0; s[@"fill"] = @YES; for (NSString *k in @[@"left",@"top",@"right",@"bottom"]) s[k] = @0; }
            styleLayer(s, b, BCCompositionLook(info), ck, overFull);
        }
        if (![s[@"input"] integerValue]) { [MREngine.shared configureLayer:slot onInput:member settings:@{@"input":@0}]; continue; }
        [MREngine.shared configureLayer:slot onInput:member settings:s];
    }
}

NSArray<MRInput *> *BCCompositionCreate(NSString *templateId, NSString *style, NSDictionary *slots, NSArray *chroma, NSString *title) {
    NSDictionary *t = BCCompositionTemplate(templateId); if (!t) return @[];
    MREngine *e = MREngine.shared;
    NSString *compId = NSUUID.UUID.UUIDString;
    NSString *group = title.length ? title : t[@"name"];
    NSSet *groups = [NSSet setWithArray:[e.inputs valueForKey:@"groupName"]];
    for (int n = 2; [groups containsObject:group]; n++) group = [NSString stringWithFormat:@"%@ %d", title.length ? title : t[@"name"], n];
    NSMutableArray *created = [NSMutableArray array];
    NSArray *shots = t[@"shots"];
    for (NSUInteger k = 0; k < shots.count; k++) {
        NSMutableDictionary *info = [@{@"id":compId, @"template":templateId, @"shot":@(k), @"style":style, @"slots":slots, @"chroma":chroma} mutableCopy];
        if ([style isEqual:@"Marca"] && BCBrandKit.activeKitId) info[@"brandKit"] = BCBrandKit.activeKitId;
        NSString *file = renderBackground(compId, templateId, k, BCCompositionLook(info), chroma);
        MRInput *input = file ? [e addInputKind:MRInputKindImage title:[NSString stringWithFormat:@"%@ · %@", shots[k][@"name"], group]
                                       settings:@{@"file":file, @"mesaComposition":json(info)}] : nil;
        if (!input) { for (MRInput *i in created) [e removeInput:i]; return @[]; }
        input.groupName = group;
        placeShot(input, info, YES);
        [created addObject:input];
    }
    for (NSString *letter in chroma) { MRInput *i = inputNumber(slots[letter]); if (i) setChroma(i, YES); }
    return created;
}

BOOL BCCompositionApply(MRInput *member, NSDictionary *changes) {
    NSDictionary *old = BCCompositionInfo(member); if (!old) return NO;
    NSDictionary *slots = changes[@"slots"] ?: old[@"slots"] ?: @{};
    NSArray *chroma = changes[@"chroma"] ?: old[@"chroma"] ?: @[];
    // Croma: se quita de las entradas que dejan de tenerlo y se pone en las nuevas.
    NSMutableSet *before = [NSMutableSet set], *after = [NSMutableSet set];
    for (NSString *l in old[@"chroma"]) if (old[@"slots"][l]) [before addObject:old[@"slots"][l]];
    for (NSString *l in chroma) if (slots[l]) [after addObject:slots[l]];
    for (NSNumber *n in before) if (![after containsObject:n]) { MRInput *i = inputNumber(n); if (i) setChroma(i, NO); }
    for (NSNumber *n in after) { MRInput *i = inputNumber(n); if (i) setChroma(i, YES); }
    for (MRInput *m in BCCompositionMembers(member)) {
        NSMutableDictionary *info = [BCCompositionInfo(m) mutableCopy];
        [info addEntriesFromDictionary:changes];
        if (changes[@"borderColor"] && [changes[@"borderColor"] isEqual:NSNull.null]) [info removeObjectForKey:@"borderColor"];
        NSString *file = renderBackground(info[@"id"], info[@"template"], [info[@"shot"] unsignedIntegerValue], BCCompositionLook(info), chroma);
        NSMutableDictionary *update = [@{@"mesaComposition":json(info)} mutableCopy];
        if (file && ![file isEqual:m.settingsSnapshot[@"file"]]) update[@"file"] = file;
        [MREngine.shared updateInput:m settings:update];
        placeShot(m, info, NO);
    }
    return YES;
}

void BCCompositionStore(MRInput *member, NSDictionary *changes) {
    NSMutableDictionary *info = [BCCompositionInfo(member) mutableCopy]; if (!info) return;
    [info addEntriesFromDictionary:changes];
    [MREngine.shared updateInput:member settings:@{@"mesaComposition":json(info)}];
}
void BCCompositionResetShot(MRInput *member) {
    NSDictionary *info = BCCompositionInfo(member); if (!info) return;
    // Si la plantilla cambió en una versión nueva, la toma toma también su nombre actual.
    NSString *name = BCCompositionTemplate(info[@"template"])[@"shots"][[info[@"shot"] unsignedIntegerValue]][@"name"];
    if (name.length && member.groupName.length) member.title = [NSString stringWithFormat:@"%@ · %@", name, member.groupName];
    placeShot(member, info, YES);
}
