import { describe, expect, it, vi } from "vitest";
import { type RecordingStreamApi, StreamingRecordingWriter } from "./streamingRecordingWriter";

function fakeApi(overrides: Partial<RecordingStreamApi> = {}) {
	const written: number[][] = [];
	const api: RecordingStreamApi = {
		openRecordingStream: vi.fn(async () => ({ success: true, streamId: "s1" })),
		appendRecordingStream: vi.fn(async (_id: string, chunk: Uint8Array) => {
			written.push([...chunk]);
			return { success: true };
		}),
		closeRecordingStream: vi.fn(async () => ({
			success: true,
			path: "/r/recording-1-webcam.mp4",
		})),
		abortRecordingStream: vi.fn(async () => ({ success: true })),
		...overrides,
	};
	return { api, written };
}

describe("StreamingRecordingWriter", () => {
	it("opens lazily with the name known at the first chunk and writes in order", async () => {
		const { api, written } = fakeApi();
		let ts = 0;
		const writer = new StreamingRecordingWriter(api, () => `recording-${ts}-webcam.mp4`);
		ts = 99;
		writer.append(new Blob([new Uint8Array([1, 2])]));
		writer.append(new Blob([new Uint8Array([3])]));
		const result = await writer.finish();
		expect(api.openRecordingStream).toHaveBeenCalledWith("recording-99-webcam.mp4");
		expect(written).toEqual([[1, 2], [3]]);
		expect(result).toEqual({ path: "/r/recording-1-webcam.mp4", warnings: [] });
	});

	it("still writes chunks queued right before finish (last timeslice at stop)", async () => {
		const { api, written } = fakeApi();
		const writer = new StreamingRecordingWriter(api, () => "recording-1-webcam.mp4");
		writer.append(new Blob([new Uint8Array([7])]));
		const finished = writer.finish();
		writer.append(new Blob([new Uint8Array([8])]));
		await finished;
		expect(written).toEqual([[7]]);
		expect(api.closeRecordingStream).toHaveBeenCalledWith("s1");
	});

	it("returns no file and no warning when nothing was recorded", async () => {
		const { api } = fakeApi();
		const writer = new StreamingRecordingWriter(api, () => "recording-1-webcam.mp4");
		expect(await writer.finish()).toEqual({ path: null, warnings: [] });
		expect(api.openRecordingStream).not.toHaveBeenCalled();
	});

	it("keeps the written part and warns when a later append fails", async () => {
		let calls = 0;
		const { api } = fakeApi({
			appendRecordingStream: vi.fn(async () =>
				++calls === 1 ? { success: true } : { success: false, message: "disk full" },
			),
		});
		const writer = new StreamingRecordingWriter(api, () => "recording-1-webcam.mp4");
		writer.append(new Blob([new Uint8Array([1])]));
		writer.append(new Blob([new Uint8Array([2])]));
		writer.append(new Blob([new Uint8Array([3])]));
		const result = await writer.finish();
		expect(calls).toBe(2);
		expect(result.path).toBe("/r/recording-1-webcam.mp4");
		expect(result.warnings).toEqual(["Webcam footage is incomplete: disk full"]);
	});

	it("aborts by deleting the stream and ignores later chunks", async () => {
		const { api } = fakeApi();
		const writer = new StreamingRecordingWriter(api, () => "recording-1-webcam.mp4");
		writer.append(new Blob([new Uint8Array([1])]));
		await vi.waitFor(() => expect(api.appendRecordingStream).toHaveBeenCalledTimes(1));
		await writer.abort();
		writer.append(new Blob([new Uint8Array([2])]));
		expect(api.abortRecordingStream).toHaveBeenCalledWith("s1");
		expect(api.appendRecordingStream).toHaveBeenCalledTimes(1);
		expect(api.closeRecordingStream).not.toHaveBeenCalled();
	});
});
