import CoreMedia
import Foundation

/// Keeps an audio track written by AVAssetWriter on the capture clock.
///
/// AVAssetWriter writes audio samples back to back and ignores gaps and
/// overlaps between buffer timestamps (checked 2026-12-15: 10 s of audio with
/// 1 s of timestamp gaps came out 10.05 s long). Two things therefore move a
/// recorded microphone away from the video:
///
/// - the device's sample clock runs at a slightly different rate than the host
///   clock the video uses. On 2026-12-09 the microphone delivered ~135 ppm
///   fewer samples than real time: the voice ran 0.35 s ahead of the picture
///   after 50 min and 0.5 s after 65 min.
/// - a buffer that could not be appended (writer not ready) is simply lost,
///   and everything after it moves earlier by its length.
///
/// The corrector compares each buffer's timestamp with the end of what was
/// already written. Small differences (clock drift) are absorbed by
/// resampling the buffer by a frame or two, which is inaudible; real gaps
/// (lost buffers) are filled with silence and overlaps are trimmed.
struct AudioTimelineCorrector {
	enum Action: Equatable {
		/// Write the buffer unchanged.
		case pass
		/// Resample the buffer to `frameCount + frames` frames (`frames` may be negative).
		case stretch(frames: Int)
		/// Write `frames` frames of silence, then the buffer.
		case insertSilence(frames: Int)
		/// Remove `frames` frames from the start of the buffer.
		case dropLeading(frames: Int)
		/// The whole buffer overlaps audio already written: skip it.
		case skip
	}

	struct Stats: Equatable {
		var writtenFrames: Int64 = 0
		var stretchedInFrames: Int64 = 0
		var stretchedOutFrames: Int64 = 0
		var silenceFrames: Int64 = 0
		var trimmedFrames: Int64 = 0
		var buffers: Int64 = 0
	}

	let sampleRate: Double
	/// Differences up to this many frames are left alone (timestamp jitter).
	let deadbandFrames: Double
	/// Differences from this many frames on are treated as a gap or overlap.
	let gapFrames: Double

	private(set) var anchorSeconds: Double?
	private(set) var stats = Stats()

	init(sampleRate: Double, deadbandSeconds: Double = 0.002, gapSeconds: Double = 0.015) {
		self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
		self.deadbandFrames = deadbandSeconds * self.sampleRate
		self.gapFrames = gapSeconds * self.sampleRate
	}

	/// Writer-timeline position (seconds) where the next written frame belongs.
	var nextOutputSeconds: Double {
		(anchorSeconds ?? 0) + Double(stats.writtenFrames) / sampleRate
	}

	/// How far (seconds) the written track is behind the capture clock at
	/// `bufferStartSeconds`; negative when it is ahead.
	func lagSeconds(at bufferStartSeconds: Double) -> Double {
		guard anchorSeconds != nil else { return 0 }
		return bufferStartSeconds - nextOutputSeconds
	}

	/// Decides how to write a buffer that starts at `bufferStartSeconds` on the
	/// writer timeline. Call `didWrite` with the frames actually appended.
	mutating func plan(bufferStartSeconds: Double, frameCount: Int) -> Action {
		guard frameCount > 0, bufferStartSeconds.isFinite else { return .skip }
		guard anchorSeconds != nil else {
			anchorSeconds = bufferStartSeconds
			return .pass
		}
		let lagFrames = lagSeconds(at: bufferStartSeconds) * sampleRate
		if lagFrames >= gapFrames {
			return .insertSilence(frames: Int(lagFrames.rounded()))
		}
		if lagFrames <= -gapFrames {
			let overlap = Int((-lagFrames).rounded())
			return overlap >= frameCount ? .skip : .dropLeading(frames: overlap)
		}
		// At most one frame per 256 (0.4 %, only while correcting) so the pitch
		// never audibly moves; that still follows ~3000 ppm of clock drift.
		let maxStep = max(1, frameCount / 256)
		if lagFrames > deadbandFrames {
			return .stretch(frames: min(maxStep, Int(lagFrames.rounded(.down))))
		}
		if lagFrames < -deadbandFrames {
			return .stretch(frames: -min(maxStep, Int((-lagFrames).rounded(.down))))
		}
		return .pass
	}

	/// Records frames appended to the writer for a planned action.
	mutating func didWrite(frames: Int, for action: Action) {
		guard frames > 0 else { return }
		stats.writtenFrames += Int64(frames)
		stats.buffers += 1
		switch action {
		case .stretch(let delta):
			if delta > 0 { stats.stretchedInFrames += Int64(delta) } else { stats.stretchedOutFrames += Int64(-delta) }
		case .insertSilence(let silence):
			stats.silenceFrames += Int64(silence)
		case .dropLeading(let dropped):
			stats.trimmedFrames += Int64(dropped)
		case .pass, .skip:
			break
		}
	}

	/// Records a skipped buffer (it overlapped audio already written).
	mutating func didSkip(frames: Int) {
		stats.trimmedFrames += Int64(max(0, frames))
	}

	/// Linear-interpolation resample of one channel to `count` frames. The
	/// first and last samples are kept so consecutive buffers join smoothly.
	static func resample(_ samples: [Float], to count: Int) -> [Float] {
		guard count > 0 else { return [] }
		guard samples.count > 1, count > 1 else {
			return [Float](repeating: samples.first ?? 0, count: count)
		}
		if samples.count == count { return samples }
		var output = [Float](repeating: 0, count: count)
		let step = Double(samples.count - 1) / Double(count - 1)
		for index in 0..<count {
			let position = Double(index) * step
			let lower = min(samples.count - 1, Int(position))
			let upper = min(samples.count - 1, lower + 1)
			let fraction = Float(position - Double(lower))
			output[index] = samples[lower] + (samples[upper] - samples[lower]) * fraction
		}
		return output
	}
}

/// Builds the CMSampleBuffers an `AudioTimelineCorrector` action needs.
/// Supports linear PCM Float32 (interleaved or not), which is what
/// ScreenCaptureKit delivers; other formats are written unchanged.
enum AudioTimelineBuffers {
	struct PCMLayout {
		let channels: Int
		let interleaved: Bool
		let bytesPerSample: Int
		let isFloat32: Bool
	}

	static func layout(of sampleBuffer: CMSampleBuffer) -> PCMLayout? {
		guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
		      let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
			return nil
		}
		let asbd = asbdPointer.pointee
		guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mChannelsPerFrame > 0 else { return nil }
		let interleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
		let channels = Int(asbd.mChannelsPerFrame)
		let bytesPerSample = interleaved ? Int(asbd.mBytesPerFrame) / channels : Int(asbd.mBytesPerFrame)
		let isFloat32 = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32
		guard bytesPerSample > 0 else { return nil }
		return PCMLayout(channels: channels, interleaved: interleaved, bytesPerSample: bytesPerSample, isFloat32: isFloat32)
	}

	/// Reads Float32 PCM as one array per channel.
	static func channels(of sampleBuffer: CMSampleBuffer, layout: PCMLayout) -> [[Float]]? {
		guard layout.isFloat32, let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
		let frames = CMSampleBufferGetNumSamples(sampleBuffer)
		let length = CMBlockBufferGetDataLength(block)
		guard frames > 0, length >= frames * layout.channels * 4 else { return nil }
		var raw = [Float](repeating: 0, count: frames * layout.channels)
		let status = raw.withUnsafeMutableBytes { pointer in
			CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * layout.channels * 4, destination: pointer.baseAddress!)
		}
		guard status == kCMBlockBufferNoErr else { return nil }
		var result = [[Float]](repeating: [], count: layout.channels)
		for channel in 0..<layout.channels {
			if layout.interleaved {
				result[channel] = stride(from: channel, to: raw.count, by: layout.channels).map { raw[$0] }
			} else {
				result[channel] = Array(raw[(channel * frames)..<((channel + 1) * frames)])
			}
		}
		return result
	}

	/// Creates a Float32 buffer in the same format from per-channel samples.
	static func makeBuffer(channels data: [[Float]], layout: PCMLayout, like template: CMSampleBuffer, at presentationTime: CMTime) -> CMSampleBuffer? {
		guard let format = CMSampleBufferGetFormatDescription(template), let frames = data.first?.count, frames > 0 else {
			return nil
		}
		var raw = [Float](repeating: 0, count: frames * layout.channels)
		for channel in 0..<layout.channels {
			let samples = data[min(channel, data.count - 1)]
			for frame in 0..<frames {
				let index = layout.interleaved ? frame * layout.channels + channel : channel * frames + frame
				raw[index] = samples[frame]
			}
		}
		return raw.withUnsafeBytes { bytes in
			makeBuffer(bytes: bytes, frames: frames, format: format, at: presentationTime)
		}
	}

	/// Creates `frames` frames of silence in the template's format.
	static func makeSilence(frames: Int, layout: PCMLayout, like template: CMSampleBuffer, at presentationTime: CMTime) -> CMSampleBuffer? {
		guard frames > 0, let format = CMSampleBufferGetFormatDescription(template) else { return nil }
		let zeros = [UInt8](repeating: 0, count: frames * layout.channels * layout.bytesPerSample)
		return zeros.withUnsafeBytes { bytes in
			makeBuffer(bytes: bytes, frames: frames, format: format, at: presentationTime)
		}
	}

	/// Copies the template with a new presentation time (data unchanged).
	static func retimed(_ sampleBuffer: CMSampleBuffer, at presentationTime: CMTime) -> CMSampleBuffer? {
		let timing = CMSampleTimingInfo(duration: sampleBuffer.duration, presentationTimeStamp: presentationTime, decodeTimeStamp: .invalid)
		return try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: [timing])
	}

	private static func makeBuffer(bytes: UnsafeRawBufferPointer, frames: Int, format: CMFormatDescription, at presentationTime: CMTime) -> CMSampleBuffer? {
		guard let base = bytes.baseAddress, bytes.count > 0 else { return nil }
		var block: CMBlockBuffer?
		guard CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault,
			memoryBlock: nil,
			blockLength: bytes.count,
			blockAllocator: kCFAllocatorDefault,
			customBlockSource: nil,
			offsetToData: 0,
			dataLength: bytes.count,
			flags: kCMBlockBufferAssureMemoryNowFlag,
			blockBufferOut: &block
		) == kCMBlockBufferNoErr, let block else {
			return nil
		}
		guard CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) == kCMBlockBufferNoErr else {
			return nil
		}
		var output: CMSampleBuffer?
		guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
			allocator: kCFAllocatorDefault,
			dataBuffer: block,
			formatDescription: format,
			sampleCount: frames,
			presentationTimeStamp: presentationTime,
			packetDescriptions: nil,
			sampleBufferOut: &output
		) == noErr else {
			return nil
		}
		return output
	}
}
