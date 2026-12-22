#import "EncoderWatch.h"
#import "BCLanguage.h"
@interface BCEncoderReading : NSObject {
@public
    uint32_t encoded, skipped;
    double since, debt, highSince, hold;
    NSInteger level;
    BOOL seen;
}
@end
@implementation BCEncoderReading
@end

@implementation BCEncoderWatch {
    NSMutableDictionary<NSValue *,BCEncoderReading *> *_channels;
    double _now, _dt, _fps;
    uint32_t _frames, _late, _step;
    NSInteger _pending;
    NSString *_group;
}
- (instancetype)init {
    if ((self=[super init])) _channels=[NSMutableDictionary dictionary];
    return self;
}
- (void)beginFrame:(uint32_t)frames late:(uint32_t)late fps:(double)fps time:(double)now {
    _dt=now-_now;
    if (_dt<=0 || _dt>2 || frames<_frames || late<_late || fps!=_fps)
        [_channels removeAllObjects];
    // Don't charge the encoder for frames the renderer itself missed.
    uint32_t delta=frames-_frames, missed=late-_late;
    _step=delta-MIN(delta,missed);
    _frames=frames; _late=late; _now=now; _fps=fps;
    _pending=0; _group=nil;
    for (BCEncoderReading *r in _channels.objectEnumerator) r->seen=NO;
}
- (void)sample:(NSValue *)key group:(NSString *)group encoded:(uint32_t)n skipped:(uint32_t)s {
    BCEncoderReading *r=_channels[key];
    if (!r || n<r->encoded || s<r->skipped) {
        r=[BCEncoderReading new]; _channels[key]=r; r->since=_now;
    } else {
        // Excess lag in seconds relative to this encoder's normal pipeline.
        // Ignore startup buffering. Slowly forgive a stable offset after a burst.
        if (_now-r->since>=0.75 && _fps>0) {
            double drift=((double)_step-(n-r->encoded))/_fps;
            r->debt=fmin(1.,fmax(0.,r->debt+drift-_dt*0.025));
            if (r->debt<0.10) r->highSince=0;
            else if (!r->highSince) r->highSince=_now;
        }
        if (s>r->skipped || r->debt>=0.45) {
            r->level=2; r->hold=_now+3;
        } else if (_now>=r->hold) {
            if (r->highSince && _now-r->highSince>=0.45) {
                r->level=1; r->hold=_now+2;
            } else r->level=0;
        }
    }
    r->seen=YES; r->encoded=n; r->skipped=s;
    if (r->level>_pending) { _pending=r->level; _group=group; }
}
- (void)observe:(obs_encoder_t *)encoder group:(NSString *)group {
    if (!encoder || !obs_encoder_active(encoder)) return;
    video_t *video=obs_encoder_video(encoder);
    if (!video) return;
    // Program and stream can share a canvas. Its skip counter is common.
    uint32_t skipped=video_output_get_skipped_frames(video);
    [self sample:[NSValue valueWithPointer:encoder] group:group
         encoded:obs_encoder_get_encoded_frames(encoder) skipped:skipped];
}
- (void)finish {
    for (NSValue *key in _channels.allKeys) if (!_channels[key]->seen) [_channels removeObjectForKey:key];
    _level=_pending;
    _message=_level ? [NSString stringWithFormat:(_level==2?BCTr(@"Codificación retrasada · %@"):BCTr(@"Codificación cerca del límite · %@")),_group] : nil;
    _advice=_level ? BCTr(@"Evita añadir salidas. Si el aviso persiste, revisa las grabaciones y emisiones simultáneas. Los ajustes no se han cambiado.") : nil;
}
#ifdef BC_STRESS_TEST
+ (BOOL)selfTest {
    BCEncoderWatch *w=[self new]; NSValue *key=[NSValue valueWithPointer:(__bridge void *)w];
    for (int i=0;i<=110;i++) {
        [w beginFrame:10*i late:0 fps:30 time:1+i/3.];
        [w sample:key group:@"MultiCorder" encoded:10*i-MIN(24,MAX(0,(i-4)*2)) skipped:i>=32];
        [w finish];
        if (i==9 || i==16) fprintf(stderr,"WATCH %ld %s %s\n",(long)w.level,w.message.UTF8String,w.advice.UTF8String);
        if ((i<=5 && w.level) || (i==9 && w.level!=1) || (i==16 && w.level!=2) ||
            (i==32 && w.level!=2) || (i==110 && w.level)) return NO;
    }
    for (int i=0;i<20;i++) {
        [w beginFrame:10*i late:3*i fps:30 time:30+i/3.];
        [w sample:key group:@"REC" encoded:7*i skipped:0]; [w finish];
        if (w.level) return NO;
    }
    [w beginFrame:200 late:60 fps:30 time:37];
    [w sample:key group:@"REC" encoded:140 skipped:1]; [w finish];
    if(w.level!=2)return NO;
    [w beginFrame:210 late:60 fps:30 time:37.33]; [w finish];
    return !w.level && !w.message && !w.advice;
}
#endif
@end
