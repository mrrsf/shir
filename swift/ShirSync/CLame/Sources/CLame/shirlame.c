#include "lame.h"
#include "include/shirlame.h"
void *sl_new(int rate, int kbps) {
    lame_global_flags *g = lame_init();
    if (!g) return 0;
    lame_set_num_channels(g, 2); lame_set_in_samplerate(g, rate); lame_set_out_samplerate(g, rate);
    lame_set_brate(g, kbps); lame_set_mode(g, JOINT_STEREO); lame_set_quality(g, 5);
    lame_set_bWriteVbrTag(g, 0); lame_set_write_id3tag_automatic(g, 0);
    if (lame_init_params(g) < 0) { lame_close(g); return 0; }
    return g;
}
int sl_encode(void *l, const short *pcm, int n, unsigned char *out, int size) { return lame_encode_buffer_interleaved(l, (short *)pcm, n, out, size); }
int sl_flush(void *l, unsigned char *out, int size) { return lame_encode_flush(l, out, size); }
void sl_free(void *l) { if (l) lame_close(l); }

#include <math.h>
#include <stdlib.h>
typedef struct { double b0,b1,b2,a1,a2,c0,c2,d1,d2, z[2][4]; int step,n; double sum; double *e; int count,cap; } loud;
void *loud_new(int rate) {
    loud *l = calloc(1, sizeof(loud)); if (!l) return 0;
    double K = tan(M_PI * 1681.974450955533 / rate), Q = 0.7071752369554196, Vh = pow(10, 3.999843853973347 / 20), Vb = pow(Vh, 0.4996667741545416), a = 1 + K / Q + K * K;
    l->b0 = (Vh + Vb * K / Q + K * K) / a; l->b1 = 2 * (K * K - Vh) / a; l->b2 = (Vh - Vb * K / Q + K * K) / a; l->a1 = 2 * (K * K - 1) / a; l->a2 = (1 - K / Q + K * K) / a;
    K = tan(M_PI * 38.13547087602444 / rate); Q = 0.5003270373238773; a = 1 + K / Q + K * K;
    l->d1 = 2 * (K * K - 1) / a; l->d2 = (1 - K / Q + K * K) / a; l->step = rate / 10; return l;
}
void loud_add(void *p, const short *pcm, int frames) {
    loud *l = p; if (!l) return;
    for (int i = 0; i < frames; i++) {
        for (int c = 0; c < 2; c++) {
            double *z = l->z[c], x = pcm[i * 2 + c] / 32768.0;
            double y = l->b0 * x + z[0]; z[0] = l->b1 * x - l->a1 * y + z[1]; z[1] = l->b2 * x - l->a2 * y;
            double w = y + z[2]; z[2] = -2 * y - l->d1 * w + z[3]; z[3] = y - l->d2 * w; l->sum += w * w;
        }
        if (++l->n == l->step) {
            if (l->count == l->cap) { int cap = l->cap ? l->cap * 2 : 4096; double *e = realloc(l->e, cap * sizeof(double)); if (!e) { l->n = 0; l->sum = 0; return; } l->e = e; l->cap = cap; }
            l->e[l->count++] = l->sum / l->step; l->n = 0; l->sum = 0;
        }
    }
}
double loud_end(void *p) {
    loud *l = p; if (!l) return -70;
    double gate = pow(10, (-70 + 0.691) / 10), mean = 0;
    for (int pass = 0; pass < 2; pass++) {
        double s = 0; int n = 0;
        for (int i = 0; i + 4 <= l->count; i++) { double e = (l->e[i] + l->e[i + 1] + l->e[i + 2] + l->e[i + 3]) / 4; if (e > gate) { s += e; n++; } }
        if (!n) { free(l->e); free(l); return -70; }
        mean = s / n; gate = mean / 10;
    }
    free(l->e); free(l); return -0.691 + 10 * log10(mean);
}
