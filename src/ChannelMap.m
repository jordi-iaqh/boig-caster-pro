#import "AudioMatrix.h"
#include <stdatomic.h>

typedef struct { atomic_uint mask; } ChannelMap;
static const char *mapName(void *unused) { return "Matriz de canales"; }
static void updateMap(void *data,obs_data_t *s) {
    atomic_store(&((ChannelMap *)data)->mask,(unsigned)obs_data_get_int(s,"routes") & 15);
}
static void *newMap(obs_data_t *s,obs_source_t *src) {
    ChannelMap *map=bzalloc(sizeof(*map));
    atomic_init(&map->mask,9);
    updateMap(map,s); return map;
}
static void defaultsMap(obs_data_t *s) { obs_data_set_default_int(s,"routes",9); }
static struct obs_audio_data *processMap(void *data,struct obs_audio_data *audio) {
    unsigned mask=atomic_load(&((ChannelMap *)data)->mask);
    float *l=(float *)audio->data[0],*r=(float *)audio->data[1];
    if (mask==9 || !l || !r) return audio;
    const float ll=(mask&1)?((mask&2)?.5f:1):0, rl=(mask&2)?((mask&1)?.5f:1):0;
    const float lr=(mask&4)?((mask&8)?.5f:1):0, rr=(mask&8)?((mask&4)?.5f:1):0;
    for(uint32_t n=0;n<audio->frames;n++) {
        float left=l[n],right=r[n];
        l[n]=left*ll+right*rl;
        r[n]=left*lr+right*rr;
    }
    return audio;
}
void BCRegisterChannelMatrix(void) {
    struct obs_source_info info={.id="boig_audio_matrix",.type=OBS_SOURCE_TYPE_FILTER,.output_flags=OBS_SOURCE_AUDIO,
        .get_name=mapName,.create=newMap,.destroy=bfree,.update=updateMap,.get_defaults=defaultsMap,.filter_audio=processMap};
    obs_register_source(&info);
}
static const char filterName[]="BC boig_audio_matrix";
NSUInteger BCChannelMask(obs_source_t *src) {
    obs_source_t *f=obs_source_get_filter_by_name(src,filterName);
    if (!f) return 9;
    obs_data_t *s=obs_source_get_settings(f);
    NSUInteger mask=obs_data_get_int(s,"routes") & 15;
    obs_data_release(s);obs_source_release(f);return mask;
}
BOOL BCSetChannelMask(obs_source_t *src,NSUInteger mask) {
    if (!src || mask>15) return NO;
    obs_source_t *f=obs_source_get_filter_by_name(src,filterName);
    if (mask==9) {
        if(f) obs_source_filter_remove(src,f);
        obs_source_release(f); return YES;
    }
    obs_data_t *s=obs_data_create();obs_data_set_int(s,"routes",mask);
    if (f) obs_source_update(f,s);
    else {
        f=obs_source_create_private("boig_audio_matrix",filterName,s);
        if(f) obs_source_filter_add(src,f);
    }
    BOOL ok=f!=NULL;
    obs_data_release(s);obs_source_release(f);return ok;
}
