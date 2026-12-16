#import "ISOAudio.h"
#include <util/platform.h>
#include <pthread.h>

// The app mixes at 48 kHz stereo. Source capture callbacks receive resampled,
// planar floats BEFORE the live mute/fader. Tag each sample with its absolute
// frame so a late packet, a disconnected guest or a wrapped ring cannot replay
// stale sound. Nothing is allocated on either audio thread.
enum { RingFrames = 1 << 17 };
static const int64_t ReadDelayNS = 100000000;
typedef struct {
    pthread_mutex_t lock;
    uint32_t rate;
    int64_t clockOffset, nextFrame;
    bool clockSet;
    int64_t tags[RingFrames];
    float left[RingFrames], right[RingFrames];
} AudioBufferISO;

static void capture(void *context, obs_source_t *source, const struct audio_data *data, bool muted)
{
    AudioBufferISO *b = context;
    if (!data->frames || !data->data[0]) return;
    int64_t packet = (int64_t)data->timestamp, now = (int64_t)os_gettime_ns();
    pthread_mutex_lock(&b->lock);
    // Browser packets can carry a wall-clock timestamp. AVFoundation and media
    // sources normally use the libobs monotonic clock. Re-anchor after a reset.
    if (!b->clockSet || llabs(packet + b->clockOffset - now) > 2000000000LL) {
        b->clockOffset = llabs(packet-now) < 2000000000LL ? 0 : now-packet;
        b->clockSet = true;
        b->nextFrame = -1;
    }
    // The ISO follows the capture clock. Mixer delay belongs to the live mix.
    int64_t timestamp = packet + b->clockOffset;
    int64_t first = ns_to_audio_frames(b->rate, MAX(0LL,timestamp));
    // Millisecond-resolution clocks (CEF) round adjacent packet timestamps.
    if (b->nextFrame >= 0 && llabs(first-b->nextFrame) <= b->rate/1000)
        first = b->nextFrame;
    b->nextFrame = first + data->frames;
    const float *left = (const float *)data->data[0], *right = (const float *)data->data[1];
    for (uint32_t i = 0; i < data->frames; i++) {
        size_t slot = (first+i) & (RingFrames-1);
        b->left[slot] = left[i];
        b->right[slot] = right ? right[i] : left[i];
        b->tags[slot] = first+i;
    }
    pthread_mutex_unlock(&b->lock);
}

static bool render(void *context, uint64_t start, uint64_t end, uint64_t *timestamp,
                   uint32_t mixers, struct audio_output_data *out)
{
    AudioBufferISO *b = context;
    // Allow jitter without shifting content in the recording: tell the encoder
    // the original presentation time of the samples, not their delivery time.
    *timestamp = start > ReadDelayNS ? start-ReadDelayNS : 0;
    if (!(mixers & 1)) return true;
    int64_t first = ns_to_audio_frames(b->rate,*timestamp);
    pthread_mutex_lock(&b->lock);
    for (int i = 0; i < AUDIO_OUTPUT_FRAMES; i++) {
        size_t slot = (first+i) & (RingFrames-1);
        if (b->tags[slot] != first+i) continue; // libobs cleared this block to silence
        out[0].data[0][i] = b->left[slot];
        out[0].data[1][i] = b->right[slot];
    }
    pthread_mutex_unlock(&b->lock);
    return true;
}

@implementation MRISOAudio {
    AudioBufferISO *_buffer;
    obs_source_t *_source;
    NSString *_name;
}
- (instancetype)initWithSource:(obs_source_t *)source name:(NSString *)name
{
    if (!(self = [super init])) return nil;
    _buffer = calloc(1,sizeof(*_buffer));
    if (!_buffer) return nil;
    if (pthread_mutex_init(&_buffer->lock,NULL) != 0) {
        free(_buffer); _buffer = NULL; return nil;
    }
    _name = [name copy];
    _buffer->rate = audio_output_get_sample_rate(obs_get_audio());
    struct audio_output_info info = {
        .name = _name.UTF8String, .samples_per_sec = _buffer->rate,
        .format = AUDIO_FORMAT_FLOAT_PLANAR, .speakers = SPEAKERS_STEREO,
        .input_callback = render, .input_param = _buffer
    };
    if (audio_output_open(&_output,&info) != AUDIO_OUTPUT_SUCCESS) return nil;
    _source = source ? obs_source_get_ref(source) : NULL;
    if (_source) obs_source_add_audio_capture_callback(_source,capture,_buffer);
    return self;
}
- (void)dealloc
{
    if (_source) {
        obs_source_remove_audio_capture_callback(_source,capture,_buffer);
        obs_source_release(_source);
    }
    if (_output) audio_output_close(_output);
    if (_buffer) { pthread_mutex_destroy(&_buffer->lock); free(_buffer); }
}
@end
