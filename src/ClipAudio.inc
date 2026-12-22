#import <MediaToolbox/MediaToolbox.h>

// 48 kHz K weighting (ITU-R BS.1770). Gate overlapping 400 ms blocks;
// retain only one energy per 100 ms and one peak per 10 ms.
typedef struct { double a,b,c,d; } BCWeightState;
static inline double BCWeighted(BCWeightState *s,double x){
    double y=1.53512485958697*x+s->a;
    s->a=-2.69169618940638*x+1.69065929318241*y+s->b;
    s->b=1.19839281085285*x-.73248077421585*y;
    double z=y+s->c;
    s->c=-2*y+1.99004745483398*z+s->d;
    s->d=y-.99007225036621*z;
    return z;
}
static double BCIntegrated(NSData *blocks){
    const double *powers=blocks.bytes;
    double threshold=pow(10.,(-70+.691)/10.),mean=0;
    for(int pass=0;pass<2;pass++){
        double sum=0;NSUInteger n=0;
        for(NSUInteger i=0;i<blocks.length/sizeof(double);i++)
            if(powers[i]>threshold){sum+=powers[i];n++;}
        if(!n)return -INFINITY;
        mean=sum/n;threshold=MAX(threshold,mean*.1);
    }
    return -.691+10*log10(mean);
}
typedef struct { double rate;NSUInteger n;float gains[]; } BCEnvelope;
static void BCAudioInit(MTAudioProcessingTapRef tap,void *p,void **storage){*storage=p;}
static void BCAudioFree(MTAudioProcessingTapRef tap){free(MTAudioProcessingTapGetStorage(tap));}
static void BCAudioPrepare(MTAudioProcessingTapRef tap,CMItemCount frames,const AudioStreamBasicDescription *fmt){
    BCEnvelope *e=MTAudioProcessingTapGetStorage(tap);
    e->rate=(fmt->mFormatFlags & kAudioFormatFlagIsFloat) && fmt->mBitsPerChannel==32?fmt->mSampleRate:0;
}
static void BCAudioProcess(MTAudioProcessingTapRef tap,CMItemCount count,MTAudioProcessingTapFlags flags,AudioBufferList *buffers,CMItemCount *out,MTAudioProcessingTapFlags *result){
    CMTimeRange range=kCMTimeRangeInvalid;
    if(MTAudioProcessingTapGetSourceAudio(tap,count,buffers,result,&range,out)!=noErr){*out=0;return;}
    BCEnvelope *e=MTAudioProcessingTapGetStorage(tap);
    if(!e->rate || !CMTIME_IS_NUMERIC(range.start))return;
    double offset=CMTimeGetSeconds(range.start)*100;
    for(UInt32 k=0;k<buffers->mNumberBuffers;k++){
        AudioBuffer buf=buffers->mBuffers[k];
        float *samples=buf.mData;
        if(!samples || !buf.mNumberChannels)continue;
        size_t frames=MIN((size_t)*out,buf.mDataByteSize/sizeof(float)/buf.mNumberChannels);
        for(size_t i=0;i<frames;i++){
            double p=fmin(e->n-1,fmax(0,offset+i*100./e->rate));
            size_t j=(size_t)p;
            float g=e->gains[j]+(p-j)*(e->gains[MIN(j+1,e->n-1)]-e->gains[j]);
            for(UInt32 c=0;c<buf.mNumberChannels;c++,samples++)
                *samples=fmaxf(-.78f,fminf(.78f,*samples*g));
        }
    }
}
static NSData *BCMeasureEnvelope(AVComposition *mix,NSProgress *task,NSString **message){
    AVAssetTrack *track=[mix tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if(!track){*message=BCTr(@"La fuente elegida no tiene audio.");return nil;}
    *message=BCTr(@"No se pudo normalizar el audio. Revisa la pista o desactiva la normalización.");
    AVAssetReader *reader=[[AVAssetReader alloc]initWithAsset:mix error:NULL];
    CMAudioFormatDescriptionRef fmt=(__bridge CMAudioFormatDescriptionRef)track.formatDescriptions.firstObject;
    const AudioStreamBasicDescription *desc=fmt?CMAudioFormatDescriptionGetStreamBasicDescription(fmt):NULL;
    if(!desc || desc->mChannelsPerFrame>2)return nil;
    int channels=desc->mChannelsPerFrame==1?1:2;
    AVAssetReaderAudioMixOutput *output=[AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:@[track] audioSettings:@{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@48000,AVNumberOfChannelsKey:@(channels),AVLinearPCMBitDepthKey:@32,AVLinearPCMIsFloatKey:@YES,AVLinearPCMIsNonInterleaved:@NO,AVLinearPCMIsBigEndianKey:@NO}];
    if(![reader canAddOutput:output])return nil;
    output.alwaysCopiesSampleData=NO;
    [reader addOutput:output];if(![reader startReading])return nil;
    NSMutableData *peaks=[NSMutableData data],*blocks=[NSMutableData data],*scratch=[NSMutableData data];
    BCWeightState state[2]={0};
    double recent[4]={0},power=0;NSUInteger ticks=0,frames=0;float peak=0;
    while(!task.cancelled){@autoreleasepool{
        CMSampleBufferRef buffer=[output copyNextSampleBuffer];if(!buffer)break;
        CMBlockBufferRef data=CMSampleBufferGetDataBuffer(buffer);
        size_t length=data?CMBlockBufferGetDataLength(data):0;
        double pts=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer));
        if(!length || !isfinite(pts) || length>16777216){CFRelease(buffer);return nil;}
        scratch.length=length;
        OSStatus err=CMBlockBufferCopyDataBytes(data,0,length,scratch.mutableBytes);
        CFRelease(buffer);if(err)return nil;
        const float *samples=scratch.bytes;
        int64_t start=llround(pts*48000);
        if(start>(int64_t)frames+48000LL*60*60*24)return nil;
        size_t n=length/(channels*sizeof(float));
        while((int64_t)frames<start+(int64_t)n){
            int64_t row=(int64_t)frames-start;
            for(int c=0;c<channels;c++){
                float value=row<0?0:samples[row*channels+c];if(!isfinite(value))return nil;
                peak=fmaxf(peak,fabsf(value));double z=BCWeighted(&state[c],value);power+=z*z;
            }
            frames++;
            if(frames%480==0){[peaks appendBytes:&peak length:sizeof peak];peak=0;}
            if(frames%4800==0){
                if(task.cancelled)break;
                recent[ticks++%4]=power;power=0;
                if(ticks>=4){
                    double block=(recent[0]+recent[1]+recent[2]+recent[3])/19200.;
                    [blocks appendBytes:&block length:sizeof block];
                }
            }
        }
    }}
    if(task.cancelled){[reader cancelReading];return nil;}
    if(reader.status!=AVAssetReaderStatusCompleted || !frames)return nil;
    [peaks appendBytes:&peak length:sizeof peak];
    double level=BCIntegrated(blocks);
    double gain=isfinite(level) && level>=-55?MIN(18.,-16.-level):0.;
    float linear=pow(10.,gain/20.);
    NSUInteger n=peaks.length/sizeof(float);
    BCEnvelope *env=calloc(1,sizeof(BCEnvelope)+n*sizeof(float));if(!env)return nil;
    env->n=n;
    const float *p=peaks.bytes;
    BOOL limited=NO;
    for(NSUInteger i=0;i<n;i++){
        float top=fmaxf(p[i],p[i?i-1:0]);
        env->gains[i]=top*linear>.70f?.70f/top:linear;
        if(env->gains[i]<linear)limited=YES;
    }
    // Ramp down before peaks, recover gradually. Never raise the local ceiling.
    for(NSUInteger i=n-1;i>0;i--)env->gains[i-1]=fminf(env->gains[i-1],env->gains[i]*1.35f);
    for(NSUInteger i=1;i<n;i++)env->gains[i]=fminf(env->gains[i],env->gains[i-1]*1.06f);
    *message=isfinite(level) && level>=-55?[NSString stringWithFormat:BCTr(@"Entrada %.1f LUFS · Ajuste %.1f dB%@"),level,gain,limited?BCTr(@" · Picos limitados"):@""]:BCTr(@"Audio muy bajo o breve. Sin aumento de volumen.");
    // The envelope contains gains only. Share within one package, never across projects.
    return [NSData dataWithBytesNoCopy:env length:sizeof(BCEnvelope)+n*sizeof(float) freeWhenDone:YES];
}
static AVAudioMix *BCApplyEnvelope(AVComposition *mix,NSData *plan){
    AVAssetTrack *track=[mix tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if(!track || !plan.length)return nil;
    // Each AVFoundation tap owns a private processing state (sample rate, cursor).
    BCEnvelope *env=malloc(plan.length);if(!env)return nil;
    memcpy(env,plan.bytes,plan.length);
    MTAudioProcessingTapCallbacks callbacks={kMTAudioProcessingTapCallbacksVersion_0,env,BCAudioInit,BCAudioFree,BCAudioPrepare,NULL,BCAudioProcess};
    MTAudioProcessingTapRef tap=NULL;
    if(MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,kMTAudioProcessingTapCreationFlag_PostEffects,&tap)!=noErr){free(env);return nil;}
    AVMutableAudioMixInputParameters *params=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    params.audioTapProcessor=tap;CFRelease(tap);
    AVMutableAudioMix *audio=[AVMutableAudioMix audioMix];audio.inputParameters=@[params];
    return audio;
}
