/**
 * Sends MediaRecorder timeslices to the main process as they arrive, so a
 * take is written to disk while it runs instead of being held in memory and
 * stored in one piece at stop (which lost the whole webcam of a 1 h take).
 *
 * The file is opened lazily on the first chunk because its name depends on
 * the session timestamp, which is set when the take actually starts.
 */
export type RecordingStreamApi = {
	openRecordingStream: (
		fileName: string,
	) => Promise<{ success: boolean; streamId?: string; path?: string; message?: string }>;
	appendRecordingStream: (
		streamId: string,
		chunk: Uint8Array,
	) => Promise<{ success: boolean; message?: string }>;
	closeRecordingStream: (
		streamId: string,
	) => Promise<{ success: boolean; path?: string; message?: string }>;
	abortRecordingStream: (streamId: string) => Promise<{ success: boolean }>;
};

export type StreamingRecordingResult = {
	/** Saved file, or null when nothing usable was written. */
	path: string | null;
	/** Problems worth showing as recording warnings. */
	warnings: string[];
};

export class StreamingRecordingWriter {
	private streamId: string | null = null;
	private queue: Promise<void> = Promise.resolve();
	private failure: string | null = null;
	private chunksWritten = 0;
	/** No new chunks are accepted; queued ones still complete. */
	private settled = false;
	private aborted = false;

	constructor(
		private readonly api: RecordingStreamApi,
		private readonly resolveFileName: () => string,
	) {}

	/** Queues one recorder chunk; never throws. */
	append(chunk: Blob): void {
		if (this.settled || chunk.size === 0) return;
		this.queue = this.queue.then(async () => {
			if (this.failure || this.aborted) return;
			try {
				if (!this.streamId) {
					const opened = await this.api.openRecordingStream(this.resolveFileName());
					if (!opened.success || !opened.streamId) {
						this.failure = opened.message || "The webcam file could not be created.";
						return;
					}
					this.streamId = opened.streamId;
				}
				const bytes = new Uint8Array(await chunk.arrayBuffer());
				const written = await this.api.appendRecordingStream(this.streamId, bytes);
				if (!written.success) {
					this.failure = written.message || "Writing the webcam file failed.";
					return;
				}
				this.chunksWritten += 1;
			} catch (error) {
				this.failure = error instanceof Error ? error.message : String(error);
			}
		});
	}

	/** Waits for queued chunks, then closes and validates the file. */
	async finish(): Promise<StreamingRecordingResult> {
		this.settled = true;
		await this.queue;
		const warnings: string[] = [];
		if (!this.streamId) {
			if (this.failure) warnings.push(`Webcam footage could not be saved: ${this.failure}`);
			return { path: null, warnings };
		}
		const streamId = this.streamId;
		this.streamId = null;
		if (this.failure && this.chunksWritten > 0) {
			warnings.push(`Webcam footage is incomplete: ${this.failure}`);
		} else if (this.failure) {
			warnings.push(`Webcam footage could not be saved: ${this.failure}`);
		}
		try {
			const closed = await this.api.closeRecordingStream(streamId);
			if (!closed.success) {
				warnings.push(closed.message || "Webcam footage could not be saved.");
				return { path: null, warnings };
			}
			return { path: closed.path ?? null, warnings };
		} catch (error) {
			warnings.push(
				`Webcam footage could not be saved: ${error instanceof Error ? error.message : String(error)}`,
			);
			return { path: null, warnings };
		}
	}

	/** Cancelled take: stop writing and delete whatever was written. */
	async abort(): Promise<void> {
		this.settled = true;
		this.aborted = true;
		await this.queue;
		const streamId = this.streamId;
		this.streamId = null;
		if (streamId) await this.api.abortRecordingStream(streamId).catch(() => undefined);
	}
}
