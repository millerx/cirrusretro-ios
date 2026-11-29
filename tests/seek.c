#include "cirrus_music.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "%s:%d: %s\n", argv[1], __LINE__, #x); return 1; } } while (0)
enum { window = 512, points = 8 };

int main(int argc, char **argv)
{
    CHECK(argc == 3);
    FILE *file = fopen(argv[1], "rb");
    CHECK(file && !fseek(file, 0, SEEK_END));
    long size = ftell(file);
    rewind(file);
    uint8_t *bytes = malloc(size);
    CHECK(bytes && fread(bytes, 1, size, file) == (size_t)size && !fclose(file));
    cr_music *reference = NULL, *seeker = NULL;
    CHECK(!cr_music_open(bytes, size, &reference));
    CHECK(!cr_music_open(bytes, size, &seeker));
    free(bytes);
    cr_music_info info;
    CHECK(!cr_music_get_info(reference, &info));
    cr_track_timing timing;
    unsigned track = info.track_count > 1 ? (info.default_track + 1) % info.track_count : 0; /* exercise non-default NSF pitch */
    CHECK(!cr_music_get_timing(reference, track, &timing));
    cr_playback_plan plan = cr_resolve_playback(NULL, timing, info.frame_limit);
    unsigned end = plan.total_frames;
    CHECK(end == (unsigned)strtoul(argv[2], NULL, 10));
    unsigned fade = end - plan.fade_frames;
    unsigned at[points] = {0, 937, end / 2 + 7, end - window,
                            fade > window ? fade - window : 0,
                            fade < end ? fade : end - window,
                            timing.kind == CR_TIMING_LOOP ? (unsigned)timing.body_frames : 139,
                            timing.kind == CR_TIMING_LOOP ? (unsigned)(timing.body_frames + timing.loop_frames) : 811};
    int16_t expected[points][window * 2], buf[CR_MUSIC_MAX_RENDER_FRAMES * 2];
    CHECK(!cr_music_select(reference, track));
    for (unsigned pos = 0; pos < end;) {
        unsigned n = end - pos;
        if (n > CR_MUSIC_MAX_RENDER_FRAMES) n = CR_MUSIC_MAX_RENDER_FRAMES;
        CHECK(!cr_music_render(reference, buf, n));
        for (unsigned i = 0; i < points; ++i) {
            unsigned left = pos > at[i] ? pos : at[i];
            unsigned right = pos + n < at[i] + window ? pos + n : at[i] + window;
            if (left < right)
                memcpy(expected[i] + 2 * (left - at[i]), buf + 2 * (left - pos),
                       (right - left) * 2 * sizeof(*buf));
        }
        pos += n;
    }
    cr_music_close(reference);
    unsigned pos = 0;
    CHECK(cr_music_seek_step(seeker, 0, &pos));
    CHECK(!cr_music_select(seeker, track));
    CHECK(cr_music_seek_step(seeker, info.frame_limit + 1, &pos));
    /* Replace distant targets before the previous target is reached. */
    for (unsigned i = 0; i < 200; ++i) {
        CHECK(!cr_music_seek_step(seeker, i % 2 ? end : 19, &pos));
        CHECK(pos <= CR_MUSIC_MAX_RENDER_FRAMES + 19);
    }
    const unsigned order[] = {3, 0, 2, 1, 4, 5, 6, 7, 3};
    clock_t began = clock(), slowest = 0;
    for (unsigned j = 0; j < sizeof order / sizeof *order; ++j) {
        unsigned i = order[j];
        clock_t start = clock();
        do {
            CHECK(!cr_music_seek_step(seeker, at[i], &pos));
        } while (pos != at[i]);
        clock_t cost = clock() - start;
        if (cost > slowest) slowest = cost;
        CHECK(!cr_music_render(seeker, buf, window));
        CHECK(!memcmp(expected[i], buf, sizeof expected[i]));
        int audible = 0;
        for (unsigned s = 0; s < window * 2; ++s) audible |= buf[s];
        CHECK(audible);
    }
    CHECK(!cr_music_seek_step(seeker, end, &pos) && pos == end);
    if (end == info.frame_limit) CHECK(cr_music_render(seeker, buf, 1));
    printf("%u frames, nine seeks in %.1f ms CPU, slowest %.1f ms\n", end,
           1000.0 * (clock() - began) / CLOCKS_PER_SEC, 1000.0 * slowest / CLOCKS_PER_SEC);
    cr_music_close(seeker);
    return 0;
}
