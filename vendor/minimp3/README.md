# minimp3, vendored

The MP3 decoder the deck's loader uses (Colin, 2026-11-23: "a small vendored public-domain
C decoder"; the coordinator accepted minimp3 the same day).

- From: https://github.com/lieff/minimp3, commit `48e3a085f0e1a99446b34614e1e7f17f09dc2e82`.
- `minimp3.h`: that commit's file as it is, SHA-256
  `eb4b44812cfe77a358aa1820462cc877473a8d97206009ebecd18b60a123875a`.
- `LICENSE`: that commit's, CC0 1.0 Universal, SHA-256
  `6a1ee543e5282cd9061881edf462e6fdab181f328da71fc2c9a6950a80e94d01`.
- Ours: `minimp3.c` (the unit that compiles it: Layer III alone, float samples), and
  `include/string.h` and `include/stdlib.h`, which stand in for the C library's: it is
  compiled freestanding, and what it takes of one (`memcpy`, `memmove`, `memset`, `memcmp`)
  is the Zig compiler's runtime's.

It is compiled into the deck's library (zbuild/program.zig) and the decoders' check
(zbuild/encoded.zig) and called from `src/deck/codec/mp3.zig` alone. A new commit is taken
only by replacing `minimp3.h` and `LICENSE` with that commit's and writing its hash and
theirs here.
