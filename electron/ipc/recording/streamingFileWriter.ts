import { randomUUID } from "node:crypto";
import type { FileHandle } from "node:fs/promises";
import fs from "node:fs/promises";
import path from "node:path";

/**
 * Writes a renderer MediaRecorder stream (the webcam layer) to disk while the
 * take is running. Holding a whole take in renderer memory and sending it as
 * one buffer at stop failed for long takes (a 1 h webcam at 8 Mbit/s is
 * ~3.9 GB) and lost the camera entirely; appending each timeslice keeps
 * memory flat and leaves a partial file even if the app dies mid-take.
 *
 * Only `recording-<digits>-webcam.(mp4|webm)` inside the recordings directory
 * may be opened, and an existing file is never overwritten.
 */
export const STREAMED_RECORDING_FILE_NAME = /^recording-\d+-webcam\.(mp4|webm)$/;

type OpenStream = {
	handle: FileHandle;
	filePath: string;
	bytesWritten: number;
	/** Serialises appends so chunks land in the order they were sent. */
	queue: Promise<void>;
	failure: string | null;
};

export type StreamingFileWriterResult =
	| { success: true; path: string; bytesWritten: number }
	| { success: false; message: string };

export class StreamingFileWriter {
	private readonly streams = new Map<string, OpenStream>();

	constructor(private readonly getDirectory: () => Promise<string>) {}

	async open(
		fileName: unknown,
	): Promise<
		{ success: true; streamId: string; path: string } | { success: false; message: string }
	> {
		if (typeof fileName !== "string" || !STREAMED_RECORDING_FILE_NAME.test(fileName)) {
			return { success: false, message: "Invalid streamed recording file name" };
		}
		try {
			const directory = await this.getDirectory();
			const filePath = path.join(directory, fileName);
			// "wx": fail instead of truncating a file that already exists.
			const handle = await fs.open(filePath, "wx");
			const streamId = randomUUID();
			this.streams.set(streamId, {
				handle,
				filePath,
				bytesWritten: 0,
				queue: Promise.resolve(),
				failure: null,
			});
			return { success: true, streamId, path: filePath };
		} catch (error) {
			return { success: false, message: `Could not create ${fileName}: ${String(error)}` };
		}
	}

	append(
		streamId: unknown,
		chunk: unknown,
	): Promise<{ success: true; bytesWritten: number } | { success: false; message: string }> {
		const stream = typeof streamId === "string" ? this.streams.get(streamId) : undefined;
		if (!stream)
			return Promise.resolve({ success: false, message: "Unknown recording stream" });
		const bytes = toUint8Array(chunk);
		if (!bytes) return Promise.resolve({ success: false, message: "Invalid recording chunk" });

		const result = stream.queue.then(async () => {
			if (stream.failure) return { success: false as const, message: stream.failure };
			try {
				let offset = 0;
				while (offset < bytes.byteLength) {
					const { bytesWritten } = await stream.handle.write(
						bytes,
						offset,
						bytes.byteLength - offset,
						stream.bytesWritten,
					);
					offset += bytesWritten;
					stream.bytesWritten += bytesWritten;
				}
				return { success: true as const, bytesWritten: stream.bytesWritten };
			} catch (error) {
				stream.failure = `Writing ${path.basename(stream.filePath)} failed: ${String(error)}`;
				return { success: false as const, message: stream.failure };
			}
		});
		stream.queue = result.then(() => undefined);
		return result;
	}

	/** Flushes pending appends and closes the file; it is kept if any byte was written. */
	async close(streamId: unknown): Promise<StreamingFileWriterResult> {
		const stream = typeof streamId === "string" ? this.streams.get(streamId) : undefined;
		if (!stream) return { success: false, message: "Unknown recording stream" };
		this.streams.delete(streamId as string);
		await stream.queue;
		try {
			await stream.handle.sync().catch(() => undefined);
			await stream.handle.close();
		} catch (error) {
			return { success: false, message: `Closing the recording failed: ${String(error)}` };
		}
		if (stream.bytesWritten === 0) {
			await fs.rm(stream.filePath, { force: true }).catch(() => undefined);
			return { success: false, message: stream.failure ?? "The recording stream was empty" };
		}
		return { success: true, path: stream.filePath, bytesWritten: stream.bytesWritten };
	}

	/** Closes and deletes the file (cancelled take). */
	async abort(streamId: unknown): Promise<{ success: boolean }> {
		const stream = typeof streamId === "string" ? this.streams.get(streamId) : undefined;
		if (!stream) return { success: false };
		this.streams.delete(streamId as string);
		await stream.queue;
		await stream.handle.close().catch(() => undefined);
		await fs.rm(stream.filePath, { force: true }).catch(() => undefined);
		return { success: true };
	}
}

function toUint8Array(chunk: unknown): Uint8Array | null {
	if (chunk instanceof Uint8Array) return chunk;
	if (chunk instanceof ArrayBuffer) return new Uint8Array(chunk);
	if (ArrayBuffer.isView(chunk)) {
		return new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength);
	}
	return null;
}
