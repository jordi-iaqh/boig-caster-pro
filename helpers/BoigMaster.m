// Sends only the PCM delivered by the parent to a muted audio process tap. The
// public aggregate exposes that tap as an input device to AVFoundation clients.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <sys/file.h>
#include <poll.h>
#include <signal.h>
#include <unistd.h>

enum { Capacity=32768, Block=512 };
static float ring[2*Capacity];
static _Atomic(uint64_t) writer,reader;
static volatile sig_atomic_t stopping;
static void endRequested(int sig){stopping=1;}
static void render(void *unused,AudioQueueRef queue,AudioQueueBufferRef buffer){
    uint64_t r=atomic_load(&reader),w=atomic_load(&writer);
    static bool primed=false;
    if(w-r<Block)primed=false;
    if(w-r>=3*1024)primed=true;
    size_t n=primed?Block:0,off=r%Capacity,left=MIN(n,Capacity-off);
    float *out=buffer->mAudioData;
    memcpy(out,ring+2*off,left*8);memcpy(out+2*left,ring,(n-left)*8);
    memset(out+2*n,0,(Block-n)*8);atomic_store(&reader,r+n);
    buffer->mAudioDataByteSize=Block*8;AudioQueueEnqueueBuffer(queue,buffer,0,NULL);
}
static void appendPCM(float *samples,size_t n){
    uint64_t w=atomic_load(&writer),r=atomic_load(&reader);
    if(w-r+n>Capacity)return;
    size_t off=w%Capacity,left=MIN(n,Capacity-off);
    memcpy(ring+2*off,samples,left*8);memcpy(ring,samples+2*left,(n-left)*8);
    atomic_store(&writer,w+n);
}
static int publish(void) API_AVAILABLE(macos(14.2));
static int publish(void){
    pid_t parent=getppid(),pid=getpid();if(parent<=1)return 1;
    AudioQueueRef queue=NULL;AudioObjectID process=0,tap=0,device=0;
    UInt32 sz=sizeof(process);
    NSString *uid=[NSString stringWithFormat:@"com.iahoraquehago.boigcaster.master.%u",getuid()];
    NSString *lockPath=[NSTemporaryDirectory() stringByAppendingPathComponent:@"BoigCasterMaster.lock"];
    int fd=open(lockPath.fileSystemRepresentation,O_CREAT|O_RDWR,0600);
    OSStatus status=fd<0 || flock(fd,LOCK_EX|LOCK_NB)!=0 ? EBUSY:0;
    AudioStreamBasicDescription fmt={48000,kAudioFormatLinearPCM,kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked,8,1,8,2,32,0};
    if(!status)status=AudioQueueNewOutput(&fmt,render,NULL,NULL,NULL,0,&queue);
    for(int k=0;k<4 && !status;k++){
        AudioQueueBufferRef buf=NULL;status=AudioQueueAllocateBuffer(queue,Block*8,&buf);
        if(!status){memset(buf->mAudioData,0,Block*8);buf->mAudioDataByteSize=Block*8;status=AudioQueueEnqueueBuffer(queue,buf,0,NULL);}
    }
    if(!status)status=AudioQueueStart(queue,NULL); // Only silence before the tap is installed.
    AudioObjectPropertyAddress addr={kAudioHardwarePropertyTranslatePIDToProcessObject,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    if(!status){
        for(int i=0;i<30 && !process;i++){sz=sizeof(process);status=AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,sizeof(pid),&pid,&sz,&process);if(!process)usleep(10000);}
        if(!process && !status)status=kAudioHardwareBadObjectError;
    }
    CATapDescription *desc=nil;
    if(!status){
        desc=[[CATapDescription alloc] initStereoMixdownOfProcesses:@[@(process)]];
        desc.name=@"Boig Caster Pro · flujo Master";desc.privateTap=NO;desc.muteBehavior=CATapMuted;
        status=AudioHardwareCreateProcessTap(desc,&tap);
    }
    if(!status){
        NSDictionary *cfg=@{@kAudioAggregateDeviceUIDKey:uid,@kAudioAggregateDeviceNameKey:@"Boig Caster Pro Master",
          @kAudioAggregateDeviceIsPrivateKey:@NO,@kAudioAggregateDeviceTapAutoStartKey:@YES,
          @kAudioAggregateDeviceTapListKey:@[@{@kAudioSubTapUIDKey:desc.UUID.UUIDString}]};
        status=AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)cfg,&device);
    }
    if(!status){
        AudioObjectPropertyAddress hz={kAudioDevicePropertyNominalSampleRate,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        Float64 rate=48000;
        AudioObjectSetPropertyData(device,&hz,0,NULL,sizeof(rate),&rate);
    }
    send(STDIN_FILENO,&status,sizeof(status),0);
    uint64_t received=0;float peak=0;BOOL diagnose=getenv("BC_AUDIO_DIAGNOSTIC")!=NULL;
    if(!status){
        float samples[8192];struct pollfd p={.fd=STDIN_FILENO,.events=POLLIN};
        while(!stopping && getppid()==parent){
            if(poll(&p,1,200)<=0)continue;
            if(p.revents&(POLLHUP|POLLERR|POLLNVAL))break;
            ssize_t bytes=recv(STDIN_FILENO,samples,sizeof(samples),0);
            if(bytes<8 || bytes%8)break;
            if(diagnose){received+=bytes/8;for(int n=0;n<bytes/4;n++)peak=fmaxf(peak,fabsf(samples[n]));}
            appendPCM(samples,(size_t)bytes/8);
        }
    }
    if(diagnose)fprintf(stderr,"Master helper: frames %llu peak %.4f consumed %llu status %d\n",(unsigned long long)received,peak,(unsigned long long)atomic_load(&reader),(int)status);
    if(queue){AudioQueueStop(queue,true);AudioQueueDispose(queue,true);}
    if(device)AudioHardwareDestroyAggregateDevice(device);
    if(tap)AudioHardwareDestroyProcessTap(tap);
    if(fd>=0)close(fd);
    return status?1:0;
}
int main(void){@autoreleasepool{
    signal(SIGTERM,endRequested);signal(SIGINT,endRequested);signal(SIGPIPE,SIG_IGN);
    if(@available(macOS 14.2,*))return publish();
    return 2;
}}
