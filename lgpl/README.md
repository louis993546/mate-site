# Mate LGPL-2.1 Compliance & Reproducible Build Scripts

This directory contains the exact reproducible Android NDK cross-compile scripts used to build the **GNU LGPL v2.1+** dynamically linked native libraries shipped in **Mate** (`mate-app` itself remains closed-source).

## Included Scripts

- `build-lgpl-ffmpeg.sh` — Builds decoder-only LGPL-2.1 shared libraries (`libavutil.so`, `libavcodec.so`, `libswresample.so`) for `arm64-v8a`, `armeabi-v7a`, `x86`, and `x86_64` with 16 KB ELF page alignment.
  - Configured with `--disable-gpl --disable-nonfree --disable-version3 --enable-shared --disable-static`.
  - Excludes `aac`, `eac3`, `truehd`, `mlp`, and `ac4` decoders.
  - Patches out DTS-HD MA lossless (`dca_xll.o`) and DTS Express (`dca_lbr.o`), and sets `core_only=1` at runtime so only Core DTS (`dca_core.o`) is active.
- `build-libass.sh` — Builds `libfribidi.so` (LGPL-2.1+, dynamically linked) and `libass.so` (ISC, with static HarfBuzz MIT & FreeType FTL archives whose symbols are hidden via `-Wl,--exclude-libs,libfreetype.a -Wl,--exclude-libs,libharfbuzz.a`).

## Pinned Upstream Source Tarballs (Mirror as GitHub Release Assets)

To satisfy LGPL-2.1 §6 source-availability obligations independent of upstream URL availability, mirror these exact tarballs as GitHub Release assets on `louis993546/mate-site`:

| Library | Version | License | Tarball | SHA-256 |
| --- | --- | --- | --- | --- |
| FFmpeg | `7.1.6` | LGPL-2.1+ | `ffmpeg-7.1.6.tar.xz` | `d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f` |
| FriBidi | `1.0.18` | LGPL-2.1+ | `fribidi-1.0.18.tar.xz` | `1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f` |
| FreeType | `2.15.0` | FTL | `freetype-2.15.0.tar.xz` | `93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5` |
| HarfBuzz | `15.2.0` | MIT | `harfbuzz-15.2.0.tar.xz` | `e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb` |
| libass | `0.17.5` | ISC | `libass-0.17.5.tar.xz` | `2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc` |

*(`.sync-hash` tracks the combined SHA-256 of `build-lgpl-ffmpeg.sh` and `build-libass.sh` from `mate-app` to detect drift.)*
