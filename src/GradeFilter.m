#import "BCLanguage.h"
#import "Grade.h"
#include <graphics/vec3.h>
#include <ctype.h>

// Tiles of successive blue slices allow trilinear lookup on a 2-D Metal texture.
typedef struct { unsigned n, tiles; bool curve; struct vec3 lo, inv; NSMutableData *__strong pixels; } Cube;
static BOOL parseCube(NSString *path, Cube *out) {
    if(![path.pathExtension.lowercaseString isEqual:@"cube"]) return NO;
    FILE *f=fopen(path.fileSystemRepresentation,"rb"); if(!f) return NO;
    float low[3]={0},high[3]={1,1,1};
    char line[2048],junk; unsigned count=0,target=0,n=0,tiles=1;
    BOOL ok=YES,curve=NO; NSMutableData *data=nil;
    while(ok && fgets(line,sizeof(line),f)){
        if(!strchr(line,'\n') && !feof(f)){ok=NO;break;}
        char *p=line; while(isspace((unsigned char)*p))p++;
        char *hash=strchr(p,'#'); if(hash)*hash=0;
        if(!*p)continue;
        float rgb[3];
        if(sscanf(p,"%f %f %f %c",&rgb[0],&rgb[1],&rgb[2],&junk)==3){
            if(!target || count>=target){ok=NO;break;}
            unsigned at=count;
            if(!curve){unsigned z=count/(n*n), y=(count/n)%n,x=count%n;at=((z/tiles)*n+y)*(tiles*n)+(z%tiles)*n+x;}
            _Float16 *dest=(_Float16 *)data.mutableBytes+4*at;
            for(int j=0;j<3;j++){if(!isfinite(rgb[j]))ok=NO;dest[j]=rgb[j];}
            dest[3]=1;count++;continue;
        }
        if(count){ok=NO;break;}
        if(!strncmp(p,"TITLE",5) && isspace((unsigned char)p[5]))continue;
        // .cube headers may use tabs; Resolve exports can specify one shared input range.
        for(char *sep=p;*sep;sep++)if(*sep=='\t')*sep=' ';
        if(!strncmp(p,"LUT_1D_INPUT_RANGE ",19) || !strncmp(p,"LUT_3D_INPUT_RANGE ",19)){
            float lo,hi;ok=sscanf(p+19,"%f %f %c",&lo,&hi,&junk)==2;
            if(ok)for(int j=0;j<3;j++){low[j]=lo;high[j]=hi;}continue;
        }
        float *domain=!strncmp(p,"DOMAIN_MIN ",11)?low:!strncmp(p,"DOMAIN_MAX ",11)?high:NULL;
        if(domain){ok=sscanf(p+11,"%f %f %f %c",&domain[0],&domain[1],&domain[2],&junk)==3;continue;}
        if(n || (strncmp(p,"LUT_1D_SIZE ",12) && strncmp(p,"LUT_3D_SIZE ",12))){ok=NO;break;}
        curve=p[4]=='1';ok=sscanf(p+12,"%u %c",&n,&junk)==1 && n>=2 && n<=(curve?16384:128);
        if(!ok)break;tiles=curve?1:ceil(sqrt(n)); target=curve?n:n*n*n;
        data=[NSMutableData dataWithLength:(size_t)(curve?n:tiles*n*tiles*n)*4*sizeof(_Float16)];
    }
    ok=ok && !ferror(f) && count && count==target; fclose(f);
    for(int j=0;j<3;j++) if(!isfinite(low[j]) || !isfinite(high[j]) || high[j]<=low[j])ok=NO;
    if(ok){out->pixels=data;out->n=n;out->tiles=tiles;out->curve=curve;vec3_set(&out->lo,low[0],low[1],low[2]);vec3_set(&out->inv,1/(high[0]-low[0]),1/(high[1]-low[1]),1/(high[2]-low[2]));}
    return ok;
}
typedef struct {obs_source_t *src;gs_effect_t *effect;gs_texture_t *texture; bool cube,curve; unsigned n,tiles;
    struct vec3 lift,gamma,gain,lo,inv;float strength;char *path;} Grade;
static const char *gradeName(void *type){return type?"Boig LUT":"Boig Lift Gamma Gain";}
static void update(void *opaque,obs_data_t *s){
    Grade *g=opaque;
    if(g->cube){
        const char *path=obs_data_get_string(s,"image_path");
        if(!g->path || strcmp(g->path,path)){
            Cube c={0};BOOL parsed=parseCube(@(path),&c);
            const uint8_t *bytes=parsed?c.pixels.bytes:NULL;
            obs_enter_graphics();
            gs_texture_t *next=parsed?gs_texture_create(c.curve?c.n:c.tiles*c.n,c.curve?1:c.tiles*c.n,GS_RGBA16F,1,&bytes,0):NULL;
            gs_texture_destroy(g->texture);g->texture=next;
            g->n=c.n;g->tiles=c.tiles;g->curve=c.curve;g->lo=c.lo;g->inv=c.inv;
            bfree(g->path);g->path=bstrdup(path);obs_leave_graphics();
        }
        obs_enter_graphics();g->strength=obs_data_get_double(s,"amount");obs_leave_graphics();
        return;
    }
    obs_enter_graphics();
    for(int i=0;i<3;i++){
        NSString *band=@[@"lift",@"gamma",@"gain"][i];
        double x=obs_data_get_double(s,[band stringByAppendingString:@"X"].UTF8String),y=obs_data_get_double(s,[band stringByAppendingString:@"Y"].UTF8String);
        double l=obs_data_get_double(s,[band stringByAppendingString:@"L"].UTF8String);
        struct vec3 *v=i==0?&g->lift:i==1?&g->gamma:&g->gain;
        for(int ch=0;ch<3;ch++){
            double angle=ch*2*M_PI/3,value=fmin(2,fmax(-2,l+x*cos(angle)+y*sin(angle)));
            v->ptr[ch]=i==0?value*.35:exp2((i==1?-1:1)*value);
        }
    }
    obs_leave_graphics();
}
static void gradeStatus(void *opaque,calldata_t *args){
    Grade *g=opaque;obs_enter_graphics();calldata_set_bool(args,"ready",g->effect && (!g->cube || g->texture));obs_leave_graphics();
}
static void *createGrade(obs_data_t *s,obs_source_t *source){
    Grade *g=bzalloc(sizeof(*g));g->src=source;g->cube=!strcmp(obs_source_get_id(source),"boig_cube");
    NSString *path=[NSBundle.mainBundle pathForResource:@"grade" ofType:@"effect"];
    obs_enter_graphics();g->effect=gs_effect_create_from_file(path.fileSystemRepresentation,NULL);obs_leave_graphics();
    if(!g->effect){bfree(g);return NULL;}update(g,s);proc_handler_add(obs_source_get_proc_handler(source),"void status(out bool ready)",gradeStatus,g);return g;
}
static void destroyGrade(void *opaque){Grade *g=opaque;obs_enter_graphics();gs_texture_destroy(g->texture);gs_effect_destroy(g->effect);obs_leave_graphics();bfree(g->path);bfree(g);}
static void render(void *opaque,gs_effect_t *unused){
    Grade *g=opaque;
    if(!g->effect || (g->cube && !g->texture)){obs_source_skip_video_filter(g->src);return;}
    if(!obs_source_process_filter_begin(g->src,GS_RGBA,OBS_NO_DIRECT_RENDERING))return;
    gs_effect_t *effect=g->effect; const char *tech="Draw";
    if(g->cube){
        tech=g->curve?"Cube1D":"Cube3D";
        gs_effect_set_texture(gs_effect_get_param_by_name(effect,"lookup"),g->texture);
        gs_effect_set_vec3(gs_effect_get_param_by_name(effect,"domainMin"),&g->lo);
        gs_effect_set_vec3(gs_effect_get_param_by_name(effect,"domainInv"),&g->inv);
        gs_effect_set_float(gs_effect_get_param_by_name(effect,"dimension"),g->n);
        gs_effect_set_float(gs_effect_get_param_by_name(effect,"tiles"),g->tiles);
        gs_effect_set_float(gs_effect_get_param_by_name(effect,"strength"),g->strength);
    }else{
        gs_effect_set_vec3(gs_effect_get_param_by_name(effect,"lift"),&g->lift);
        gs_effect_set_vec3(gs_effect_get_param_by_name(effect,"gammaValue"),&g->gamma);
        gs_effect_set_vec3(gs_effect_get_param_by_name(effect,"gain"),&g->gain);
    }
    obs_source_process_filter_tech_end(g->src,effect,0,0,tech);
}
static void defaults(obs_data_t *s){obs_data_set_default_double(s,"amount",1);}
void BCRegisterGrade(void){
    struct obs_source_info t={.id="boig_wheels",.type=OBS_SOURCE_TYPE_FILTER,.output_flags=OBS_SOURCE_VIDEO,.get_name=gradeName,.create=createGrade,.destroy=destroyGrade,.update=update,.video_render=render,.get_defaults=defaults};
    obs_register_source(&t);t.id="boig_cube";t.type_data=(void *)1;obs_register_source(&t);
}
static void collectCube(obs_source_t *parent, obs_source_t *filter, void *context) {
    if (!strcmp(obs_source_get_id(filter),"boig_cube"))
        [(__bridge NSMutableArray *)context addObject:@(obs_source_get_name(filter))];
}
NSArray<NSString *> *BCCubeNames(MRInput *input) {
    NSMutableArray *names=[NSMutableArray array];
    obs_source_enum_filters(input.source,collectCube,(__bridge void *)names);
    return names;
}
static BOOL setNamedCube(MRInput *input,NSString *path,NSString *name,NSString **error){
    Cube c={0};
    if(!parseCube(path,&c)){if(error)*error=@"LUT no válida. Comprueba el tamaño, el dominio y el número de filas del archivo .cube.";return NO;}
    c.pixels=nil;
    obs_data_t *s=obs_data_create();obs_data_set_string(s,"image_path",path.fileSystemRepresentation);
    obs_source_t *previous=obs_source_get_filter_by_name(input.source,name.UTF8String);
    int index=previous?obs_source_filter_get_index(input.source,previous):-1;
    if(previous){
        obs_data_t *saved=obs_source_get_settings(previous);
        obs_data_set_double(s,"amount",obs_data_get_double(saved,"amount"));
        obs_data_release(saved);
    }
    obs_source_t *next=obs_source_create_private("boig_cube",name.UTF8String,s);
    obs_data_release(s);
    calldata_t state={0};
    BOOL ok=next && proc_handler_call(obs_source_get_proc_handler(next),"status",&state) && calldata_bool(&state,"ready");
    calldata_free(&state);
    if(ok){
        obs_enter_graphics();
        if(previous)obs_source_filter_remove(input.source,previous);
        obs_source_filter_add(input.source,next);
        if(index>=0)obs_source_filter_set_index(input.source,next,(size_t)index);
        obs_leave_graphics();
    }else if(error)*error=@"El motor de vídeo no pudo activar la LUT.";
    obs_source_release(next);obs_source_release(previous);return ok;
}

BOOL BCSetCube(MRInput *input, NSString *path, NSString **error) {
    return setNamedCube(input,path,@"BC boig_cube",error);
}
NSString *BCAppendCube(MRInput *input, NSString *path, NSString **error) {
    NSString *name=BCCubeNames(input).count ? [@"BC LUT " stringByAppendingString:NSUUID.UUID.UUIDString] : @"BC boig_cube";
    return setNamedCube(input,path,name,error) ? name : nil;
}

static NSArray<NSString *> *houseLUTs(void){ return @[@"Sombra",@"Retoque"]; // File and filter identifiers. Localize in GradePanel only.
 }
NSString *BCHouseLUTName(NSString *filterName){
    for(NSString *n in houseLUTs()) if([filterName isEqual:[@"BC LUT " stringByAppendingString:n]]) return n;
    return nil;
}
void BCEnsureHouseLUTs(MRInput *input){
    switch(input.kind){
        case MRInputKindCamera: case MRInputKindVideoFile: case MRInputKindImage: case MRInputKindScreen:
        case MRInputKindBrowser: case MRInputKindSRT: break;
        default: return;
    }
    if(!input.source) return;
    for(NSString *n in houseLUTs()){
        NSString *path=[NSBundle.mainBundle pathForResource:n ofType:@"cube" inDirectory:@"LUTs"];
        if(!path) continue;
        NSString *name=[@"BC LUT " stringByAppendingString:n];
        obs_source_t *f=obs_source_get_filter_by_name(input.source,name.UTF8String);
        if(f){
            // La app puede haberse movido: apunta siempre a la copia del paquete, sin tocar si está activa.
            obs_data_t *s=obs_source_get_settings(f);
            if(strcmp(obs_data_get_string(s,"image_path"),path.fileSystemRepresentation)){
                obs_data_t *u=obs_data_create();obs_data_set_string(u,"image_path",path.fileSystemRepresentation);obs_source_update(f,u);obs_data_release(u);
            }
            obs_data_release(s);obs_source_release(f);continue;
        }
        obs_data_t *s=obs_data_create();obs_data_set_string(s,"image_path",path.fileSystemRepresentation);
        f=obs_source_create_private("boig_cube",name.UTF8String,s);obs_data_release(s);
        if(!f) continue;
        obs_source_set_enabled(f,false);
        obs_source_filter_add(input.source,f);
        obs_source_release(f);
    }
}
