import { describe, expect, it } from "vitest";
import {
	buildWebcamConstraints,
	getWebcamResolution,
	loadWebcamResolutionId,
	saveWebcamResolutionId,
	WEBCAM_RESOLUTION_STORAGE_KEY,
} from "./webcamConstraints";

function memoryStorage(initial: Record<string, string> = {}) {
	const data = new Map(Object.entries(initial));
	return {
		getItem: (key: string) => data.get(key) ?? null,
		setItem: (key: string, value: string) => void data.set(key, value),
	};
}

describe("webcam resolution", () => {
	it("opens the camera in a native full-frame mode, never a Chromium crop", () => {
		expect(buildWebcamConstraints(undefined)).toEqual({
			video: {
				width: { ideal: 1920 },
				height: { ideal: 1440 },
				frameRate: { ideal: 30, max: 30 },
				resizeMode: "none",
			},
			audio: false,
		});
	});

	it("pins the chosen device", () => {
		const video = buildWebcamConstraints("cam-1").video as MediaTrackConstraints;
		expect(video.deviceId).toEqual({ exact: "cam-1" });
	});

	it("defaults the recorded size to 4:3 1280x960", () => {
		expect(getWebcamResolution(loadWebcamResolutionId(null))).toMatchObject({
			width: 1280,
			height: 960,
		});
	});

	it("falls back to the default for unknown stored values", () => {
		expect(
			loadWebcamResolutionId(memoryStorage({ [WEBCAM_RESOLUTION_STORAGE_KEY]: "4k" })),
		).toBe("1280x960");
		expect(loadWebcamResolutionId(null)).toBe("1280x960");
		expect(getWebcamResolution("nope").id).toBe("1280x960");
	});

	it("remembers the choice", () => {
		const storage = memoryStorage();
		saveWebcamResolutionId("1920x1440", storage);
		expect(loadWebcamResolutionId(storage)).toBe("1920x1440");
	});

	it("raises the bitrate only for 1920-wide modes", () => {
		expect(getWebcamResolution("1280x960").bitsPerSecond).toBe(8_000_000);
		expect(getWebcamResolution("1920x1440").bitsPerSecond).toBe(12_000_000);
	});
});
