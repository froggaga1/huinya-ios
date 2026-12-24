#include "OpusShim.h"

#include <stdlib.h>

#include "limiter.h"

OpusEncoder *huinya_encoder_create(void) {
    int err = 0;
    OpusEncoder *enc = opus_encoder_create(48000, 1, OPUS_APPLICATION_AUDIO, &err);
    if (!enc || err != OPUS_OK) return NULL;
    opus_encoder_ctl(enc, OPUS_SET_BITRATE(96000));
    opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(10));
    return enc;
}

int huinya_encode(OpusEncoder *enc, const float *pcm, unsigned char *out, int maxBytes) {
    return opus_encode_float(enc, pcm, 960, out, maxBytes);
}

void huinya_encoder_destroy(OpusEncoder *enc) {
    if (enc) opus_encoder_destroy(enc);
}

void *huinya_limiter_create(void) {
    HuinyaLimiter *l = malloc(sizeof(HuinyaLimiter));
    if (l) huinya_limiter_reset(l);
    return l;
}

void huinya_limiter_process(void *limiter, float *pcm, int count, float volume) {
    if (limiter) huinya_limiter_run(limiter, pcm, count, volume);
}

void huinya_limiter_destroy(void *limiter) { free(limiter); }
