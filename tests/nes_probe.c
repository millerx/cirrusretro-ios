/* Local inventory worker. One process per file, bounded PCM, no audio files. */
#include "cirrus_music.h"
#include <stdio.h>
#include <stdlib.h>
#include <inttypes.h>
#include <string.h>

int main(int argc, char **argv)
{
    int full = argc == 3 && !strcmp(argv[2], "--full-plan");
    if (argc != 2 && !full) return 2;
    size_t size = strtoul(argv[1], NULL, 10);
    if (!size || size > CR_MUSIC_MAX_BYTES) return 2;
    uint8_t *data = malloc(size);
    if (!data || fread(data, 1, size, stdin) != size) return 2;
    cr_music *music;
    const char *error = cr_music_open(data, size, &music);
    free(data);
    if (error) {
        printf("open-error\t%s\n", error);
        return 1;
    }
    cr_music_info info;
    cr_music_get_info(music, &info);
    printf("open\t%u\t%u\n", info.track_count, info.default_track);
    for (unsigned i = 0; i < info.track_count; ++i) {
        cr_track_timing timing;
        cr_music_get_timing(music, i, &timing);
        cr_playback_plan plan = cr_resolve_playback(NULL, timing, info.frame_limit);
        error = cr_music_select(music, i);
        uint64_t hash = UINT64_C(14695981039346656037);
        unsigned peak = 0, frames = 0;
        int16_t pcm[2 * CR_MUSIC_MAX_RENDER_FRAMES];
        unsigned limit = full ? plan.total_frames : 6 * CR_MUSIC_RATE;
        while (!error && frames < limit) {
            unsigned n = limit - frames;
            if (n > CR_MUSIC_MAX_RENDER_FRAMES) n = CR_MUSIC_MAX_RENDER_FRAMES;
            error = cr_music_render(music, pcm, n);
            if (error) break;
            if (full) cr_apply_playback_fade(plan, frames, pcm, n);
            for (unsigned j = 0; j < 2*n; ++j) {
                unsigned magnitude = (unsigned)abs(pcm[j]);
                if (magnitude > peak) peak = magnitude;
                hash = (hash ^ (uint16_t)pcm[j]) * UINT64_C(1099511628211);
            }
            frames += n;
        }
        printf("track\t%u\t%u\t%u\t%016" PRIx64 "\t%u\t%u\t%s\n", i, frames, peak, hash,
               plan.total_frames, plan.fade_frames, error ? error : "");
    }
    cr_music_close(music);
    return 0;
}
