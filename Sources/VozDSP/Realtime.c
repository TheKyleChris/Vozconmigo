#include "VozDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { slots = 128, chunk = 1024, voices = 96 };
typedef struct {
    float data[chunk];
    int n;
    double time;
} Block;
struct VoicePipe {
    _Atomic unsigned read, write, drops;
    Block blocks[slots];
    VoiceEvent *events;
    int count, next, active[voices], used, loop;
    _Atomic float gain[3];
    _Atomic double origin;
    double start, end, pos, speed;
};

VoicePipe *vp_create(const VoiceEvent *events, int count, double start, double end, double lead,
                     double speed, int loop) {
    VoicePipe *p = calloc(1, sizeof(*p));
    if (!p)
        return NULL;
    if (count) {
        p->events = malloc(sizeof(*events) * count);
        if (!p->events) {
            free(p);
            return NULL;
        }
        memcpy(p->events, events, sizeof(*events) * count);
    }
    p->count = count;
    p->speed = speed;
    p->start = start;
    p->pos = start - lead;
    p->end = end;
    p->loop = loop;
    return p;
}
void vp_destroy(VoicePipe *p) {
    free(p->events);
    free(p);
}

// SPSC. Publishing a slot transfers ownership until read advances.
void vp_push(VoicePipe *p, const float *samples, int count, double time, double rate) {
    while (count > 0) {
        unsigned w = atomic_load_explicit(&p->write, memory_order_relaxed);
        if (w - atomic_load_explicit(&p->read, memory_order_acquire) >= slots) {
            atomic_fetch_add(&p->drops, 1);
            return;
        }
        Block *b = &p->blocks[w % slots];
        int n = count > chunk ? chunk : count;
        memcpy(b->data, samples, n * sizeof(float));
        b->n = n;
        b->time = time;
        atomic_store_explicit(&p->write, w + 1, memory_order_release);
        samples += n;
        count -= n;
        time += n / rate;
    }
}
int vp_pop(VoicePipe *p, float *out, double *time) {
    unsigned r = atomic_load_explicit(&p->read, memory_order_relaxed);
    if (r == atomic_load_explicit(&p->write, memory_order_acquire))
        return 0;
    Block *b = &p->blocks[r % slots];
    int n = b->n;
    *time = b->time;
    memcpy(out, b->data, n * sizeof(float));
    atomic_store_explicit(&p->read, r + 1, memory_order_release);
    return n;
}
int vp_drops(VoicePipe *p) { return atomic_load(&p->drops); }
void vp_levels(VoicePipe *p, float guide, float backing, float click) {
    atomic_store(&p->gain[0], guide);
    atomic_store(&p->gain[1], backing);
    atomic_store(&p->gain[2], click);
}
double vp_origin(VoicePipe *p) { return atomic_load(&p->origin); }

void vp_render(VoicePipe *p, float *out, int count, double host, double rate) {
    if (!vp_origin(p))
        atomic_store(&p->origin, host);
    float level[4] = {0, 0, 0, 1};
    for (int j = 0; j < 3; j++)
        level[j] = atomic_load(&p->gain[j]);
    for (int i = 0; i < count; i++) {
        if (p->pos >= p->end) {
            if (!p->loop) {
                memset(out + i, 0, (count - i) * sizeof(float));
                return;
            }
            p->pos = p->start + (p->pos - p->end);
            p->next = 0;
            p->used = 0;
        }
        while (p->next < p->count && p->events[p->next].start <= p->pos) {
            if (p->used < voices && p->events[p->next].end > p->pos)
                p->active[p->used++] = p->next;
            p->next++;
        }
        float mix = 0;
        for (int j = 0; j < p->used;) {
            VoiceEvent e = p->events[p->active[j]];
            double left = (e.end - p->pos) / p->speed;
            if (left <= 0) {
                p->active[j] = p->active[--p->used];
                continue;
            }
            double t = (p->pos - e.start) / p->speed;
            float env = fmin(1, fmin(t * 160, left * 45));
            float phase = 2 * M_PI * e.hz * t;
            float wave = sinf(phase);
            if (e.lane == 1)
                wave = (wave + 0.25f * sinf(2 * phase)) * (0.5f + 0.5f * expf(-3 * t));
            mix += wave * env * e.volume * level[e.lane];
            j++;
        }
        out[i] = tanhf(mix);
        p->pos += p->speed / rate;
    }
}
