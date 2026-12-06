#ifndef CIRRUS_MUSIC_H
#define CIRRUS_MUSIC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cr_nsf cr_music;
enum {
    CR_MUSIC_RATE = 44100,
    CR_MUSIC_CHANNELS = 2,
    CR_MUSIC_MAX_TRACK_SECONDS = 3600,
    CR_MUSIC_MAX_TRACK_FRAMES = CR_MUSIC_RATE * CR_MUSIC_MAX_TRACK_SECONDS,
    CR_MUSIC_MAX_BYTES = 8 * 1024 * 1024,
    CR_MUSIC_MAX_RENDER_FRAMES = 4096
};

typedef enum { CR_FORMAT_NSF, CR_FORMAT_SPC, CR_FORMAT_VGM, CR_FORMAT_NSFE } cr_format;

typedef struct {
    cr_format format;
    unsigned track_count;
    unsigned frame_limit; /* per selection, shortened for finite VGM streams */
    unsigned default_track; /* zero-based */
    char title[33], artist[33], copyright[33]; /* NUL-terminated text, up to 32 bytes */
} cr_music_info;

/* NULL means success. Errors are static strings. Serialize all calls on one
   handle (including close) on one worker or serial queue. Calls have no
   physical-thread affinity and provide no real-time guarantee.
   Open identifies the format by content and consumes the input synchronously. On success the caller owns
   *out and can release the bytes. On error *out is NULL. */
const char *cr_music_open(const uint8_t *bytes, size_t size, cr_music **out);
/* Copies metadata into caller storage, independent of the handle's lifetime. */
const char *cr_music_get_info(const cr_music *music, cr_music_info *out);

/* Native NSFe labels and full album credit fields. Owned by the handle until
   close. Missing fields and non-NSFe handles yield NULL. Indices are native,
   zero-based subsongs regardless of an embedded playlist. */
const char *cr_music_track_label(const cr_music *music, unsigned track);
/* Library display order lists each native subsong once, starting with first
   occurrence in plst, then omitted subsongs. Returns -1 for invalid rows. */
int cr_music_native_at(const cr_music *music, unsigned row);
int cr_music_is_sound_effect(const cr_music *music, unsigned native);
typedef enum { CR_ALBUM_TITLE, CR_ALBUM_ARTIST, CR_ALBUM_COPYRIGHT, CR_ALBUM_RIPPER } cr_album_field;
const char *cr_music_album_text(const cr_music *music, cr_album_field field);

/* Timing evidence in 44,100 Hz frames, independent of the decoder's render
   limit. FINITE uses body_frames and an optional authored ending fade.
   LOOP uses body_frames for the intro and loop_frames for one full lap. */
typedef enum { CR_TIMING_UNKNOWN, CR_TIMING_FINITE, CR_TIMING_LOOP } cr_timing_kind;
typedef struct {
    cr_timing_kind kind;
    uint64_t body_frames, loop_frames, fade_frames;
} cr_track_timing;

const char *cr_music_get_timing(const cr_music *music, unsigned track, cr_track_timing *out);

typedef struct {
    unsigned total_frames, fade_frames;
} cr_playback_plan;

/* The player supplies validated curated evidence when a future format supports it.
   Decoder ceilings also apply to curated plans. Raw PCM clients retain their limits. */
cr_playback_plan cr_resolve_playback(const cr_track_timing *curated, cr_track_timing detected,
                                     unsigned frame_limit);
/* Apply the plan to one rendered stereo block at its absolute frame offset. */
void cr_apply_playback_fade(cr_playback_plan plan, unsigned first, int16_t *pcm, unsigned frames);

/* Select before rendering. Selecting again restarts at frame zero.
   An out-of-range track preserves the current position and selection.
   An engine selection error requires selecting again or closing. */
const char *cr_music_select(cr_music *music, unsigned track);
/* Writes exactly frames of interleaved native-endian signed 16-bit L,R PCM
   at CR_MUSIC_RATE. Supply room for frames * CR_MUSIC_CHANNELS samples.
   Valid block size is 1..CR_MUSIC_MAX_RENDER_FRAMES. Discard the entire block
   on error. Each selection permits up to CR_MUSIC_MAX_TRACK_FRAMES (one hour).
   A block that exceeds the remaining frame_limit allowance leaves the position unchanged.
   An engine error requires selecting a track again or closing. */
const char *cr_music_render(cr_music *music, int16_t *pcm, size_t frames);
/* Seek the selected subsong to an absolute stereo frame, including frame_limit.
   Each call renders/discards at most one max-size block, restarting on rewind.
   Repeat until *position == target. Between calls the position is playable
   and the target can change. Invalid arguments preserve state. An engine
   error requires reselecting. Use on the decoder worker, outside audio callbacks. */
const char *cr_music_seek_step(cr_music *music, unsigned target, unsigned *position);
/* Check the narrower cirruspack v1 PSG profile. No allocation or emulation. */
const char *cr_check_pack_vgm(const uint8_t *bytes, size_t size);
/* Accepts NULL. Release each successful open exactly once. */
void cr_music_close(cr_music *music);

#ifdef __cplusplus
}
#endif
#endif
