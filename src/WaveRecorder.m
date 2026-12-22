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
    uint64_t _limit, _written, _payload;
    uint32_t _pending;
    obs_output_t *_reference;
    uint64_t _originNS, _committed, _boundary, _total;
    BOOL _aligned, _closing, _follow;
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
static void observeStart(obs_output_t *output, struct encoder_packet *pkt, struct encoder_packet_time *time, void *ctx) {
    if(pkt->type!=OBS_ENCODER_VIDEO || pkt->sys_dts_usec<=0) return;
    BCWaveRecorder *w=(__bridge BCWaveRecorder *)ctx;
    uint64_t unset=0;
    __atomic_compare_exchange_n(&w->_originNS,&unset,(uint64_t)pkt->sys_dts_usec*1000,false,__ATOMIC_RELEASE,__ATOMIC_RELAXED);
}
// Follow actual file changes, including the AAC packet rounding of each part.
static void audioCommitted(void *ctx, calldata_t *args) {
    BCWaveRecorder *w=(__bridge BCWaveRecorder *)ctx;
    int64_t samples=calldata_int(args,"samples");
    if(samples>0) __atomic_store_n(&w->_committed,samples,__ATOMIC_RELEASE);
}
static void audioSplit(void *ctx, calldata_t *args) {
    BCWaveRecorder *w=(__bridge BCWaveRecorder *)ctx;
    uint64_t end=__atomic_load_n(&w->_committed,__ATOMIC_ACQUIRE);
    uint64_t empty=0;
    if(!__atomic_compare_exchange_n(&w->_boundary,&empty,end,false,__ATOMIC_RELEASE,__ATOMIC_RELAXED))
        __atomic_store_n(&w->_error,-1,__ATOMIC_RELAXED);
}
- (void)synchronizeWith:(obs_output_t *)output {
    if(!output)return;
    _reference=obs_output_get_ref(output);
    _follow=!strncmp(obs_output_get_id(output),"boig_sequence_",14);
    if(_follow) {
        signal_handler_t *sh=obs_output_get_signal_handler(output);
        signal_handler_connect(sh,"bc_audio_committed",audioCommitted,(__bridge void *)self);
        signal_handler_connect(sh,"file_changed",audioSplit,(__bridge void *)self);
    }
    _limit=UINT64_MAX;
    if(!_writer) _writer=dispatch_queue_create("com.iahoraquehago.mesa.wave",DISPATCH_QUEUE_SERIAL);
    obs_output_add_packet_callback(output,observeStart,(__bridge void *)self);
}
- (void)writeSamples:(NSData *)samples frames:(uint32_t)frames timestamp:(uint64_t)ts {
    uint32_t offset=0;
    if (_reference && !_aligned) {
        // Buffer only on this track's private writer, never block the audio mixer.
        uint64_t origin;
        while (!(origin=__atomic_load_n(&_originNS,__ATOMIC_ACQUIRE))) {
            if (__atomic_load_n(&_closing,__ATOMIC_ACQUIRE) || self.failed) return;
            [NSThread sleepForTimeInterval:0.002];
        }
        if (origin>ts) {
            uint64_t skip=(origin-ts)*48000/1000000000;
            if (skip>=frames) return;
            offset=(uint32_t)skip;
        } else if (ts>origin) {
            uint64_t pad=(ts-origin)*48000/1000000000;
            if(pad>48000*5) { __atomic_store_n(&_error,-1,__ATOMIC_RELAXED); return; }
            _aligned=YES;
            if(pad) [self writeSamples:[NSMutableData dataWithLength:pad*8] frames:(uint32_t)pad timestamp:origin];
        }
        _aligned=YES;
    }
    while (offset<frames && !self.failed) {
        uint64_t available=frames-offset;
        if (_follow) {
            uint64_t end=__atomic_load_n(&_committed,__ATOMIC_ACQUIRE);
            uint64_t split=__atomic_load_n(&_boundary,__ATOMIC_ACQUIRE);
            if(split && _total==split) {
                OSStatus close=ExtAudioFileDispose(_file); _file=NULL; _written=0;
                __atomic_store_n(&_boundary,0,__ATOMIC_RELEASE);
                if(close){ __atomic_store_n(&_error,close,__ATOMIC_RELAXED); return; }
            } else if(split) end=MIN(end,split);
            if(end<=_total) {
                if(__atomic_load_n(&_closing,__ATOMIC_ACQUIRE))return;
                [NSThread sleepForTimeInterval:0.004];
                continue;
            }
            available=MIN(available,end-_total);
        }
        if (!_file && ![self openPart:BCSequencePart(_firstPath,++_part)]) {
            __atomic_store_n(&_error,-1,__ATOMIC_RELAXED); break;
        }
        uint32_t count=(uint32_t)MIN(available,_limit-_written);
        AudioBufferList list={.mNumberBuffers=1,.mBuffers={{2,count*8,(uint8_t *)samples.bytes+offset*8}}};
        OSStatus status=ExtAudioFileWrite(_file,count,&list);
        if(!status)__atomic_add_fetch(&_payload,(uint64_t)count*6,__ATOMIC_RELAXED);
        offset+=count; _written+=count; _total+=count;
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
        uint32_t frames=data->frames; uint64_t ts=data->timestamp;
        if(__atomic_add_fetch(&writer->_pending,frames,__ATOMIC_RELAXED)>48000*5) {
            __atomic_store_n(&writer->_error,-1,__ATOMIC_RELAXED); return;
        }
        @autoreleasepool {
            NSData *samples=[NSData dataWithBytes:data->data[0] length:(NSUInteger)frames*8];
            dispatch_async(writer->_writer,^{
                [writer writeSamples:samples frames:frames timestamp:ts];
                __atomic_sub_fetch(&writer->_pending,frames,__ATOMIC_RELAXED);
            });
        }
        return;
    }
    AudioBufferList list={.mNumberBuffers=1,.mBuffers={{.mNumberChannels=2,.mDataByteSize=data->frames*8,.mData=data->data[0]}}};
    OSStatus status=ExtAudioFileWriteAsync(writer->_file,data->frames,&list);
    if(status) __atomic_store_n(&writer->_error,status,__ATOMIC_RELAXED);
    else __atomic_add_fetch(&writer->_payload,(uint64_t)data->frames*6,__ATOMIC_RELAXED);
}
- (NSString *)firstPath {return _firstPath;}
- (uint64_t)payloadBytes { return __atomic_load_n(&_payload,__ATOMIC_RELAXED); }
- (BOOL)failed { return __atomic_load_n(&_error,__ATOMIC_RELAXED)!=0; }
- (BOOL)start {
    struct audio_convert_info convert={.format=AUDIO_FORMAT_FLOAT,.samples_per_sec=48000,.speakers=SPEAKERS_STEREO};
    _active=audio_output_connect(_audio,_mix,&convert,writeWave,(__bridge void *)self);
    return _active;
}
- (void)stop {
    // Keep collecting delayed mixer samples until the reference has drained.
    if(_active && _follow) {
        for(int i=0;i<200 && obs_output_active(_reference);i++) [NSThread sleepForTimeInterval:0.01];
        for(int i=0;i<50 && !self.failed && self.payloadBytes/6<__atomic_load_n(&_committed,__ATOMIC_ACQUIRE);i++)
            [NSThread sleepForTimeInterval:0.01];
    }
    if(_active) { audio_output_disconnect(_audio,_mix,writeWave,(__bridge void *)self); _active=NO; }
    __atomic_store_n(&_closing,YES,__ATOMIC_RELEASE);
    if(_writer) dispatch_sync(_writer,^{});
    if(_reference) {
        if(_follow) {
            signal_handler_t *sh=obs_output_get_signal_handler(_reference);
            signal_handler_disconnect(sh,"bc_audio_committed",audioCommitted,(__bridge void *)self);
            signal_handler_disconnect(sh,"file_changed",audioSplit,(__bridge void *)self);
        }
        obs_output_remove_packet_callback(_reference,observeStart,(__bridge void *)self);
        obs_output_release(_reference); _reference=NULL;
    }
    if(_file) { OSStatus status=ExtAudioFileDispose(_file); if(status) __atomic_store_n(&_error,status,__ATOMIC_RELAXED); _file=NULL; }
}
- (void)dealloc { [self stop]; }
@end
