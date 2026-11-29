#include "cirrus_music.h"
#include "cirrus_nsf.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(test) do { if (!(test)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #test); return 1; \
} } while (0)

int main(int argc, char **argv)
{
    CHECK(argc == 3);
    FILE *f = fopen(argv[1], "rb");
    CHECK(f && !fseek(f, 0, SEEK_END));
    long size = ftell(f);
    CHECK(size > 0 && size <= CR_MUSIC_MAX_BYTES + 1);
    rewind(f);
    uint8_t *data = malloc(size);
    CHECK(data && fread(data, 1, size, f) == (size_t)size && !fclose(f));
    cr_music *music = NULL;
    cr_music_info info;
    CHECK(cr_nsf_open(data, size, &music) && !music);
    if (!strcmp(argv[2], "reject")) {
        CHECK(cr_music_open(data, size, &music) && !music);
        free(data);
        return 0;
    }
    CHECK(!cr_music_open(data, size, &music));
    cr_track_timing timing;
    CHECK(!cr_music_get_timing(music, 0, &timing));
    CHECK(cr_music_get_timing(music, 1, &timing));
    if (!strcmp(argv[2], "spc")) {
        CHECK(timing.kind == CR_TIMING_UNKNOWN);
        memcpy(data + 0x9e, "01/23/2026", 10);
        const char *fields[] = {"00300125", "3  00125", "0x300125", "0030x125", "00300125"};
        for (unsigned i = 0; i < 5; ++i) {
            memcpy(data + 0xa9, fields[i], 8);
            if (i == 4)
                data[0x23] = 0x1b; /* ID666 absent */
            cr_music *tagged = NULL;
            CHECK(!cr_music_open(data, size, &tagged));
            CHECK(!cr_music_get_timing(tagged, 0, &timing));
            CHECK(timing.kind == (i <= 1 ? CR_TIMING_FINITE : CR_TIMING_UNKNOWN));
            if (i <= 1) {
                CHECK(timing.body_frames == 3 * CR_MUSIC_RATE);
                CHECK(timing.fade_frames == 5513);
            }
            cr_music_close(tagged);
        }
        /* Binary seconds 0x003031 spell ASCII "10" with NUL padding. */
        data[0x23] = 0x1a;
        memset(data + 0x9e, 0, 0xd1 - 0x9e);
        data[0xa9] = 0x31;
        data[0xaa] = 0x30;
        cr_music *ambiguous = NULL;
        CHECK(!cr_music_open(data, size, &ambiguous));
        CHECK(!cr_music_get_timing(ambiguous, 0, &timing));
        CHECK(timing.kind == CR_TIMING_UNKNOWN);
        CHECK(cr_resolve_playback(NULL, timing, CR_MUSIC_MAX_TRACK_FRAMES).total_frames == 185 * CR_MUSIC_RATE);
        cr_music_close(ambiguous);
    } else if (!strcmp(argv[2], "dac")) {
        CHECK(timing.kind == CR_TIMING_LOOP && timing.body_frames == 0 && timing.loop_frames == 80);
    } else {
        CHECK(timing.kind == CR_TIMING_FINITE && timing.body_frames == CR_MUSIC_RATE);
    }
    free(data); /* GME owns all bytes needed for subsequent starts and loops. */
    CHECK(!cr_music_get_info(music, &info));
    CHECK(info.track_count == 1 && info.default_track == 0);
    int spc = !strcmp(argv[2], "spc");
    int dac = !strcmp(argv[2], "dac");
    int fm = !strcmp(argv[2], "fm");
    CHECK(info.format == (spc ? CR_FORMAT_SPC : CR_FORMAT_VGM));
    CHECK(!strcmp(info.title, spc ? "BRR pulse" : (dac || fm) ? "" : "PSG pulse"));
    CHECK(!strcmp(info.artist, (dac || fm) ? "" : "Cirrus test"));
    CHECK(info.frame_limit == (spc || dac ? CR_MUSIC_MAX_TRACK_FRAMES : 44100));
    int16_t first[8192], replay[8192];
    CHECK(cr_music_render(music, first, 4096));
    CHECK(!cr_music_select(music, 0));
    CHECK(!cr_music_render(music, first, 4096));
    CHECK(!cr_music_select(music, 0));
    CHECK(!cr_music_render(music, replay, 1024));
    CHECK(cr_music_select(music, 1));
    CHECK(!cr_music_render(music, replay + 2048, 3072));
    CHECK(!memcmp(first, replay, sizeof first));
    int crossings = 0;
    for (size_t i = 2; i < 8192; i += 2)
        crossings += first[i-2] < 0 && first[i] >= 0;
    CHECK(crossings >= 35 && crossings <= 55); /* BRR tone, 500 Hz */
    if (!spc && !dac) {
        unsigned remaining = info.frame_limit - 4096;
        while (remaining > 4096) {
            CHECK(!cr_music_render(music, replay, 4096));
            remaining -= 4096;
        }
        CHECK(!cr_music_render(music, replay, remaining));
        CHECK(cr_music_render(music, replay, 1));
        CHECK(!cr_music_select(music, 0));
    }
    cr_music_close(music);
    return 0;
}
