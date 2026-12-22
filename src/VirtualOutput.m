#import "BCLanguage.h"
#import "VirtualOutput.h"
#import <CoreMediaIO/CMIOHardware.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreVideo/CoreVideo.h>
#import <obs.h>
#include <stdatomic.h>
#import "Engine.h"
#include <pthread.h>
#include <sys/socket.h>
#include <poll.h>
#include <fcntl.h>
#include <unistd.h>

static NSData *cameraProperty(CMIOObjectID object, CMIOObjectPropertySelector key) {
    CMIOObjectPropertyAddress addr={key,kCMIOObjectPropertyScopeGlobal,kCMIOObjectPropertyElementMain};
    UInt32 size=0,used=0;
    if(CMIOObjectGetPropertyDataSize(object,&addr,0,NULL,&size) || !size)return nil;
    NSMutableData *data=[NSMutableData dataWithLength:size];
    if(CMIOObjectGetPropertyData(object,&addr,0,NULL,size,&used,data.mutableBytes) || used!=size)return nil;
    return data;
}
static NSArray *ids(NSData *data) {
    NSMutableArray *result=[NSMutableArray new];
    const UInt32 *values=data.bytes;
    for(NSUInteger i=0;i<data.length/sizeof(*values);i++)[result addObject:@(values[i])];
    return result;
}
static NSString *audioString(AudioDeviceID dev,AudioObjectPropertySelector key) {
    AudioObjectPropertyAddress addr={key,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    CFStringRef result=NULL;UInt32 size=sizeof(result);
    if(AudioObjectGetPropertyData(dev,&addr,0,NULL,&size,&result))return nil;
    return CFBridgingRelease(result);
}

// A raw libobs output binds to the Programme canvas independently of REC and ISO.
static void videoFrame(void *opaque,struct video_data *frame);
typedef struct {
    obs_output_t *output;
    pthread_mutex_t lock;
    void *owner;
} CameraFeed;
static const char *feedName(void *unused){return "Cámara virtual · Programa";}
static void *createFeed(obs_data_t *settings,obs_output_t *output){
    CameraFeed *f=calloc(1,sizeof(*f));if(!f)return NULL;
    f->output=output;pthread_mutex_init(&f->lock,NULL);return f;
}
static void destroyFeed(void *ptr){CameraFeed *f=ptr;pthread_mutex_destroy(&f->lock);free(f);}
static bool startFeed(void *ptr){return obs_output_begin_data_capture(((CameraFeed *)ptr)->output,0);}
static void stopFeed(void *ptr,uint64_t timestamp){obs_output_end_data_capture(((CameraFeed *)ptr)->output);}
static void renderFeed(void *ptr,struct video_data *frame){
    CameraFeed *f=ptr;pthread_mutex_lock(&f->lock);
    if(f->owner)videoFrame(f->owner,frame);
    pthread_mutex_unlock(&f->lock);
}
void BCRegisterVirtualOutput(void){
    struct obs_output_info info={.id="boig_program_camera",.flags=OBS_OUTPUT_VIDEO,.get_name=feedName,
       .create=createFeed,.destroy=destroyFeed,.start=startFeed,.stop=stopFeed,.raw_video=renderFeed};
    obs_register_output(&info);
}

enum { RingFrames=32768, QueueFrames=512 };
@implementation BCVirtualOutput {
    obs_output_t *_feed;
    CMIODeviceID _camera;
    CMIOStreamID _sink;
    uint64_t _cameraFrames, _cameraEnqueued, _queueFull;
    CMSimpleQueueRef _queue;
    CVPixelBufferPoolRef _pool;
    CMVideoFormatDescriptionRef _format;
    struct obs_video_info _video;
    AudioQueueRef _audio;
    NSTask *_publisher;
    dispatch_source_t _handshake;
    int _peer;
    BOOL _micConnected;
    float _ring[RingFrames*2];
    _Atomic(uint64_t) _readFrame,_writeFrame;
}
+ (NSArray *)cameras {
    NSMutableArray *items=[NSMutableArray new];
    for(NSNumber *dev in ids(cameraProperty(kCMIOObjectSystemObject,kCMIOHardwarePropertyDevices))) {
        CMIODeviceID device=dev.unsignedIntValue;
        NSArray *streams=ids(cameraProperty(device,kCMIODevicePropertyStreams));
        if(streams.count<2)continue;
        NSNumber *sink=nil;BOOL source=NO;
        for(NSNumber *stream in streams){
            NSData *d=cameraProperty(stream.unsignedIntValue,kCMIOStreamPropertyDirection);
            if(d.length!=sizeof(UInt32))continue;
            UInt32 direction=*(const UInt32 *)d.bytes;
            if(direction==0)sink=stream;else if(direction==1)source=YES;
        }
        if(!source || !sink)continue;
        NSData *property=cameraProperty(device,kCMIOObjectPropertyName);
        if(property.length!=sizeof(CFStringRef))continue;
        NSString *name=CFBridgingRelease(*(CFStringRef const *)property.bytes);
        if(name)[items addObject:@{@"name":name,@"device":dev,@"sink":sink}];
    }
    return items;
}
+ (NSArray *)audioDestinations {
    AudioObjectPropertyAddress addr={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size=0;
    if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&addr,0,NULL,&size))return @[];
    NSMutableData *data=[NSMutableData dataWithLength:size];
    if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,&size,data.mutableBytes))return @[];
    NSMutableArray *items=[NSMutableArray new];
    for(NSNumber *dev in ids(data)){
        AudioDeviceID d=dev.unsignedIntValue;
        AudioObjectPropertyAddress streams={kAudioDevicePropertyStreams,kAudioDevicePropertyScopeOutput,kAudioObjectPropertyElementMain};
        if(AudioObjectGetPropertyDataSize(d,&streams,0,NULL,&size)||!size)continue;
        NSString *name=audioString(d,kAudioObjectPropertyName), *uid=audioString(d,kAudioDevicePropertyDeviceUID);
        if(name && uid)[items addObject:@{@"name":name,@"uid":uid}];
    }
    return items;
}
static void videoFrame(void *opaque,struct video_data *frame) {
    BCVirtualOutput *self=(__bridge BCVirtualOutput *)opaque;
    self->_cameraFrames++;
    if(CMSimpleQueueGetFullness(self->_queue)>=1){self->_queueFull++;return;}
    CVPixelBufferRef pix=NULL;
    if(CVPixelBufferPoolCreatePixelBuffer(NULL,self->_pool,&pix))return;
    if(CVPixelBufferLockBaseAddress(pix,0)){CVPixelBufferRelease(pix);return;}
    for(size_t p=0;p<2;p++){
        uint8_t *dst=CVPixelBufferGetBaseAddressOfPlane(pix,p);
        size_t pitch=CVPixelBufferGetBytesPerRowOfPlane(pix,p);
        for(size_t y=0;y<CVPixelBufferGetHeightOfPlane(pix,p);y++)
            memcpy(dst+y*pitch,frame->data[p]+y*frame->linesize[p],self->_video.output_width);
    }
    CVPixelBufferUnlockBaseAddress(pix,0);
    CMSampleBufferRef sample=NULL;
    // This is a live CMIO sink. Its consumer negotiates the frame duration.
    // Supplying a fixed duration as well can make CMIO discard valid frames
    // when it rounds the host timestamp onto its capture clock.
    CMSampleTimingInfo timing={.duration=kCMTimeInvalid,
        .presentationTimeStamp=CMTimeMake(frame->timestamp,1000000000),
        .decodeTimeStamp=kCMTimeInvalid};
    if(CMSampleBufferCreateReadyWithImageBuffer(NULL,pix,self->_format,&timing,&sample)==noErr){
        if(CMSimpleQueueEnqueue(self->_queue,sample)==noErr)self->_cameraEnqueued++;
        else CFRelease(sample);
    }
    CVPixelBufferRelease(pix);
}
static void queueChanged(CMIOStreamID stream,void *token,void *ref) {}
- (BOOL)startCamera:(NSDictionary *)device error:(NSString **)error {
    obs_canvas_t *canvas=MREngine.shared.programCanvas;
    if(_cameraName || !canvas || !obs_canvas_get_video_info(canvas,&_video))return NO;
    _camera=[device[@"device"] unsignedIntValue];_sink=[device[@"sink"] unsignedIntValue];
    NSDictionary *attrs=@{(id)kCVPixelBufferWidthKey:@(_video.output_width),(id)kCVPixelBufferHeightKey:@(_video.output_height),
        (id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),(id)kCVPixelBufferIOSurfacePropertiesKey:@{},
        (id)kCVBufferPropagatedAttachmentsKey:@{(id)kCVImageBufferColorPrimariesKey:(id)kCVImageBufferColorPrimaries_ITU_R_709_2,(id)kCVImageBufferTransferFunctionKey:(id)kCVImageBufferTransferFunction_ITU_R_709_2,(id)kCVImageBufferYCbCrMatrixKey:(id)kCVImageBufferYCbCrMatrix_ITU_R_709_2}};
    OSStatus status=CVPixelBufferPoolCreate(NULL,NULL,(__bridge CFDictionaryRef)attrs,&_pool);
    CVPixelBufferRef exemplar=NULL;
    if(!status)status=CVPixelBufferPoolCreatePixelBuffer(NULL,_pool,&exemplar);
    if(!status)status=CMVideoFormatDescriptionCreateForImageBuffer(NULL,exemplar,&_format);
    if(exemplar)CVPixelBufferRelease(exemplar);
    if(!status)status=CMIOStreamCopyBufferQueue(_sink,queueChanged,NULL,&_queue);
    if(!status && !_queue)status=-1;
    if(!status)status=CMIODeviceStartStream(_camera,_sink);
    if(status){
        if(error)*error=[NSString stringWithFormat:BCTr(@"La cámara no admite la salida o está ocupada (%d)."),(int)status];
        [self stopCamera];return NO;
    }
    struct video_scale_info conversion={.format=VIDEO_FORMAT_NV12,.width=_video.output_width,.height=_video.output_height,.colorspace=VIDEO_CS_709,.range=VIDEO_RANGE_PARTIAL};
    _cameraFrames=_cameraEnqueued=_queueFull=0;
    _cameraName=[device[@"name"] copy];
    _feed=obs_output_create("boig_program_camera","Salida de Programa a cámara",NULL,NULL);
    if(_feed){
        CameraFeed *f=obs_obj_get_data(_feed);f->owner=(__bridge void *)self;
        obs_output_set_media(_feed,obs_canvas_get_video(canvas),NULL);
        obs_output_set_video_conversion(_feed,&conversion);
    }
    if(!_feed || !obs_output_start(_feed)){
        if(error)*error=BCTr(@"No se pudo conectar la salida al lienzo de Programa.");
        [self stopCamera];return NO;
    }
    return YES;
}
- (void)stopCamera {
    if(_feed){
        CameraFeed *f=obs_obj_get_data(_feed);pthread_mutex_lock(&f->lock);f->owner=NULL;pthread_mutex_unlock(&f->lock);
        obs_output_stop(_feed);obs_output_release(_feed);_feed=NULL;
    }
    if(_cameraName){
        blog(LOG_INFO,"Virtual camera: received=%llu enqueued=%llu queue_full=%llu",
             (unsigned long long)_cameraFrames,(unsigned long long)_cameraEnqueued,(unsigned long long)_queueFull);
        CMIODeviceStopStream(_camera,_sink);_cameraName=nil;}
    if(_queue){CFRelease(_queue);_queue=NULL;}if(_pool){CVPixelBufferPoolRelease(_pool);_pool=NULL;}if(_format){CFRelease(_format);_format=NULL;}
}
static void masterAudio(void *opaque,size_t mix,struct audio_data *data) {
    BCVirtualOutput *self=(__bridge BCVirtualOutput *)opaque;
    uint64_t w=atomic_load(&self->_writeFrame),r=atomic_load(&self->_readFrame);
    if(!data->data[0] || data->frames>RingFrames-(w-r))return;
    size_t off=w%RingFrames,first=MIN(data->frames,RingFrames-off);
    const float *samples=(const float *)data->data[0];
    memcpy(self->_ring+2*off,samples,first*2*sizeof(float));
    memcpy(self->_ring,samples+2*first,(data->frames-first)*2*sizeof(float));
    atomic_store(&self->_writeFrame,w+data->frames);
}
static void playMaster(void *opaque,AudioQueueRef queue,AudioQueueBufferRef buffer) {
    BCVirtualOutput *self=(__bridge BCVirtualOutput *)opaque;
    uint64_t r=atomic_load(&self->_readFrame),w=atomic_load(&self->_writeFrame);
    size_t n=MIN(w-r,QueueFrames),off=r%RingFrames,first=MIN(n,RingFrames-off);
    float *out=buffer->mAudioData;
    memcpy(out,self->_ring+2*off,first*2*sizeof(float));
    memcpy(out+2*first,self->_ring,(n-first)*2*sizeof(float));
    memset(out+2*n,0,(QueueFrames-n)*2*sizeof(float));
    atomic_store(&self->_readFrame,r+n);
    buffer->mAudioDataByteSize=QueueFrames*2*sizeof(float);
    AudioQueueEnqueueBuffer(queue,buffer,0,NULL);
}
static void micPCM(void *opaque,size_t mix,struct audio_data *data){
    BCVirtualOutput *self=(__bridge BCVirtualOutput *)opaque;
    if(!data->data[0])return;
    for(uint32_t pos=0;pos<data->frames;pos+=1024){
        uint32_t count=MIN(1024,data->frames-pos);
        send(self->_peer,data->data[0]+8*pos,8*count,MSG_DONTWAIT);
    }
}
- (BOOL)microphonePending {return _publisher!=nil && !_micConnected;}
- (void)startMicrophoneWithCompletion:(void (^)(NSString *))completion {
    if(_publisher || _audioName || !obs_get_audio()){completion(BCTr(@"La salida de audio está ocupada."));return;}
    if(@available(macOS 14.2,*)){}else{completion(BCTr(@"El micrófono integrado requiere macOS 14.2 o posterior."));return;}
    int sockets[2];
    if(socketpair(AF_UNIX,SOCK_DGRAM,0,sockets)){completion(BCTr(@"No se pudo abrir la conexión de audio local."));return;}
    // Darwin's default local datagram limit is smaller than one stereo OBS block.
    int sendBytes=128*1024,receiveBytes=256*1024;
    if(setsockopt(sockets[0],SOL_SOCKET,SO_SNDBUF,&sendBytes,sizeof(sendBytes)) ||
       setsockopt(sockets[1],SOL_SOCKET,SO_RCVBUF,&receiveBytes,sizeof(receiveBytes))){
        close(sockets[0]);close(sockets[1]);completion(BCTr(@"No se pudo reservar el búfer para el audio Master."));return;
    }
    _peer=sockets[0];
    fcntl(_peer,F_SETFD,FD_CLOEXEC);
    int yes=1;setsockopt(_peer,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
    NSFileHandle *child=[[NSFileHandle alloc] initWithFileDescriptor:sockets[1] closeOnDealloc:YES];
    _publisher=[NSTask new];
    _publisher.executableURL=[NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Helpers/BoigMaster"];
    _publisher.standardInput=child;
    NSTask *task=_publisher;__weak BCVirtualOutput *weak=self;
    task.terminationHandler=^(NSTask *finished){dispatch_async(dispatch_get_main_queue(),^{
        BCVirtualOutput *owner=weak;
        if(!owner || owner->_publisher!=finished)return;
        BOOL starting=owner.microphonePending;[owner stopAudio];
        if(starting)completion(BCTr(@"El proceso de audio terminó antes de publicar el micrófono."));
    });};
    NSError *failure=nil;
    BOOL launched=[task launchAndReturnError:&failure];[child closeFile];
    if(!launched){[self stopAudio];completion(failure.localizedDescription);return;}
    _handshake=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,_peer,0,dispatch_get_main_queue());
    dispatch_source_set_event_handler(_handshake,^{
        BCVirtualOutput *owner=weak;
        if(!owner || owner->_publisher!=task || !owner->_handshake)return;
        OSStatus status=-1;
        if(recv(owner->_peer,&status,sizeof(status),MSG_DONTWAIT)!=sizeof(status))status=-1;
        dispatch_source_cancel(owner->_handshake);owner->_handshake=nil;
        struct audio_convert_info conv={.samples_per_sec=48000,.speakers=SPEAKERS_STEREO,.format=AUDIO_FORMAT_FLOAT};
        if(!status)owner->_micConnected=audio_output_connect(obs_get_audio(),0,&conv,micPCM,(__bridge void *)owner);
        if(!owner->_micConnected){
            [owner stopAudio];completion([NSString stringWithFormat:BCTr(@"No se pudo publicar el micrófono (%d). Comprueba el permiso de audio de macOS o si otra sesión lo está usando."),(int)status]);return;
        }
        owner->_audioName=@"Boig Caster Pro Master";completion(nil);
    });
    dispatch_resume(_handshake);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        BCVirtualOutput *owner=weak;if(!owner || owner->_publisher!=task || !owner.microphonePending)return;
        [owner stopAudio];completion(BCTr(@"macOS no respondió al iniciar el micrófono. Comprueba el permiso de captura de audio."));
    });
}
- (BOOL)startAudio:(NSDictionary *)device error:(NSString **)error {
    if(_publisher || _audioName || !obs_get_audio() || ![device[@"uid"] length])return NO;
    atomic_store(&_readFrame,0);atomic_store(&_writeFrame,0);
    AudioStreamBasicDescription fmt={48000,kAudioFormatLinearPCM,kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked,8,1,8,2,32,0};
    OSStatus status=AudioQueueNewOutput(&fmt,playMaster,(__bridge void *)self,NULL,NULL,0,&_audio);
    CFStringRef uid=(__bridge CFStringRef)device[@"uid"];
    if(!status)status=AudioQueueSetProperty(_audio,kAudioQueueProperty_CurrentDevice,&uid,sizeof(uid));
    for(int k=0;k<4 && !status;k++){
        AudioQueueBufferRef buf=NULL;status=AudioQueueAllocateBuffer(_audio,QueueFrames*8,&buf);
        if(!status){memset(buf->mAudioData,0,QueueFrames*8);buf->mAudioDataByteSize=QueueFrames*8;status=AudioQueueEnqueueBuffer(_audio,buf,0,NULL);}
    }
    // Prefill with two callbacks worth of silence to absorb independent device callback phases.
    atomic_store(&_writeFrame,2048);memset(_ring,0,sizeof(_ring));
    struct audio_convert_info conv={.samples_per_sec=48000,.speakers=SPEAKERS_STEREO,.format=AUDIO_FORMAT_FLOAT};
    if(!status && !audio_output_connect(obs_get_audio(),0,&conv,masterAudio,(__bridge void *)self))status=-1;
    else if(!status){_audioName=[device[@"name"] copy];status=AudioQueueStart(_audio,NULL);}
    if(status){if(error)*error=[NSString stringWithFormat:BCTr(@"CoreAudio no ha podido abrir el destino (%d)."),(int)status];[self stopAudio];return NO;}
    return YES;
}
- (void)stopAudio {
    if(_micConnected){audio_output_disconnect(obs_get_audio(),0,micPCM,(__bridge void *)self);_micConnected=NO;}
    if(_handshake){dispatch_source_cancel(_handshake);_handshake=nil;}
    if(_publisher){char stop=0;send(_peer,&stop,1,MSG_DONTWAIT);close(_peer);_publisher=nil;}
    if(_audio && _audioName)audio_output_disconnect(obs_get_audio(),0,masterAudio,(__bridge void *)self);
    _audioName=nil;
    if(_audio){AudioQueueDispose(_audio,true);_audio=NULL;}
}
- (void)dealloc {[self stopCamera];[self stopAudio];}
@end
