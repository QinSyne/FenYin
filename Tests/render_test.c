#include "../Sources/Render.h"
#include <assert.h>
#include <stdio.h>
#include <math.h>
int main(void) {
    float samples[1024], output[1026];
    for (int i=0;i<1024;++i) samples[i] = (i%2 ? -0.8f:0.2f);
    AudioBufferList src = {1,{{2,sizeof(samples),samples}}};
    AudioBufferList dst = {1,{{2,sizeof(samples),output}}};
    mix_context *a = mix_new(1,0), *b = mix_new(0.25,0);
    output[1024] = 4;
    mix_gain(a,0.5);
    mix_render(0,NULL,&src,NULL,&dst,NULL,a);
    assert(output[0]>0.1 && output[0]<0.2);
    assert(output[1022]==0.1f && output[1023]==-0.4f && output[1024]==4);
    for(int i=2;i<1024;i+=2) assert(output[i]<=output[i-2]);
    mix_gain(a,0);
    for(int i=0;i<2;i++) mix_render(0,NULL,&src,NULL,&dst,NULL,a);
    assert(mix_peak(a,1)==0 && mix_cycles(a)==3);
    mix_render(0,NULL,&src,NULL,&dst,NULL,b);
    assert(mix_peak(b,0)==0.8f && mix_peak(b,1)==0.2f && mix_cycles(b)==1);
    src.mBuffers[0].mDataByteSize=16;
    mix_gain(b,1.5);
    mix_render(0,NULL,&src,NULL,&dst,NULL,b);
    assert(output[3]==-0.8f && output[4]==0 && output[1024]==4);
    mix_free(a);mix_free(b);
    puts("PASS: independent stereo routes, monotonic gain ramp, mute, clipping limit, short buffers");
}
