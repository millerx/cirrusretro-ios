#include "nsfe.h"
#include <string.h>

static uint32_t le32(const uint8_t *b)
{
    return b[0] | ((uint32_t)b[1] << 8) | ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
}

static const char *read_text(const uint8_t *p, size_t n, cr_nsfe_tags *tags, int auth, unsigned count)
{
    unsigned i = 0;
    while (n) {
        const uint8_t *end = memchr(p, 0, n);
        if (!end) return "unterminated NSFe text";
        size_t length = (size_t)(end - p);
        if (i < count) {
            char *out = auth ? tags->auth[i] : tags->tracks[i].label;
            if (length >= 256) return "NSFe display field exceeds 255 bytes";
            memcpy(out, p, length);
        }
        ++i;
        n -= length + 1;
        p = end + 1;
    }
    return NULL;
}

const char *cr_read_nsfe(const uint8_t *bytes, size_t size, cr_music_info *info, cr_nsfe_tags *tags)
{
    static const char names[][5] = {"INFO", "BANK", "DATA", "NEND", "auth", "tlbl",
                                    "time", "fade", "plst", "psfx"};
    enum { INFO, BANK, DATA, NEND, AUTH, TLBL, TIME, FADE, PLST, PSFX };
    unsigned seen = 0, load = 0;
    size_t pos = 4;
    unsigned listed = 0;
    uint8_t included[255] = {0};
    for (unsigned i = 0; i < 255; ++i) {
        tags->tracks[i].body_ms = -1;
        tags->tracks[i].fade_ms = -1;
    }
    while (size - pos >= 8) {
        uint32_t n = le32(bytes + pos);
        const uint8_t *name = bytes + pos + 4;
        pos += 8;
        if (n > size - pos) return "truncated NSFe chunk";
        const uint8_t *p = bytes + pos;
        pos += n;
        unsigned kind = 0;
        while (kind < sizeof names / sizeof names[0] && memcmp(name, names[kind], 4))
            ++kind;
        if (kind == sizeof names / sizeof names[0]) {
            if (!memcmp(name, "regn", 4) || !memcmp(name, "mixe", 4))
                return "unsupported NSFe region or mixing override";
            if (name[0] < 'a' || name[0] > 'z') return "unsupported required NSFe chunk";
            continue;
        }
        if (seen & (1u << kind)) return "duplicate NSFe chunk";
        if (kind != INFO && !(seen & (1u << INFO))) return "NSFe INFO must precede dependent chunks";
        seen |= 1u << kind;
        switch (kind) {
        case INFO:
            if (n < 9 || n > 10 || p[1] < 0x80 || p[3] < 0x80 || p[5] < 0x80 ||
                p[6] > 3) return "unsupported NSFe INFO profile";
            if (p[7] != 0 && p[7] != 8 && p[7] != 32) return "unsupported NSFe expansion audio";
            load = p[0] | ((unsigned)p[1] << 8);
            info->track_count = p[8];
            info->default_track = n == 10 ? p[9] : 0;
            if (info->default_track >= info->track_count) return "invalid native NSFe track range";
            break;
        case BANK:
            if (!n || n > 8 || (seen & (1u << DATA))) return "invalid or late NSFe BANK chunk";
            if (!memcmp(p, "\0\0\0\0\0\0\0\0", n)) return "unsupported all-zero NSFe BANK";
            break;
        case DATA:
            /* GME maps eight initial pages. Additional bytes stay in the ROM
               bank store and can only enter the CPU window via a bank write. */
            if (!n || n > 1024u * 1024u - (load & 0xfff)) return "invalid NSFe ROM length";
            break;
        case TIME:
        case FADE:
            if (!n || n % 4 || n > 4 * 255) return "invalid NSFe timing array";
            for (unsigned i = 0; i < n / 4 && i < info->track_count; ++i) {
                uint32_t value = le32(p + 4*i);
                int32_t ms = value <= INT32_MAX ? (int32_t)value : -1;
                if (kind == TIME) tags->tracks[i].body_ms = ms;
                else tags->tracks[i].fade_ms = ms;
            }
            break;
        case PLST:
        case PSFX:
            if (!n || n > 255) return "unsupported NSFe playlist length";
            for (unsigned i = 0; i < n; ++i) {
                unsigned native = p[i];
                if (native >= info->track_count) return "invalid NSFe playlist reference";
                if (kind == PSFX) tags->sound_effect[native] = 1;
                else if (!included[native]) {
                    tags->order[listed++] = (uint8_t)native;
                    included[native] = 1;
                }
            }
            break;
        case AUTH:
        case TLBL: {
            /* Bound the upstream string-offset table as well as display text. */
            if (n > 65536) return "NSFe text chunk too large";
            const char *error = read_text(p, n, tags, kind == AUTH, kind == AUTH ? 4 : info->track_count);
            if (error) return error;
            break;
        }
        case NEND:
            /* Some writers append a second empty terminator. */
            if (size - pos == 8 && !memcmp(bytes + pos, "\0\0\0\0NEND", 8)) pos += 8;
            if (n || pos != size || !(seen & (1u << DATA))) return "invalid NSFe terminator";
            for (unsigned i = 0; i < info->track_count; ++i)
                if (!included[i]) tags->order[listed++] = (uint8_t)i;
            return NULL;
        }
    }
    return "missing NSFe terminator";
}
