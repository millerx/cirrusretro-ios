#include "cirrus_music.h"
#include <stdio.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); return 1; } } while (0)

int main(void)
{
    const unsigned rate = CR_MUSIC_RATE, limit = CR_MUSIC_MAX_TRACK_FRAMES;
    cr_track_timing unknown = {0};
    cr_track_timing finite = { .kind = CR_TIMING_FINITE, .body_frames = rate };
    cr_track_timing loop = { .kind = CR_TIMING_LOOP, .body_frames = rate / 2, .loop_frames = rate };
    cr_playback_plan plan = cr_resolve_playback(NULL, unknown, limit);
    CHECK(plan.total_frames == 185 * rate && plan.fade_frames == 5 * rate);
    plan = cr_resolve_playback(&unknown, loop, limit);
    CHECK(plan.total_frames == rate / 2 + 7 * rate && plan.fade_frames == 5 * rate);
    plan = cr_resolve_playback(&finite, loop, limit);
    CHECK(plan.total_frames == rate && !plan.fade_frames);
    plan = cr_resolve_playback(&loop, finite, rate);
    CHECK(plan.total_frames == rate && plan.fade_frames == rate);
    loop.body_frames = loop.loop_frames = UINT64_MAX;
    plan = cr_resolve_playback(NULL, loop, limit);
    CHECK(plan.total_frames == limit && plan.fade_frames == 5 * rate);
    finite.fade_frames = 5;
    plan = cr_resolve_playback(NULL, finite, limit);
    int16_t pcm[] = {9,-9, 8,-8, 8,-8, 8,-8, 8,-8, 8,-8};
    cr_apply_playback_fade(plan, rate - 1, pcm, 3);
    cr_apply_playback_fade(plan, rate + 2, pcm + 6, 3);
    const int16_t expected[] = {9,-9, 8,-8, 6,-6, 4,-4, 2,-2, 0,0};
    for (unsigned i = 0; i < 12; ++i)
        CHECK(pcm[i] == expected[i]);
    return 0;
}
