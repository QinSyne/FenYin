#pragma once
#include <CoreAudio/CoreAudio.h>

typedef struct mix_context mix_context;
mix_context *mix_new(float gain, UInt32 input_index);
void mix_free(mix_context *context);
void mix_gain(mix_context *context, float gain);
UInt32 mix_cycles(mix_context *context);
float mix_peak(mix_context *context, int output);
OSStatus mix_select_input(AudioDeviceID device, AudioDeviceIOProcID proc, UInt32 count);
OSStatus mix_render(AudioDeviceID device, const AudioTimeStamp *now,
                    const AudioBufferList *input, const AudioTimeStamp *in_time,
                    AudioBufferList *output, const AudioTimeStamp *out_time, void *data);
int parent_pid(int pid);
int executable_path(int pid, char *path, int size);
OSStatus mix_connect(AudioDeviceID device, mix_context *ctx, AudioDeviceIOProcID *proc);
int webkit_owner_pid(int pid);
