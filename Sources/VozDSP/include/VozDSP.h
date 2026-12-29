#pragma once
#include <stdint.h>

typedef struct VoicePipe VoicePipe;
typedef struct {
    double start, end, hz;
    float volume;
    int lane;
} VoiceEvent;
// Events must be ordered by start. Times are seconds on the unscaled MIDI clock.
VoicePipe *vp_create(const VoiceEvent *events, int count, double start, double end, double lead,
                     double speed, int loop);
void vp_destroy(VoicePipe *p);
void vp_push(VoicePipe *p, const float *samples, int count, double time, double rate);
int vp_pop(VoicePipe *p, float *out, double *time);
int vp_drops(VoicePipe *p);
void vp_levels(VoicePipe *p, float guide, float backing, float click);
void vp_render(VoicePipe *p, float *out, int count, double host, double rate);
double vp_origin(VoicePipe *p);
