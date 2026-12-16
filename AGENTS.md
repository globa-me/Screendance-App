# Agent Notes

## Renamed to Screendance Legacy — 1.8.0 (2026-12-16)

This Electron app is now **Screendance Legacy** (`docs/releases/v1.8.0.md`).
The name "Screendance App" belongs to the native Swift rewrite in
`../ScreendanceApp` (clean room: do not copy code/assets from here into it).
Bundle id `dev.screendance.app` and the data folder
`~/Library/Application Support/Screendance App` are intentionally unchanged
(`electron/appPaths.ts`, `cli/client.ts`). Older notes below say "Screendance
App" for this app; that is history.

The bundled FFmpeg is built from source without nonfree
(`scripts/build-macos-ffmpeg.mjs`, `docs/releasing/ffmpeg.md`); the prebuilt
ffmpeg-static binary is no longer shipped.

## Intel (x64) support discontinued — 2026-11-03

The owner discontinued macOS Intel support. 1.7.1 is the last x64 release and
stays published as is. Build, test and release **arm64 only**; do not build,
smoke-test, notarize, fix or document x64 again, and do not suggest it. The
committed `electron/native/bin/darwin-x64/*` helpers are frozen at 1.7.1 and are
not rebuilt. Universal pieces that cost nothing (staged universal FFmpeg, the
universal `Contents/MacOS/screendance` launcher and its test) were left as is.
Windows/Linux x64 jobs in `.github/workflows` are upstream Recordly leftovers,
not Intel Mac support.

## Audit 2026-11-04 (bugs + Mac App Store)

`docs/audits/2026-11-04-mac-app-store-and-bugs/README.md` lists open security
bugs (extension sandbox bypass, renderer-controlled exec/write/read paths, media
server CORS), quit/recording races, and MAS blockers (nonfree FFmpeg still in
1.7.1, AGPL rights, Apple-looking wallpapers, AX/uiohook, extensions). Nothing
from it is fixed except B1–B5 (security; see its status table). Keep these
boundaries: renderer writes only to `approveWriteDestination` targets, reads via
`isRendererReadablePath` (also enforced on every `file://` request by
`electron/fileAccessGuard.ts`, needed because HUD/editor use `webSecurity:false`),
media-server URLs need the per-launch token, custom Whisper executables must be
trusted via the main dialog, and renderer/project-supplied paths are approved only
if they are media files. Extensions are NOT isolated (B1 open); installing one
needs the main-process confirmation. Update that file when items are resolved.
Export cancel (B17, fixed): never close a WebCodecs encoder/decoder without
waking whoever awaits its output (`close()` fires no callback). Keep
`StreamingVideoDecoder.wakeActiveDecode`, `notifyEncodeCapacityAvailable()` in
`ModernVideoExporter.cancel()/cleanup()` and the bounded UI wait in
`handleCancelExport`.

## 1.7.0 work in progress (branch `screendance/v1.7.0`)

Read `docs/releases/v1.7.0.md` first: source thumbnails, paused-only live
capture changes (`switch_source`/`set_microphone` helper commands, letterboxed
source + `cursorContentViewport`, canvas webcam compositor + `webcam.hiddenRanges`),
content-anchored `highlight` annotations (source-frame percentages, drawn in
the camera container), last-wallpaper reuse and the HUD hit-zone fix. CLI/MCP
now has 85 commands (`recording.adjust`). The dual-arch 1.7.0 release is built,
notarized, stapled and verified in `release/notarized-v1.7.0` and published as GitHub release v1.7.0;
the notarized arm64 app is installed in /Applications, 1.5.0 backup was removed on 2026-11-05 (see cleanup below). Never modify/re-sign those bundles. Keep highlights out of screen-space
annotation paths and hidden ranges out of presets.

## 1.7.1 fixes after 1.7.0

Read `docs/releases/v1.7.1.md`: a closed recorded window now pauses the
take (helper `SOURCE_UNAVAILABLE_PAUSED`, resume refused until a new source),
recovery runs for every interruption, unsaved-changes prompt before opening,
one mic sidecar per role, and File → Open Video… / Projects "Open video…".
1.7.1 is built, notarized and verified in `release/notarized-v1.7.1`, published
as GitHub release v1.7.1 and installed (arm64) in /Applications. Never
modify/re-sign those bundles.

Disk cleanup 2026-11-13: the local folders `release/notarized-v1.7.0` and
`release/notarized-v1.7.1` were deleted to free space. Their notarized
ZIP/DMG artifacts remain available from GitHub releases v1.7.0 and v1.7.1;
only `release/notarized-v1.7.2` is kept locally.

## 1.7.2 local release (not published)

Read `docs/releases/v1.7.2.md`: security fixes B1–B5 plus the export-cancel
fix B17. Built, notarized and verified in `release/notarized-v1.7.2` and
installed (arm64) in /Applications on 2026-11-04; NOT published on GitHub (no
tag/release). Never modify/re-sign those bundles. To publish, follow the 1.7.1
publication steps in `docs/releases/v1.7.1.md`.

## 1.7.3 release (2026-11-16)

Read `docs/releases/v1.7.3.md`. Built, notarized and verified in
`release/notarized-v1.7.3`, installed (arm64) in /Applications and published
as GitHub release v1.7.3 (includes the unpublished 1.7.2 fixes). Never
modify/re-sign those bundles. Changes in 1.7.3:

- HUD hide: with the floating camera preview visible, "hide" folds only the
  control bar into a small pill (`hudBarCollapsed` in `LaunchWindow.tsx`);
  the window is minimized only when no preview is shown. Main sends
  `hud-overlay-expand-bar` on tray/dock show to unfold it.
- Floating camera preview: S/M/L size (128/192/288px, remembered in
  localStorage `screendance.hud.webcamPreviewSize`, see
  `floatingWebcamPreview.ts`) and collapse to a 44px camera button. The
  preview container carries `launch-theme` so its surface/border variables
  resolve (otherwise the collapsed button is transparent).
- Continuity Camera drops: on 2026-11-16 the macOS log showed the wireless
  iPhone link failing (RTCP errors, `kCMContinuityCaptureEventRemoteClientDisconnect`)
  and a 14 s frozen span in the webcam file — an OS/wireless issue. The
  compositor now reports a camera track `ended` (`onCameraEnded`) and
  `useScreenRecorder.reconnectWebcamCamera` reopens the same device (20×1.5 s).
  A muted/frozen-but-not-ended track cannot be fixed by the app; a USB cable
  to the iPhone is the reliable option.
- Presets no longer own app-wide preferences: applying a preset ignores
  `autoApplyFreshRecordingAutoZooms`, new-zoom defaults, last manual focus and
  Whisper paths (fields stay in old snapshots for compatibility). Fresh videos
  read `loadEditorPreferences().autoApplyFreshRecordingAutoZooms`.
- Timeline: "Remove all zooms" toolbar button (one undo step, 8 s toast with Undo);
  short non-clip/audio items get a centred 44px minimum hit width
  (`TIMELINE_ITEM_MIN_HIT_WIDTH_PX`, must exceed `resizeHandleWidth` 28).
- Manual check 2026-11-16 (`npm run dev`): HUD fold/unfold, preview S/M/L and
  collapse, remove-all + undo and moving a short zoom on a 6:20 video all work.
  A dev Electron started from an agent gets no camera frames (TCC attributes
  it to the agent, which lacks the camera entitlement); the HUD is visible in
  screenshots only with `hud-overlay-settings.json` `hiddenFromCapture:false`.

## Webcam written to disk during the take (2026-12-09, unreleased)

On 2026-12-09 a 1 h 04 min take (`recording-1796812996931`) kept screen + mic
but lost the whole webcam: the HUD renderer buffered every MediaRecorder chunk
in memory and sent one ~3.9 GB ArrayBuffer (8 Mbit/s) via `store-recorded-video`
at stop, which failed; the editor showed "Запись готова с ограничениями". The
buffer died with the HUD window, so that footage is unrecoverable.

Fix (branch `screendance/window-close-pause`; built and notarized as local
1.7.4 in `release/notarized-v1.7.4`, see `docs/releases/v1.7.4.md`; installed
in /Applications on 2026-12-09; not published on GitHub; never modify/re-sign those bundles): MP4
webcam chunks are appended to `recording-<ts>-webcam.mp4` as they arrive —
renderer `src/hooks/streamingRecordingWriter.ts` (lazy open on first chunk,
ordered queue, `finish()` still writes chunks queued before it, `abort()` on
cancel deletes the file) and main `electron/ipc/recording/streamingFileWriter.ts`
(IPC `recording-stream-open/append/close/abort`; only
`recording-<digits>-webcam.(mp4|webm)` in the recordings dir, opened `wx`, never
overwrites; close runs the same `finalizeStoredVideo` as `store-recorded-video`).
A failed append keeps the part already written and adds an "incomplete" warning.
WebM (non-mac fallback) still uses the in-memory path because it needs
`fixWebmDuration` over the whole blob. Covered by unit tests only; a real
long take with a camera has not been recorded with this build yet (an agent-run
dev Electron gets no camera frames, see 1.7.3 notes).

## Webcam resolution (1.7.5–1.7.7, 2026-12-09, local, not on GitHub)

Read `docs/releases/v1.7.7.md` (and v1.7.5/v1.7.6 for history). Rules:
the camera is opened only in a native full-frame mode (`buildWebcamConstraints`:
ideal 1920×1440, `resizeMode: "none"`), identically by the HUD preview and the
recorder (Chromium/macOS shares one format per device, first opener wins).
Never request a smaller camera mode: non-native sizes come back as a Chromium
centre crop, which zoomed the iPhone image in 1.7.5–1.7.6. The HUD popover's
resolution selector (pre-take, localStorage `screendance.hud.webcamResolution`,
default 4:3 1280×960) only sets the compositor's output size and bitrate
(12 Mbit/s for 1920-wide, else 8).

## Editor preview audio silent until restart (2026-12-10, source only)

On 2026-12-10 the editor played no sound for the take `РЕКЛАМА 10 12` until the
app was restarted (output was AirPods Pro via Bluetooth). Source/mic preview
audio plays through plain `HTMLAudioElement`s, but `useAudioPreviewSync` still
awaited `AudioContext.resume()` before every `play()` although nothing was
routed through Web Audio since the pitch fix (commit 4c1a6317). After an
output-device change that promise can stay pending (Chromium "interrupted"
context), and the shared pending promise blocked every later Play. The unused
AudioContext/master gain were removed; elements now play directly. Guarded by
`useAudioPreviewSync.test.ts` (source-level, Vitest has no DOM). Not yet in a
build; not verified with a real AirPods switch.

## Microphone drifting ahead of video on long takes (2026-12-15, local 1.7.8)

The take `РЕКЛАМА 10 12` (`recording-1796827821575`, 50 min) had the voice
ahead of the picture, growing towards the end (~0.5 s by minute 45; measured by
cross-correlating mouth motion in the webcam with mic loudness, same in the
source files and the export, so export/preview are not the cause). Cause: the
native helper writes mic (and system audio) through AVAssetWriter, which writes
samples back to back and IGNORES timestamp gaps (verified with a test writer:
10 s of audio with 1 s of gaps came out 10.05 s). The mic's sample clock ran
~135–150 ppm slow against the host clock (mic files of all long takes are short
by the same ratio: −0.35 s/50 min, −0.5 s/65 min), and lost buffers
(`isReadyForMoreMediaData == false`) also shifted everything after them.

Fix: `electron/native/AudioTimelineCorrector.swift` (compiled into
`recordly-screencapturekit-helper`; `scripts/build-native-helpers.mjs` stages
the recorder as `main.swift` plus `extraSources`). Every audio buffer is planned
against the written sample count: drift within ±15 ms is absorbed by resampling
the buffer by ≤1 frame per 256 (inaudible), larger gaps get silence, overlaps
are trimmed; written buffers get contiguous timestamps. At stop the helper
prints `AUDIO_TIMELINE {...}` per track, logged by main to `screendance.log`
as `[native-capture] AUDIO_TIMELINE`. Tests: `npm run test:native-audio`
(includes an end-to-end AVAssetWriter check). Not verified with a real long take
yet: check the `AUDIO_TIMELINE` line (expect `stretchedInFrames` ≈ 0.00014 ×
seconds × 48000 for this mic) and lip sync after the next 30+ min recording.
A constant ~0.1 s webcam lag (camera pipeline) may remain; it does not grow.

Built, notarized (app + DMG), finalized and installed as local 1.7.8 on
2026-12-15 (`release/notarized-v1.7.8`, `docs/releases/v1.7.8.md`; not on
GitHub; never modify/re-sign those bundles).

The existing take was repaired by hand: its mic was resampled by 145 ppm
(`asetrate=47993.041,aresample=48000`, `aac_at`); the original is kept as
`recording-1796827821575.mic-original-before-drift-fix.m4a` in the recordings
folder. The already exported `~/Downloads/рекл старт.mp4` still has the drift.

## CLI/MCP automation

Stages 1–6 are implemented in source for 1.6.0: 84 commands registered through
`shared/automation.ts` and the editor/job/system contracts. Read
`docs/automation/README.md`, `coverage.md` and `validation.md` before extending it.
Both arm64/x64 apps passed all 16 packaged scenarios with bundled CLI/MCP; x64
ran via Rosetta on this Apple Silicon Mac. Both apps/DMGs are G2 signed, notarized,
stapled and Gatekeeper-verified; post-staple ZIP/mounted-DMG QA and all nine final
checksums passed. The local 1.6.0 build is not published/installed over the user
app. Read `docs/releases/v1.6.0.md`, automation validation and release-signing
notes before changing artifacts. Never modify/re-sign a notarized bundle in place.

The live editor owns persisted state. Use `editor.get` snapshots, revision and
`documentId`; mutations share the UI document controller/full undo history and
require the expected revision. Pass expected document identity when available.
Validate/prepare the entire batch before committing once; source-media coordinates
and clip display spans differ with speed. Path-based saves use main-only prepared
targets and atomic writes. Only the captured persisted snapshot becomes the saved
baseline; later edits stay dirty. Preserve legacy project migration, session
cursor override, current webcam media/offset and preset semantics below.

Export/caption/model jobs are app-owned, durable and independent of MCP clients.
Freeze document/export/source-audio/media state before work; use the dedicated
frozen export renderer. Per-clip audio maps must not depend on current selection.
Caption application checks originating document ID/source/revision and enables
captions atomically. Restart marks unfinished jobs interrupted; retry is explicit.
Do not auto-retry ambiguous mutations or overwrite a competing output. Keep the
retained finished artifact available when publication fails, for `export.save`.

Recorder controls must reuse the complete `useScreenRecorder` pipeline, including
mic/webcam finalization/recovery, rather than native capture IPC alone. Keep the
HUD alive after editor handoff. Stop/recover reconcile an existing editor; inspect
`editor.opened` and warnings. Countdown cancellation settles start even while its
window loads. Native start returns its owned path; discard-stop preserves prior
project context and deletes only that take. Automation launches disable passive
mic/camera previews/prompts; explicit start/permission requests may acquire devices.

System commands reuse direct services/narrow renderer bridges, never arbitrary
IPC/JS evaluation. Preferences and declared extension settings synchronize live
windows. Preserve transactional extension install/rollback, trusted marketplace
archive checks and typed registered setting validation. Hidden marketplace admin
review endpoints are outside the app-user contract. Close/quit/update installation
must inspect live dirty/loading/saving/export/caption/recording/job state.

The host is opt-in (`--automation` or `SCREENDANCE_AUTOMATION=1`); development uses
`npm run dev:automation`. Build the Node22+ development bundle using
`npm run build:automation`. The packaged universal native launcher at
`Contents/MacOS/screendance` runs the bundled Electron runtime without external
Node; `install` creates only its own user symlink and `setup` prints client
registration commands without applying them. Only arm64 is maintained.

Real smoke uses generated media and isolated profiles: `npm run smoke:automation`
and `node scripts/smoke-automation-upgrade.mjs`. Packaged smoke uses
`SCREENDANCE_SMOKE_APP=/absolute/path/App.app` with restricted CLI/MCP PATH;
x64 on this Apple Silicon Mac is Rosetta evidence, not physical Intel coverage.
Never use a person's live profile/projects or log/commit endpoint tokens. Claude
MCP-only connection/discovery was verified at the user's choice without login;
model-driven Claude calls were not tested. Upgrade caption smoke uses an explicitly
fake speech runtime; physical mic/camera/recognition accuracy are separate tests.

When changing automation, run TypeScript and relevant contract/host/editor/jobs/
recorder/system tests; meaningful export changes require the regression suites
below. Full current check: `npm test` (1121 tests/107 files at documented run).
The static PNG uses FrameRenderer: retain source-time/compositor limitations;
do not claim sequential spring/motion-blur equivalence from a PNG.

## ProRes Alpha Export Guardrail

Do not change ProRes alpha export without re-checking macOS Quick Look/Finder
preview behavior. `ffprobe` can report a valid alpha plane while Apple UI still
shows a black matte.

Known-good behavior:

- Output extension is `.mov`.
- Codec is ProRes 4444 (`ap4h`) via `prores_ks`.
- Pixel format is alpha-capable (`yuva444p10le` during encode; `ffprobe` may
  report `yuva444p12le`).
- Stream vendor remains FFmpeg default `FFMP`.
- Encoded frame strings include `Lavc`, not `apl0`.
- BT.709 metadata is present.
- On macOS, prefer system FFmpeg for ProRes alpha if available.

Do not add `-vendor apl0` or `vendor_id=apl0` for this export path. That caused
the June 2026 regression where files contained an alpha plane but macOS Quick
Look showed a black background.

Before accepting export/transcoding changes, run:

```bash
npx tsc --noEmit
npm test -- electron/ipc/nativeVideoExport.test.ts electron/ipc/register/export.test.ts electron/ipc/export/native-video.test.ts
```

For manual verification:

```bash
ffprobe -hide_banner -show_streams -show_format -of json output.mov
ffmpeg -hide_banner -v error -i output.mov \
  -vf "alphaextract,signalstats,metadata=print:file=-" \
  -frames:v 5 -f null -
strings -a output.mov | rg 'Lavc|apl0|ap4h|colr|nclc|nclx'
```

Reference from the regression investigation:

- Good: `/Users/gennadiyzakharov/Downloads/mf0test1.mov`
- Bad: `/Users/gennadiyzakharov/Downloads/mf0test2-2.mov` before the fix

## macOS architecture release guardrail

The supported target is macOS 14+ on Apple Silicon (`arm64` artifacts only).
Intel (`x64`) was discontinued after 1.7.1 (see the top of this file); the
builder, Swift helper build and Whisper runtime build target arm64 only.

`ffmpeg-static` is staged as a universal macOS executable before packaging.
FFprobe must remain packaged for both Darwin architectures; excluding
`node_modules/ffprobe-static/bin/darwin/**` makes recording validation and native
export fail on a clean Mac.

For a local release, use `npm run build:mac`, then run packaged smoke on
`release/<dir>/mac-arm64` with `PACKAGED_SMOKE_ARCH_TAGS=darwin-arm64`. After
notarizing and stapling the DMG, run:

```bash
node scripts/finalize-macos-release.mjs release/<dir>
```

The September 11, 2026 validation record and Apple submission IDs are in
`docs/releasing/macos-signing.md`.

## Editor preset guardrail

Editor presets are persisted in `src/components/video-editor/editorPreferences.ts`.
They own reusable presentation and export settings, including cursor visibility,
padding, main-video crop, webcam layout, aspect ratio, output format, alpha/GIF
options, caption styling, and default zoom-creation behavior.

The ID of the last explicitly applied or newly saved preset is stored separately
under `recordly.editor.lastPresetId`. Apply that preset to fresh recordings and
newly imported videos only. Since 1.7.0 the background is the exception: the
wallpaper last chosen explicitly (panel or applied preset) is kept in
`preferences.wallpaper` and wins for fresh videos; the auto-save effect must not
write `wallpaper`, so loading a project never changes it. A saved `.scrdance`/`.recordly` project remains the
authoritative source of its editor state and must not be overwritten by the last
preset during load.

Webcam preset application must preserve the current video's `sourcePath` and
`timeOffsetMs`; never carry camera media from the video where the preset was
created. Session-level `hideOverlayCursorByDefault` also remains stronger than a
preset so native recordings do not display a duplicate cursor.


## Local artifact cleanup — 2026-10-27

Owner authorized removing old builds. Unpacked mac/mac-arm64 in notarized-v1.6.0-automation were byte-exact duplicates of retained final ZIPs and were removed; restore both from ZIP before rerunning release finalization. All final ZIP/DMG/blockmaps/update metadata/checksums, installed app and old 1.5 ZIP/DMG remain. Old unpacked1.5 G2 candidates were removed (arm64 was ad hoc packaging output). Removed only exact Chromium cache children under 20 synthetic QA profiles and .tmp FFmpeg/FFprobe staging; profile state, recordings/jobs/reports and canonical node_modules runtimes remain. Source/retained files SHA-verified, installed deep/strict signature passed. Private inventory/recovery: ~/Documents/Codex/maintenance/cleanup-20261027/README.md. Never replay historical cleanup scripts.

## Local artifact cleanup — 2026-11-05

At the owner's request: moved `test_transcode_ks.mov`, the stale 1.7.0
`release/mac-arm64` build output and `release/builder-debug.yml` to
`~/.Trash/screendance-cleanup-20261105`; deleted `dist*` build outputs (rebuilt by
`npm run build*`), the `.tmp/release-v1.7.{0,1}-upload` hard-link copies of the
release folders, Chromium caches under `.tmp/*/profile` and `.DS_Store`. Smoke
reports/logs, `.tmp/ffmpeg-static`, `.tmp/ffprobe-packages` and all
`release/notarized-*`/backup folders were kept. Docs mentioning the removed
upload folders refer to files still present in `release/notarized-v1.7.{0,1}`.
Later the same day the owner also approved removing the old releases:
`release/notarized-v1.5.0-g2`, `release/backup-installed-1.5.0` and
`release/notarized-v1.6.0-automation` went to the same Trash folder. Only
`release/notarized-v1.7.{0,1,2}` remain; docs about 1.5/1.6 artifacts are history.
