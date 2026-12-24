/* Look-ahead peak limiter in plain C (shared with the iPhone app: keep ios/Huinya/Bridge/limiter.h identical).
 * Turns loud moments down smoothly instead of flattening the wave, so "200%" is louder but not raspy.
 * Adds HUINYA_LOOKAHEAD samples of delay; the output never exceeds HUINYA_CEILING. */
#pragma once

#include <math.h>
#include <string.h>

#define HUINYA_LOOKAHEAD 240 /* 5 ms at 48 kHz */
#define HUINYA_CEILING 0.89f /* -1 dB */

typedef struct HuinyaLimiter {
    float delay[HUINYA_LOOKAHEAD];
    float need[HUINYA_LOOKAHEAD + 1]; /* gain every recent sample asks for */
    float gain[HUINYA_LOOKAHEAD];     /* smoothed gain history, averaged for the output */
    double sum;
    float held;
    int at, needAt, hot;
} HuinyaLimiter;

static inline void huinya_limiter_reset(HuinyaLimiter *l) {
    int i;
    memset(l, 0, sizeof(*l));
    for (i = 0; i <= HUINYA_LOOKAHEAD; i++) l->need[i] = 1.0f;
    for (i = 0; i < HUINYA_LOOKAHEAD; i++) l->gain[i] = 1.0f;
    l->sum = HUINYA_LOOKAHEAD;
    l->held = 1.0f;
}

/* In place: x[i] * volume, limited. */
static inline void huinya_limiter_run(HuinyaLimiter *l, float *x, int n, float volume) {
    int i, k;
    for (i = 0; i < n; i++) {
        float in = x[i] * volume;
        float a = fabsf(in);
        float want = a > HUINYA_CEILING ? HUINYA_CEILING / a : 1.0f;
        float low = 1.0f, out;
        l->need[l->needAt] = want;
        if (++l->needAt > HUINYA_LOOKAHEAD) l->needAt = 0;
        if (want < 1.0f) l->hot = HUINYA_LOOKAHEAD + 1;
        if (l->hot > 0) {
            for (k = 0; k <= HUINYA_LOOKAHEAD; k++) if (l->need[k] < low) low = l->need[k];
            l->hot--;
        }
        /* down at once (the average below makes it a ramp), back up over ~150 ms */
        l->held = low < l->held ? low : l->held + (low - l->held) * 0.00014f;
        l->sum += (double)l->held - l->gain[l->at];
        l->gain[l->at] = l->held;
        out = l->delay[l->at] * (float)(l->sum / HUINYA_LOOKAHEAD);
        l->delay[l->at] = in;
        x[i] = out;
        if (++l->at == HUINYA_LOOKAHEAD) l->at = 0;
    }
}
