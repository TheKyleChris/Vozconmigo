#include "VozDSP.h"
#include <assert.h>
#include <math.h>
#include <string.h>

static void input_queue(void) {
    VoicePipe *p = vp_create(NULL, 0, 0, 1, 0, 1, 0);
    assert(p);
    float samples[1500], out[1024];
    for (int i = 0; i < 1500; ++i) samples[i] = i;
    double time;
    vp_push(p, samples, 1500, 2, 48000);
    assert(vp_pop(p, out, &time) == 1024 && time == 2);
    assert(memcmp(samples, out, sizeof(out)) == 0);
    assert(vp_pop(p, out, &time) == 476);
    assert(fabs(time - (2 + 1024.0 / 48000)) < 1e-10);
    assert(memcmp(samples + 1024, out, 476 * sizeof(float)) == 0);
    assert(vp_pop(p, out, &time) == 0);
    for (int i = 0; i < 129; ++i) vp_push(p, samples + i, 1, i, 48000);
    assert(vp_drops(p) == 1);
    for (int i = 0; i < 128; ++i) {
        assert(vp_pop(p, out, &time) == 1);
        assert(time == i && out[0] == i);
    }
    vp_destroy(p);
}

static void guide_audio(void) {
    VoiceEvent event = {0, 0.1, 440, 1, 0};
    VoicePipe *p = vp_create(&event, 1, 0, 0.1, 0, 1, 0);
    assert(p);
    float out[1024];
    vp_levels(p, 1, 0, 0);
    vp_render(p, out, 1024, 42, 8000);
    assert(vp_origin(p) == 42);
    double energy = 0;
    for (int i = 0; i < 800; ++i) energy += out[i] * out[i];
    assert(isfinite(energy) && energy > 1);
    for (int i = 800; i < 1024; ++i) assert(out[i] == 0);
    vp_destroy(p);
}

int main(void) {
    input_queue();
    guide_audio();
}
