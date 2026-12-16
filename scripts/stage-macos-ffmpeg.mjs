// Stages the FFmpeg executable packaged with the macOS app.
//
// Since 2026-12-16 the app no longer ships the prebuilt ffmpeg-static binary
// (configured with --enable-nonfree, not redistributable). It ships an arm64
// GPL build made from pinned sources by scripts/build-macos-ffmpeg.mjs, copied
// over node_modules/ffmpeg-static/ffmpeg so the existing resolution
// (electron/ipc/ffmpeg/binary.ts) and electron-builder packaging stay the same.
// See docs/releasing/ffmpeg.md.

import { execFileSync } from "node:child_process";
import { chmod, copyFile } from "node:fs/promises";
import path from "node:path";

if (process.platform !== "darwin") {
	console.log("[ffmpeg] macOS staging skipped outside macOS.");
	process.exit(0);
}

const projectRoot = process.cwd();
const ffmpegPath = path.join(projectRoot, "node_modules", "ffmpeg-static", "ffmpeg");
const builtPath = path.join(projectRoot, ".tmp", "ffmpeg-build", "out", "ffmpeg");

execFileSync(process.execPath, [path.join(projectRoot, "scripts", "build-macos-ffmpeg.mjs")], {
	cwd: projectRoot,
	stdio: "inherit",
});

await copyFile(builtPath, ffmpegPath);
await chmod(ffmpegPath, 0o755);
execFileSync("lipo", ["-info", ffmpegPath], { stdio: "inherit" });
const buildconf = execFileSync(ffmpegPath, ["-hide_banner", "-buildconf"], { encoding: "utf8" });
if (buildconf.includes("--enable-nonfree")) {
	throw new Error("staged FFmpeg is configured with --enable-nonfree");
}
console.log("[ffmpeg] staged GPL build without nonfree components");
