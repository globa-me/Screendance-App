import { spawnSync } from "node:child_process";
import { chmod, copyFile, mkdir, mkdtemp, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

const projectRoot = process.cwd();
const nativeRoot = path.join(projectRoot, "electron", "native");

if (process.platform !== "darwin") {
	console.log("[build-native-helpers] Skipping: host platform is not macOS.");
	process.exit(0);
}

function getTargetConfigs() {
	const configured = process.env.MACOS_NATIVE_ARCHS?.trim() || process.arch;
	const architectures =
		configured === "all"
			? ["arm64", "x64"]
			: configured
					.split(",")
					.map((entry) => entry.trim())
					.filter(Boolean);
	const supported = new Set(["arm64", "x64"]);
	const invalid = architectures.filter((arch) => !supported.has(arch));

	if (invalid.length > 0) {
		throw new Error(
			`[build-native-helpers] Unsupported macOS architecture: ${invalid.join(", ")}`,
		);
	}

	return [...new Set(architectures)].map((arch) => ({
		archTag: `darwin-${arch}`,
		swiftTarget: `${arch === "x64" ? "x86_64" : "arm64"}-apple-macos14.0`,
	}));
}

const helpers = [
	{
		source: "ScreenCaptureKitRecorder.swift",
		// Helpers with top-level code compile from several files only when the
		// entry file is named main.swift, so these are staged in a temp dir.
		extraSources: ["AudioTimelineCorrector.swift"],
		output: "recordly-screencapturekit-helper",
	},
	{
		source: "ScreenCaptureKitWindowList.swift",
		output: "recordly-window-list",
	},
	{
		source: "SystemCursorAssets.swift",
		output: "recordly-system-cursors",
	},
	{
		source: "NativeCursorMonitor.swift",
		output: "recordly-native-cursor-monitor",
	},
];

async function stageHelperSources(helper) {
	const sourcePath = path.join(nativeRoot, helper.source);
	if (!helper.extraSources?.length) {
		return { sources: [sourcePath], cleanup: async () => {} };
	}
	const stagingDir = await mkdtemp(path.join(os.tmpdir(), "screendance-native-"));
	const mainPath = path.join(stagingDir, "main.swift");
	await copyFile(sourcePath, mainPath);
	const extras = helper.extraSources.map((source) => path.join(nativeRoot, source));
	return {
		sources: [mainPath, ...extras],
		cleanup: () => rm(stagingDir, { recursive: true, force: true }),
	};
}

const swiftcCheck = spawnSync("swiftc", ["--version"], { encoding: "utf8" });
if (swiftcCheck.status !== 0) {
	const details = [swiftcCheck.stderr, swiftcCheck.stdout].filter(Boolean).join("\n").trim();
	throw new Error(details || "swiftc is unavailable; install Xcode Command Line Tools.");
}

for (const target of getTargetConfigs()) {
	const outputDir = path.join(nativeRoot, "bin", target.archTag);
	await mkdir(outputDir, { recursive: true });

	for (const helper of helpers) {
		const outputPath = path.join(outputDir, helper.output);
		const { sources, cleanup } = await stageHelperSources(helper);

		let result;
		try {
			result = spawnSync(
				"swiftc",
				["-O", "-target", target.swiftTarget, ...sources, "-o", outputPath],
				{
					encoding: "utf8",
					timeout: 120000,
				},
			);
		} finally {
			await cleanup();
		}

		if (result.status !== 0) {
			const details = [result.stderr, result.stdout].filter(Boolean).join("\n").trim();
			throw new Error(details || `Failed to compile ${helper.source} for ${target.archTag}`);
		}

		await chmod(outputPath, 0o755);
		console.log(
			`[build-native-helpers] Built ${helper.output} (${target.archTag}) -> ${outputPath}`,
		);
	}
}
