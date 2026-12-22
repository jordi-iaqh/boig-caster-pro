#import "BCLanguage.h"
// Pizarra y control directo de una entrada. Ver Whiteboard.h.
#import "Whiteboard.h"
#import "ColorWell.h"
#import "WebKitSource.h"
#import "Compositions.h"
#include <obs.h>
#include <graphics/graphics.h>
#include <graphics/matrix4.h>
#include <graphics/vec3.h>
#include <pthread.h>

#pragma mark - Fuente «bc_whiteboard»: una imagen RGBA del tamaño del lienzo que se sube a la GPU cuando cambia

typedef struct {
    obs_source_t *self;
    pthread_mutex_t lock;
    uint32_t w, h;
    uint8_t *pixels;        // RGBA premultiplicado, w*h*4 (copia que pone el hilo principal)
    BOOL dirty;
    gs_texture_t *tex;
} BCBoardSource;

static const char *boardName(void *unused) { return "Boig · pizarra"; }
static void *boardCreate(obs_data_t *s, obs_source_t *source) {
    BCBoardSource *b = bzalloc(sizeof(BCBoardSource));
    b->self = source; pthread_mutex_init(&b->lock, NULL);
    b->w = 1920; b->h = 1080;   // se ajusta al subir la primera imagen
    return b;
}
static void boardDestroy(void *data) {
    BCBoardSource *b = data;
    obs_enter_graphics(); if (b->tex) gs_texture_destroy(b->tex); obs_leave_graphics();
    bfree(b->pixels); pthread_mutex_destroy(&b->lock); bfree(b);
}
static uint32_t boardWidth(void *data) { return ((BCBoardSource *)data)->w; }
static uint32_t boardHeight(void *data) { return ((BCBoardSource *)data)->h; }
static void boardRender(void *data, gs_effect_t *unused) {
    BCBoardSource *b = data;
    pthread_mutex_lock(&b->lock);
    if (b->dirty && b->pixels) {
        if (b->tex && (gs_texture_get_width(b->tex) != b->w || gs_texture_get_height(b->tex) != b->h)) { gs_texture_destroy(b->tex); b->tex = NULL; }
        if (!b->tex) b->tex = gs_texture_create(b->w, b->h, GS_RGBA, 1, NULL, GS_DYNAMIC);
        if (b->tex) gs_texture_set_image(b->tex, b->pixels, b->w * 4, false);
        b->dirty = NO;
    }
    gs_texture_t *tex = b->tex; uint32_t w = b->w, h = b->h;
    pthread_mutex_unlock(&b->lock);
    if (!tex) return;
    gs_effect_t *eff = obs_get_base_effect(OBS_EFFECT_PREMULTIPLIED_ALPHA);
    const bool srgb = gs_framebuffer_srgb_enabled();
    gs_enable_framebuffer_srgb(false);
    gs_blend_state_push();
    gs_blend_function(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
    gs_effect_set_texture(gs_effect_get_param_by_name(eff, "image"), tex);
    while (gs_effect_loop(eff, "Draw")) gs_draw_sprite(tex, 0, w, h);
    gs_blend_state_pop();
    gs_enable_framebuffer_srgb(srgb);
}
#pragma mark - Filtro «Pizarra · Boig»: lo dibujado, el puntero y la lupa van pegados a la fuente
// Así salen allí donde se use la entrada: en Programa, como capa de una composición o de un Merge, en las grabaciones…

typedef struct {
    obs_source_t *self;
    obs_weak_source_t *board;         // board: fuente bc_whiteboard (referencia débil: al cerrar, libobs puede destruirla antes que el filtro)
    pthread_mutex_t lock;
    struct matrix4 toSource;          // lienzo de la entrada (px) → píxeles de la fuente filtrada
    bool showBoard, pointerOn; int style; float px, py, sceneH, zoom;
    gs_texrender_t *tr;
} BCBoardFilter;

static const char *filterName(void *unused) { return "Pizarra · Boig"; }
static void *filterCreate(obs_data_t *s, obs_source_t *source) {
    BCBoardFilter *f = bzalloc(sizeof(BCBoardFilter)); f->self = source; pthread_mutex_init(&f->lock, NULL);
    matrix4_identity(&f->toSource); f->sceneH = 1080; return f;
}
static void filterDestroy(void *data) {
    BCBoardFilter *f = data;
    obs_enter_graphics(); if (f->tr) gs_texrender_destroy(f->tr); obs_leave_graphics();
    if (f->board) obs_weak_source_release(f->board);
    pthread_mutex_destroy(&f->lock); bfree(f);
}
// Punteros: 0 punto rojo, 1 punto blanco, 2 aro amarillo (dibujados una vez a 128 px).
static gs_texture_t *dotTexture(int style) {
    static gs_texture_t *dots[3];
    if (style < 0 || style > 2) return NULL;
    if (dots[style]) return dots[style];
    const int S = 128; uint8_t *px = calloc((size_t)S * S, 4);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, S, S, 8, S * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big); CGColorSpaceRelease(cs);
    if (c) {
        CGContextSetShouldAntialias(c, true);
        if (style == 2) {
            CGContextSetRGBFillColor(c, 1, .85, 0, .22); CGContextFillEllipseInRect(c, CGRectMake(8, 8, S - 16, S - 16));
            CGContextSetRGBStrokeColor(c, 1, .85, 0, .95); CGContextSetLineWidth(c, 9); CGContextStrokeEllipseInRect(c, CGRectMake(10, 10, S - 20, S - 20));
        } else {
            CGContextSetRGBFillColor(c, 0, 0, 0, .35); CGContextFillEllipseInRect(c, CGRectMake(6, 4, S - 12, S - 12));
            if (style == 0) CGContextSetRGBFillColor(c, .95, .12, .12, 1); else CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            CGContextFillEllipseInRect(c, CGRectMake(10, 10, S - 20, S - 20));
            if (style == 0) CGContextSetRGBStrokeColor(c, 1, 1, 1, 1); else CGContextSetRGBStrokeColor(c, .1, .1, .1, 1);
            CGContextSetLineWidth(c, 8); CGContextStrokeEllipseInRect(c, CGRectMake(14, 14, S - 28, S - 28));
        }
        CGContextRelease(c);
    }
    const uint8_t *planes[1] = {px};
    dots[style] = gs_texture_create(S, S, GS_RGBA, 1, planes, 0);
    free(px); return dots[style];
}
// Lupa redonda: muestra una zona de la imagen dentro de un círculo de bordes suaves con un aro blanco fino y translúcido.
static gs_effect_t *lensEffect(void) {
    static gs_effect_t *eff; static bool tried;
    if (eff || tried) return eff; tried = true;
    const char *src =
        "uniform float4x4 ViewProj;\n"
        "uniform texture2d image;\n"
        "uniform float2 uv_off;\n"
        "uniform float2 uv_scale;\n"
        "sampler_state def_sampler { Filter = Linear; AddressU = Clamp; AddressV = Clamp; };\n"
        "struct VertInOut { float4 pos : POSITION; float2 uv : TEXCOORD0; };\n"
        "VertInOut VSDefault(VertInOut v) { VertInOut o; o.pos = mul(float4(v.pos.xyz, 1.0), ViewProj); o.uv = v.uv; return o; }\n"
        "float4 PSLens(VertInOut v) : TARGET {\n"
        "  float2 d = v.uv - float2(0.5, 0.5);\n"
        "  float r = length(d) * 2.0;\n"
        "  float inside = 1.0 - smoothstep(0.975, 1.0, r);\n"
        "  float4 c = image.Sample(def_sampler, uv_off + v.uv * uv_scale);\n"
        "  float ring = smoothstep(0.93, 0.955, r) * 0.6;\n"
        "  float3 col = c.rgb * (1.0 - ring) + float3(1.0, 1.0, 1.0) * ring;\n"
        "  return float4(col * inside, inside);\n"
        "}\n"
        "technique Draw { pass { vertex_shader = VSDefault(v); pixel_shader = PSLens(v); } }\n";
    char *err = NULL;
    eff = gs_effect_create(src, "bc_lens.effect", &err);
    if (!eff) blog(LOG_WARNING, "[pizarra] lupa: no se pudo crear el efecto: %s", err ?: "?");
    bfree(err);
    return eff;
}
static void drawPremultiplied(gs_texture_t *tex, float x, float y, float w, float h) {
    gs_effect_t *eff = obs_get_base_effect(OBS_EFFECT_PREMULTIPLIED_ALPHA);
    gs_effect_set_texture(gs_effect_get_param_by_name(eff, "image"), tex);
    gs_matrix_push(); gs_matrix_translate3f(x, y, 0);
    while (gs_effect_loop(eff, "Draw")) gs_draw_sprite(tex, 0, (uint32_t)w, (uint32_t)h);
    gs_matrix_pop();
}
static void filterRender(void *data, gs_effect_t *unused) {
    BCBoardFilter *f = data;
    pthread_mutex_lock(&f->lock);
    obs_source_t *board = f->board ? obs_weak_source_get_source(f->board) : NULL;
    struct matrix4 m = f->toSource; bool show = f->showBoard, ptr = f->pointerOn; int style = f->style;
    float px = f->px, py = f->py, k = f->sceneH / 1080.0f, zoom = f->zoom;
    pthread_mutex_unlock(&f->lock);
    obs_source_t *target = obs_filter_get_target(f->self);
    uint32_t w = target ? obs_source_get_base_width(target) : 0, h = target ? obs_source_get_base_height(target) : 0;
    struct vec3 sp, c; vec3_set(&sp, px, py, 0); vec3_transform(&c, &sp, &m);   // puntero en píxeles de la fuente
    bool lens = ptr && zoom > 1.01f && w && h;
    gs_texture_t *tex = NULL;
    if (lens) {
        if (!f->tr) f->tr = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
        gs_texrender_reset(f->tr);
        const bool prev = gs_framebuffer_srgb_enabled(); gs_enable_framebuffer_srgb(gs_get_linear_srgb());
        if (gs_texrender_begin(f->tr, w, h)) {
            struct vec4 clear; vec4_zero(&clear); gs_clear(GS_CLEAR_COLOR, &clear, 0.0f, 0);
            gs_ortho(0.0f, (float)w, 0.0f, (float)h, -100.0f, 100.0f);
            gs_blend_state_push(); gs_blend_function(GS_BLEND_ONE, GS_BLEND_ZERO);
            obs_source_skip_video_filter(f->self);
            gs_blend_state_pop(); gs_texrender_end(f->tr);
            tex = gs_texrender_get_texture(f->tr);
        }
        gs_enable_framebuffer_srgb(prev);
    }
    if (tex) {
        const bool prev = gs_framebuffer_srgb_enabled(); const bool lin = gs_get_linear_srgb(); gs_enable_framebuffer_srgb(lin);
        gs_effect_t *def = obs_get_base_effect(OBS_EFFECT_DEFAULT); gs_eparam_t *img = gs_effect_get_param_by_name(def, "image");
        if (lin) gs_effect_set_texture_srgb(img, tex); else gs_effect_set_texture(img, tex);
        while (gs_effect_loop(def, "Draw")) gs_draw_sprite(tex, 0, w, h);
        // Lupa redonda alrededor del puntero.
        float lw = h * 0.36f, lh = lw, rw = lw / zoom, rh = lh / zoom;
        float rx = fminf(fmaxf(c.x - rw / 2, 0), w - rw), ry = fminf(fmaxf(c.y - rh / 2, 0), h - rh);
        float dx = fminf(fmaxf(c.x - lw / 2, 0), w - lw), dy = fminf(fmaxf(c.y - lh / 2, 0), h - lh), bw = fmaxf(3, w / 400.0f);
        gs_effect_t *lensFx = lensEffect();
        if (lensFx) {
            gs_eparam_t *li = gs_effect_get_param_by_name(lensFx, "image");
            if (lin) gs_effect_set_texture_srgb(li, tex); else gs_effect_set_texture(li, tex);
            struct vec2 off, sc; vec2_set(&off, rx / w, ry / h); vec2_set(&sc, rw / w, rh / h);
            gs_effect_set_vec2(gs_effect_get_param_by_name(lensFx, "uv_off"), &off);
            gs_effect_set_vec2(gs_effect_get_param_by_name(lensFx, "uv_scale"), &sc);
            gs_blend_state_push(); gs_blend_function(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
            gs_matrix_push(); gs_matrix_translate3f(c.x - lw / 2, c.y - lh / 2, 0);
            while (gs_effect_loop(lensFx, "Draw")) gs_draw_sprite(tex, 0, (uint32_t)lw, (uint32_t)lh);
            gs_matrix_pop(); gs_blend_state_pop();
            gs_enable_framebuffer_srgb(prev);
            goto overlay;
        }
        gs_effect_t *solid = obs_get_base_effect(OBS_EFFECT_SOLID);
        struct vec4 white; vec4_set(&white, 1, 1, 1, 1); gs_effect_set_vec4(gs_effect_get_param_by_name(solid, "color"), &white);
        struct vec4 dark; vec4_set(&dark, 0, 0, 0, 1); gs_effect_set_vec4(gs_effect_get_param_by_name(solid, "color"), &dark);
        gs_matrix_push(); gs_matrix_translate3f(dx - 2 * bw, dy - 2 * bw, 0);
        while (gs_effect_loop(solid, "Solid")) gs_draw_sprite(NULL, 0, (uint32_t)(lw + 4 * bw), (uint32_t)(lh + 4 * bw));
        gs_matrix_pop();
        gs_effect_set_vec4(gs_effect_get_param_by_name(solid, "color"), &white);
        gs_matrix_push(); gs_matrix_translate3f(dx - bw, dy - bw, 0);
        while (gs_effect_loop(solid, "Solid")) gs_draw_sprite(NULL, 0, (uint32_t)(lw + 2 * bw), (uint32_t)(lh + 2 * bw));
        gs_matrix_pop();
        if (lin) gs_effect_set_texture_srgb(img, tex); else gs_effect_set_texture(img, tex);
        gs_matrix_push(); gs_matrix_translate3f(dx, dy, 0); gs_matrix_scale3f(zoom, zoom, 1);
        while (gs_effect_loop(def, "Draw")) gs_draw_sprite_subregion(tex, 0, (uint32_t)rx, (uint32_t)ry, (uint32_t)rw, (uint32_t)rh);
        gs_matrix_pop();
        gs_enable_framebuffer_srgb(prev);
    } else obs_source_skip_video_filter(f->self);
overlay:;
    const bool srgb = gs_framebuffer_srgb_enabled(); gs_enable_framebuffer_srgb(false);
    gs_blend_state_push(); gs_blend_function(GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
    if (board && show) { gs_matrix_push(); gs_matrix_mul(&m); obs_source_video_render(board); gs_matrix_pop(); }
    if (ptr && style >= 0 && style <= 2) {
        gs_texture_t *dot = dotTexture(style);
        float size = (style == 2 ? 84 : 40) * k;
        if (dot) { gs_matrix_push(); gs_matrix_mul(&m); drawPremultiplied(dot, px - size / 2, py - size / 2, size, size); gs_matrix_pop(); }
    }
    gs_blend_state_pop(); gs_enable_framebuffer_srgb(srgb);
    if (board) obs_source_release(board);
}
void BCRegisterWhiteboard(void) {
    struct obs_source_info filter = {
        .id = "bc_board_filter", .type = OBS_SOURCE_TYPE_FILTER, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CAP_DISABLED,
        .get_name = filterName, .create = filterCreate, .destroy = filterDestroy, .video_render = filterRender,
    };
    obs_register_source(&filter);
    struct obs_source_info info = {
        .id = "bc_whiteboard", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW | OBS_SOURCE_CAP_DISABLED,
        .get_name = boardName, .create = boardCreate, .destroy = boardDestroy,
        .get_width = boardWidth, .get_height = boardHeight, .video_render = boardRender,
    };
    obs_register_source(&info);
}
static void boardUpload(obs_source_t *src, const uint8_t *px, uint32_t w, uint32_t h) {
    BCBoardSource *b = obs_obj_get_data(src); if (!b) return;
    pthread_mutex_lock(&b->lock);
    if (b->w != w || b->h != h || !b->pixels) { bfree(b->pixels); b->pixels = bmalloc((size_t)w * h * 4); b->w = w; b->h = h; }
    memcpy(b->pixels, px, (size_t)w * h * 4); b->dirty = YES;
    pthread_mutex_unlock(&b->lock);
}

#pragma mark - Lo dibujado en cada entrada

// Un trazo: tool, color (NSColor), width (px a 1080 líneas), points (NSValue en 0…1 del lienzo), text.
@interface BCBoard : NSObject
@property (nonatomic, weak) MRInput *input;
@property (nonatomic) obs_source_t *source;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *strokes, *redo;
@property (nonatomic, strong) NSDictionary *live;   // trazo que se está dibujando
@property (nonatomic) BOOL hidden;
@property (nonatomic) NSPoint pointer;   // 0…1 del lienzo
@property (nonatomic) BOOL pointerOn;
@property (nonatomic) NSInteger style;   // 0 rojo, 1 blanco, 2 aro amarillo, -1 sin puntero
@property (nonatomic) double zoom;       // lupa: 0 apagada, 1,5 / 2 / 3
@property (nonatomic, strong) NSMutableArray<NSValue *> *filters;   // obs_source_t* (con referencia)
@end
@implementation BCBoard
- (instancetype)init {
    if ((self = [super init])) {
        _strokes = [NSMutableArray array]; _redo = [NSMutableArray array]; _filters = [NSMutableArray array];
        NSNumber *st = [NSUserDefaults.standardUserDefaults objectForKey:@"BCPointerStyle"]; _style = st ? st.integerValue : 0;
        _zoom = [NSUserDefaults.standardUserDefaults doubleForKey:@"BCLensZoom"];
    }
    return self;
}
- (void)dealloc {
    for (NSValue *v in _filters) { obs_source_t *f = v.pointerValue; obs_source_t *parent = obs_filter_get_parent(f); if (parent) obs_source_filter_remove(parent, f); obs_source_release(f); }
    if (_source) obs_source_release(_source);
}
@end

static NSMapTable<MRInput *, BCBoard *> *gBoards;
// Las tomas de una composición comparten una sola pizarra (guardada en la primera toma).
static NSArray<MRInput *> *boardMembers(MRInput *i) {
    if (!i) return @[];
    NSArray *m = BCCompositionInfo(i) ? BCCompositionMembers(i) : nil;
    return m.count ? m : @[i];
}
static BCBoard *boardFor(MRInput *i, BOOL create) {
    if (!gBoards) gBoards = [NSMapTable weakToStrongObjectsMapTable];
    i = boardMembers(i).firstObject; if (!i) return nil;
    BCBoard *b = [gBoards objectForKey:i];
    if (!b && create) { b = [BCBoard new]; b.input = i; [gBoards setObject:b forKey:i]; }
    return b;
}

static void strokePath(CGContextRef c, NSArray<NSValue *> *pts, CGFloat W, CGFloat H) {
    if (!pts.count) return;
    CGPoint p0 = NSPointToCGPoint(pts[0].pointValue); p0.x *= W; p0.y *= H;
    CGContextMoveToPoint(c, p0.x, p0.y);
    if (pts.count == 1) { CGContextAddLineToPoint(c, p0.x + 0.01, p0.y); return; }
    // Curva suave por los puntos medios.
    for (NSUInteger k = 1; k < pts.count; k++) {
        CGPoint a = NSPointToCGPoint(pts[k - 1].pointValue), b = NSPointToCGPoint(pts[k].pointValue);
        a.x *= W; a.y *= H; b.x *= W; b.y *= H;
        CGContextAddQuadCurveToPoint(c, a.x, a.y, (a.x + b.x) / 2, (a.y + b.y) / 2);
    }
    CGPoint last = NSPointToCGPoint(pts.lastObject.pointValue); CGContextAddLineToPoint(c, last.x * W, last.y * H);
}
static void drawStroke(CGContextRef c, NSDictionary *s, CGFloat W, CGFloat H) {
    NSString *tool = s[@"tool"]; NSColor *col = s[@"color"]; NSArray<NSValue *> *pts = s[@"points"];
    CGFloat k = H / 1080.0, w = [s[@"width"] doubleValue] * k;
    if (!pts.count) return;
    CGPoint a = NSPointToCGPoint(pts.firstObject.pointValue), b = NSPointToCGPoint(pts.lastObject.pointValue);
    a.x *= W; a.y *= H; b.x *= W; b.y *= H;
    CGContextSaveGState(c);
    CGContextSetLineJoin(c, kCGLineJoinRound); CGContextSetLineCap(c, kCGLineCapRound);
    CGColorRef cg = col.CGColor;
    CGContextSetStrokeColorWithColor(c, cg); CGContextSetFillColorWithColor(c, cg);
    if ([tool isEqual:@"lapiz"] || [tool isEqual:@"rotulador"] || [tool isEqual:@"resaltador"]) {
        if ([tool isEqual:@"rotulador"]) w *= 2.2;
        if ([tool isEqual:@"resaltador"]) { w *= 4.5; CGContextSetAlpha(c, 0.38); CGContextSetLineCap(c, kCGLineCapSquare); }
        CGContextSetLineWidth(c, MAX(1, w)); strokePath(c, pts, W, H); CGContextStrokePath(c);
    } else if ([tool isEqual:@"linea"] || [tool isEqual:@"flecha"]) {
        CGContextSetLineWidth(c, MAX(1, w));
        CGFloat len = hypot(b.x - a.x, b.y - a.y), head = MAX(w * 4.2, 18 * k);
        CGPoint end = b;
        if ([tool isEqual:@"flecha"] && len > 1) { end.x = b.x - (b.x - a.x) / len * head * 0.6; end.y = b.y - (b.y - a.y) / len * head * 0.6; }
        CGContextMoveToPoint(c, a.x, a.y); CGContextAddLineToPoint(c, end.x, end.y); CGContextStrokePath(c);
        if ([tool isEqual:@"flecha"] && len > 1) {
            CGFloat ang = atan2(b.y - a.y, b.x - a.x), spread = 0.45;
            CGContextMoveToPoint(c, b.x, b.y);
            CGContextAddLineToPoint(c, b.x - head * cos(ang - spread), b.y - head * sin(ang - spread));
            CGContextAddLineToPoint(c, b.x - head * cos(ang + spread), b.y - head * sin(ang + spread));
            CGContextClosePath(c); CGContextFillPath(c);
        }
    } else if ([tool isEqual:@"rect"] || [tool isEqual:@"circulo"]) {
        CGRect r = CGRectStandardize(CGRectMake(a.x, a.y, b.x - a.x, b.y - a.y));
        CGContextSetLineWidth(c, MAX(1, w));
        if ([tool isEqual:@"rect"]) CGContextStrokeRect(c, r); else CGContextStrokeEllipseInRect(c, r);
    } else if ([tool isEqual:@"texto"] || [tool isEqual:@"emoji"]) {
        NSString *t = s[@"text"]; if (!t.length) { CGContextRestoreGState(c); return; }
        BOOL emoji = [tool isEqual:@"emoji"];
        CGFloat size = emoji ? ([s[@"width"] doubleValue] * 7 + 44) * k : ([s[@"width"] doubleValue] * 4 + 26) * k;
        NSShadow *sh = [NSShadow new]; sh.shadowColor = [NSColor colorWithWhite:0 alpha:emoji ? .35 : .6]; sh.shadowBlurRadius = 6 * k; sh.shadowOffset = NSMakeSize(0, 2 * k);
        NSDictionary *attr = @{NSFontAttributeName: [NSFont systemFontOfSize:size weight:NSFontWeightBold], NSForegroundColorAttributeName: col, NSShadowAttributeName: sh};
        NSGraphicsContext *prev = NSGraphicsContext.currentContext;
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
        NSSize sz = [t sizeWithAttributes:attr];
        NSPoint at = emoji ? NSMakePoint(a.x - sz.width / 2, a.y - sz.height / 2) : NSMakePoint(a.x, a.y - sz.height / 2);
        [t drawAtPoint:at withAttributes:attr];
        NSGraphicsContext.currentContext = prev;
    }
    CGContextRestoreGState(c);
}
// Rectángulo (en 0…1) que ocupa un trazo, para la goma.
static NSRect strokeBounds(NSDictionary *s) {
    NSArray<NSValue *> *pts = s[@"points"]; if (!pts.count) return NSZeroRect;
    CGFloat x0 = 1, y0 = 1, x1 = 0, y1 = 0;
    for (NSValue *v in pts) { NSPoint p = v.pointValue; x0 = MIN(x0, p.x); y0 = MIN(y0, p.y); x1 = MAX(x1, p.x); y1 = MAX(y1, p.y); }
    if ([s[@"tool"] isEqual:@"texto"] || [s[@"tool"] isEqual:@"emoji"]) {
        BOOL emoji = [s[@"tool"] isEqual:@"emoji"];
        CGFloat size = emoji ? [s[@"width"] doubleValue] * 7 + 44 : [s[@"width"] doubleValue] * 4 + 26;   // como drawStroke a 1080
        NSSize sz = [s[@"text"] ?: @"" sizeWithAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:size weight:NSFontWeightBold]}];
        CGFloat w = sz.width / 1920, h = sz.height / 1080;
        return emoji ? NSMakeRect(x0 - w / 2, y0 - h / 2, w, h) : NSMakeRect(x0, y0 - h / 2, w, h);
    }
    return NSMakeRect(x0, y0, x1 - x0, y1 - y0);
}
static BOOL strokeHit(NSDictionary *s, NSPoint p, CGFloat tol) {
    NSString *tool = s[@"tool"]; NSArray<NSValue *> *pts = s[@"points"];
    if ([tool isEqual:@"texto"] || [tool isEqual:@"emoji"] || [tool isEqual:@"rect"] || [tool isEqual:@"circulo"])
        return NSPointInRect(p, NSInsetRect(strokeBounds(s), -tol, -tol));
    NSArray *path = ([tool isEqual:@"linea"] || [tool isEqual:@"flecha"]) ? @[pts.firstObject, pts.lastObject] : pts;
    for (NSUInteger k = 0; k < path.count; k++) {
        NSPoint a = [path[k] pointValue], b = [path[MIN(k + 1, path.count - 1)] pointValue];
        CGFloat dx = b.x - a.x, dy = (b.y - a.y) * 9 / 16, L = dx * dx + dy * dy;
        CGFloat t = L > 0 ? MAX(0, MIN(1, ((p.x - a.x) * dx + (p.y - a.y) * 9 / 16 * dy) / L)) : 0;
        if (hypot(p.x - (a.x + t * dx), (p.y - (a.y + t * (b.y - a.y))) * 9 / 16) < tol) return YES;
    }
    return NO;
}

typedef struct { obs_source_t *src; obs_sceneitem_t *found; } BCFind;
static bool findItem(obs_scene_t *scene, obs_sceneitem_t *item, void *param) {
    BCFind *f = param; if (obs_sceneitem_get_source(item) == f->src) { f->found = item; return false; } return true;
}
static obs_sceneitem_t *itemFor(obs_scene_t *scene, obs_source_t *src) { BCFind f = {src, NULL}; obs_scene_enum_items(scene, findItem, &f); return f.found; }

@implementation BCWhiteboard
static MRInput *inputNumbered(NSInteger n) { for (MRInput *i in MREngine.shared.inputs) if (i.number == n) return i; return nil; }
// Capas web (navegables) de una composición, de la de arriba a la de abajo.
static NSArray<NSDictionary *> *webLayers(MRInput *base) {
    NSMutableArray *out = [NSMutableArray array];
    if (!base || !BCCompositionInfo(base)) return out;
    for (NSInteger slot = 6; slot >= 1; slot--) {
        NSDictionary *L = [base layerAtSlot:slot]; NSInteger n = [L[@"input"] integerValue];
        if (!n || (L[@"visible"] && ![L[@"visible"] boolValue])) continue;
        MRInput *li = inputNumbered(n); if (!li || li.kind != MRInputKindBrowser || !li.source) continue;
        double sw = obs_source_get_width(li.source), sh = obs_source_get_height(li.source); if (sw < 1 || sh < 1) continue;
        double l = [L[@"left"] doubleValue], t = [L[@"top"] doubleValue], r = [L[@"right"] doubleValue], b = [L[@"bottom"] doubleValue];
        NSRect c = BCLayerContentRect(L, sw, sh);
        NSRect vis = NSMakeRect([L[@"x"] doubleValue] + c.origin.x, [L[@"y"] doubleValue] + c.origin.y, c.size.width, c.size.height);
        double k = vis.size.width / MAX(1, sw - l - r);
        NSRect full = NSMakeRect(vis.origin.x - l * k, vis.origin.y - t * k, sw * k, sh * k);
        [out addObject:@{@"input": li, @"visible": [NSValue valueWithRect:vis], @"full": [NSValue valueWithRect:full],
                         @"crop": [NSValue valueWithRect:NSMakeRect(l, t, sw - l - r, sh - t - b)]}];
    }
    return out;
}
static NSRect unitRect(NSRect r) { return NSMakeRect(r.origin.x / 1920, r.origin.y / 1080, r.size.width / 1920, r.size.height / 1080); }
+ (BOOL)canNavigate:(MRInput *)input { return input.kind == MRInputKindBrowser || webLayers(input).count > 0; }
+ (BOOL)hasDrawing:(MRInput *)input { BCBoard *b = boardFor(input, NO); return b.strokes.count > 0; }
+ (void)clearInput:(MRInput *)input {
    BCBoard *b = boardFor(input, NO); if (!b.strokes.count) return;
    [b.redo setArray:[[b.strokes reverseObjectEnumerator] allObjects]]; [b.strokes removeAllObjects]; [self render:b];
}
// Dibuja todos los trazos, los sube a la fuente y se asegura de que la capa está encima de todo en la escena de la entrada.
// Dónde va el filtro: en una composición, sobre la escena de cada toma; en las demás entradas, sobre la propia fuente
// (así lo dibujado viaja con ella a las capas, Merge y grabaciones).
static NSArray<NSValue *> *filterTargets(BCBoard *b) {
    NSMutableArray *t = [NSMutableArray array]; MRInput *i = b.input; if (!i) return t;
    if (BCCompositionInfo(i)) { for (MRInput *m in boardMembers(i)) if (m.sceneSource) [t addObject:[NSValue valueWithPointer:m.sceneSource]]; }
    else if (i.source) [t addObject:[NSValue valueWithPointer:i.source]];
    return t;
}
// Lienzo de la entrada → píxeles de la fuente: deshace la colocación de la capa principal (posición, escala, giro) y suma el recorte.
static struct matrix4 canvasToSource(MRInput *i, obs_source_t *target) {
    struct matrix4 m; matrix4_identity(&m);
    if (target != i.source || !i.primaryItem) return m;
    struct matrix4 d; obs_sceneitem_get_draw_transform(i.primaryItem, &d);
    if (!matrix4_inv(&m, &d)) { matrix4_identity(&m); return m; }
    struct obs_sceneitem_crop crop; obs_sceneitem_get_crop(i.primaryItem, &crop);
    matrix4_translate3f(&m, &m, (float)crop.left, (float)crop.top, 0);
    return m;
}
static void pushState(BCBoard *b) {
    MRInput *i = b.input; if (!i || !b.source) return;
    NSArray<NSValue *> *targets = filterTargets(b);
    // Quita filtros de sitios que ya no tocan (o copias sueltas restauradas al deshacer) y pone los que falten.
    for (NSValue *v in [b.filters copy]) {
        obs_source_t *f = v.pointerValue, *parent = obs_filter_get_parent(f);
        if (!parent || ![targets containsObject:[NSValue valueWithPointer:parent]]) { if (parent) obs_source_filter_remove(parent, f); obs_source_release(f); [b.filters removeObject:v]; }
    }
    uint32_t H = i.sceneSource ? obs_source_get_height(i.sceneSource) : 1080; if (H < 180) H = 1080;
    uint32_t W = i.sceneSource ? obs_source_get_width(i.sceneSource) : 1920; if (W < 320) W = 1920;
    BOOL any = b.strokes.count || b.live;
    for (NSValue *tv in targets) {
        obs_source_t *target = tv.pointerValue, *f = NULL;
        for (NSValue *v in b.filters) if (obs_filter_get_parent(v.pointerValue) == target) f = v.pointerValue;
        if (!f) {
            obs_source_t *old = obs_source_get_filter_by_name(target, "Pizarra · Boig");
            if (old) { obs_source_filter_remove(target, old); obs_source_release(old); }
            f = obs_source_create_private("bc_board_filter", "Pizarra · Boig", NULL); if (!f) continue;
            obs_source_filter_add(target, f); [b.filters addObject:[NSValue valueWithPointer:f]];
        }
        BCBoardFilter *d = obs_obj_get_data(f); if (!d) continue;
        struct matrix4 m = canvasToSource(i, target);
        pthread_mutex_lock(&d->lock);
        if (!d->board || !obs_weak_source_references_source(d->board, b.source)) { if (d->board) obs_weak_source_release(d->board); d->board = obs_source_get_weak_source(b.source); }
        d->toSource = m; d->showBoard = any && !b.hidden; d->sceneH = H;
        d->pointerOn = b.pointerOn; d->style = (int)b.style; d->px = b.pointer.x * W; d->py = b.pointer.y * H; d->zoom = b.pointerOn ? b.zoom : 0;
        pthread_mutex_unlock(&d->lock);
    }
}
+ (void)pointer:(MRInput *)input at:(NSPoint)u inside:(BOOL)inside {
    BCBoard *b = boardFor(input, inside); if (!b) return;
    BOOL on = inside && (b.style >= 0 || b.zoom > 1.01);
    if (!on && !b.pointerOn) return;
    b.pointer = u; b.pointerOn = on;
    if (!b.source) { b.source = obs_source_create_private("bc_whiteboard", "Pizarra", NULL); [self render:b]; return; }
    pushState(b);
}
+ (void)setPointerStyle:(NSInteger)style zoom:(double)zoom forInput:(MRInput *)input {
    [NSUserDefaults.standardUserDefaults setInteger:style forKey:@"BCPointerStyle"]; [NSUserDefaults.standardUserDefaults setDouble:zoom forKey:@"BCLensZoom"];
    BCBoard *b = boardFor(input, YES); b.style = style; b.zoom = zoom;
    if (b.source) pushState(b);
}
+ (void)render:(BCBoard *)b {
    MRInput *i = b.input; if (!i || !i.scene) return;
    BOOL any = b.strokes.count || b.live;
    if (!b.source && !any) return;
    if (!b.source) b.source = obs_source_create_private("bc_whiteboard", "Pizarra", NULL);
    if (!b.source) return;
    pushState(b);
    // Tamaño de la escena de la entrada (el lienzo principal de libobs es 64×36, solo audio).
    uint32_t W = b.input.sceneSource ? obs_source_get_width(b.input.sceneSource) : 0, H = b.input.sceneSource ? obs_source_get_height(b.input.sceneSource) : 0;
    if (W < 320 || H < 180) { W = 1920; H = 1080; }
    static uint8_t *buf; static size_t cap;
    size_t need = (size_t)W * H * 4; if (cap < need) { free(buf); buf = malloc(need); cap = need; }
    memset(buf, 0, need);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(buf, W, H, 8, W * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs); if (!c) return;
    CGContextTranslateCTM(c, 0, H); CGContextScaleCTM(c, 1, -1);   // y hacia abajo, como el lienzo
    CGContextSetShouldAntialias(c, true); CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    for (NSDictionary *s in b.strokes) drawStroke(c, s, W, H);
    if (b.live) drawStroke(c, b.live, W, H);
    CGContextRelease(c);
    boardUpload(b.source, buf, W, H);
}

#pragma mark Ventana

+ (void)showForInput:(MRInput *)input near:(NSWindow *)parent
{
    static NSMapTable<MRInput *, NSWindowController *> *windows;
    if (!windows) windows = [NSMapTable weakToStrongObjectsMapTable];
    NSWindowController *wc = [windows objectForKey:input];
    if (!wc) {
        Class C = NSClassFromString(@"BCBoardWindow");
        wc = [[C alloc] performSelector:@selector(initWithInput:) withObject:input];
        if (!wc) return;
        [windows setObject:wc forKey:input];
        NSRect f = wc.window.frame;
        if (parent) f.origin = NSMakePoint(NSMidX(parent.frame) - f.size.width / 2, NSMidY(parent.frame) - f.size.height / 2);
        [wc.window setFrame:f display:NO];
    }
    wc.window.title = [NSString stringWithFormat:BCTr(@"Entrada %ld · %@"), (long)input.number, input.title];
    [wc showWindow:nil]; [wc.window makeKeyAndOrderFront:nil];
}
@end

#pragma mark - Vista que recibe el ratón y el teclado

@class BCBoardWindow;
@interface BCBoardView : NSView
@property (nonatomic, weak) BCBoardWindow *owner;
- (NSRect)content;
@end

// Ventana que puede ser principal aunque no tenga bordes (pantalla completa).
@interface BCBoardNSWindow : NSWindow
@end
@implementation BCBoardNSWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end
// Vista transparente al ratón salvo en lo que tenga dentro.
@interface BCPassView : NSView
@end
@implementation BCPassView
- (NSView *)hitTest:(NSPoint)p { NSView *h = [super hitTest:p]; return h == self ? nil : h; }
@end

@interface BCBoardWindow : NSWindowController <NSWindowDelegate>
- (instancetype)initWithInput:(MRInput *)input;
@property (nonatomic, weak, readonly) MRInput *input;
@property (nonatomic, readonly) BOOL navigating;
@property (nonatomic, copy, readonly) NSString *tool;
@property (nonatomic, readonly) NSColor *color;
@property (nonatomic, readonly) CGFloat width;
@property (nonatomic, copy, readonly) NSString *emoji;
@end

static uint32_t interactMods(NSEventModifierFlags f) {
    uint32_t m = 0;
    if (f & NSEventModifierFlagShift) m |= INTERACT_SHIFT_KEY;
    if (f & NSEventModifierFlagControl) m |= INTERACT_CONTROL_KEY;
    if (f & NSEventModifierFlagOption) m |= INTERACT_ALT_KEY;
    if (f & NSEventModifierFlagCommand) m |= INTERACT_COMMAND_KEY;
    if (f & NSEventModifierFlagCapsLock) m |= INTERACT_CAPS_KEY;
    return m;
}

@implementation BCBoardView {
    NSTrackingArea *_track; BOOL _drawing, _moving; NSUInteger _buttons, _moveIndex; NSPoint _moveFrom; MRInput *__weak _grab, *__weak _keys, *__weak _hover;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect | NSTrackingCursorUpdate owner:self userInfo:nil];
    [self addTrackingArea:_track]; [super updateTrackingAreas];
}
- (void)cursorUpdate:(NSEvent *)e {
    if (self.owner.navigating) [NSCursor.arrowCursor set];
    else if ([self.owner.tool isEqual:@"mover"]) [NSCursor.openHandCursor set];
    else [NSCursor.crosshairCursor set];
}
// Rectángulo donde se ve la imagen (16:9 centrado, como MRVideoView).
- (NSRect)content {
    NSRect b = self.bounds; CGFloat s = MIN(b.size.width / 16.0, b.size.height / 9.0);
    return NSMakeRect((b.size.width - 16 * s) / 2, (b.size.height - 9 * s) / 2, 16 * s, 9 * s);
}
- (NSPoint)unit:(NSEvent *)e {   // 0…1 del lienzo
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; NSRect r = [self content];
    return NSMakePoint((p.x - r.origin.x) / r.size.width, (p.y - r.origin.y) / r.size.height);
}
// Navegador al que va el ratón: la propia entrada web o, en una composición, la capa web bajo el puntero
// (mientras hay un botón pulsado, la que se pulsó). Devuelve el punto en píxeles de su fuente.
static BOOL interactive(MRInput *i) { return i.kind == MRInputKindBrowser && i.source && (obs_source_get_output_flags(i.source) & OBS_SOURCE_INTERACTION); }
- (MRInput *)target:(NSEvent *)e x:(int32_t *)x y:(int32_t *)y {
    MRInput *i = self.owner.input; if (!i) return nil;
    if (interactive(i)) return [self sourcePoint:e input:i x:x y:y] ? i : nil;
    NSPoint u = [self unit:e], c = NSMakePoint(u.x * 1920, u.y * 1080);
    for (NSDictionary *L in webLayers(i)) {
        MRInput *li = L[@"input"]; if (!interactive(li)) continue;
        if (_grab && _grab != li) continue;
        NSRect vis = [L[@"visible"] rectValue], crop = [L[@"crop"] rectValue];
        if (!_grab && !NSPointInRect(c, vis)) continue;
        *x = (int32_t)lround(crop.origin.x + (c.x - vis.origin.x) / vis.size.width * crop.size.width);
        *y = (int32_t)lround(crop.origin.y + (c.y - vis.origin.y) / vis.size.height * crop.size.height);
        return li;
    }
    return nil;
}
// Punto en píxeles de la fuente de la entrada (deshace posición, escala, giro y recorte de su capa principal).
- (BOOL)sourcePoint:(NSEvent *)e input:(MRInput *)i x:(int32_t *)x y:(int32_t *)y {
    if (!i.primaryItem) return NO;
    uint32_t cw = i.sceneSource ? obs_source_get_width(i.sceneSource) : 0, ch = i.sceneSource ? obs_source_get_height(i.sceneSource) : 0;
    if (cw < 320 || ch < 180) { cw = 1920; ch = 1080; }
    NSPoint u = [self unit:e];
    struct matrix4 m, inv; obs_sceneitem_get_draw_transform(i.primaryItem, &m);
    if (!matrix4_inv(&inv, &m)) return NO;
    struct vec3 p, o; vec3_set(&p, u.x * cw, u.y * ch, 0); vec3_transform(&o, &p, &inv);
    struct obs_sceneitem_crop crop; obs_sceneitem_get_crop(i.primaryItem, &crop);
    *x = (int32_t)lround(o.x + crop.left); *y = (int32_t)lround(o.y + crop.top);
    return YES;
}
- (void)sendMove:(NSEvent *)e leave:(BOOL)leave {
    struct obs_mouse_event m = {0}; MRInput *t = [self target:e x:&m.x y:&m.y];
    if (t != _hover && _hover.source) { struct obs_mouse_event o = {0}; obs_source_send_mouse_move(_hover.source, &o, true); }
    _hover = t; if (!t) return; obs_source_t *s = t.source;
    m.modifiers = interactMods(e.modifierFlags) | (uint32_t)_buttons;
    obs_source_send_mouse_move(s, &m, leave);
}
- (void)sendClick:(NSEvent *)e button:(int32_t)button up:(BOOL)up {
    struct obs_mouse_event m = {0}; MRInput *t = [self target:e x:&m.x y:&m.y]; if (!t) return;
    obs_source_t *s = t.source;
    if (!up) { _grab = t; _keys = t; }
    uint32_t flag = button == MOUSE_LEFT ? INTERACT_MOUSE_LEFT : button == MOUSE_RIGHT ? INTERACT_MOUSE_RIGHT : INTERACT_MOUSE_MIDDLE;
    if (up) _buttons &= ~flag; else _buttons |= flag;
    m.modifiers = interactMods(e.modifierFlags) | (uint32_t)_buttons;
    obs_source_send_mouse_click(s, &m, button, up, (uint32_t)MAX(1, e.clickCount));
    if (up && !_buttons) _grab = nil;
}
- (void)focusBrowser:(NSEvent *)e {
    int32_t x, y; MRInput *t = [self target:e x:&x y:&y]; if (!t) return;
    if (_keys && _keys != t && _keys.source) obs_source_send_focus(_keys.source, false);
    _keys = t; obs_source_send_focus(t.source, true);
}

- (void)mouseMoved:(NSEvent *)e { if (self.owner.navigating) [self sendMove:e leave:NO]; }
- (void)mouseExited:(NSEvent *)e { if (self.owner.navigating) [self sendMove:e leave:YES]; }
- (void)mouseDown:(NSEvent *)e {
    [self.window makeFirstResponder:self];
    if (self.owner.navigating) { [self focusBrowser:e]; [self sendClick:e button:MOUSE_LEFT up:NO]; return; }
    [self beginDraw:e];
}
- (void)mouseDragged:(NSEvent *)e { if (self.owner.navigating) [self sendMove:e leave:NO]; else [self continueDraw:e]; }
- (void)mouseUp:(NSEvent *)e { if (self.owner.navigating) [self sendClick:e button:MOUSE_LEFT up:YES]; else [self endDraw:e]; }
- (void)rightMouseDown:(NSEvent *)e { if (self.owner.navigating) { [self focusBrowser:e]; [self sendClick:e button:MOUSE_RIGHT up:NO]; } }
- (void)rightMouseUp:(NSEvent *)e { if (self.owner.navigating) [self sendClick:e button:MOUSE_RIGHT up:YES]; }
- (void)rightMouseDragged:(NSEvent *)e { if (self.owner.navigating) [self sendMove:e leave:NO]; }
- (void)otherMouseDown:(NSEvent *)e { if (self.owner.navigating) [self sendClick:e button:MOUSE_MIDDLE up:NO]; }
- (void)otherMouseUp:(NSEvent *)e { if (self.owner.navigating) [self sendClick:e button:MOUSE_MIDDLE up:YES]; }
- (void)scrollWheel:(NSEvent *)e {
    if (!self.owner.navigating) return;
    struct obs_mouse_event m = {0}; MRInput *t = [self target:e x:&m.x y:&m.y]; if (!t) return;
    obs_source_t *s = t.source;
    m.modifiers = interactMods(e.modifierFlags);
    CGFloat k = e.hasPreciseScrollingDeltas ? 1 : 40;
    obs_source_send_mouse_wheel(s, &m, (int)lround(e.scrollingDeltaX * k), (int)lround(e.scrollingDeltaY * k));
}
- (void)sendKey:(NSEvent *)e up:(BOOL)up text:(NSString *)text {
    MRInput *t = interactive(self.owner.input) ? self.owner.input : _keys;
    obs_source_t *s = interactive(t) ? t.source : NULL; if (!s) return;
    struct obs_key_event k = {0};
    k.modifiers = interactMods(e.modifierFlags); k.native_modifiers = k.modifiers;
    k.native_vkey = e.keyCode; k.native_scancode = e.keyCode;
    const char *utf = text.UTF8String ?: "";
    k.text = (char *)utf;
    obs_source_send_key_click(s, &k, up);
}
- (void)keyDown:(NSEvent *)e {
    if (!self.owner.navigating) {
        if (e.keyCode == 51 || e.keyCode == 117) { [(id)self.owner performSelector:@selector(undo:) withObject:nil]; return; }   // ⌫: quita el último trazo
        [super keyDown:e]; return;
    }
    [self sendKey:e up:NO text:e.characters ?: @""];
}
- (void)keyUp:(NSEvent *)e { if (self.owner.navigating) [self sendKey:e up:YES text:e.characters ?: @""]; }
// Con el navegador activo, ⌘V pega el portapapeles escribiéndolo, y ⌘A/⌘C/⌘X/⌘Z van a la página (no a la mesa).
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (self.window.firstResponder != self || !(e.modifierFlags & NSEventModifierFlagCommand)) return [super performKeyEquivalent:e];
    NSString *ch = e.charactersIgnoringModifiers.lowercaseString;
    if (!self.owner.navigating) {
        if ([ch isEqual:@"z"]) { if (e.modifierFlags & NSEventModifierFlagShift) [(id)self.owner performSelector:@selector(redo:) withObject:nil]; else [(id)self.owner performSelector:@selector(undo:) withObject:nil]; return YES; }
        return [super performKeyEquivalent:e];
    }
    if ([ch isEqual:@"v"]) {
        NSString *clip = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
        if (clip.length > 4000) clip = [clip substringToIndex:4000];
        [clip enumerateSubstringsInRange:NSMakeRange(0, clip.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r1, NSRange r2, BOOL *stop) {
            NSEvent *fake = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                           characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:0];
            [self sendKey:fake up:NO text:c]; [self sendKey:fake up:YES text:c];
        }];
        return YES;
    }
    if ([@[@"a", @"c", @"x", @"z"] containsObject:ch]) { [self sendKey:e up:NO text:e.characters ?: @""]; [self sendKey:e up:YES text:e.characters ?: @""]; return YES; }
    return [super performKeyEquivalent:e];
}

#pragma mark Dibujar
- (void)beginDraw:(NSEvent *)e {
    BCBoardWindow *o = self.owner; MRInput *i = o.input; if (!i) return;
    BCBoard *b = boardFor(i, YES); NSPoint u = [self unit:e];
    if (u.x < 0 || u.y < 0 || u.x > 1 || u.y > 1) return;
    NSString *tool = o.tool;
    if ([tool isEqual:@"goma"]) { _drawing = YES; [self erase:u]; return; }
    // Mover: agarra lo de arriba bajo el puntero (con Texto o Emoji, solo textos y emojis ya puestos).
    BOOL textual = [tool isEqual:@"texto"] || [tool isEqual:@"emoji"];
    if ([tool isEqual:@"mover"] || textual) {
        for (NSInteger k = (NSInteger)b.strokes.count - 1; k >= 0; k--) {
            NSDictionary *st = b.strokes[(NSUInteger)k];
            if (textual && ![@[@"texto", @"emoji"] containsObject:st[@"tool"]]) continue;
            if (strokeHit(st, u, 0.008)) { _moving = YES; _drawing = YES; _moveIndex = (NSUInteger)k; _moveFrom = u; [NSCursor.closedHandCursor set]; return; }
        }
        if ([tool isEqual:@"mover"]) return;
    }
    if ([tool isEqual:@"texto"]) {
        NSAlert *a = [NSAlert new]; a.messageText = BCTr(@"Texto en la pizarra");
        NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)]; a.accessoryView = f;
        [a addButtonWithTitle:BCTr(@"Poner")]; [a addButtonWithTitle:BCTr(@"Cancelar")]; a.window.initialFirstResponder = f;
        if ([a runModal] != NSAlertFirstButtonReturn || !f.stringValue.length) return;
        [b.strokes addObject:@{@"tool": tool, @"color": o.color, @"width": @(o.width), @"points": @[[NSValue valueWithPoint:u]], @"text": f.stringValue}];
        [b.redo removeAllObjects]; [BCWhiteboard render:b]; return;
    }
    if ([tool isEqual:@"emoji"]) {
        [b.strokes addObject:@{@"tool": tool, @"color": o.color, @"width": @(o.width), @"points": @[[NSValue valueWithPoint:u]], @"text": o.emoji ?: @"👉"}];
        [b.redo removeAllObjects]; [BCWhiteboard render:b]; return;
    }
    _drawing = YES;
    b.live = @{@"tool": tool, @"color": o.color, @"width": @(o.width), @"points": @[[NSValue valueWithPoint:u]]};
    [BCWhiteboard render:b];
}
- (void)continueDraw:(NSEvent *)e {
    if (!_drawing) return;
    BCBoard *b = boardFor(self.owner.input, NO); if (!b) return;
    NSPoint u = [self unit:e]; u.x = MAX(0, MIN(1, u.x)); u.y = MAX(0, MIN(1, u.y));
    if (_moving) {
        if (_moveIndex >= b.strokes.count) return;
        CGFloat dx = u.x - _moveFrom.x, dy = u.y - _moveFrom.y; _moveFrom = u;
        NSMutableDictionary *st = [b.strokes[_moveIndex] mutableCopy]; NSMutableArray *pts = [NSMutableArray array];
        for (NSValue *v in st[@"points"]) { NSPoint p = v.pointValue; [pts addObject:[NSValue valueWithPoint:NSMakePoint(p.x + dx, p.y + dy)]]; }
        st[@"points"] = pts; b.strokes[_moveIndex] = st;
        [BCWhiteboard render:b]; return;
    }
    if ([self.owner.tool isEqual:@"goma"]) { [self erase:u]; return; }
    if (!b.live) return;
    NSMutableDictionary *l = [b.live mutableCopy]; NSMutableArray *pts = [l[@"points"] mutableCopy];
    BOOL freehand = [@[@"lapiz", @"rotulador", @"resaltador"] containsObject:l[@"tool"]];
    if (!freehand && pts.count > 1) [pts removeLastObject];
    if (freehand && pts.count) { NSPoint q = [pts.lastObject pointValue]; if (hypot(q.x - u.x, (q.y - u.y) * 9 / 16) < 0.0015) return; }
    // Mayúsculas: líneas y flechas rectas (cada 45°) y formas cuadradas o círculos perfectos.
    if (!freehand && (e.modifierFlags & NSEventModifierFlagShift)) {
        NSPoint a = [pts[0] pointValue]; CGFloat dx = u.x - a.x, dy = (u.y - a.y) * 9 / 16;
        if ([l[@"tool"] isEqual:@"rect"] || [l[@"tool"] isEqual:@"circulo"]) { CGFloat d = MAX(fabs(dx), fabs(dy)); u = NSMakePoint(a.x + copysign(d, dx), a.y + copysign(d, dy) * 16 / 9); }
        else { CGFloat ang = round(atan2(dy, dx) / (M_PI / 4)) * (M_PI / 4), len = hypot(dx, dy); u = NSMakePoint(a.x + len * cos(ang), a.y + len * sin(ang) * 16 / 9); }
    }
    [pts addObject:[NSValue valueWithPoint:u]]; l[@"points"] = pts; b.live = l;
    [BCWhiteboard render:b];
}
- (void)endDraw:(NSEvent *)e {
    if (!_drawing) return; _drawing = NO;
    if (_moving) { _moving = NO; [self.window invalidateCursorRectsForView:self]; [self cursorUpdate:e]; return; }
    BCBoard *b = boardFor(self.owner.input, NO); if (!b.live) return;
    NSDictionary *l = b.live; b.live = nil;
    NSArray *pts = l[@"points"];
    BOOL freehand = [@[@"lapiz", @"rotulador", @"resaltador"] containsObject:l[@"tool"]];
    if (freehand || pts.count > 1) { [b.strokes addObject:l]; [b.redo removeAllObjects]; }
    [BCWhiteboard render:b];
}
- (void)erase:(NSPoint)u {
    BCBoard *b = boardFor(self.owner.input, NO); if (!b) return;
    for (NSInteger k = (NSInteger)b.strokes.count - 1; k >= 0; k--)
        if (strokeHit(b.strokes[k], u, 0.012)) { [b.redo addObject:b.strokes[k]]; [b.strokes removeObjectAtIndex:k]; [BCWhiteboard render:b]; return; }
}
@end

#pragma mark - Ventana con la barra de herramientas

static NSArray<NSArray *> *tools(void) {
    return @[@[@"lapiz", @"pencil", BCTr(@"Lápiz")], @[@"rotulador", @"paintbrush.pointed", BCTr(@"Rotulador (trazo grueso)")], @[@"resaltador", @"highlighter", BCTr(@"Resaltador (transparente)")],
             @[@"linea", @"line.diagonal", BCTr(@"Línea (⇧ recta)")], @[@"flecha", @"arrow.up.right", BCTr(@"Flecha (⇧ recta)")], @[@"rect", @"rectangle", BCTr(@"Rectángulo (⇧ cuadrado)")],
             @[@"circulo", @"circle", BCTr(@"Círculo (⇧ perfecto)")], @[@"texto", @"textformat", BCTr(@"Texto")], @[@"emoji", @"face.smiling", BCTr(@"Emoji o símbolo (elígelo en el menú)")],
             @[@"goma", @"eraser", BCTr(@"Goma: borra el trazo que toques")],
             @[@"mover", @"hand.point.up.left", BCTr(@"Mover: arrastra un texto, emoji o dibujo ya hecho (con Texto o Emoji también puedes arrastrar los suyos)")]];
}
static NSArray<NSColor *> *swatches(void) {
    return @[NSColor.systemRedColor, [NSColor colorWithSRGBRed:1 green:.55 blue:0 alpha:1], [NSColor colorWithSRGBRed:1 green:.88 blue:0 alpha:1], [NSColor colorWithSRGBRed:.1 green:.85 blue:.3 alpha:1],
             [NSColor colorWithSRGBRed:0 green:.75 blue:1 alpha:1], [NSColor colorWithSRGBRed:.2 green:.35 blue:1 alpha:1], [NSColor colorWithSRGBRed:.75 green:.3 blue:1 alpha:1],
             NSColor.whiteColor, NSColor.blackColor];
}
static NSArray<NSString *> *emojis(void) {
    return @[@"👉", @"👈", @"👆", @"👇", @"➡️", @"⬅️", @"⬆️", @"⬇️", @"↗️", @"🔄", @"✅", @"❌", @"✔️", @"✖️", @"⭐", @"🌟", @"❤️", @"💯", @"🔥", @"💡",
             @"⚠️", @"❓", @"❗", @"🎯", @"📌", @"📍", @"🔴", @"🟢", @"🔵", @"🟡", @"👍", @"👎", @"👏", @"🙌", @"😀", @"😂", @"😮", @"🤔", @"😍", @"😎",
             @"🎉", @"🚀", @"💰", @"📈", @"📉", @"🏆", @"⏰", @"🎙️", @"🎬", @"💬"];
}

@implementation BCBoardWindow {
    MRInput *__weak _input; BCBoardView *_board; MRVideoView *_video;
    NSSegmentedControl *_mode, *_tools; NSSlider *_size; BCColorWell *_well; NSPopUpButton *_emoji;
    NSTextField *_url, *_hint; NSButton *_hide;
    NSPopUpButton *_more; NSButton *_lensButton; BOOL _lensOn; NSInteger _pStyle; double _pZoom; id _ptrMonitor;
    BCWebHost *_host, *_layerHost; NSView *_webArea, *_bar; CGFloat _bars; BOOL _full; NSRect _savedFrame; NSWindowStyleMask _savedMask; id _monitor, _resign; NSButton *_exitButton; NSApplicationPresentationOptions _savedPresentation; NSSegmentedControl *_tabBar; NSButton *_back, *_fwd, *_mute; NSMutableArray<NSButton *> *_swatches; NSString *_tool, *_emojiText; NSColor *_color;
}
- (MRInput *)input { return _input; }
- (BOOL)navigating { return _mode && _mode.selectedSegment == 0 && [BCWhiteboard canNavigate:_input]; }
- (NSString *)tool { return _tool; }
- (NSColor *)color { return _color; }
- (CGFloat)width { return _size.doubleValue; }
- (NSString *)emoji { return _emojiText; }

- (instancetype)initWithInput:(MRInput *)input {
    BOOL web = input.kind == MRInputKindBrowser, nav = [BCWhiteboard canNavigate:input];
    BCWebHost *host = [BCWebHost hostFor:input.source];
    CGFloat bars = host ? 122 : web ? 84 : 46;
    NSWindow *w = [[BCBoardNSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1290, 726 + bars)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:w])) return nil;
    _input = input; _host = host; _tool = @"lapiz"; _color = NSColor.systemRedColor; _emojiText = @"👉"; _swatches = [NSMutableArray array];
    w.releasedWhenClosed = NO; w.delegate = self; w.minSize = NSMakeSize(1000, 420); w.acceptsMouseMovedEvents = YES; _bars = bars;
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]; w.backgroundColor = NSColor.blackColor;
    w.level = NSFloatingWindowLevel; w.hidesOnDeactivate = NO; w.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSView *v = w.contentView; NSRect B = v.bounds;

    NSView *bar = [[NSView alloc] initWithFrame:NSMakeRect(0, B.size.height - bars, B.size.width, bars)];
    bar.wantsLayer = YES; bar.layer.backgroundColor = [NSColor colorWithWhite:.11 alpha:1].CGColor; bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [v addSubview:bar]; _bar = bar;
    CGFloat y = bars - 40; __block CGFloat x = 10;
    NSButton *(^small)(NSView *, NSString *, NSString *, SEL, CGFloat, CGFloat) = ^NSButton *(NSView *in, NSString *sym, NSString *tip, SEL sel, CGFloat bx, CGFloat by) {
        NSButton *b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:tip] target:self action:sel]; b.title = @"";
        b.toolTip = tip; b.bezelStyle = NSBezelStyleTexturedRounded; b.frame = NSMakeRect(bx, by, 34, 28); [in addSubview:b]; return b; };
    if (nav) {
        _mode = [NSSegmentedControl segmentedControlWithLabels:@[BCTr(@"🖱 Navegar"), BCTr(@"✏️ Dibujar")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(modeChanged:)];
        _mode.selectedSegment = 0; _mode.frame = NSMakeRect(x, y + 4, 190, 28); [bar addSubview:_mode]; x += 200;
    }
    NSMutableArray *imgs = [NSMutableArray array]; for (NSArray *t in tools()) [imgs addObject:[NSImage imageWithSystemSymbolName:t[1] accessibilityDescription:t[2]] ?: [NSImage new]];
    _tools = [NSSegmentedControl segmentedControlWithImages:imgs trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(toolChanged:)];
    for (NSUInteger k = 0; k < tools().count; k++) { [_tools setToolTip:tools()[k][2] forSegment:k]; [_tools setWidth:31 forSegment:k]; }
    _tools.selectedSegment = 0; _tools.frame = NSMakeRect(x, y + 4, 31 * tools().count + 12, 28); [bar addSubview:_tools]; x += 31 * tools().count + 18;
    _emoji = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(x, y + 4, 64, 28) pullsDown:NO];
    for (NSString *e in emojis()) [_emoji addItemWithTitle:e];
    _emoji.target = self; _emoji.action = @selector(emojiChanged:); _emoji.toolTip = BCTr(@"Emoji o símbolo que pone la herramienta ☺"); [bar addSubview:_emoji]; x += 70;
    for (NSColor *c in swatches()) {
        NSButton *s = [NSButton buttonWithTitle:@"" target:self action:@selector(swatch:)]; s.bordered = NO; s.wantsLayer = YES;
        s.layer.backgroundColor = c.CGColor; s.layer.cornerRadius = 11; s.layer.borderColor = NSColor.whiteColor.CGColor;
        s.frame = NSMakeRect(x, y + 7, 22, 22); s.tag = (NSInteger)_swatches.count; [bar addSubview:s]; [_swatches addObject:s]; x += 23;
    }
    _well = [[BCColorWell alloc] initWithFrame:NSMakeRect(x + 2, y + 6, 40, 24)]; _well.color = _color; _well.target = self; _well.action = @selector(wellChanged:);
    _well.toolTip = BCTr(@"Cualquier otro color"); [bar addSubview:_well]; x += 46;
    _size = [NSSlider sliderWithValue:6 minValue:1 maxValue:30 target:nil action:nil]; _size.toolTip = BCTr(@"Grosor del trazo"); _size.frame = NSMakeRect(x, y + 8, 64, 22); [bar addSubview:_size]; x += 70;
    NSButton *(^btn)(NSString *, NSString *, SEL) = ^NSButton *(NSString *sym, NSString *tip, SEL sel) {
        NSButton *b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:sym accessibilityDescription:tip] target:self action:sel]; b.title = @"";
        b.toolTip = tip; b.bezelStyle = NSBezelStyleTexturedRounded; b.frame = NSMakeRect(x, y + 4, 34, 28); [bar addSubview:b]; return b; };
    btn(@"arrow.uturn.backward", BCTr(@"Deshacer el último trazo (⌘Z)"), @selector(undo:)); x += 35;
    btn(@"arrow.uturn.forward", BCTr(@"Rehacer (⇧⌘Z)"), @selector(redo:)); x += 35;
    _hide = btn(@"eye", BCTr(@"Ocultar o mostrar lo dibujado (en la imagen y en directo)"), @selector(toggleHidden:)); x += 38;
    NSButton *clr = [NSButton buttonWithTitle:BCTr(@"Borrar todo") image:[NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:BCTr(@"Borrar")] target:self action:@selector(clearAll:)];
    clr.imagePosition = NSImageLeading; clr.bezelStyle = NSBezelStyleTexturedRounded; clr.contentTintColor = NSColor.systemRedColor;
    clr.toolTip = BCTr(@"Borra de una vez todo lo dibujado (se puede rehacer con ⇧⌘Z)"); clr.frame = NSMakeRect(x, y + 4, 96, 28); [bar addSubview:clr]; x += 99;
    btn(@"arrow.up.left.and.arrow.down.right", BCTr(@"Pantalla completa sin barras (Esc para salir; lleva el ratón arriba para ver las herramientas)"), @selector(toggleFull:)); x += 36;
    _lensButton = btn(@"magnifyingglass", BCTr(@"Lupa redonda que ve el público, alrededor del ratón: activar / desactivar"), @selector(toggleLens:)); _lensButton.buttonType = NSButtonTypePushOnPushOff; x += 36;
    _more = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(x, y + 4, 44, 28) pullsDown:YES]; _more.bezelStyle = NSBezelStyleTexturedRounded; _more.toolTip = BCTr(@"Puntero y lupa");
    [_more addItemWithTitle:@""]; _more.itemArray.firstObject.image = [NSImage imageWithSystemSymbolName:@"ellipsis.circle" accessibilityDescription:BCTr(@"Más")];
    for (NSString *t in @[BCTr(@"Puntero para el público"), BCTr(@"🔴 Punto rojo"), BCTr(@"⚪️ Punto blanco"), BCTr(@"🟡 Aro amarillo"), BCTr(@"Sin puntero"), @"-", BCTr(@"Aumento de la lupa"), BCTr(@"× 1,5"), @"× 2", @"× 3"]) {
        if ([t isEqual:@"-"]) { [_more.menu addItem:NSMenuItem.separatorItem]; continue; }
        NSMenuItem *it = [_more.menu addItemWithTitle:t action:@selector(moreChosen:) keyEquivalent:@""]; it.target = self;
        if ([t isEqual:BCTr(@"Puntero para el público")] || [t isEqual:BCTr(@"Aumento de la lupa")]) { it.enabled = NO; it.action = nil; }
    }
    _more.autoenablesItems = NO; [bar addSubview:_more]; x += 48;
    _pStyle = [NSUserDefaults.standardUserDefaults objectForKey:@"BCPointerStyle"] ? [NSUserDefaults.standardUserDefaults integerForKey:@"BCPointerStyle"] : 0;
    _pZoom = [NSUserDefaults.standardUserDefaults doubleForKey:@"BCLensZoom"]; if (_pZoom < 1.25) _pZoom = 2;
    [self refreshMore];
    _swatches[0].layer.borderWidth = 2;

    {   // Seguir el ratón (también sobre la página web) para el puntero y la lupa que ve el público.
        __weak BCBoardWindow *weakSelf = self;
        _ptrMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged
                                                            handler:^NSEvent *(NSEvent *e) { [weakSelf trackPointer:e]; return e; }];
    }

    if (host) {
        CGFloat y2 = 44;
        _back = small(bar, @"chevron.left", BCTr(@"Atrás (⌘[)"), @selector(webBack:), 10, y2);
        _fwd = small(bar, @"chevron.right", BCTr(@"Adelante (⌘])"), @selector(webForward:), 46, y2);
        small(bar, @"arrow.clockwise", BCTr(@"Recargar (⌘R)"), @selector(reloadPage:), 82, y2);
        _url = [NSTextField textFieldWithString:@""]; _url.frame = NSMakeRect(122, y2 + 2, B.size.width - 122 - 300, 24);
        _url.placeholderString = BCTr(@"Dirección web o búsqueda"); _url.target = self; _url.action = @selector(go:); _url.autoresizingMask = NSViewWidthSizable; [bar addSubview:_url];
        _mute = small(bar, @"speaker.wave.2", BCTr(@"Silenciar el sonido de las páginas (sale por los altavoces, no por el mezclador)"), @selector(toggleMute:), B.size.width - 172, y2);
        _mute.autoresizingMask = NSViewMinXMargin;
        _hint = [NSTextField labelWithString:@""]; _hint.font = [NSFont systemFontOfSize:11]; _hint.textColor = NSColor.secondaryLabelColor;
        _hint.frame = NSMakeRect(B.size.width - 132, y2 + 6, 126, 16); _hint.autoresizingMask = NSViewMinXMargin; [bar addSubview:_hint];
        _tabBar = [NSSegmentedControl segmentedControlWithLabels:@[@""] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(tabPicked:)];
        _tabBar.frame = NSMakeRect(10, 8, B.size.width - 100, 28); _tabBar.autoresizingMask = NSViewWidthSizable; [bar addSubview:_tabBar];
        NSButton *plus = small(bar, @"plus", BCTr(@"Pestaña nueva (⌘T)"), @selector(webNewTab:), B.size.width - 82, 8); plus.autoresizingMask = NSViewMinXMargin;
        NSButton *cl = small(bar, @"xmark", BCTr(@"Cerrar la pestaña actual"), @selector(webCloseTab:), B.size.width - 44, 8); cl.autoresizingMask = NSViewMinXMargin;
        __weak BCBoardWindow *weak = self;
        host.onChange = ^{ [weak refreshWeb]; };
    } else if (web) {
        CGFloat y2 = 6;
        NSButton *rl = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.clockwise" accessibilityDescription:BCTr(@"Recargar")] target:self action:@selector(reloadPage:)];
        rl.bezelStyle = NSBezelStyleTexturedRounded; rl.toolTip = BCTr(@"Recargar la página"); rl.frame = NSMakeRect(10, y2, 34, 28); [bar addSubview:rl];
        _url = [NSTextField textFieldWithString:[input.settingsSnapshot[@"url"] description] ?: @""]; _url.frame = NSMakeRect(50, y2 + 2, 560, 24);
        _url.placeholderString = BCTr(@"Dirección web"); _url.target = self; _url.action = @selector(go:); _url.autoresizingMask = NSViewWidthSizable; [bar addSubview:_url];
        _hint = [NSTextField labelWithString:@""]; _hint.font = [NSFont systemFontOfSize:11]; _hint.textColor = NSColor.secondaryLabelColor;
        _hint.frame = NSMakeRect(620, y2 + 6, B.size.width - 630, 16); _hint.autoresizingMask = NSViewMinXMargin; [bar addSubview:_hint];
    }

    NSRect vr = NSMakeRect(0, 0, B.size.width, B.size.height - bars);
    _video = [[MRVideoView alloc] initWithFrame:vr]; _video.mode = MRVideoViewInput; _video.input = input; _video.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [v addSubview:_video];
    _board = [[BCBoardView alloc] initWithFrame:vr]; _board.owner = self; _board.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [v addSubview:_board];
    if (host || webLayers(input).count) { _webArea = [[BCPassView alloc] initWithFrame:vr]; _webArea.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [v addSubview:_webArea]; }
    [v addSubview:bar positioned:NSWindowAbove relativeTo:nil];
    w.initialFirstResponder = _board;
    [self modeChanged:nil];
    BCBoard *b = boardFor(input, NO); if (b) [BCWhiteboard render:b];
    return self;
}
- (void)modeChanged:(id)sender {
    BOOL nav = self.navigating;
    // Al volver a Navegar desde Dibujar se borra lo dibujado (se puede recuperar con Rehacer).
    if (sender == _mode && nav && _input) [BCWhiteboard clearInput:_input];
    _tools.enabled = !nav; _emoji.enabled = !nav; _size.enabled = !nav; _well.enabled = !nav;
    for (NSButton *s in _swatches) s.enabled = !nav;
    _hint.stringValue = nav ? BCTr(@"Ratón y teclado van a la página (también en Previo y Programa). ⌘V pega el texto copiado.") : BCTr(@"Dibujando: lo que pintes sale en la imagen de esta entrada.");
    [self.window invalidateCursorRectsForView:_board];
    [self.window makeFirstResponder:_board];
    if (!_host && _webArea) {   // composición con una capa del navegador Safari: la página real encima de su caja
        [_layerHost detach]; _layerHost = nil; _board.hidden = NO;
        if (nav && self.window.isVisible) for (NSDictionary *L in webLayers(_input)) {
            BCWebHost *h = [BCWebHost hostFor:((MRInput *)L[@"input"]).source]; if (!h) continue;
            _layerHost = h; _webArea.hidden = NO;
            [h attachTo:_webArea visible:unitRect([L[@"visible"] rectValue]) full:unitRect([L[@"full"] rectValue])]; break;
        }
        if (!_layerHost) _webArea.hidden = YES;
    }
    if (_host) {
        if (_mode.selectedSegment == 0 && self.window.isVisible) { _webArea.hidden = NO; _board.hidden = YES; [_host attachTo:_webArea]; }
        else { [_host detach]; _webArea.hidden = YES; _board.hidden = NO; }
        _hint.stringValue = nav ? BCTr(@"Navegando en vivo") : BCTr(@"Dibujando");
        [self refreshWeb];
    }
}
- (void)showWindow:(id)sender { [super showWindow:sender]; if (_host) [self modeChanged:nil]; }
- (void)windowWillClose:(NSNotification *)n { [BCWhiteboard pointer:_input at:NSZeroPoint inside:NO]; if (_full) [self toggleFull:nil]; [_host detach]; [_layerHost detach]; _layerHost = nil; }
#pragma mark Pantalla completa
// Ventana sin bordes que ocupa toda la pantalla; la barra se esconde y aparece al llevar el ratón arriba.
- (void)layoutContent {
    NSView *v = self.window.contentView; NSRect B = v.bounds;
    NSRect area = _full ? B : NSMakeRect(0, 0, B.size.width, B.size.height - _bars);
    _video.frame = area; _board.frame = area; _webArea.frame = area;
    _bar.frame = NSMakeRect(0, B.size.height - _bars, B.size.width, _bars);
}
- (void)toggleFull:(id)sender {
    NSWindow *w = self.window; __weak BCBoardWindow *weak = self;
    if (!_full) {
        _full = YES; _savedFrame = w.frame; _savedMask = w.styleMask;
        NSScreen *scr = w.screen ?: NSScreen.mainScreen;
        // Nivel normal de ventana flotante (nunca por encima del sistema) y barra de menús/Dock ocultos solo mientras la mesa está delante.
        w.styleMask = NSWindowStyleMaskBorderless; w.level = NSFloatingWindowLevel;
        _savedPresentation = NSApp.presentationOptions;
        @try { NSApp.presentationOptions = NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar; } @catch (NSException *x) {}
        [w setFrame:scr.frame display:YES];
        _bar.hidden = YES; _bar.alphaValue = 0.94;
        _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            BCBoardWindow *s = weak; if (!s) return e;
            if (e.type == NSEventTypeKeyDown) { if (e.keyCode == 53) { [s toggleFull:nil]; return nil; } return e; }   // Esc sale siempre
            if (e.window == s.window) [s revealBar:e];
            return e;
        }];
        // Si cambias a otra app (⌘Tab, Mission Control…), se sale sola de la pantalla completa.
        _resign = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            BCBoardWindow *s = weak; if (s && s->_full) [s toggleFull:nil];
        }];
        // Botón de salida siempre visible en la esquina.
        NSButton *ex = [NSButton buttonWithTitle:BCTr(@"Salir de pantalla completa (Esc)") image:[NSImage imageWithSystemSymbolName:@"arrow.down.right.and.arrow.up.left" accessibilityDescription:BCTr(@"Salir")] target:self action:@selector(toggleFull:)];
        ex.imagePosition = NSImageLeading; ex.bezelStyle = NSBezelStyleTexturedRounded; ex.alphaValue = 0.55;
        NSRect CB = w.contentView.bounds; ex.frame = NSMakeRect(CB.size.width - 250, CB.size.height - 40, 236, 28); ex.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
        [w.contentView addSubview:ex positioned:NSWindowAbove relativeTo:nil]; _exitButton = ex;
        NSTextField *tip = [NSTextField labelWithString:BCTr(@"Pantalla completa · Esc para salir · lleva el ratón arriba para ver las herramientas")];
        tip.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium]; tip.textColor = NSColor.whiteColor; tip.alignment = NSTextAlignmentCenter;
        tip.wantsLayer = YES; tip.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:.65].CGColor; tip.layer.cornerRadius = 10;
        NSRect B = w.contentView.bounds; tip.frame = NSMakeRect(B.size.width / 2 - 330, B.size.height / 2 - 18, 660, 36);
        [w.contentView addSubview:tip];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [tip removeFromSuperview]; });
    } else {
        _full = NO;
        if (_monitor) [NSEvent removeMonitor:_monitor]; _monitor = nil;
        if (_resign) [NSNotificationCenter.defaultCenter removeObserver:_resign]; _resign = nil;
        [_exitButton removeFromSuperview]; _exitButton = nil;
        @try { NSApp.presentationOptions = _savedPresentation; } @catch (NSException *x) {}
        w.styleMask = _savedMask; w.level = NSFloatingWindowLevel; [w setFrame:_savedFrame display:YES];
        _bar.hidden = NO; _bar.alphaValue = 1;
    }
    [self layoutContent];
    [w makeKeyAndOrderFront:nil];
    if (_host || _layerHost) [self modeChanged:nil];
}
- (void)revealBar:(NSEvent *)e {
    CGFloat H = self.window.contentView.bounds.size.height, y = e.locationInWindow.y;
    BOOL show = _bar.hidden ? y > H - 8 : y > H - _bars - 40;
    if (show == _bar.hidden) _bar.hidden = !show;
    _exitButton.hidden = show;
}
- (void)refreshWeb {
    if (!_host) return;
    NSArray<WKWebView *> *tabs = _host.tabs;
    _tabBar.segmentCount = (NSInteger)MAX(tabs.count, 1);
    CGFloat each = MIN(220, MAX(60, (_tabBar.frame.size.width - 8) / MAX(tabs.count, 1)));
    for (NSUInteger k = 0; k < tabs.count; k++) {
        NSString *t = tabs[k].title.length ? tabs[k].title : (tabs[k].URL.host.length ? tabs[k].URL.host : (tabs[k].URL.lastPathComponent ?: BCTr(@"Pestaña nueva")));
        if (tabs[k].isLoading) t = [@"⏳ " stringByAppendingString:t];
        [_tabBar setLabel:t forSegment:(NSInteger)k]; [_tabBar setWidth:each forSegment:(NSInteger)k];
        [_tabBar setToolTip:tabs[k].URL.absoluteString forSegment:(NSInteger)k];
    }
    _tabBar.selectedSegment = _host.active;
    WKWebView *cur = _host.current;
    _back.enabled = cur.canGoBack; _fwd.enabled = cur.canGoForward;
    if (!(_url.currentEditor && self.window.firstResponder == _url.currentEditor)) _url.stringValue = cur.URL.absoluteString ?: @"";
    _mute.image = [NSImage imageWithSystemSymbolName:_host.muted ? @"speaker.slash" : @"speaker.wave.2" accessibilityDescription:BCTr(@"Sonido")];
}
- (void)refreshMore {
    NSArray *titles = @[BCTr(@"🔴 Punto rojo"), BCTr(@"⚪️ Punto blanco"), BCTr(@"🟡 Aro amarillo"), BCTr(@"Sin puntero")];
    for (NSMenuItem *it in _more.itemArray) {
        NSUInteger k = [titles indexOfObject:it.title];
        if (k != NSNotFound) it.state = ((NSInteger)k == (_pStyle < 0 ? 3 : _pStyle)) ? NSControlStateValueOn : NSControlStateValueOff;
        if ([it.title hasPrefix:@"× "]) { double z = [it.title isEqual:BCTr(@"× 1,5")] ? 1.5 : [it.title isEqual:@"× 2"] ? 2 : 3; it.state = fabs(z - _pZoom) < .01 ? NSControlStateValueOn : NSControlStateValueOff; }
    }
    _lensButton.state = _lensOn ? NSControlStateValueOn : NSControlStateValueOff;
    _lensButton.contentTintColor = _lensOn ? NSColor.systemYellowColor : nil;
    [BCWhiteboard setPointerStyle:_pStyle zoom:_lensOn ? _pZoom : 0 forInput:_input];
    [NSUserDefaults.standardUserDefaults setDouble:_pZoom forKey:@"BCLensZoom"];
}
- (void)moreChosen:(NSMenuItem *)it {
    NSArray *titles = @[BCTr(@"🔴 Punto rojo"), BCTr(@"⚪️ Punto blanco"), BCTr(@"🟡 Aro amarillo"), BCTr(@"Sin puntero")];
    NSUInteger k = [titles indexOfObject:it.title];
    if (k != NSNotFound) _pStyle = k == 3 ? -1 : (NSInteger)k;
    else { _pZoom = [it.title isEqual:BCTr(@"× 1,5")] ? 1.5 : [it.title isEqual:@"× 2"] ? 2 : 3; _lensOn = YES; }
    [self refreshMore];
}
- (void)toggleLens:(id)sender { _lensOn = !_lensOn; [self refreshMore]; }
- (void)trackPointer:(NSEvent *)e {
    if (!_input) return;
    BOOL mine = e.window == self.window && self.window.isVisible;
    NSPoint p = [_board convertPoint:e.locationInWindow fromView:nil]; NSRect r = [_board content];
    BOOL inside = mine && NSPointInRect(p, r) && NSPointInRect([_board convertPoint:e.locationInWindow fromView:nil], _board.bounds) && (_bar.hidden || !NSPointInRect([_bar convertPoint:e.locationInWindow fromView:nil], _bar.bounds));
    [BCWhiteboard pointer:_input at:NSMakePoint((p.x - r.origin.x) / r.size.width, (p.y - r.origin.y) / r.size.height) inside:inside];
}
- (void)tabPicked:(NSSegmentedControl *)s { [_host selectTab:s.selectedSegment]; }
- (void)webBack:(id)sender { [_host goBack]; }
- (void)webForward:(id)sender { [_host goForward]; }
- (void)webNewTab:(id)sender { [_host newTab:nil]; [self.window makeFirstResponder:_url]; }
- (void)webCloseTab:(id)sender { [_host closeTab:_host.active]; }
- (void)toggleMute:(id)sender { _host.muted = !_host.muted; [self refreshWeb]; }
- (void)toolChanged:(NSSegmentedControl *)s { _tool = tools()[(NSUInteger)s.selectedSegment][0]; [_board cursorUpdate:nil]; }
- (void)emojiChanged:(NSPopUpButton *)p { _emojiText = p.titleOfSelectedItem; _tools.selectedSegment = 8; _tool = @"emoji"; }
- (void)swatch:(NSButton *)b { _color = swatches()[(NSUInteger)b.tag]; _well.color = _color; for (NSButton *s in _swatches) s.layer.borderWidth = s == b ? 2 : 0; }
- (void)wellChanged:(NSColorWell *)w { _color = [w.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: w.color; for (NSButton *s in _swatches) s.layer.borderWidth = 0; }
- (void)undo:(id)sender {
    BCBoard *b = boardFor(_input, NO); if (!b.strokes.count) { NSBeep(); return; }
    [b.redo addObject:b.strokes.lastObject]; [b.strokes removeLastObject]; [BCWhiteboard render:b];
}
- (void)redo:(id)sender {
    BCBoard *b = boardFor(_input, NO); if (!b.redo.count) { NSBeep(); return; }
    [b.strokes addObject:b.redo.lastObject]; [b.redo removeLastObject]; [BCWhiteboard render:b];
}
- (void)clearAll:(id)sender { [BCWhiteboard clearInput:_input]; }
- (void)toggleHidden:(id)sender {
    BCBoard *b = boardFor(_input, YES); b.hidden = !b.hidden;
    _hide.image = [NSImage imageWithSystemSymbolName:b.hidden ? @"eye.slash" : @"eye" accessibilityDescription:BCTr(@"Ocultar")];
    [BCWhiteboard render:b];
}
- (void)go:(id)sender {
    NSString *u = [_url.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; if (!u.length || !_input) return;
    if (_host) { [_host load:u]; if (_host.current) [self.window makeFirstResponder:_host.current]; return; }
    if (![u containsString:@"://"]) u = [@"https://" stringByAppendingString:u];
    _url.stringValue = u;
    [MREngine.shared updateInput:_input settings:@{@"url": u}];
    [self.window makeFirstResponder:_board];
}
- (void)reloadPage:(id)sender {
    if (_host) { [_host reload]; return; }
    if (!_input.source) return;
    obs_properties_t *props = obs_source_properties(_input.source); if (!props) return;
    obs_property_t *p = obs_properties_get(props, "refreshnocache");
    if (p) obs_property_button_clicked(p, _input.source);
    obs_properties_destroy(props);
}
- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window { return nil; }
@end
