/* minimp3, vendored: the one unit that compiles it, into the deck's library only, called
 * from src/deck/codec/mp3.zig only. MPEG Layer III alone, samples out as floats. Compiled
 * freestanding: what it takes of a C library (memcpy, memmove, memset, memcmp) is the Zig
 * compiler's runtime's, declared by include/string.h. vendor/minimp3/README.md says where
 * it comes from. */
#define MINIMP3_IMPLEMENTATION
#define MINIMP3_ONLY_MP3
#define MINIMP3_FLOAT_OUTPUT
#include "minimp3.h"
