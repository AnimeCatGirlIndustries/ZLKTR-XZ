/* What minimp3 takes of string.h, compiled freestanding: the four functions the Zig
 * compiler's runtime gives every program. Ours, not minimp3's. */
#ifndef ZLKTR_MINIMP3_STRING_H
#define ZLKTR_MINIMP3_STRING_H
#include <stddef.h>
void *memcpy(void *restrict to, const void *restrict from, size_t n);
void *memmove(void *to, const void *from, size_t n);
void *memset(void *to, int byte, size_t n);
int memcmp(const void *a, const void *b, size_t n);
#endif
