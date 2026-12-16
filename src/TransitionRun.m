#import "TransitionRun.h"
#include <graphics/matrix4.h>
#include <util/platform.h>

#import "RoundLayer.h"

// Rectángulo que ocupa un elemento en el lienzo: centro, tamaño mostrado y giro (radianes).
typedef struct { double cx, cy, w, h, rot; } MRRect;
// Elemento animado. Capas: tamaño sin recortar (W, H) y recorte (izq., arriba, der., abajo) de la fuente; durante la
// transición se dibujan con un envoltorio privado (wrap) de recorte fraccionario, para que la capa de Programa y la
// de Previo muestren exactamente la misma imagen en cada fotograma (si no, el fundido entre dos encuadres distintos
// deja una estela). Marcos: cuánto sobresalen (pad) y su copia privada (frame), redibujada a su tamaño real.
typedef struct { obs_sceneitem_t *item; double sw, sh, pad, W, H, crop[4]; obs_source_t *wrap, *frame; uint32_t color; } MRPart;
typedef struct {
    MRPart a, b, borderA, borderB;   // los marcos son opcionales (item NULL)
    MRRect start, end;
    double radiusStart, radiusEnd;   // radio de las esquinas en px del lienzo
} MRMove;

static bool collect(obs_scene_t *scene, obs_sceneitem_t *item, void *ctx)
{
    if (obs_sceneitem_visible(item))
        [(__bridge NSMutableArray *)ctx addObject:[NSValue valueWithPointer:item]];
    return true;
}

@implementation MRTransitionRun {
    obs_scene_t *_a, *_b;
    NSMutableData *_moves;
    obs_source_t *_transition, *_target, *_overlay, *_movie;
    uint64_t _start;
    uint32_t _duration, _cut;
    BOOL _registered, _done, _cutDone;
}

// Tamaño de la fuente tras el recorte (el del envoltorio si la capa es redondeada).
static BOOL partSize(obs_sceneitem_t *item, MRPart *part)
{
    obs_source_t *s = obs_sceneitem_get_source(item);
    struct obs_sceneitem_crop c; obs_sceneitem_get_crop(item, &c);
    part->item = item;
    if (BCRoundIsWrap(s)) {
        NSSize z = BCRoundTargetSize(s); part->W = z.width; part->H = z.height;
        BCRoundGetWrap(s, part->crop);
    } else {
        part->W = obs_source_get_width(s); part->H = obs_source_get_height(s);
        part->crop[0] = c.left; part->crop[1] = c.top; part->crop[2] = c.right; part->crop[3] = c.bottom;
    }
    part->sw = (double)obs_source_get_width(s) - c.left - c.right;
    part->sh = (double)obs_source_get_height(s) - c.top - c.bottom;
    return part->sw > 0 && part->sh > 0;
}
// Rectángulo mostrado a partir de la matriz de dibujo (filas: eje x, eje y, traslación).
static MRRect partRect(MRPart *part)
{
    struct matrix4 m;
    obs_sceneitem_force_update_transform(part->item);
    obs_sceneitem_get_draw_transform(part->item, &m);
    MRRect r;
    r.w = hypot(m.x.x, m.x.y) * part->sw; r.h = hypot(m.y.x, m.y.y) * part->sh;
    r.rot = atan2(m.x.y, m.x.x);
    r.cx = m.t.x + (m.x.x * part->sw + m.y.x * part->sh) / 2;
    r.cy = m.t.y + (m.x.y * part->sw + m.y.y * part->sh) / 2;
    return r;
}
// Coloca una capa (con su envoltorio y el recorte dado) o un marco (con su sobrante pad) en el rectángulo r.
static void placePart(MRPart *part, MRRect r, double radius, const double *crop, double pad)
{
    if (!part->item) return;
    double w = r.w + 2 * pad, h = r.h + 2 * pad, c = cos(r.rot), s = sin(r.rot);
    struct obs_transform_info info = {0};
    info.alignment = OBS_ALIGN_LEFT | OBS_ALIGN_TOP;
    if (part->frame) {
        // El marco se redibuja a su tamaño real: esquinas sin deformar.
        BCRoundSetColor(part->frame, part->color, (uint32_t)MAX(1, lround(w)), (uint32_t)MAX(1, lround(h)), (float)(radius > 0 ? radius + pad : 0));
        info.scale.x = (float)(w / MAX(1, lround(w))); info.scale.y = (float)(h / MAX(1, lround(h)));
    } else if (part->wrap) {
        double sw = MAX(1, part->W - crop[0] - crop[2]), sh = MAX(1, part->H - crop[1] - crop[3]);
        info.scale.x = (float)(w / MAX(1, lround(sw))); info.scale.y = (float)(h / MAX(1, lround(sh)));
        BCRoundSetWrapf(part->wrap, (float)crop[0], (float)crop[1], (float)crop[2], (float)crop[3], (float)(radius * sw / MAX(1e-6, w)));
    } else {
        info.scale.x = (float)(w / part->sw); info.scale.y = (float)(h / part->sh);
    }
    info.rot = (float)(r.rot * 180 / M_PI);
    info.pos.x = (float)(r.cx - (c * w - s * h) / 2);
    info.pos.y = (float)(r.cy - (s * w + c * h) / 2);
    obs_sceneitem_set_info2(part->item, &info);
}
static void applyTransform(MRMove *move, float t)
{
    double dr = remainder(move->end.rot - move->start.rot, 2 * M_PI);
    MRRect r = {
        move->start.cx + (move->end.cx - move->start.cx) * t, move->start.cy + (move->end.cy - move->start.cy) * t,
        move->start.w + (move->end.w - move->start.w) * t, move->start.h + (move->end.h - move->start.h) * t,
        move->start.rot + dr * t };
    double radius = move->radiusStart + (move->radiusEnd - move->radiusStart) * t;
    // Misma fuente en las dos escenas: el encuadre (recorte) también se interpola y ambas muestran la misma imagen.
    BOOL same = fabs(move->a.W - move->b.W) < 0.5 && fabs(move->a.H - move->b.H) < 0.5;
    double crop[4];
    for (int k = 0; k < 4; k++) crop[k] = move->a.crop[k] + (move->b.crop[k] - move->a.crop[k]) * t;
    placePart(&move->a, r, radius, same ? crop : move->a.crop, 0);
    placePart(&move->b, r, radius, same ? crop : move->b.crop, 0);
    double pa = move->borderA.pad, pb = move->borderB.pad;
    if (move->borderA.item && move->borderB.item) pa = pb = pa + (pb - pa) * t;
    placePart(&move->borderA, r, radius, NULL, pa); placePart(&move->borderB, r, radius, NULL, pb);
}
// Sustituye en la escena temporal el elemento por una fuente privada en el mismo sitio y orden: copia del marco,
// copia del envoltorio redondeado, o un envoltorio nuevo (radio 0) de una capa normal con su recorte.
static obs_sceneitem_t *privatize(obs_sceneitem_t *item, obs_source_t **copyOut)
{
    obs_source_t *src = obs_sceneitem_get_source(item);
    struct obs_sceneitem_crop crop; obs_sceneitem_get_crop(item, &crop);
    obs_source_t *copy = BCRoundCopy(src);
    if (!copy) {
        copy = BCRoundCreateWrap(src);
        if (!copy) return item;
        BCRoundSetWrap(copy, crop.left, crop.top, crop.right, crop.bottom, 0);
        crop = (struct obs_sceneitem_crop){0};
    }
    obs_scene_t *scene = obs_sceneitem_get_scene(item);
    obs_sceneitem_t *fresh = obs_scene_add(scene, copy); obs_source_release(copy);
    if (!fresh) return item;
    struct obs_transform_info info; obs_sceneitem_get_info2(item, &info); obs_sceneitem_set_info2(fresh, &info);
    obs_sceneitem_set_crop(fresh, &crop);
    obs_sceneitem_set_order_position(fresh, obs_sceneitem_get_order_position(item));
    obs_sceneitem_remove(item);
    *copyOut = copy;
    return fresh;
}
// Radio de las esquinas en px del lienzo de una capa (0 si no está redondeada).
static double canvasRadius(MRPart *part, MRRect r)
{
    obs_source_t *s = obs_sceneitem_get_source(part->item);
    return BCRoundIsWrap(s) ? BCRoundRadius(s) * r.w / part->sw : 0;
}
// Marco que va justo debajo de la capa (la mesa ordena marco y capa por parejas).
static MRPart borderBelow(NSArray *items, NSUInteger index, MRRect layer)
{
    MRPart part = {0};
    if (index == 0) return part;
    obs_sceneitem_t *below = [items[index - 1] pointerValue];
    if (!BCRoundIsColor(obs_sceneitem_get_source(below)) || !partSize(below, &part)) return (MRPart){0};
    MRRect r = partRect(&part);
    part.pad = MAX(0, (r.w - layer.w) / 2);
    part.color = BCRoundColor(obs_sceneitem_get_source(below));
    return part;
}

- (BOOL)mergeFrom:(obs_scene_t *)from to:(obs_scene_t *)to transition:(obs_source_t *)transition duration:(uint32_t)ms
{
    _a = obs_scene_duplicate(from, "Merge A", OBS_SCENE_DUP_PRIVATE_REFS);
    _b = obs_scene_duplicate(to, "Merge B", OBS_SCENE_DUP_PRIVATE_REFS);
    if (!_a || !_b) return NO;
    NSMutableArray *outgoing = [NSMutableArray array], *incoming = [NSMutableArray array];
    obs_scene_enum_items(_a, collect, (__bridge void *)outgoing);
    obs_scene_enum_items(_b, collect, (__bridge void *)incoming);
    NSArray *allA = [outgoing copy], *allB = [incoming copy];
    _moves = [NSMutableData data];
    // Cada fuente presente en Programa y en Previo se desliza y transforma (posición, tamaño, giro); las capas
    // redondeadas se emparejan por la fuente que envuelven y sus marcos las acompañan.
    for (NSValue *v in outgoing) {
        obs_sceneitem_t *a = v.pointerValue;
        obs_source_t *id = BCRoundIdentity(obs_sceneitem_get_source(a));
        if (BCRoundIsColor(id)) continue;
        NSUInteger i = [incoming indexOfObjectPassingTest:^BOOL(NSValue *w, NSUInteger idx, BOOL *stop) {
            return BCRoundIdentity(obs_sceneitem_get_source(w.pointerValue)) == id;
        }];
        if (i == NSNotFound) continue;
        MRMove move = {0};
        if (!partSize(a, &move.a) || !partSize([incoming[i] pointerValue], &move.b)) continue;
        move.start = partRect(&move.a); move.end = partRect(&move.b);
        move.radiusStart = canvasRadius(&move.a, move.start); move.radiusEnd = canvasRadius(&move.b, move.end);
        move.borderA = borderBelow(allA, [allA indexOfObject:v], move.start);
        move.borderB = borderBelow(allB, [allB indexOfObject:incoming[i]], move.end);
        [_moves appendBytes:&move length:sizeof(move)];
        [incoming removeObjectAtIndex:i];
    }
    if (!_moves.length) return NO; // El motor aplica el fundido entre entradas sin capas comunes.
    // Con todo medido, las capas y los marcos pasan a fuentes privadas de las escenas temporales.
    MRMove *list = _moves.mutableBytes;
    for (NSUInteger k = 0; k < _moves.length / sizeof(MRMove); k++) {
        MRMove *mv = &list[k];
        MRPart *layers[2] = {&mv->a, &mv->b}, *frames[2] = {&mv->borderA, &mv->borderB};
        for (int j = 0; j < 2; j++) {
            layers[j]->item = privatize(layers[j]->item, &layers[j]->wrap);
            if (frames[j]->item) frames[j]->item = privatize(frames[j]->item, &frames[j]->frame);
        }
        applyTransform(mv, 0);
    }
    _target = obs_source_get_ref(obs_scene_get_source(to));
    _transition = transition;
    _duration = ms;
    obs_transition_set(_transition, obs_scene_get_source(_a));
    obs_transition_start(_transition, OBS_TRANSITION_MODE_AUTO, ms, obs_scene_get_source(_b));
    [self startTick];
    return YES;
}

- (BOOL)stinger:(NSString *)path to:(obs_source_t *)target transition:(obs_source_t *)transition
         overlay:(obs_source_t *)overlay duration:(uint32_t)ms cut:(uint32_t)cut
{
    obs_data_t *s = obs_data_create();
    obs_data_set_bool(s, "is_local_file", true);
    obs_data_set_string(s, "local_file", path.fileSystemRepresentation);
    obs_data_set_bool(s, "clear_on_media_end", true);
    _movie = obs_source_create_private("ffmpeg_source", "Vídeo Stinger", s);
    obs_data_release(s);
    if (!_movie) return NO;
    _transition = transition;
    _target = obs_source_get_ref(target);
    _overlay = overlay;
    _duration = ms;
    _cut = cut;
    obs_transition_set(_overlay, _movie);
    obs_set_output_source(0, _movie); // Audio del clip al máster de la mesa.
    obs_source_media_restart(_movie);
    [self startTick];
    return YES;
}

static void tick(void *ctx, float seconds)
{
    [(__bridge MRTransitionRun *)ctx advance];
}

- (void)startTick
{
    _start = os_gettime_ns();
    _registered = YES;
    obs_add_tick_callback(tick, (__bridge void *)self);
}

- (void)advance
{
    if (_done) return;
    uint64_t elapsed = (os_gettime_ns() - _start) / 1000000;
    if (_movie) {
        enum obs_media_state state = obs_source_media_get_state(_movie);
        int64_t position = obs_source_media_get_time(_movie);
        BOOL ended = state == OBS_MEDIA_STATE_ENDED;
        BOOL failed = state == OBS_MEDIA_STATE_ERROR || elapsed > _duration + 5000ULL;
        // El tick prepara el fotograma siguiente al que marca el decodificador.
        int64_t nextFrame = position + (int64_t)(obs_get_frame_interval_ns() / 1000000);
        if (!_cutDone && (nextFrame >= _cut || ended || failed)) {
            obs_transition_set(_transition, _target);
            _cutDone = YES;
        }
        if (position < _duration && !ended && !failed) return;
        obs_transition_set(_overlay, NULL);
        obs_source_media_stop(_movie);
    } else {
        float p = fminf(1, (float)elapsed / _duration);
        float t = p * p * (3 - 2 * p);
        MRMove *moves = _moves.mutableBytes;
        for (NSUInteger i = 0; i < _moves.length / sizeof(MRMove); i++) applyTransform(&moves[i], t);
        if (p < 1) return;
    }
    _done = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.finished) self.finished(); });
}

- (void)finish
{
    if (_registered) {
        obs_remove_tick_callback(tick, (__bridge void *)self);
        _registered = NO;
        obs_transition_set(_transition, _target);
        if (_movie) {
            obs_transition_set(_overlay, NULL);
            obs_set_output_source(0, NULL);
            obs_source_media_stop(_movie);
        }
    }
    self.finished = nil;
    obs_source_release(_movie);
    obs_source_release(_target);
    obs_scene_release(_a);
    obs_scene_release(_b);
    _movie = _target = NULL;
    _a = _b = NULL;
}
@end
