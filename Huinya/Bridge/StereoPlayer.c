#include "StereoPlayer.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>

#include "opus.h"

enum { kCapacity = 1 << 16, kFrame = 960, kMaxFrame = 5760, kFade = 240, kMinTarget = 3360, kMaxTarget = 12000 };

struct HuinyaStereo {
    OpusDecoder *decoder;
    int lastSeq;
    float pcm[kMaxFrame * 2];
    float ring[kCapacity * 2];
    atomic_uint write, read; // frames, wrap around by themselves
    // audio thread
    unsigned target;
    bool playing;
    int fade;
    unsigned waited, calm;
    float last[2];
};

static void put(HuinyaStereo *s, int frames) {
    unsigned w = atomic_load_explicit(&s->write, memory_order_relaxed);
    unsigned r = atomic_load_explicit(&s->read, memory_order_acquire);
    unsigned space = kCapacity - (w - r);
    if ((unsigned)frames > space) frames = (int)space;
    for (int i = 0; i < frames; i++) {
        unsigned at = (w + (unsigned)i) % kCapacity;
        s->ring[at * 2] = s->pcm[i * 2];
        s->ring[at * 2 + 1] = s->pcm[i * 2 + 1];
    }
    atomic_store_explicit(&s->write, w + (unsigned)frames, memory_order_release);
}

HuinyaStereo *huinya_stereo_create(void) {
    HuinyaStereo *s = calloc(1, sizeof(HuinyaStereo));
    if (!s) return NULL;
    int err = 0;
    s->decoder = opus_decoder_create(48000, 2, &err);
    if (!s->decoder) {
        free(s);
        return NULL;
    }
    s->lastSeq = -1;
    s->target = 4320;
    return s;
}

void huinya_stereo_destroy(HuinyaStereo *s) {
    if (!s) return;
    opus_decoder_destroy(s->decoder);
    free(s);
}

bool huinya_stereo_push(HuinyaStereo *s, int seq, const unsigned char *packet, int len) {
    int gap = s->lastSeq < 0 ? 0 : ((seq - s->lastSeq - 1) & 0xFFFF);
    s->lastSeq = seq;
    if (gap > 0 && gap <= 3) {
        for (int i = 0; i < gap; i++) {
            int n = opus_decode_float(s->decoder, NULL, 0, s->pcm, kFrame, 0);
            if (n > 0) put(s, n);
        }
    }
    int n = opus_decode_float(s->decoder, packet, len, s->pcm, kMaxFrame, 0);
    if (n <= 0) return false;
    put(s, n);
    return true;
}

static float tail(int i) { return i < kFade ? 1.0f - (float)(i + 1) / kFade : 0.0f; }

void huinya_stereo_pull(HuinyaStereo *s, float *left, float *right, int frames, float volume) {
    unsigned r = atomic_load_explicit(&s->read, memory_order_relaxed);
    unsigned avail = atomic_load_explicit(&s->write, memory_order_acquire) - r;
    int got = 0;
    if (!s->playing) {
        if (avail > 0) s->waited += (unsigned)frames;
        if (avail >= s->target || (avail > 0 && s->waited > s->target * 2)) {
            s->playing = true;
            s->fade = 0;
        }
    }
    if (s->playing) {
        if (avail > s->target + 7200) {
            // More than 150 ms late: jump to the present, softly.
            r += avail - s->target;
            avail = s->target;
            s->fade = 0;
        }
        got = avail < (unsigned)frames ? (int)avail : frames;
        for (int i = 0; i < got; i++) {
            unsigned at = (r + (unsigned)i) % kCapacity;
            float t = 1.0f;
            if (s->fade < kFade) t = (float)s->fade++ / kFade;
            left[i] = s->last[0] = s->ring[at * 2] * t;
            right[i] = s->last[1] = s->ring[at * 2 + 1] * t;
        }
        atomic_store_explicit(&s->read, r + (unsigned)got, memory_order_release);
    }
    if (got < frames) {
        if (s->playing) {
            if (fabsf(s->last[0]) + fabsf(s->last[1]) > 0.01f && s->target < kMaxTarget) s->target += 960;
            s->playing = false;
            s->waited = 0;
            s->calm = 0;
        }
        for (int i = got; i < frames; i++) {
            left[i] = s->last[0] * tail(i - got);
            right[i] = s->last[1] * tail(i - got);
        }
        s->last[0] = s->last[1] = 0;
    } else if ((s->calm += (unsigned)frames) > 48000 * 20) {
        s->calm = 0;
        if (s->target > kMinTarget) s->target -= 480;
    }
    for (int i = 0; i < frames; i++) {
        float l = left[i] * volume, rr = right[i] * volume;
        left[i] = l > 1 ? 1 : (l < -1 ? -1 : l);
        right[i] = rr > 1 ? 1 : (rr < -1 ? -1 : rr);
    }
}

void huinya_stereo_reset(HuinyaStereo *s) {
    atomic_store(&s->read, atomic_load(&s->write));
    s->playing = false;
    s->waited = s->calm = 0;
    s->last[0] = s->last[1] = 0;
    s->lastSeq = -1;
}
