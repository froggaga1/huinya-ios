#include "OpusShim.h"

OpusEncoder *huinya_encoder_create(void) {
    int err = 0;
    OpusEncoder *enc = opus_encoder_create(48000, 1, OPUS_APPLICATION_VOIP, &err);
    if (!enc || err != OPUS_OK) return NULL;
    opus_encoder_ctl(enc, OPUS_SET_BITRATE(32000));
    opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY(8));
    opus_encoder_ctl(enc, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE));
    return enc;
}

int huinya_encode(OpusEncoder *enc, const float *pcm, unsigned char *out, int maxBytes) {
    return opus_encode_float(enc, pcm, 960, out, maxBytes);
}

void huinya_encoder_destroy(OpusEncoder *enc) {
    if (enc) opus_encoder_destroy(enc);
}
