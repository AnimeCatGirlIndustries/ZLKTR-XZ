# Spleen 8x16, vendored

The face the deck's screen sets its text in (`src/deck/scene/face.zig`): a monospaced
bitmap face, 8 pixels across and 16 tall, by Frederic Cambus, under the BSD 2-Clause
licence.

- From: https://github.com/fcambus/spleen, release `2.3.0`
  (`spleen-2.3.0.tar.gz`, SHA-256
  `7b5729aaa8378e9987eccdb98c644180a875dcc22ee7258d8be3791238b87a02`).
- `LICENSE`: that release's, as it is, SHA-256
  `f33fe8679d5b2abecc4f1313ce6c6bfa58262964de5f7bca146596a7318047af`.
- `spleen-8x16-latin1.bdf`: that release's `spleen-8x16.bdf` (SHA-256
  `3be74111b39d48647a9a944528bd0bfaf0b926817cf85ff3746658c3f7532147`) cut to the glyphs
  of U+0020 to U+007E and U+00A0 to U+00FF, which is what a face of the drawing library holds
  (`src/draw/text.zig`, the first 256 code points), its header and every glyph kept as
  they are and `CHARS` counting what is left: 191 glyphs. SHA-256
  `e18fb667470779e04c863de75332a7510ee1632cf1e52c2cce70e3259fd48a91`.

The cut, from the release's directory:

```sh
awk '
/^CHARS /{ hold=1; next }
hold==0 { print; next }
/^STARTCHAR/{ buf=$0 "\n"; inchar=1; next }
inchar { buf=buf $0 "\n"; if ($1=="ENCODING") enc=$2; if ($1=="ENDCHAR") { inchar=0; if ((enc>=32 && enc<=126) || (enc>=160 && enc<=255)) { out=out buf; n++ } } next }
/^ENDFONT/{ printf "CHARS %d\n%s", n, out; print; next }
' spleen-8x16.bdf > spleen-8x16-latin1.bdf
```

It is embedded in the deck's library (`zbuild/program.zig`, the import `spleen`) and read
at compile time by `src/deck/scene/face.zig` alone, into the face's glyphs and its page. A
new release is taken by cutting its `spleen-8x16.bdf` the same way, replacing `LICENSE`
with its own, and writing the hashes here.
