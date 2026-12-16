#import "RoundLayer.h"
#include <graphics/graphics.h>
#include <graphics/vec4.h>
#include <pthread.h>

// Máscara de rectángulo redondeado con borde suavizado (distancia con signo).
static const char *kRoundEffect =
"uniform float4x4 ViewProj;\n"
"uniform texture2d image;\n"
"uniform float2 size;\n"
"uniform float radius;\n"
"uniform float4 color;\n"
"uniform float2 uv_offset;\n"
"uniform float2 uv_scale;\n"
"sampler_state def_sampler { Filter = Linear; AddressU = Clamp; AddressV = Clamp; };\n"
"struct VertInOut { float4 pos : POSITION; float2 uv : TEXCOORD0; };\n"
"VertInOut VSDefault(VertInOut v) { VertInOut o; o.pos = mul(float4(v.pos.xyz, 1.0), ViewProj); o.uv = v.uv; return o; }\n"
"float mask(float2 uv) {\n"
"  float2 h = size * 0.5; float r = min(radius, min(h.x, h.y));\n"
"  float2 q = abs(uv * size - h) - (h - r);\n"
"  float d = length(max(q, float2(0.0, 0.0))) + min(max(q.x, q.y), 0.0) - r;\n"
"  return saturate(0.5 - d);\n"
"}\n"
"float4 PSTex(VertInOut v) : TARGET { float4 c = image.Sample(def_sampler, uv_offset + v.uv * uv_scale); c.a *= mask(v.uv); return c; }\n"
"float4 PSColor(VertInOut v) : TARGET { float4 c = color; c.a *= mask(v.uv); return c; }\n"
"technique DrawTex { pass { vertex_shader = VSDefault(v); pixel_shader = PSTex(v); } }\n"
"technique DrawColor { pass { vertex_shader = VSDefault(v); pixel_shader = PSColor(v); } }\n";

static gs_effect_t *gRoundEffect;

typedef struct {
    obs_source_t *self;
    obs_weak_source_t *target;   // solo en el envoltorio
    BOOL isColor;
    pthread_mutex_t lock;
    float left, top, right, bottom;
    float radius;
    uint32_t color, width, height;
    gs_texrender_t *render;
} BCRound;

static const char *roundName(void *unused) { return "Boig · capa redondeada"; }
static void *roundCreate(obs_data_t *s, obs_source_t *source) {
    BCRound *r = bzalloc(sizeof(BCRound));
    r->self = source; pthread_mutex_init(&r->lock, NULL);
    r->isColor = obs_data_get_bool(s, "bcRoundColor");
    r->color = 0xFF00F0F6u; r->width = r->height = 64;
    obs_enter_graphics();
    if (!gRoundEffect) {
        char *error = NULL;
        gRoundEffect = gs_effect_create(kRoundEffect, "bc-round.effect", &error);
        if (error) { blog(LOG_WARNING, "bc_round: %s", error); bfree(error); }
    }
    obs_leave_graphics();
    return r;
}
static void roundDestroy(void *data) {
    BCRound *r = data;
    obs_enter_graphics(); gs_texrender_destroy(r->render); obs_leave_graphics();
    obs_weak_source_release(r->target);
    pthread_mutex_destroy(&r->lock); bfree(r);
}
static obs_source_t *roundTarget(BCRound *r) {
    pthread_mutex_lock(&r->lock);
    obs_source_t *t = r->target ? obs_weak_source_get_source(r->target) : NULL;
    pthread_mutex_unlock(&r->lock);
    return t;
}
static uint32_t roundWidth(void *data) {
    BCRound *r = data;
    if (r->isColor) return r->width;
    obs_source_t *t = roundTarget(r); if (!t) return 0;
    long w = lround(obs_source_get_width(t) - r->left - r->right); obs_source_release(t);
    return w > 0 ? (uint32_t)w : 0;
}
static uint32_t roundHeight(void *data) {
    BCRound *r = data;
    if (r->isColor) return r->height;
    obs_source_t *t = roundTarget(r); if (!t) return 0;
    long h = lround(obs_source_get_height(t) - r->top - r->bottom); obs_source_release(t);
    return h > 0 ? (uint32_t)h : 0;
}
static void roundEnum(void *data, obs_source_enum_proc_t cb, void *param) {
    BCRound *r = data; obs_source_t *t = roundTarget(r);
    if (t) { cb(r->self, t, param); obs_source_release(t); }
}
static void roundRender(void *data, gs_effect_t *unused) {
    BCRound *r = data; if (!gRoundEffect) return;
    pthread_mutex_lock(&r->lock);
    float l = r->left, tp = r->top, rt = r->right, bt = r->bottom; float radius = r->radius;
    uint32_t color = r->color, cw0 = r->width, ch0 = r->height; BOOL isColor = r->isColor;
    pthread_mutex_unlock(&r->lock);
    const bool srgb = gs_framebuffer_srgb_enabled();
    if (isColor) {
        struct vec4 c; vec4_from_rgba_srgb(&c, color);
        struct vec2 size; vec2_set(&size, (float)cw0, (float)ch0);
        gs_effect_set_vec4(gs_effect_get_param_by_name(gRoundEffect, "color"), &c);
        gs_effect_set_vec2(gs_effect_get_param_by_name(gRoundEffect, "size"), &size);
        gs_effect_set_float(gs_effect_get_param_by_name(gRoundEffect, "radius"), radius);
        gs_enable_framebuffer_srgb(true);
        gs_blend_state_push();
        gs_blend_function_separate(GS_BLEND_SRCALPHA, GS_BLEND_INVSRCALPHA, GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
        while (gs_effect_loop(gRoundEffect, "DrawColor")) gs_draw_sprite(NULL, 0, cw0, ch0);
        gs_blend_state_pop();
        gs_enable_framebuffer_srgb(srgb);
        return;
    }
    obs_source_t *t = roundTarget(r); if (!t) return;
    uint32_t w = obs_source_get_width(t), h = obs_source_get_height(t);
    float cwf = w - l - rt, chf = h - tp - bt; long cw = lround(cwf), ch = lround(chf);
    if (!w || !h || cw <= 0 || ch <= 0) { obs_source_release(t); return; }
    if (!r->render) r->render = gs_texrender_create(GS_RGBA, GS_ZS_NONE);
    gs_texrender_reset(r->render);
    gs_blend_state_push(); gs_blend_function(GS_BLEND_ONE, GS_BLEND_ZERO);
    if (gs_texrender_begin(r->render, w, h)) {
        struct vec4 zero; vec4_zero(&zero);
        gs_clear(GS_CLEAR_COLOR, &zero, 0.0f, 0);
        gs_ortho(0.0f, (float)w, 0.0f, (float)h, -100.0f, 100.0f);
        obs_source_video_render(t);
        gs_texrender_end(r->render);
    }
    gs_blend_state_pop();
    obs_source_release(t);
    gs_texture_t *tex = gs_texrender_get_texture(r->render); if (!tex) return;
    struct vec2 size, off, scale;
    vec2_set(&size, (float)cw, (float)ch);
    vec2_set(&off, (float)l / w, (float)tp / h);
    vec2_set(&scale, cwf / w, chf / h);
    gs_effect_set_texture_srgb(gs_effect_get_param_by_name(gRoundEffect, "image"), tex);
    gs_effect_set_vec2(gs_effect_get_param_by_name(gRoundEffect, "size"), &size);
    gs_effect_set_vec2(gs_effect_get_param_by_name(gRoundEffect, "uv_offset"), &off);
    gs_effect_set_vec2(gs_effect_get_param_by_name(gRoundEffect, "uv_scale"), &scale);
    gs_effect_set_float(gs_effect_get_param_by_name(gRoundEffect, "radius"), radius);
    gs_enable_framebuffer_srgb(true);
    gs_blend_state_push();
    gs_blend_function_separate(GS_BLEND_SRCALPHA, GS_BLEND_INVSRCALPHA, GS_BLEND_ONE, GS_BLEND_INVSRCALPHA);
    while (gs_effect_loop(gRoundEffect, "DrawTex")) gs_draw_sprite(tex, 0, (uint32_t)cw, (uint32_t)ch);
    gs_blend_state_pop();
    gs_enable_framebuffer_srgb(srgb);
}

void BCRegisterRoundLayer(void) {
    struct obs_source_info info = {
        .id = "bc_round_layer", .type = OBS_SOURCE_TYPE_INPUT, .output_flags = OBS_SOURCE_VIDEO | OBS_SOURCE_CUSTOM_DRAW | OBS_SOURCE_CAP_DISABLED,
        .get_name = roundName, .create = roundCreate, .destroy = roundDestroy,
        .get_width = roundWidth, .get_height = roundHeight, .video_render = roundRender,
        .enum_active_sources = roundEnum, .enum_all_sources = roundEnum,
    };
    obs_register_source(&info);
}

static BCRound *roundData(obs_source_t *s) {
    if (!s || strcmp(obs_source_get_id(s), "bc_round_layer") != 0) return NULL;
    return obs_obj_get_data(s);
}
obs_source_t *BCRoundCreateWrap(obs_source_t *target) {
    obs_source_t *s = obs_source_create_private("bc_round_layer", "Capa redondeada", NULL);
    BCRound *r = roundData(s); if (!r) return s;
    pthread_mutex_lock(&r->lock); r->target = obs_source_get_weak_source(target); pthread_mutex_unlock(&r->lock);
    return s;
}
obs_source_t *BCRoundCreateColor(void) {
    obs_data_t *d = obs_data_create(); obs_data_set_bool(d, "bcRoundColor", true);
    obs_source_t *s = obs_source_create_private("bc_round_layer", "Marco de capa", d);
    obs_data_release(d); return s;
}
BOOL BCRoundIsWrap(obs_source_t *source) { BCRound *r = roundData(source); return r && !r->isColor; }
BOOL BCRoundIsColor(obs_source_t *source) { BCRound *r = roundData(source); return r && r->isColor; }
obs_source_t *BCRoundIdentity(obs_source_t *source) {
    BCRound *r = roundData(source); if (!r || r->isColor) return source;
    obs_source_t *t = roundTarget(r); obs_source_release(t); return t;
}
BOOL BCRoundWraps(obs_source_t *wrap, obs_source_t *target) {
    BCRound *r = roundData(wrap); if (!r || r->isColor) return NO;
    obs_source_t *t = roundTarget(r); BOOL same = t == target; obs_source_release(t); return same;
}
void BCRoundSetWrap(obs_source_t *wrap, int left, int top, int right, int bottom, float radius) {
    BCRoundSetWrapf(wrap, left, top, right, bottom, radius);
}
void BCRoundSetWrapf(obs_source_t *wrap, float left, float top, float right, float bottom, float radius) {
    BCRound *r = roundData(wrap); if (!r) return;
    pthread_mutex_lock(&r->lock);
    // Un recorte negativo deja el actual (para cambiar solo el radio).
    if (left >= 0) r->left = left; if (top >= 0) r->top = top; if (right >= 0) r->right = right; if (bottom >= 0) r->bottom = bottom;
    r->radius = MAX(0, radius);
    pthread_mutex_unlock(&r->lock);
}
void BCRoundSetColor(obs_source_t *source, uint32_t color, uint32_t width, uint32_t height, float radius) {
    BCRound *r = roundData(source); if (!r) return;
    pthread_mutex_lock(&r->lock);
    r->color = color; r->width = MAX(1u, width); r->height = MAX(1u, height); r->radius = MAX(0, radius);
    pthread_mutex_unlock(&r->lock);
}
NSSize BCRoundTargetSize(obs_source_t *wrap) {
    BCRound *r = roundData(wrap); if (!r) return NSZeroSize;
    obs_source_t *t = roundTarget(r); if (!t) return NSZeroSize;
    NSSize z = NSMakeSize(obs_source_get_width(t), obs_source_get_height(t)); obs_source_release(t); return z;
}

obs_source_t *BCRoundCopy(obs_source_t *source) {
    BCRound *r = roundData(source); if (!r) return NULL;
    if (r->isColor) {
        obs_source_t *c = BCRoundCreateColor(); BCRound *d = roundData(c); if (!d) return c;
        pthread_mutex_lock(&r->lock); uint32_t col = r->color, w = r->width, h = r->height; float rad = r->radius; pthread_mutex_unlock(&r->lock);
        BCRoundSetColor(c, col, w, h, rad); return c;
    }
    obs_source_t *t = roundTarget(r); if (!t) return NULL;
    obs_source_t *c = BCRoundCreateWrap(t); obs_source_release(t);
    pthread_mutex_lock(&r->lock); float l = r->left, tp = r->top, rt = r->right, b = r->bottom; float rad = r->radius; pthread_mutex_unlock(&r->lock);
    BCRoundSetWrapf(c, l, tp, rt, b, rad); return c;
}
float BCRoundRadius(obs_source_t *source) {
    BCRound *r = roundData(source); if (!r) return 0;
    pthread_mutex_lock(&r->lock); float v = r->radius; pthread_mutex_unlock(&r->lock); return v;
}
uint32_t BCRoundColor(obs_source_t *source) {
    BCRound *r = roundData(source); if (!r) return 0;
    pthread_mutex_lock(&r->lock); uint32_t v = r->color; pthread_mutex_unlock(&r->lock); return v;
}
void BCRoundGetWrap(obs_source_t *wrap, double crop[4]) {
    BCRound *r = roundData(wrap); crop[0] = crop[1] = crop[2] = crop[3] = 0; if (!r) return;
    pthread_mutex_lock(&r->lock); crop[0] = r->left; crop[1] = r->top; crop[2] = r->right; crop[3] = r->bottom; pthread_mutex_unlock(&r->lock);
}
