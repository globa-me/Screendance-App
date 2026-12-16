// Compiles and runs electron/native/tests/AudioTimelineCorrectorTests.swift
// against electron/native/AudioTimelineCorrector.swift (macOS only).
import { spawnSync } from "node:child_process";
import { copyFile, mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

if (process.platform !== "darwin") {
	console.log("[test-native-audio] Skipping: host platform is not macOS.");
	process.exit(0);
}

const nativeRoot = path.join(process.cwd(), "electron", "native");
const stagingDir = await mkdtemp(path.join(os.tmpdir(), "screendance-native-test-"));
try {
	const mainPath = path.join(stagingDir, "main.swift");
	const binaryPath = path.join(stagingDir, "audio-timeline-tests");
	await copyFile(path.join(nativeRoot, "tests", "AudioTimelineCorrectorTests.swift"), mainPath);
	const build = spawnSync(
		"swiftc",
		["-O", mainPath, path.join(nativeRoot, "AudioTimelineCorrector.swift"), "-o", binaryPath],
		{ stdio: "inherit", timeout: 300000 },
	);
	if (build.status !== 0) process.exit(build.status ?? 1);
	const run = spawnSync(binaryPath, [], { stdio: "inherit", timeout: 300000 });
	process.exitCode = run.status ?? 1;
} finally {
	await rm(stagingDir, { recursive: true, force: true });
}
