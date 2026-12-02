#pragma once

#include "opus.h"

/// Swift can't call the variadic opus_encoder_ctl, so the setup lives here.
/// 48 kHz mono, VOIP, 32 kbit/s, complexity 8 — same as the desktop client.
OpusEncoder *huinya_encoder_create(void);
int huinya_encode(OpusEncoder *enc, const float *pcm, unsigned char *out, int maxBytes);
void huinya_encoder_destroy(OpusEncoder *enc);
