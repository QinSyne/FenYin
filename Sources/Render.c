#include "Render.h"
#include <math.h>
#include <libproc.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct mix_context {
    _Atomic float target;
    _Atomic float peaks[2];
    _Atomic UInt32 cycles;
    UInt32 input_index;
    float current;
};

int parent_pid(int pid) {
    struct proc_bsdinfo info;
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info ? info.pbi_ppid : 0;
}
int executable_path(int pid, char *path, int size) { return proc_pidpath(pid, path, size); }

mix_context *mix_new(float gain, UInt32 input_index) {
    mix_context *ctx = calloc(1, sizeof(*ctx));
    if (ctx) {
        ctx->input_index = input_index;
        ctx->current = gain;
        ctx->target = gain;
    }
    return ctx;
}
void mix_free(mix_context *ctx) { free(ctx); }
void mix_gain(mix_context *ctx, float gain) { ctx->target = fminf(1, fmaxf(0, gain)); }
UInt32 mix_cycles(mix_context *ctx) { return ctx->cycles; }
float mix_peak(mix_context *ctx, int output) { return ctx->peaks[output != 0]; }

// 双向声卡也会把输入流带进聚合设备。只打开末尾追加的应用音频流。
OSStatus mix_select_input(AudioDeviceID device, AudioDeviceIOProcID proc, UInt32 count) {
    if (count <= 1) return noErr;
    UInt32 size = (UInt32)sizeof(AudioHardwareIOProcStreamUsage) + (count-1)*sizeof(UInt32);
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (!usage) return -108;
    usage->mIOProc = (void *)proc;
    usage->mNumberStreams = count;
    usage->mStreamIsOn[count-1] = 1;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyIOProcStreamUsage,kAudioObjectPropertyScopeInput,0};
    OSStatus status = AudioObjectSetPropertyData(device,&a,0,NULL,size,usage);
    free(usage);
    return status;
}

OSStatus mix_render(AudioDeviceID device, const AudioTimeStamp *now,
                    const AudioBufferList *input, const AudioTimeStamp *in_time,
                    AudioBufferList *output, const AudioTimeStamp *out_time, void *data) {
    mix_context *ctx = data;
    if (!output) return noErr;
    for (UInt32 i=0; i<output->mNumberBuffers; ++i) {
        AudioBuffer *buffer = &output->mBuffers[i];
        if (buffer->mData) memset(buffer->mData,0,buffer->mDataByteSize);
    }
    if (!input || !output->mNumberBuffers || input->mNumberBuffers <= ctx->input_index) return noErr;
    const AudioBuffer *src = &input->mBuffers[ctx->input_index];
    AudioBuffer *dst = &output->mBuffers[0];
    UInt32 channels = src->mNumberChannels;
    if (!channels || channels != dst->mNumberChannels || !src->mData || !dst->mData) return noErr;
    const float *samples = src->mData;
    float *result = dst->mData;
    UInt32 bytes = src->mDataByteSize < dst->mDataByteSize ? src->mDataByteSize : dst->mDataByteSize;
    UInt32 frames = bytes / (sizeof(float)*channels);
    if (!frames) return noErr;
    // 左右声道共用同一条斜坡。每次拖动都从上一帧的音量接着变，避免爆音。
    float goal = atomic_load_explicit(&ctx->target,memory_order_relaxed);
    float gain = ctx->current, peak_in = 0, peak_out = 0;
    UInt32 ramp = frames < 256 ? frames : 256;
    float step = (goal-gain)/ramp;
    for (UInt32 frame=0, i=0; frame<frames; ++frame) {
        gain = frame+1 >= ramp ? goal : gain+step;
        for (UInt32 c=0; c<channels; ++c,++i) {
            float v = samples[i];
            result[i] = v*gain;
            peak_in = fmaxf(peak_in,fabsf(v));
            peak_out = fmaxf(peak_out,fabsf(result[i]));
        }
    }
    ctx->current = goal;
    atomic_store_explicit(&ctx->peaks[0],peak_in,memory_order_relaxed);
    atomic_store_explicit(&ctx->peaks[1],peak_out,memory_order_relaxed);
    atomic_fetch_add_explicit(&ctx->cycles,1,memory_order_relaxed);
    return noErr;
}
OSStatus mix_connect(AudioDeviceID device, mix_context *ctx, AudioDeviceIOProcID *proc) {
    return AudioDeviceCreateIOProcID(device, mix_render, ctx, proc);
}

#include <dlfcn.h>
#include <pthread.h>
static pid_t (*find_owner)(pid_t);
static void load_owner_lookup(void) {
    // 这是系统内部接口，缺失时仍能显示独立的 WebKit 行。
    find_owner = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
}
int webkit_owner_pid(int pid) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, load_owner_lookup);
    if (!find_owner || pid <= 1) return 0;
    int owner = find_owner(pid);
    return owner > 1 && owner != pid ? owner : 0;
}
