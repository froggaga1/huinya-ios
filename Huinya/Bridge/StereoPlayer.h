#pragma once

#include <stdbool.h>

/// Sound of a shared screen: opus stereo from the network -> a cushion against jitter -> the audio engine.
/// One thread pushes packets, the audio thread pulls. Same behaviour as StereoPlayer in the desktop client.
typedef struct HuinyaStereo HuinyaStereo;

HuinyaStereo *huinya_stereo_create(void);
void huinya_stereo_destroy(HuinyaStereo *s);
/// A packet from the relay. Returns false when it can't be decoded.
bool huinya_stereo_push(HuinyaStereo *s, int seq, const unsigned char *packet, int len);
/// Audio thread: always fills both channels, with silence when there is nothing to play.
void huinya_stereo_pull(HuinyaStereo *s, float *left, float *right, int frames, float volume);
/// Audio thread stopped, throw away what is left.
void huinya_stereo_reset(HuinyaStereo *s);
