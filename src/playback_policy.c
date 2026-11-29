#include "cirrus_music.h"

static unsigned bounded(uint64_t frames, unsigned limit)
{
    return frames < limit ? (unsigned)frames : limit;
}

static int has_timing(cr_track_timing t)
{
    return (t.kind == CR_TIMING_FINITE && t.body_frames > 0) ||
           (t.kind == CR_TIMING_LOOP && t.loop_frames > 0);
}

cr_playback_plan cr_resolve_playback(const cr_track_timing *curated, cr_track_timing detected,
                                     unsigned frame_limit)
{
    cr_track_timing t = curated && has_timing(*curated) ? *curated : detected;
    unsigned limit = bounded(frame_limit, CR_MUSIC_MAX_TRACK_FRAMES);
    unsigned fade = bounded(5 * CR_MUSIC_RATE, limit);
    unsigned body;
    if (t.kind == CR_TIMING_FINITE && t.body_frames) {
        body = bounded(t.body_frames, limit);
        fade = bounded(t.fade_frames, limit - body);
    } else if (t.kind == CR_TIMING_LOOP && t.loop_frames) {
        unsigned intro = bounded(t.body_frames, limit);
        uint64_t two_laps = 2ULL * bounded(t.loop_frames, limit);
        body = bounded(intro + two_laps, limit - fade);
    } else {
        body = bounded(180 * CR_MUSIC_RATE, limit - fade);
    }
    return (cr_playback_plan){body + fade, fade};
}

void cr_apply_playback_fade(cr_playback_plan plan, unsigned first, int16_t *pcm, unsigned frames)
{
    if (!plan.fade_frames || plan.fade_frames > plan.total_frames || first >= plan.total_frames)
        return;
    frames = bounded(frames, plan.total_frames - first);
    unsigned start = plan.total_frames - plan.fade_frames;
    unsigned i = first < start ? start - first : 0;
    /* Unity at fade onset, exact digital silence on the last sourced frame. */
    unsigned denominator = plan.fade_frames > 1 ? plan.fade_frames - 1 : 1;
    for (; i < frames; ++i) {
        int64_t gain = plan.total_frames - 1 - (first + i);
        for (unsigned ch = 0; ch < CR_MUSIC_CHANNELS; ++ch) {
            int16_t *sample = &pcm[i * CR_MUSIC_CHANNELS + ch];
            *sample = (int16_t)(*sample * gain / denominator);
        }
    }
}
