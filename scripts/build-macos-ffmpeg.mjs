// Builds the FFmpeg executable bundled with the macOS app from source.
//
// Why: the prebuilt ffmpeg-static binary is configured with --enable-nonfree,
// which FFmpeg itself labels "not legally redistributable" (audit A1,
// docs/audits/2026-11-04-mac-app-store-and-bugs). This build is GPLv2+ only:
// no --enable-nonfree, no --enable-version3.
//
// Only what the app uses is enabled (see docs/releasing/ffmpeg.md):
//   encoders: libx264, h264_videotoolbox, prores_ks, aac, gif, png
//   decoders: everything built in + libvpx-vp9 (WebM with alpha)
//   filters:  all built-in filters (scale, overlay, palettegen, loudnorm, ...)
//
// Output: .tmp/ffmpeg-build/out/ffmpeg in the project (arm64, static apart from system
// frameworks/libs). Sources are pinned below; a rebuild is skipped when the
// output exists and was built from the same pins. Use --force to rebuild.

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { cpus, homedir } from "node:os";
import path from "node:path";

export const FFMPEG_SOURCES = {
	ffmpeg: { url: "https://git.ffmpeg.org/ffmpeg.git", ref: "n7.1.6" },
	x264: {
		url: "https://code.videolan.org/videolan/x264.git",
		ref: "b35605ace3ddf7c1a5d67a2eb553f034aef41d55",
	},
	libvpx: { url: "https://chromium.googlesource.com/webm/libvpx", ref: "v1.15.2" },
};

const MACOS_MIN = "14.0";

const projectRoot = process.cwd();
// Sources and libraries are built outside the project: the x264/libvpx/FFmpeg
// makefiles break on the spaces in this project's path.
const buildRoot =
	process.env.SCREENDANCE_FFMPEG_BUILD_DIR ??
	path.join(homedir(), "Library", "Caches", "screendance-ffmpeg-build");
if (/\s/.test(buildRoot)) throw new Error(`FFmpeg build dir must not contain spaces: ${buildRoot}`);
const srcRoot = path.join(buildRoot, "src");
const prefix = path.join(buildRoot, "prefix");
const outDir = path.join(projectRoot, ".tmp", "ffmpeg-build", "out");
export const BUILT_FFMPEG_PATH = path.join(outDir, "ffmpeg");
const stampPath = path.join(outDir, "build-stamp.json");

const jobs = String(Math.max(2, cpus().length));
const cflags = `-arch arm64 -mmacosx-version-min=${MACOS_MIN} -O2`;
const env = {
	...process.env,
	CFLAGS: cflags,
	CXXFLAGS: cflags,
	LDFLAGS: `-arch arm64 -mmacosx-version-min=${MACOS_MIN}`,
	MACOSX_DEPLOYMENT_TARGET: MACOS_MIN,
	PKG_CONFIG_PATH: path.join(prefix, "lib", "pkgconfig"),
	// Never pick up Homebrew libraries by accident.
	PKG_CONFIG_LIBDIR: path.join(prefix, "lib", "pkgconfig"),
};

function run(cmd, args, cwd) {
	console.log(`[ffmpeg-build] ${path.basename(cwd)}$ ${cmd} ${args.join(" ")}`);
	execFileSync(cmd, args, { cwd, env, stdio: "inherit" });
}

function checkout(name) {
	const { url, ref } = FFMPEG_SOURCES[name];
	const dir = path.join(srcRoot, name);
	if (!existsSync(path.join(dir, ".git"))) {
		mkdirSync(srcRoot, { recursive: true });
		run("git", ["init", "-q", dir], srcRoot);
		run("git", ["remote", "add", "origin", url], dir);
	}
	run("git", ["fetch", "-q", "--depth", "1", "origin", ref], dir);
	run("git", ["checkout", "-q", "--force", "FETCH_HEAD"], dir);
	run("git", ["clean", "-qfdx"], dir);
	return dir;
}

function buildX264() {
	const dir = checkout("x264");
	run(
		"./configure",
		[
			`--prefix=${prefix}`,
			"--host=aarch64-apple-darwin",
			"--enable-static",
			"--disable-shared",
			"--disable-cli",
			"--enable-pic",
		],
		dir,
	);
	run("make", ["-j", jobs], dir);
	run("make", ["install"], dir);
}

function buildLibvpx() {
	const dir = checkout("libvpx");
	run(
		"./configure",
		[
			`--prefix=${prefix}`,
			"--target=arm64-darwin23-gcc",
			"--enable-static",
			"--disable-shared",
			"--disable-examples",
			"--disable-tools",
			"--disable-docs",
			"--disable-unit-tests",
			"--enable-vp9-highbitdepth",
			"--enable-pic",
		],
		dir,
	);
	run("make", ["-j", jobs], dir);
	run("make", ["install"], dir);
}

export const FFMPEG_CONFIGURE_FLAGS = [
	"--arch=arm64",
	"--cc=clang",
	"--enable-gpl",
	"--disable-nonfree",
	"--enable-static",
	"--disable-shared",
	"--disable-ffplay",
	"--disable-ffprobe",
	"--disable-doc",
	"--disable-debug",
	"--disable-autodetect",
	"--enable-videotoolbox",
	"--enable-audiotoolbox",
	"--enable-zlib",
	"--enable-libx264",
	"--enable-libvpx",
	"--pkg-config-flags=--static",
];

function buildFfmpeg() {
	const dir = checkout("ffmpeg");
	// Shallow checkout has no tags; VERSION makes `ffmpeg -version` print the release.
	writeFileSync(path.join(dir, "VERSION"), FFMPEG_SOURCES.ffmpeg.ref);
	run(
		"./configure",
		[
			`--prefix=${prefix}`,
			...FFMPEG_CONFIGURE_FLAGS,
			`--extra-cflags=${cflags} -I${path.join(prefix, "include")}`,
			`--extra-ldflags=-arch arm64 -mmacosx-version-min=${MACOS_MIN} -L${path.join(prefix, "lib")}`,
		],
		dir,
	);
	run("make", ["-j", jobs], dir);
	mkdirSync(outDir, { recursive: true });
	execFileSync("cp", [path.join(dir, "ffmpeg"), BUILT_FFMPEG_PATH]);
	execFileSync("strip", ["-x", BUILT_FFMPEG_PATH]);
}

function verify() {
	const buildconf = execFileSync(BUILT_FFMPEG_PATH, ["-hide_banner", "-buildconf"], {
		encoding: "utf8",
	});
	if (/--enable-nonfree/.test(buildconf)) {
		throw new Error("built FFmpeg is configured with --enable-nonfree");
	}
	const version = execFileSync(BUILT_FFMPEG_PATH, ["-hide_banner", "-L"], { encoding: "utf8" });
	if (!/GNU General Public License/.test(version) || /nonfree|unredistributable/i.test(version)) {
		throw new Error(`unexpected FFmpeg license:\n${version}`);
	}
	const encoders = execFileSync(BUILT_FFMPEG_PATH, ["-hide_banner", "-encoders"], {
		encoding: "utf8",
	});
	const decoders = execFileSync(BUILT_FFMPEG_PATH, ["-hide_banner", "-decoders"], {
		encoding: "utf8",
	});
	for (const name of ["libx264", "h264_videotoolbox", "prores_ks", "aac", "gif", "png"]) {
		if (!new RegExp(`\\s${name}\\s`).test(encoders)) throw new Error(`missing encoder ${name}`);
	}
	if (!/\slibvpx-vp9\s/.test(decoders)) throw new Error("missing decoder libvpx-vp9");
	const libs = execFileSync("otool", ["-L", BUILT_FFMPEG_PATH], { encoding: "utf8" });
	const foreign = libs
		.split("\n")
		.slice(1)
		.map((line) => line.trim().split(" ")[0])
		.filter((lib) => lib && !lib.startsWith("/usr/lib/") && !lib.startsWith("/System/"));
	if (foreign.length > 0) throw new Error(`non-system dylibs linked: ${foreign.join(", ")}`);
	console.log(`[ffmpeg-build] verified ${BUILT_FFMPEG_PATH}`);
}

const pins = JSON.stringify({ sources: FFMPEG_SOURCES, flags: FFMPEG_CONFIGURE_FLAGS, MACOS_MIN });
const force = process.argv.includes("--force");
const upToDate =
	!force &&
	existsSync(BUILT_FFMPEG_PATH) &&
	existsSync(stampPath) &&
	readFileSync(stampPath, "utf8") === pins;

if (upToDate) {
	console.log("[ffmpeg-build] up to date, skipping build");
} else {
	rmSync(prefix, { recursive: true, force: true });
	rmSync(outDir, { recursive: true, force: true });
	buildX264();
	buildLibvpx();
	buildFfmpeg();
	writeFileSync(stampPath, pins);
}
verify();
