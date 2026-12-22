#import "BCLanguage.h"
// Motor DSP del procesador de audio: EQ 16 bandas (biquads RBJ), compresor multibanda con cruces
// Linkwitz-Riley de 4.º orden, autoganancia por RMS con puerta y limitador de picos.
#import "AudioFX.h"
#import <pthread.h>

#define MAXCH 8
typedef struct { double b0,b1,b2,a1,a2; } Coef;
typedef struct { double z1,z2; } State;

static inline double run(const Coef *c, State *s, double x){
    double y=c->b0*x+s->z1; s->z1=c->b1*x-c->a1*y+s->z2; s->z2=c->b2*x-c->a2*y; return y;
}

static Coef design(BCEQType type, double f, double gainDb, double q, double fs){
    Coef c={1,0,0,0,0};
    f=fmin(fmax(f,10),fs*0.45); q=fmax(q,0.1);
    double A=pow(10,gainDb/40), w=2*M_PI*f/fs, cw=cos(w), sw=sin(w), al=sw/(2*q), a0=1;
    double b0=1,b1=0,b2=0,a1=0,a2=0;
    switch(type){
        case BCEQPeak: b0=1+al*A; b1=-2*cw; b2=1-al*A; a0=1+al/A; a1=-2*cw; a2=1-al/A; break;
        case BCEQLowShelf: { double sa=2*sqrt(A)*al;
            b0=A*((A+1)-(A-1)*cw+sa); b1=2*A*((A-1)-(A+1)*cw); b2=A*((A+1)-(A-1)*cw-sa);
            a0=(A+1)+(A-1)*cw+sa; a1=-2*((A-1)+(A+1)*cw); a2=(A+1)+(A-1)*cw-sa; break; }
        case BCEQHighShelf: { double sa=2*sqrt(A)*al;
            b0=A*((A+1)+(A-1)*cw+sa); b1=-2*A*((A-1)+(A+1)*cw); b2=A*((A+1)+(A-1)*cw-sa);
            a0=(A+1)-(A-1)*cw+sa; a1=2*((A-1)-(A+1)*cw); a2=(A+1)-(A-1)*cw-sa; break; }
        case BCEQHighPass: b0=(1+cw)/2; b1=-(1+cw); b2=(1+cw)/2; a0=1+al; a1=-2*cw; a2=1-al; break;
        case BCEQLowPass: b0=(1-cw)/2; b1=1-cw; b2=(1-cw)/2; a0=1+al; a1=-2*cw; a2=1-al; break;
        case BCEQNotch: b0=1; b1=-2*cw; b2=1; a0=1+al; a1=-2*cw; a2=1-al; break;
    }
    c.b0=b0/a0; c.b1=b1/a0; c.b2=b2/a0; c.a1=a1/a0; c.a2=a2/a0; return c;
}
static double magnitudeDb(Coef c, double f, double fs){
    double w=2*M_PI*f/fs, cr=cos(w), ci=-sin(w), c2r=cos(2*w), c2i=-sin(2*w);
    double nr=c.b0+c.b1*cr+c.b2*c2r, ni=c.b1*ci+c.b2*c2i, dr=1+c.a1*cr+c.a2*c2r, di=c.a1*ci+c.a2*c2i;
    return 10*log10((nr*nr+ni*ni)/fmax(dr*dr+di*di,1e-30));
}
static double defaultFreq(int b){ return 25*pow(16000.0/25,b/15.0); }
static NSString *key(int b,const char *k){ return [NSString stringWithFormat:@"b%d_%s",b,k]; }
static NSString *ckey(int b,const char *k){ return [NSString stringWithFormat:@"c%d_%s",b,k]; }

NSArray<NSString *> *BCEQTypeNames(void){ return @[BCTr(@"Campana"),BCTr(@"Estante graves"),BCTr(@"Estante agudos"),BCTr(@"Paso alto"),BCTr(@"Paso bajo"),@"Notch"]; }
static BOOL bandActive(obs_data_t *s,int b,BCEQType *type){
    if(!obs_data_get_bool(s,key(b,"on").UTF8String)) return NO;
    *type=(BCEQType)obs_data_get_int(s,key(b,"type").UTF8String);
    return !((*type==BCEQPeak||*type==BCEQLowShelf||*type==BCEQHighShelf) && fabs(obs_data_get_double(s,key(b,"g").UTF8String))<0.01);
}
double BCEQResponse(obs_data_t *s, double hz){
    if(!obs_data_get_bool(s,"eq_on")) return 0;
    double db=0;
    for(int b=0;b<BC_EQ_BANDS;b++){ BCEQType t; if(!bandActive(s,b,&t)) continue;
        db+=magnitudeDb(design(t,obs_data_get_double(s,key(b,"f").UTF8String),obs_data_get_double(s,key(b,"g").UTF8String),obs_data_get_double(s,key(b,"q").UTF8String),48000),hz,48000); }
    return db;
}

typedef struct {
    obs_source_t *src; pthread_mutex_t lock; double fs;
    // EQ
    BOOL eqOn; int nb; Coef eq[BC_EQ_BANDS]; State eqs[BC_EQ_BANDS][MAXCH];
    // Multibanda
    BOOL mbcOn; Coef lp1,hp1,lp2,hp2; State xs[8][MAXCH]; // lp1 a,b · hp1 a,b · lp2 a,b · hp2 a,b
    State aps[4][MAXCH]; // allpass de la banda grave en el cruce 2 (lp2 a,b + hp2 a,b)
    double thr[3],ratio[3],att[3],rel[3],makeup[3],env[3];
    // Autoganancia
    BOOL agcOn; double target,maxGain,speed,gate,rms,agc;
    // Salida
    BOOL limOn; double outGain,limEnv;
    BCAudioFXStats stats;
    float *scratch; size_t scratchFrames;
} FX;

static const char *fxName(void *u){ return "Boig procesador de audio"; }
static void fxDefaults(obs_data_t *s){
    obs_data_set_default_bool(s,"eq_on",true);
    for(int b=0;b<BC_EQ_BANDS;b++){
        obs_data_set_default_bool(s,key(b,"on").UTF8String,true);
        obs_data_set_default_int(s,key(b,"type").UTF8String,BCEQPeak);
        obs_data_set_default_double(s,key(b,"f").UTF8String,round(defaultFreq(b)));
        obs_data_set_default_double(s,key(b,"g").UTF8String,0);
        obs_data_set_default_double(s,key(b,"q").UTF8String,1.4);
    }
    obs_data_set_default_bool(s,"mbc_on",false);
    obs_data_set_default_double(s,"x1",180); obs_data_set_default_double(s,"x2",3000);
    double thr[]={-24,-22,-26}, ratio[]={3,2.5,3};
    for(int b=0;b<3;b++){
        obs_data_set_default_double(s,ckey(b,"thr").UTF8String,thr[b]);
        obs_data_set_default_double(s,ckey(b,"ratio").UTF8String,ratio[b]);
        obs_data_set_default_double(s,ckey(b,"att").UTF8String,b==0?20:b==1?10:5);
        obs_data_set_default_double(s,ckey(b,"rel").UTF8String,b==0?200:b==1?150:100);
        obs_data_set_default_double(s,ckey(b,"gain").UTF8String,0);
    }
    obs_data_set_default_bool(s,"agc_on",false);
    obs_data_set_default_double(s,"agc_target",-18); obs_data_set_default_double(s,"agc_max",12);
    obs_data_set_default_double(s,"agc_speed",3); obs_data_set_default_double(s,"agc_gate",-50);
    obs_data_set_default_bool(s,"lim_on",true); obs_data_set_default_double(s,"out_gain",0);
}
static void fxUpdate(void *data, obs_data_t *s){
    FX *fx=data; pthread_mutex_lock(&fx->lock);
    double fs=fx->fs;
    fx->eqOn=obs_data_get_bool(s,"eq_on"); fx->nb=0;
    for(int b=0;b<BC_EQ_BANDS;b++){ BCEQType t; if(!bandActive(s,b,&t)) continue;
        Coef c=design(t,obs_data_get_double(s,key(b,"f").UTF8String),obs_data_get_double(s,key(b,"g").UTF8String),obs_data_get_double(s,key(b,"q").UTF8String),fs);
        fx->eq[fx->nb++]=c;
    }
    fx->mbcOn=obs_data_get_bool(s,"mbc_on");
    double x1=fmax(40,obs_data_get_double(s,"x1")), x2=fmax(x1*1.5,obs_data_get_double(s,"x2"));
    fx->lp1=design(BCEQLowPass,x1,0,M_SQRT1_2,fs); fx->hp1=design(BCEQHighPass,x1,0,M_SQRT1_2,fs);
    fx->lp2=design(BCEQLowPass,x2,0,M_SQRT1_2,fs); fx->hp2=design(BCEQHighPass,x2,0,M_SQRT1_2,fs);
    for(int b=0;b<3;b++){
        fx->thr[b]=obs_data_get_double(s,ckey(b,"thr").UTF8String);
        fx->ratio[b]=fmax(1,obs_data_get_double(s,ckey(b,"ratio").UTF8String));
        fx->att[b]=exp(-1.0/(fmax(0.1,obs_data_get_double(s,ckey(b,"att").UTF8String))*0.001*fs));
        fx->rel[b]=exp(-1.0/(fmax(1,obs_data_get_double(s,ckey(b,"rel").UTF8String))*0.001*fs));
        fx->makeup[b]=pow(10,obs_data_get_double(s,ckey(b,"gain").UTF8String)/20);
    }
    BOOL agc=obs_data_get_bool(s,"agc_on"); if(agc && !fx->agcOn) fx->agc=1;
    fx->agcOn=agc;
    fx->target=obs_data_get_double(s,"agc_target"); fx->maxGain=obs_data_get_double(s,"agc_max");
    fx->speed=fmax(0.2,obs_data_get_double(s,"agc_speed")); fx->gate=obs_data_get_double(s,"agc_gate");
    fx->limOn=obs_data_get_bool(s,"lim_on"); fx->outGain=pow(10,obs_data_get_double(s,"out_gain")/20);
    pthread_mutex_unlock(&fx->lock);
}
static void fxStats(void *data, calldata_t *cd){
    FX *fx=data; pthread_mutex_lock(&fx->lock); BCAudioFXStats st=fx->stats; pthread_mutex_unlock(&fx->lock);
    calldata_set_data(cd,"stats",&st,sizeof st);
}
static void *fxCreate(obs_data_t *s, obs_source_t *src){
    FX *fx=bzalloc(sizeof(FX)); fx->src=src; pthread_mutex_init(&fx->lock,NULL);
    fx->fs=audio_output_get_sample_rate(obs_get_audio()) ?: 48000; fx->agc=1;
    fxUpdate(fx,s);
    proc_handler_add(obs_source_get_proc_handler(src),"void stats()",fxStats,fx);
    return fx;
}
static void fxDestroy(void *data){ FX *fx=data; pthread_mutex_destroy(&fx->lock); bfree(fx->scratch); bfree(fx); }

static inline double toDb(double v){ return v>1e-9?20*log10(v):-180; }

static struct obs_audio_data *fxProcess(void *data, struct obs_audio_data *a){
    FX *fx=data; size_t n=a->frames; int ch=(int)audio_output_get_channels(obs_get_audio()); if(ch>MAXCH) ch=MAXCH;
    float **p=(float**)a->data; for(int c=0;c<ch;c++) if(!p[c]){ ch=c; break; }
    if(!ch || !n) return a;
    pthread_mutex_lock(&fx->lock);
    double peakIn=0, peakOut=0, grMax[3]={0,0,0};
    double fs=fx->fs, agcCoef=exp(-1.0/(fx->speed*fs)), rmsCoef=exp(-1.0/(0.3*fs)), limRel=exp(-1.0/(0.08*fs));
    for(size_t i=0;i<n;i++){
        double x[MAXCH];
        for(int c=0;c<ch;c++){ x[c]=p[c][i]; peakIn=fmax(peakIn,fabs(x[c])); }
        if(fx->eqOn) for(int b=0;b<fx->nb;b++) for(int c=0;c<ch;c++) x[c]=run(&fx->eq[b],&fx->eqs[b][c],x[c]);
        if(fx->mbcOn){
            double band[3][MAXCH], lvl[3]={0,0,0};
            for(int c=0;c<ch;c++){
                double lo=run(&fx->lp1,&fx->xs[1][c],run(&fx->lp1,&fx->xs[0][c],x[c]));
                double rest=run(&fx->hp1,&fx->xs[3][c],run(&fx->hp1,&fx->xs[2][c],x[c]));
                double mid=run(&fx->lp2,&fx->xs[5][c],run(&fx->lp2,&fx->xs[4][c],rest));
                double hi=run(&fx->hp2,&fx->xs[7][c],run(&fx->hp2,&fx->xs[6][c],rest));
                // La banda grave pasa por el mismo desfase que el cruce 2 para que la suma sea plana.
                lo=run(&fx->lp2,&fx->aps[1][c],run(&fx->lp2,&fx->aps[0][c],lo))+run(&fx->hp2,&fx->aps[3][c],run(&fx->hp2,&fx->aps[2][c],lo));
                band[0][c]=lo; band[1][c]=mid; band[2][c]=hi;
                for(int b=0;b<3;b++) lvl[b]=fmax(lvl[b],fabs(band[b][c]));
            }
            for(int c=0;c<ch;c++) x[c]=0;
            for(int b=0;b<3;b++){
                double d=toDb(lvl[b]), over=d-fx->thr[b], knee=6, grDb=0;
                if(over>knee/2) grDb=over*(1-1/fx->ratio[b]);
                else if(over>-knee/2){ double t=over+knee/2; grDb=(1-1/fx->ratio[b])*t*t/(2*knee); }
                double coef=grDb>fx->env[b]?fx->att[b]:fx->rel[b];
                fx->env[b]=grDb+coef*(fx->env[b]-grDb);
                grMax[b]=fmax(grMax[b],fx->env[b]);
                double g=pow(10,-fx->env[b]/20)*fx->makeup[b];
                for(int c=0;c<ch;c++) x[c]+=band[b][c]*g;
            }
        }
        if(fx->agcOn){
            double sq=0; for(int c=0;c<ch;c++) sq+=x[c]*x[c]; sq/=ch;
            fx->rms=sq+rmsCoef*(fx->rms-sq);
            double level=toDb(sqrt(fx->rms));
            if(level>fx->gate){
                double want=fmin(fx->maxGain,fmax(-fx->maxGain,fx->target-level));
                double cur=toDb(fx->agc), next=want+agcCoef*(cur-want);
                fx->agc=pow(10,next/20);
            }
            for(int c=0;c<ch;c++) x[c]*=fx->agc;
        }
        double peak=0;
        for(int c=0;c<ch;c++){ x[c]*=fx->outGain; peak=fmax(peak,fabs(x[c])); }
        if(fx->limOn){
            const double ceiling=0.891; // −1 dBFS
            double need=peak>ceiling?peak/ceiling:1;
            fx->limEnv=need>fx->limEnv?need:1+limRel*(fx->limEnv-1);
            if(fx->limEnv<1) fx->limEnv=1;
            for(int c=0;c<ch;c++){ x[c]/=fx->limEnv; if(x[c]>ceiling) x[c]=ceiling; else if(x[c]<-ceiling) x[c]=-ceiling; }
        }
        for(int c=0;c<ch;c++){ p[c][i]=(float)x[c]; peakOut=fmax(peakOut,fabs(x[c])); }
    }
    for(int b=0;b<3;b++) fx->stats.gr[b]=fx->mbcOn?(float)grMax[b]:0;
    fx->stats.agcGain=fx->agcOn?(float)toDb(fx->agc):0;
    fx->stats.inDb=(float)toDb(peakIn); fx->stats.outDb=(float)toDb(peakOut);
    fx->stats.limiter=fx->limOn?(float)toDb(fx->limEnv):0;
    pthread_mutex_unlock(&fx->lock);
    return a;
}

void BCRegisterAudioFX(void){
    struct obs_source_info info={.id="boig_audio_fx",.type=OBS_SOURCE_TYPE_FILTER,.output_flags=OBS_SOURCE_AUDIO,
        .get_name=fxName,.create=fxCreate,.destroy=fxDestroy,.update=fxUpdate,.get_defaults=fxDefaults,.filter_audio=fxProcess};
    obs_register_source(&info);
}
obs_source_t *BCAudioFXFor(MRInput *input, BOOL create){
    obs_source_t *target=input.audioSource; if(!target) return NULL;
    obs_source_t *f=obs_source_get_filter_by_name(target,"BC Procesador de audio");
    if(f || !create) return f;
    f=obs_source_create_private("boig_audio_fx","BC Procesador de audio",NULL);
    if(f) obs_source_filter_add(target,f);
    return f;
}
BOOL BCAudioFXReadStats(obs_source_t *filter, BCAudioFXStats *out){
    if(!filter) return NO;
    calldata_t cd={0}; BOOL ok=NO;
    if(proc_handler_call(obs_source_get_proc_handler(filter),"stats",&cd)){
        if(calldata_get_data(&cd,"stats",out,sizeof *out)) ok=YES;
    }
    calldata_free(&cd); return ok;
}

#pragma mark Autoprueba
static double sineGainDb(FX *fx, double hz, double amp, double seconds){
    const size_t N=480; float L[N],R[N]; double phase=0, inSq=0, outSq=0; size_t total=(size_t)(seconds*fx->fs/N), count=0;
    for(size_t blk=0;blk<total;blk++){
        for(size_t i=0;i<N;i++){ L[i]=R[i]=(float)(amp*sin(phase)); phase+=2*M_PI*hz/fx->fs; }
        double in=0; for(size_t i=0;i<N;i++) in+=L[i]*L[i];
        struct obs_audio_data a={0}; a.data[0]=(uint8_t*)L; a.data[1]=(uint8_t*)R; a.frames=(uint32_t)N;
        fxProcess(fx,&a);
        if(blk>=total*3/4){ inSq+=in; for(size_t i=0;i<N;i++) outSq+=L[i]*L[i]; count++; }
    }
    return 10*log10(outSq/inSq);
}
static FX *testFX(NSDictionary *values, obs_source_t **holder){
    obs_data_t *s=obs_data_create();
    for(NSString *k in values){ id v=values[k]; if(!strcmp([v objCType],"c")) obs_data_set_bool(s,k.UTF8String,[v boolValue]); else if(!strcmp([v objCType],"q")) obs_data_set_int(s,k.UTF8String,[v longLongValue]); else obs_data_set_double(s,k.UTF8String,[v doubleValue]); }
    *holder=obs_source_create_private("boig_audio_fx","prueba",s); obs_data_release(s);
    return *holder?obs_obj_get_data(*holder):NULL;
}
BOOL BCAudioFXSelfTest(void){
    BOOL ok=YES; obs_source_t *h=NULL; FX *fx;
    fx=testFX(@{},&h); if(!fx){ fprintf(stderr,"AUDIOFX FAIL crear\n"); return NO; }
    double flat=sineGainDb(fx,1000,0.5,0.5); obs_source_release(h);
    fprintf(stderr,"AUDIOFX plano 1 kHz %.2f dB\n",flat); ok&=fabs(flat)<0.1;
    fx=testFX(@{@"b9_g":@6.0,@"b9_f":@1000.0,@"b9_q":@1.0},&h);
    double peak=sineGainDb(fx,1000,0.1,0.5), off=sineGainDb(fx,8000,0.1,0.5); obs_source_release(h);
    fprintf(stderr,"AUDIOFX campana +6 dB a 1 kHz: %.2f dB · a 8 kHz %.2f dB\n",peak,off); ok&=fabs(peak-6)<0.3 && fabs(off)<0.5;
    NSMutableDictionary *m=[@{@"mbc_on":@YES} mutableCopy]; for(int b=0;b<3;b++){ m[ckey(b,"thr")]=@0.0; m[ckey(b,"ratio")]=@1.0; }
    for(NSNumber *hz in @[@60,@180,@1000,@3000,@9000]){
        fx=testFX(m,&h); double g=sineGainDb(fx,hz.doubleValue,0.2,0.5); obs_source_release(h);
        fprintf(stderr,"AUDIOFX multibanda neutra %5.0f Hz: %.2f dB\n",hz.doubleValue,g); ok&=fabs(g)<0.3;
    }
    m=[@{@"mbc_on":@YES} mutableCopy]; for(int b=0;b<3;b++){ m[ckey(b,"thr")]=@-30.0; m[ckey(b,"ratio")]=@4.0; }
    fx=testFX(m,&h); double comp=sineGainDb(fx,1000,0.5,1.0); obs_source_release(h);
    fprintf(stderr,"AUDIOFX compresión 4:1 umbral −30 con −6 dBFS: %.2f dB (esperado ≈ −18)\n",comp); ok&=comp<-14 && comp>-21;
    fx=testFX(@{@"agc_on":@YES,@"agc_target":@-18.0,@"agc_max":@12.0,@"agc_speed":@1.0},&h);
    double agc=sineGainDb(fx,1000,0.0177,8); obs_source_release(h); // −35 dBFS pico ≈ −38 RMS
    fprintf(stderr,"AUDIOFX autoganancia señal baja: %+.2f dB (tope +12)\n",agc); ok&=agc>10 && agc<12.5;
    fx=testFX(@{@"out_gain":@12.0},&h); double lim=sineGainDb(fx,1000,0.8,0.5); obs_source_release(h);
    fprintf(stderr,"AUDIOFX limitador con +12 dB sobre −2 dBFS: salida %.2f dB respecto a la entrada (≤ +1)\n",lim); ok&=lim<1.2;
    fprintf(stderr,ok?"AUDIOFX OK\n":"AUDIOFX FAIL\n"); return ok;
}
