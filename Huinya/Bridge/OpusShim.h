#pragma once

#include "opus.h"

/// Swift can't call the variadic opus_encoder_ctl, so the setup lives here.
/// 48 kHz mono, 96 kbit/s, complexity 10 — same as the desktop client.
OpusEncoder *huinya_encoder_create(void);
int huinya_encode(OpusEncoder *enc, const float *pcm, unsigned char *out, int maxBytes);
void huinya_encoder_destroy(OpusEncoder *enc);

/// Peak limiter (limiter.h, shared with the desktop client): pcm * volume without distortion, 5 ms of delay.
void *huinya_limiter_create(void);
void huinya_limiter_process(void *limiter, float *pcm, int count, float volume);
void huinya_limiter_destroy(void *limiter);
