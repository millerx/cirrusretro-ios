#include "cirrus_music.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "line %d: %s\n", __LINE__, #x); return 1; } } while (0)

int main(int argc, char **argv)
{
    CHECK(argc == 2);
    FILE *in = fopen(argv[1], "rb");
    unsigned char bytes[1024];
    CHECK(in);
    size_t size = fread(bytes, 1, sizeof bytes, in);
    CHECK(feof(in) && !fclose(in));
    cr_music *music = NULL;
    CHECK(!cr_music_open(bytes, size, &music));
    memset(bytes, 0, size);
    cr_music_info info;
    CHECK(!cr_music_get_info(music, &info));
    CHECK(info.format == CR_FORMAT_NSFE && info.track_count == 2 && info.default_track == 1);
    CHECK(cr_music_native_at(music, 0) == 1 && cr_music_native_at(music, 1) == 0);
    CHECK(cr_music_native_at(music, 2) == -1);
    CHECK(!strcmp(cr_music_album_text(music, CR_ALBUM_RIPPER), "Fixture author"));
    for (unsigned i = 0; i < 2; ++i) {
        CHECK(!strcmp(cr_music_track_label(music, i), i ? "High" : "Low"));
        cr_track_timing timing;
        CHECK(!cr_music_get_timing(music, i, &timing));
        cr_playback_plan plan = cr_resolve_playback(NULL, timing, info.frame_limit);
        CHECK(plan.total_frames == (i ? 180 : 3) * CR_MUSIC_RATE);
        CHECK(plan.fade_frames == (i ? 0 : CR_MUSIC_RATE));
        CHECK(!cr_music_select(music, i));
        int crossings = 0, previous = 0;
        for (unsigned pos = 0; pos < 3 * CR_MUSIC_RATE;) {
            int16_t pcm[1024 * 2];
            unsigned n = 3 * CR_MUSIC_RATE - pos;
            if (n > 1024) n = 1024;
            CHECK(!cr_music_render(music, pcm, n));
            cr_apply_playback_fade(plan, pos, pcm, n);
            for (unsigned j = 0; j < n; ++j) {
                int sample = pcm[j*2];
                CHECK(sample == pcm[j*2+1]);
                if (pos+j >= CR_MUSIC_RATE/2 && pos+j < CR_MUSIC_RATE*3/2)
                    crossings += previous <= 0 && sample > 0;
                previous = sample;
            }
            pos += n;
            if (pos == plan.total_frames) CHECK(pcm[2*n-2] == 0);
        }
        printf("native %u: %d Hz during full-level window\n", i, crossings);
        CHECK(i ? (crossings >= 870 && crossings <= 885) : (crossings >= 437 && crossings <= 444));
    }
    cr_music_close(music);
    return 0;
}
