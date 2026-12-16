import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

// Vitest runs in Node without a DOM, so this guards the 2026-12-10 fix at the
// source level: editor preview audio must not wait for an AudioContext. Its
// resume() could stay pending after a macOS output-device change (AirPods),
// which silenced playback until the app was restarted.
const source = readFileSync(
	fileURLToPath(new URL("./useAudioPreviewSync.ts", import.meta.url)),
	"utf8",
);

describe("useAudioPreviewSync", () => {
	it("plays preview audio elements without gating on an AudioContext", () => {
		expect(source).not.toMatch(/new AudioContext\(/);
		expect(source).not.toMatch(/\.resume\(\)/);
		expect(source).toMatch(/audio\.play\(\)/);
	});
});
