#pragma once
/// Small front for the LAME MP3 encoder: 16-bit stereo in, MP3 out.
void *sl_new(int rate, int kbps);
int sl_encode(void *l, const short *pcm, int frames, unsigned char *out, int size);
int sl_flush(void *l, unsigned char *out, int size);
void sl_free(void *l);
/// How loud a song is to the ear (EBU R128 / BS.1770, in LUFS), measured while it's converted.
void *loud_new(int rate);
void loud_add(void *l, const short *pcm, int frames);
double loud_end(void *l);
