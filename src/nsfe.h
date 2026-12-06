#ifndef CIRRUS_NSFE_H
#define CIRRUS_NSFE_H
#include "cirrus_music.h"

/* Display fields are bounded independently of the input and emulator. */
typedef struct {
    char auth[4][256];
    uint8_t order[255], sound_effect[255];
    struct {
        char label[256];
        int32_t body_ms, fade_ms;
    } tracks[255];
} cr_nsfe_tags;

const char *cr_read_nsfe(const uint8_t *data, size_t size, cr_music_info *info, cr_nsfe_tags *tags);
#endif
