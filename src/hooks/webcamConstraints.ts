/**
 * Camera constraints shared by the recording and the HUD camera preview.
 *
 * Chromium on macOS runs a camera in one format for every open stream: the
 * first `getUserMedia` on a device picks it and later opens get that format
 * (downscaled at most). The HUD preview opens the camera before the take, so
 * preview and recorder must request the same size: when the preview asked for
 * 320×320 every webcam file was 640×480.
 *
 * The chosen resolution is the size of the recorded webcam file, produced by
 * scaling the full camera frame (see buildWebcamConstraints). 4:3 is the
 * default: 16:9 output cuts the top and bottom of a 4:3 camera frame.
 */
export type WebcamResolutionId = "960x720" | "1280x960" | "1920x1440" | "1280x720" | "1920x1080";

export type WebcamResolution = {
	id: WebcamResolutionId;
	width: number;
	height: number;
	aspect: "4:3" | "16:9";
	/** MediaRecorder bitrate; ~3.6 GB per hour at 8 Mbit/s. */
	bitsPerSecond: number;
};

export const WEBCAM_RESOLUTIONS: readonly WebcamResolution[] = [
	{ id: "960x720", width: 960, height: 720, aspect: "4:3", bitsPerSecond: 8_000_000 },
	{ id: "1280x960", width: 1280, height: 960, aspect: "4:3", bitsPerSecond: 8_000_000 },
	{ id: "1920x1440", width: 1920, height: 1440, aspect: "4:3", bitsPerSecond: 12_000_000 },
	{ id: "1280x720", width: 1280, height: 720, aspect: "16:9", bitsPerSecond: 8_000_000 },
	{ id: "1920x1080", width: 1920, height: 1080, aspect: "16:9", bitsPerSecond: 12_000_000 },
];

export const DEFAULT_WEBCAM_RESOLUTION_ID: WebcamResolutionId = "1280x960";
export const WEBCAM_RESOLUTION_STORAGE_KEY = "screendance.hud.webcamResolution";
export const WEBCAM_FRAME_RATE = 30;

export function getWebcamResolution(id: string | null | undefined): WebcamResolution {
	return (
		WEBCAM_RESOLUTIONS.find((resolution) => resolution.id === id) ??
		(WEBCAM_RESOLUTIONS.find(
			(resolution) => resolution.id === DEFAULT_WEBCAM_RESOLUTION_ID,
		) as WebcamResolution)
	);
}

function safeLocalStorage(): Storage | null {
	try {
		return typeof window !== "undefined" ? window.localStorage : null;
	} catch {
		return null;
	}
}

export function loadWebcamResolutionId(
	storage: Pick<Storage, "getItem"> | null = safeLocalStorage(),
): WebcamResolutionId {
	try {
		return getWebcamResolution(storage?.getItem(WEBCAM_RESOLUTION_STORAGE_KEY)).id;
	} catch {
		return DEFAULT_WEBCAM_RESOLUTION_ID;
	}
}

export function saveWebcamResolutionId(
	id: WebcamResolutionId,
	storage: Pick<Storage, "setItem"> | null = safeLocalStorage(),
) {
	try {
		storage?.setItem(WEBCAM_RESOLUTION_STORAGE_KEY, id);
	} catch {
		// Preference only; ignore storage failures.
	}
}

/**
 * The camera is always opened in its full 4:3 frame. Smaller modes are not
 * downscaled by the camera: Chromium/Continuity Camera serves them as a centre
 * crop, so on an iPhone every mode but 1920×1440 looked zoomed in (1.7.6). The
 * recorder's canvas compositor scales this frame to the chosen resolution.
 */
export const WEBCAM_CAPTURE_WIDTH = 1920;
export const WEBCAM_CAPTURE_HEIGHT = 1440;

export function buildWebcamConstraints(
	deviceId: string | undefined | null,
): MediaStreamConstraints {
	// resizeMode "none": only the camera's own modes, never a Chromium crop or
	// rescale (that crop is what zoomed the iPhone image in 1.7.5/1.7.6).
	// 640×480 looked right before 1.7.5 because it is a native iPhone mode.
	const video = {
		width: { ideal: WEBCAM_CAPTURE_WIDTH },
		height: { ideal: WEBCAM_CAPTURE_HEIGHT },
		frameRate: { ideal: WEBCAM_FRAME_RATE, max: WEBCAM_FRAME_RATE },
		resizeMode: "none",
	} as MediaTrackConstraints;
	return {
		video: deviceId ? { ...video, deviceId: { exact: deviceId } } : video,
		audio: false,
	};
}
