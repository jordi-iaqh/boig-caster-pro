#import "WaveRecorder.h"
#import "RecordingSequence.h"
#import <AudioToolbox/AudioToolbox.h>

@implementation BCWaveRecorder {
    audio_t *_audio;
    size_t _mix;
    ExtAudioFileRef _file;
    BOOL _active;
    int32_t _error;
    dispatch_queue_t _writer;
    NSString *_firstPath;
    NSUInteger _part;
    uint64_t _limit, _written;
    uint32_t _pending;
}
- (instancetype)initWithAudio:(audio_t *)audio mix:(size_t)mix path:(NSString *)path segmentSeconds:(NSUInteger)seconds {
    if(!(self=[super init]) || !audio) return nil;
    _audio=audio; _mix=mix;
    _firstPath=BCSequenceStart(path,seconds);
    if (!_firstPath) return nil;
    if (seconds) {
        _limit=(uint64_t)seconds*48000;
        _writer=dispatch_queue_create("com.iahoraquehago.mesa.wave",DISPATCH_QUEUE_SERIAL);
    }
    _part=1;
    return [self openPart:_firstPath] ? self : nil;
}
- (BOOL)openPart:(NSString *)path {
    AudioStreamBasicDescription disk={.mSampleRate=48000,.mFormatID=kAudioFormatLinearPCM,
        .mFormatFlags=kAudioFormatFlagIsSignedInteger|kAudioFormatFlagIsPacked,.mBytesPerPacket=6,
        .mFramesPerPacket=1,.mBytesPerFrame=6,.mChannelsPerFrame=2,.mBitsPerChannel=24};
    OSStatus status=ExtAudioFileCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],kAudioFileWAVEType,&disk,NULL,0,&_file);
    if(status) return NO;
    AudioStreamBasicDescription input={.mSampleRate=48000,.mFormatID=kAudioFormatLinearPCM,
        .mFormatFlags=kAudioFormatFlagsNativeFloatPacked,.mBytesPerPacket=8,.mFramesPerPacket=1,.mBytesPerFrame=8,.mChannelsPerFrame=2,.mBitsPerChannel=32};
    if(ExtAudioFileSetProperty(_file,kExtAudioFileProperty_ClientDataFormat,sizeof(input),&input) || (!_writer && ExtAudioFileWriteAsync(_file,0,NULL))) return NO;
    return YES;
}
- (void)writeSamples:(NSData *)samples frames:(uint32_t)frames {
    uint32_t offset=0;
    while (offset<frames && !self.failed) {
        if (!_file && ![self openPart:BCSequencePart(_firstPath,++_part)]) {
            __atomic_store_n(&_error,-1,__ATOMIC_RELAXED); break;
        }
        uint32_t count=(uint32_t)MIN((uint64_t)(frames-offset),_limit-_written);
        AudioBufferList list={.mNumberBuffers=1,.mBuffers={{2,count*8,(uint8_t *)samples.bytes+offset*8}}};
        OSStatus status=ExtAudioFileWrite(_file,count,&list);
        offset+=count; _written+=count;
        if (_written==_limit) {
            OSStatus close=ExtAudioFileDispose(_file); _file=NULL; _written=0;
            if(!status) status=close;
        }
        if(status) __atomic_store_n(&_error,status,__ATOMIC_RELAXED);
    }
}
static void writeWave(void *ctx,size_t mix,struct audio_data *data) {
    BCWaveRecorder *writer=(__bridge BCWaveRecorder *)ctx;
    if(writer->_writer) {
        if(writer.failed) return;
        uint32_t frames=data->frames;
        if(__atomic_add_fetch(&writer->_pending,frames,__ATOMIC_RELAXED)>48000*5) {
            __atomic_store_n(&writer->_error,-1,__ATOMIC_RELAXED); return;
        }
        @autoreleasepool {
            NSData *samples=[NSData dataWithBytes:data->data[0] length:(NSUInteger)frames*8];
            dispatch_async(writer->_writer,^{
                [writer writeSamples:samples frames:frames];
                __atomic_sub_fetch(&writer->_pending,frames,__ATOMIC_RELAXED);
            });
        }
        return;
    }
    AudioBufferList list={.mNumberBuffers=1,.mBuffers={{.mNumberChannels=2,.mDataByteSize=data->frames*8,.mData=data->data[0]}}};
    OSStatus status=ExtAudioFileWriteAsync(writer->_file,data->frames,&list);
    if(status) __atomic_store_n(&writer->_error,status,__ATOMIC_RELAXED);
}
- (BOOL)failed { return __atomic_load_n(&_error,__ATOMIC_RELAXED)!=0; }
- (BOOL)start {
    struct audio_convert_info convert={.format=AUDIO_FORMAT_FLOAT,.samples_per_sec=48000,.speakers=SPEAKERS_STEREO};
    _active=audio_output_connect(_audio,_mix,&convert,writeWave,(__bridge void *)self);
    return _active;
}
- (void)stop {
    if(_active) { audio_output_disconnect(_audio,_mix,writeWave,(__bridge void *)self); _active=NO; }
    if(_writer) dispatch_sync(_writer,^{});
    if(_file) { OSStatus status=ExtAudioFileDispose(_file); if(status) __atomic_store_n(&_error,status,__ATOMIC_RELAXED); _file=NULL; }
}
- (void)dealloc { [self stop]; }
@end
