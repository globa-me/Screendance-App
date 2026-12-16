# Bundled FFmpeg (macOS)

Since 2026-12-16 the macOS app ships an FFmpeg built from source by
`scripts/build-macos-ffmpeg.mjs` instead of the prebuilt `ffmpeg-static`
binary. The prebuilt one (6.0) was configured with `--enable-nonfree`, which
FFmpeg labels "not legally redistributable" (audit A1 in
`docs/audits/2026-11-04-mac-app-store-and-bugs/README.md`). It contained no
nonfree library (no fdk-aac, no OpenSSL), so dropping the flag changes no
feature. Releases up to 1.7.8 still contain the old binary.

## What is built

- FFmpeg `n7.1.6`, x264 `stable` (commit pinned), libvpx `v1.15.2`; pins in
  `FFMPEG_SOURCES` in the script.
- arm64 only, macOS 14+, static except system libraries and frameworks
  (the script fails if anything outside `/usr/lib` or `/System` is linked).
- `--enable-gpl --disable-nonfree --disable-autodetect` plus only:
  VideoToolbox, AudioToolbox, zlib, libx264, libvpx. License: **GPLv2+**.
- The app needs: encoders `libx264`, `h264_videotoolbox`, `prores_ks`, `aac`,
  `gif`, `png`; decoder `libvpx-vp9` (WebM with alpha in
  `buildWebmToProResArgs`); built-in filters only. The script checks these.
  If code starts using another external codec (`libopus`, `libmp3lame`, ...),
  add it to the build first.

## How it is used

`npm run stage:mac-ffmpeg` (part of `build:mac:package`) runs the build
script, then copies `.tmp/ffmpeg-build/out/ffmpeg` over
`node_modules/ffmpeg-static/ffmpeg`, so `electron/ipc/ffmpeg/binary.ts` and
electron-builder packaging are unchanged. Sources/libraries are built in
`~/Library/Caches/screendance-ffmpeg-build` (override with
`SCREENDANCE_FFMPEG_BUILD_DIR`; no spaces allowed, the makefiles break on the
spaces in this project's path). A rebuild is skipped when the pins match the
stamp; `node scripts/build-macos-ffmpeg.mjs --force` rebuilds. A fresh
`npm install` restores the prebuilt binary in `node_modules` until the next
staging. The first build takes a few minutes and needs only Xcode CLT, git
and network access.

## Checked on 2026-12-16

- `-L` prints GPL v2+, no nonfree; `otool -L` shows system libs only.
- ProRes 4444 alpha (Quick Look guardrail in `AGENTS.md`): `ap4h`,
  `yuva444p12le`, vendor `FFMP`, `Lavc61.19.101`, no `apl0`, alpha plane
  varies (signalstats YMIN 256 / YMAX 3763 on a half-transparent test).
- libx264 + aac MP4, h264_videotoolbox, GIF palettegen/paletteuse work.
- `npx tsc --noEmit` and the three export test files pass.
- Not yet: a packaged app built with it, a real editor export, Finder Quick
  Look of an exported ProRes file by eye.

## App Store note

GPL (x264) conflicts with the App Store terms like AGPL does. For an App
Store build, drop libx264 (use `h264_videotoolbox` only) and `--enable-gpl`
to get an LGPL build, or avoid FFmpeg (AVFoundation/VideoToolbox cover
H.264/HEVC, ProRes 4444 alpha and AAC; ImageIO covers GIF).

GPL also requires offering the corresponding source with the binary: the
pins above identify it exactly; a source offer/notice in the app's license
notices is still missing (audit "Метаданные").
