import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { StreamingFileWriter } from "./streamingFileWriter";

describe("StreamingFileWriter", () => {
	let dir: string;
	let writer: StreamingFileWriter;

	beforeEach(async () => {
		dir = await fs.mkdtemp(path.join(os.tmpdir(), "sd-stream-"));
		writer = new StreamingFileWriter(async () => dir);
	});
	afterEach(async () => {
		await fs.rm(dir, { recursive: true, force: true });
	});

	it("appends chunks in order and keeps the file on close", async () => {
		const opened = await writer.open("recording-123-webcam.mp4");
		if (!opened.success) throw new Error(opened.message);
		await Promise.all([
			writer.append(opened.streamId, new Uint8Array([1, 2])),
			writer.append(opened.streamId, new Uint8Array([3])),
			writer.append(opened.streamId, new Uint8Array([4, 5, 6]).buffer),
		]);
		const closed = await writer.close(opened.streamId);
		expect(closed).toMatchObject({ success: true, bytesWritten: 6 });
		expect([...(await fs.readFile(path.join(dir, "recording-123-webcam.mp4")))]).toEqual([
			1, 2, 3, 4, 5, 6,
		]);
	});

	it("rejects names outside the webcam pattern and path traversal", async () => {
		for (const name of ["../x-webcam.mp4", "recording-1.mp4", "recording-1-webcam.mov", 42]) {
			expect((await writer.open(name)).success).toBe(false);
		}
	});

	it("never overwrites an existing file", async () => {
		await fs.writeFile(path.join(dir, "recording-7-webcam.mp4"), "keep");
		expect((await writer.open("recording-7-webcam.mp4")).success).toBe(false);
		expect(await fs.readFile(path.join(dir, "recording-7-webcam.mp4"), "utf8")).toBe("keep");
	});

	it("deletes the file on abort and an empty file on close", async () => {
		const a = await writer.open("recording-1-webcam.mp4");
		const b = await writer.open("recording-2-webcam.mp4");
		if (!a.success || !b.success) throw new Error("open failed");
		await writer.append(a.streamId, new Uint8Array([1]));
		await writer.abort(a.streamId);
		expect((await writer.close(b.streamId)).success).toBe(false);
		expect(await fs.readdir(dir)).toEqual([]);
	});

	it("refuses unknown streams and non-binary chunks", async () => {
		expect((await writer.append("nope", new Uint8Array([1]))).success).toBe(false);
		const opened = await writer.open("recording-3-webcam.webm");
		if (!opened.success) throw new Error(opened.message);
		expect((await writer.append(opened.streamId, "text")).success).toBe(false);
	});
});
