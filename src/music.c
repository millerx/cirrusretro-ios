#include "cirrus_music.h"
#include "cirrus_nsf.h"
#include "vgm.h"
#include "nsfe.h"
#include <gme/gme.h>
#include <stdlib.h>
#include <string.h>

struct cr_nsf {
    Music_Emu *emu;
    cr_nsfe_tags *tags;
    cr_music_info info;
    cr_track_timing timing;
    int playing;
    unsigned frames_left, track;
};

static unsigned little16(const uint8_t *p)
{
    return p[0] | ((unsigned)p[1] << 8);
}

static const char *validate_nsf(const uint8_t *b, size_t size, size_t *engine_size)
{
    if (!b || size <= 128 || size > CR_NSF_MAX_BYTES)
        return "NSF size outside supported range";
    /* Legacy 0xff is an invalid version marker observed on otherwise v1
       flat NTSC data. Never infer v1 from arbitrary future versions. */
    int legacy = b[5] == 0xff && !memcmp(b + 112, "\0\0\0\0\0\0\0\0", 8) &&
                 !memcmp(b + 122, "\0\0\0\0\0\0", 6);
    if (memcmp(b, "NESM\x1a", 5) || (b[5] != 1 && !legacy))
        return "expected a raw NSF version 1 file";
    if (!b[6] || !b[7] || b[7] > b[6])
        return "invalid NSF track count or start track";
    if (b[123])
        return "expansion audio is outside this prototype";

    unsigned load = little16(b + 8);
    if (load < 0x8000 || little16(b + 10) < 0x8000 || little16(b + 12) < 0x8000)
        return "expected ROM load, init and play addresses";
    size_t payload = size - 128;
    size_t declared = little16(b + 125) | ((size_t)b[127] << 16);
    if (declared > payload)
        return "declared program length exceeds input";
    if (declared)
        payload = declared;
    *engine_size = 128 + payload;
    const uint8_t flat_banks[8] = {0};
    if (memcmp(b + 112, flat_banks, 8) == 0) {
        if (payload > 0x10000u - load)
            return "unbanked payload exceeds ROM address space";
    } else if (payload + (load & 0xfff) > 1024u * 1024u) {
        return "payload exceeds 256 ROM banks";
    }
    return NULL;
}

/* ID666 has no text/binary discriminator. A complete ASCII dump date in the
   fixed date slot distinguishes text from a binary date and its reserved bytes.
   Without that independent evidence, even several ASCII digits can be binary. */
static int text_spc_date(const uint8_t *date)
{
    for (unsigned i = 0; i < 10; ++i) {
        if (i == 2 || i == 5) {
            if (date[i] != '/')
                return 0;
        } else if (date[i] < '0' || date[i] > '9') {
            return 0;
        }
    }
    return date[10] == 0 || date[10] == ' ';
}

/* ASCII decimal, optionally followed by NUL/space padding. */
static int decimal_field(const uint8_t *field, unsigned size, unsigned *value)
{
    unsigned i = 0;
    *value = 0;
    while (i < size && field[i] >= '0' && field[i] <= '9') {
        *value = *value * 10 + (field[i++] - '0');
    }
    while (i < size && (!field[i] || field[i] == ' '))
        ++i;
    return i == size;
}

const char *cr_music_open(const uint8_t *bytes, size_t size, cr_music **out)
{
    if (!out)
        return "missing output handle";
    *out = NULL;
    if (!bytes || size < 4 || size > CR_MUSIC_MAX_BYTES)
        return "music file size outside supported range";

    cr_music_info info = {.frame_limit = CR_MUSIC_MAX_TRACK_FRAMES};
    cr_track_timing timing = {0};
    size_t engine_size = size;
    cr_nsfe_tags *tags = NULL;
    if (memcmp(bytes, "NESM", 4) == 0) {
        const char *error = validate_nsf(bytes, size, &engine_size);
        if (error)
            return error;
        info.format = CR_FORMAT_NSF;
        info.track_count = bytes[6];
        info.default_track = bytes[7] - 1u;
        memcpy(info.title, bytes + 14, 32);
        memcpy(info.artist, bytes + 46, 32);
        memcpy(info.copyright, bytes + 78, 32);
    } else if (!memcmp(bytes, "NSFE", 4)) {
        tags = calloc(1, sizeof *tags);
        if (!tags) return "out of memory";
        const char *error = cr_read_nsfe(bytes, size, &info, tags);
        if (error) {
            free(tags);
            return error;
        }
        info.format = CR_FORMAT_NSFE;
        memcpy(info.title, tags->auth[0], 32);
        memcpy(info.artist, tags->auth[1], 32);
        memcpy(info.copyright, tags->auth[2], 32);
    } else if (memcmp(bytes, "SNES", 4) == 0) {
        static const char signature[] = "SNES-SPC700 Sound File Data v0.30\x1a\x1a";
        if (size < 0x10180 || memcmp(bytes, signature, sizeof signature - 1) ||
            (bytes[0x23] != 0x1a && bytes[0x23] != 0x1b))
            return "expected an SPC v0.30 snapshot";
        // Only the header, APU RAM and DSP registers are needed for playback.
        // Keep optional extended metadata outside the engine's tag parser.
        engine_size = 0x10180;
        info.format = CR_FORMAT_SPC;
        info.track_count = 1;
        if (bytes[0x23] == 0x1a) {
            unsigned seconds, fade_ms;
            if (text_spc_date(bytes + 0x9e) && decimal_field(bytes + 0xa9, 3, &seconds) &&
                seconds > 0 &&
                decimal_field(bytes + 0xac, 5, &fade_ms)) {
                timing.kind = CR_TIMING_FINITE;
                timing.body_frames = (uint64_t)seconds * CR_MUSIC_RATE;
                timing.fade_frames = ((uint64_t)fade_ms * CR_MUSIC_RATE + 500) / 1000;
            }
            memcpy(info.title, bytes + 0x2e, 32);
            // Text ID666 uses a five-byte fade field; binary uses four.
            size_t artist = bytes[0xb0] < ' ' ||
                            (bytes[0xb0] >= '0' && bytes[0xb0] <= '9') ? 0xb1 : 0xb0;
            memcpy(info.artist, bytes + artist, 32);
        }
    } else if (memcmp(bytes, "Vgm ", 4) == 0) {
        const char *error = cr_validate_vgm(bytes, size, &info, &timing);
        if (error)
            return error;
        info.format = CR_FORMAT_VGM;
        info.track_count = 1;
    } else {
        return "unsupported music file signature";
    }

    cr_music *music = calloc(1, sizeof *music);
    if (!music) {
        free(tags);
        return "out of memory";
    }
    music->tags = tags;
    if (gme_open_data(bytes, (long)engine_size, &music->emu, CR_MUSIC_RATE)) {
        free(tags);
        free(music);
        return "engine could not load music file";
    }
    if (tags) {
        gme_clear_playlist(music->emu);
        if ((unsigned)gme_track_count(music->emu) != info.track_count || gme_warning(music->emu)) {
            cr_music_close(music);
            return "engine could not enumerate native NSFe subsongs";
        }
    }
    gme_ignore_silence(music->emu, 1);
    gme_set_autoload_playback_limit(music->emu, 0);
    if (info.format == CR_FORMAT_VGM && memcmp(bytes + 0x14, "\0\0\0\0", 4)) {
        gme_info_t *tag = NULL;
        if (gme_track_info(music->emu, &tag, 0)) {
            cr_music_close(music);
            return "engine could not read VGM metadata";
        }
        strncpy(info.title, tag->song, sizeof info.title - 1);
        strncpy(info.artist, tag->author, sizeof info.artist - 1);
        gme_free_info(tag);
    }
    music->info = info;
    music->timing = timing;
    *out = music;
    return NULL;
}

const char *cr_music_get_info(const cr_music *music, cr_music_info *out)
{
    if (!music || !out)
        return "missing handle or metadata buffer";
    *out = music->info;
    return NULL;
}

const char *cr_music_get_timing(const cr_music *music, unsigned track, cr_track_timing *out)
{
    if (!music || !out || track >= music->info.track_count)
        return "invalid track timing request";
    *out = music->timing;
    if (music->tags) {
        int32_t body = music->tags->tracks[track].body_ms;
        int32_t fade = music->tags->tracks[track].fade_ms;
        if (body >= 0 || fade >= 0) {
            out->kind = CR_TIMING_FINITE;
            out->body_frames = ((uint64_t)(body >= 0 ? body : 180000) * CR_MUSIC_RATE + 500) / 1000;
            out->fade_frames = ((uint64_t)(fade >= 0 ? fade : 5000) * CR_MUSIC_RATE + 500) / 1000;
        }
    }
    return NULL;
}

const char *cr_music_track_label(const cr_music *music, unsigned track)
{
    if (!music || !music->tags || track >= music->info.track_count) return NULL;
    const char *label = music->tags->tracks[track].label;
    return *label ? label : NULL;
}

int cr_music_native_at(const cr_music *music, unsigned row)
{
    if (!music || row >= music->info.track_count) return -1;
    return music->tags ? music->tags->order[row] : (int)row;
}

int cr_music_is_sound_effect(const cr_music *music, unsigned native)
{
    return music && music->tags && native < music->info.track_count && music->tags->sound_effect[native];
}

const char *cr_music_album_text(const cr_music *music, cr_album_field field)
{
    if (!music || !music->tags || (unsigned)field > CR_ALBUM_RIPPER) return NULL;
    const char *label = music->tags->auth[field];
    return *label ? label : NULL;
}

/* The C API returns static diagnostics even after a handle is closed. */
static const char *engine_error(const char *err, const char *fallback)
{
    static const char *const errors[] = {
        "Invalid bank", "Emulation error (illegal instruction)", "NSF guest work limit",
        "Unsupported MMC5 PCM", "Unsupported Sunsoft 5B noise or envelope"
    };
    if (err)
        for (size_t i = 0; i < sizeof errors / sizeof errors[0]; ++i)
            if (!strcmp(err, errors[i])) return errors[i];
    return fallback;
}

const char *cr_music_select(cr_music *music, unsigned track)
{
    if (!music || track >= music->info.track_count)
        return "track outside track range";
    const char *err = gme_start_track(music->emu, (int)track);
    if (!err) err = gme_warning(music->emu);
    music->playing = !err;
    music->track = track;
    music->frames_left = music->info.frame_limit;
    return err ? engine_error(err, "engine could not start track") : NULL;
}

const char *cr_music_render(cr_music *music, int16_t *pcm, size_t frames)
{
    if (!music || !music->playing)
        return "select a track before rendering";
    if (!pcm || !frames || frames > CR_MUSIC_MAX_RENDER_FRAMES)
        return "invalid PCM buffer or frame count";
    if (frames > music->frames_left)
        return "render exceeds remaining track duration";
    const char *err = gme_play(music->emu, (int)frames * CR_MUSIC_CHANNELS, pcm);
    if (!err) err = gme_warning(music->emu);
    if (err) {
        music->playing = 0;
        return engine_error(err, "engine error during playback");
    }
    music->frames_left -= (unsigned)frames;
    return NULL;
}

const char *cr_music_seek_step(cr_music *music, unsigned target, unsigned *position)
{
    if (!music || !music->playing || !position || target > music->info.frame_limit)
        return "invalid seek request";
    unsigned current = music->info.frame_limit - music->frames_left;
    if (target < current) {
        const char *error = cr_music_select(music, music->track);
        if (error)
            return error;
        current = 0;
    }
    unsigned frames = target - current;
    if (frames > CR_MUSIC_MAX_RENDER_FRAMES)
        frames = CR_MUSIC_MAX_RENDER_FRAMES;
    if (frames) {
        int16_t discarded[CR_MUSIC_MAX_RENDER_FRAMES * CR_MUSIC_CHANNELS];
        const char *error = cr_music_render(music, discarded, frames);
        if (error)
            return error;
    }
    *position = current + frames;
    return NULL;
}

void cr_music_close(cr_music *music)
{
    if (music) {
        gme_delete(music->emu);
        free(music->tags);
        free(music);
    }
}

/* Keep the NSF v1 entry points and metadata layout for existing clients. */
const char *cr_nsf_open(const uint8_t *bytes, size_t size, cr_nsf **out)
{
    if (!out)
        return "missing output handle";
    *out = NULL;
    if (!bytes || size < 6 || size > CR_NSF_MAX_BYTES || bytes[5] != 1 || memcmp(bytes, "NESM\x1a", 5))
        return "expected a raw NSF version 1 file";
    return cr_music_open(bytes, size, out);
}

const char *cr_nsf_get_info(const cr_nsf *nsf, cr_nsf_info *out)
{
    if (!nsf || !out)
        return "missing handle or metadata buffer";
    out->track_count = nsf->info.track_count;
    out->default_track = nsf->info.default_track;
    memcpy(out->title, nsf->info.title, sizeof out->title);
    memcpy(out->artist, nsf->info.artist, sizeof out->artist);
    memcpy(out->copyright, nsf->info.copyright, sizeof out->copyright);
    return NULL;
}

const char *cr_nsf_select(cr_nsf *nsf, unsigned track) { return cr_music_select(nsf, track); }

const char *cr_nsf_render(cr_nsf *nsf, int16_t *pcm, size_t frames)
{
    return cr_music_render(nsf, pcm, frames);
}

void cr_nsf_close(cr_nsf *nsf) { cr_music_close(nsf); }
