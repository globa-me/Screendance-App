// Tests for AudioTimelineCorrector.swift. Run with `npm run test:native-audio`
// (scripts/test-native-audio-timeline.mjs compiles this file as main.swift
// together with the corrector).
import AVFoundation
import CoreMedia
import Foundation

var failures = 0
func check(_ condition: Bool, _ message: String) {
	if condition {
		print("  ok  \(message)")
	} else {
		failures += 1
		print("  FAIL \(message)")
	}
}

let sampleRate = 48_000.0
let frames = 960

/// Drives the corrector like the recorder does and returns the corrector.
func simulate(bufferCount: Int, bufferStart: (Int) -> Double?) -> AudioTimelineCorrector {
	var corrector = AudioTimelineCorrector(sampleRate: sampleRate)
	for index in 0..<bufferCount {
		guard let start = bufferStart(index) else { continue } // lost buffer
		let action = corrector.plan(bufferStartSeconds: start, frameCount: frames)
		switch action {
		case .skip: corrector.didSkip(frames: frames)
		case .pass: corrector.didWrite(frames: frames, for: action)
		case .stretch(let delta): corrector.didWrite(frames: frames + delta, for: action)
		case .insertSilence(let silence): corrector.didWrite(frames: silence + frames, for: action)
		case .dropLeading(let drop): corrector.didWrite(frames: frames - drop, for: action)
		}
	}
	return corrector
}

print("clock drift")
do {
	// 50 minutes from a device whose clock is 135 ppm slow: each buffer of
	// 960 frames covers 960/48000 * (1 + 135e-6) host seconds.
	let bufferSeconds = Double(frames) / sampleRate * (1 + 135e-6)
	let count = Int(3000 / bufferSeconds)
	let corrector = simulate(bufferCount: count) { Double($0) * bufferSeconds }
	let captureEnd = Double(count) * bufferSeconds
	let writtenEnd = corrector.nextOutputSeconds
	check(abs(captureEnd - writtenEnd) < 0.003, "slow clock: written end \(writtenEnd) within 3 ms of capture end \(captureEnd)")
	check(corrector.stats.silenceFrames == 0, "slow clock: no silence inserted (\(corrector.stats.silenceFrames))")
	check(corrector.stats.stretchedInFrames > 0, "slow clock: frames added by resampling (\(corrector.stats.stretchedInFrames))")
}
do {
	let bufferSeconds = Double(frames) / sampleRate * (1 - 200e-6)
	let count = Int(3000 / bufferSeconds)
	let corrector = simulate(bufferCount: count) { Double($0) * bufferSeconds }
	let captureEnd = Double(count) * bufferSeconds
	check(abs(captureEnd - corrector.nextOutputSeconds) < 0.003, "fast clock: written end within 3 ms of capture end")
	check(corrector.stats.stretchedOutFrames > 0 && corrector.stats.trimmedFrames == 0, "fast clock: frames removed by resampling, nothing trimmed")
}
do {
	// Jitter of ±1 ms around an exact clock must not change anything.
	let bufferSeconds = Double(frames) / sampleRate
	var generator = SystemRandomNumberGenerator()
	let corrector = simulate(bufferCount: 20_000) { Double($0) * bufferSeconds + Double.random(in: -0.001...0.001, using: &generator) }
	check(corrector.stats.stretchedInFrames + corrector.stats.stretchedOutFrames == 0, "exact clock with 1 ms jitter: no corrections")
}

print("gaps and overlaps")
do {
	let bufferSeconds = Double(frames) / sampleRate
	// Every 100th buffer is lost (writer not ready).
	let corrector = simulate(bufferCount: 10_000) { $0 % 100 == 50 ? nil : Double($0) * bufferSeconds }
	let expectedEnd = 10_000 * bufferSeconds
	check(abs(corrector.nextOutputSeconds - expectedEnd) < 0.001, "lost buffers: replaced by silence, end stays on the clock")
	check(corrector.stats.silenceFrames == Int64(100 * frames), "lost buffers: one buffer of silence per lost buffer (\(corrector.stats.silenceFrames))")
}
do {
	var corrector = AudioTimelineCorrector(sampleRate: sampleRate)
	_ = corrector.plan(bufferStartSeconds: 1.0, frameCount: frames)
	corrector.didWrite(frames: frames, for: .pass)
	let overlapping = corrector.plan(bufferStartSeconds: 1.0 + 0.020 - 0.030, frameCount: 2 * frames)
	check(overlapping == .dropLeading(frames: 1440), "overlap of 30 ms trims 1440 frames (\(overlapping))")
	let small = corrector.plan(bufferStartSeconds: 1.0 + 0.020 - 0.005, frameCount: frames)
	check(small == .stretch(frames: -3), "overlap of 5 ms is resampled away (\(small))")
	let repeated = corrector.plan(bufferStartSeconds: 0.5, frameCount: frames)
	check(repeated == .skip, "buffer entirely before the written end is skipped")
	let gap = corrector.plan(bufferStartSeconds: 1.0 + 0.020 + 0.5, frameCount: frames)
	check(gap == .insertSilence(frames: 24_000), "500 ms gap inserts 500 ms of silence (\(gap))")
}

print("resampling")
do {
	let ramp = (0..<960).map { Float($0) }
	let longer = AudioTimelineCorrector.resample(ramp, to: 961)
	check(longer.count == 961 && longer.first == 0 && longer.last == 959, "stretch keeps first and last sample")
	let shorter = AudioTimelineCorrector.resample(ramp, to: 959)
	let monotonic = zip(shorter, shorter.dropFirst()).allSatisfy { $0 < $1 }
	check(shorter.count == 959 && monotonic, "shrink keeps a ramp monotonic")
	check(AudioTimelineCorrector.resample([], to: 3) == [0, 0, 0], "empty input gives silence")
}

print("AVAssetWriter end to end")
func writeDriftingTake(seconds: Double, ppm: Double, correct: Bool) -> Double {
	let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("audio-timeline-\(correct)-\(UUID().uuidString).m4a")
	defer { try? FileManager.default.removeItem(at: url) }
	let writer = try! AVAssetWriter(url: url, fileType: .m4a)
	let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
		AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
	])
	input.expectsMediaDataInRealTime = true
	writer.add(input)
	writer.startWriting()
	writer.startSession(atSourceTime: .zero)

	var asbd = AudioStreamBasicDescription(
		mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
		mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
		mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
	var format: CMAudioFormatDescription?
	CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
	let layout = AudioTimelineBuffers.PCMLayout(channels: 2, interleaved: false, bytesPerSample: 4, isFloat32: true)

	// A template buffer in the capture format, as ScreenCaptureKit would deliver.
	let template = AudioTimelineBuffers.makeSilence(frames: frames, layout: layout, like: {
		var buffer: CMSampleBuffer?
		var block: CMBlockBuffer?
		CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
		CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: 8)
		CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: 1, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer)
		return buffer!
	}(), at: .zero)!

	var corrector = AudioTimelineCorrector(sampleRate: sampleRate)
	let bufferSeconds = Double(frames) / sampleRate * (1 + ppm * 1e-6)
	let count = Int(seconds / bufferSeconds)
	for index in 0..<count {
		let start = Double(index) * bufferSeconds
		let tone = (0..<frames).map { Float(sin(Double(index * frames + $0) * 0.05) * 0.3) }
		let capture = AudioTimelineBuffers.makeBuffer(channels: [tone, tone], layout: layout, like: template, at: CMTime(seconds: start, preferredTimescale: 48_000))!
		while !input.isReadyForMoreMediaData { usleep(500) }
		if !correct {
			input.append(capture)
			continue
		}
		let action = corrector.plan(bufferStartSeconds: start, frameCount: frames)
		let at = CMTime(seconds: corrector.nextOutputSeconds, preferredTimescale: 48_000)
		var output = capture
		var written = frames
		if case .insertSilence(let silence) = action {
			let gap = AudioTimelineBuffers.makeSilence(frames: silence, layout: layout, like: capture, at: at)!
			input.append(gap)
			while !input.isReadyForMoreMediaData { usleep(500) }
			output = AudioTimelineBuffers.retimed(capture, at: CMTime(seconds: corrector.nextOutputSeconds + Double(silence) / sampleRate, preferredTimescale: 48_000))!
			written = silence + frames
		} else if case .stretch(let delta) = action {
			let channels = AudioTimelineBuffers.channels(of: capture, layout: layout)!
			output = AudioTimelineBuffers.makeBuffer(channels: channels.map { AudioTimelineCorrector.resample($0, to: frames + delta) }, layout: layout, like: capture, at: at)!
			written = frames + delta
		} else {
			output = AudioTimelineBuffers.retimed(capture, at: at)!
		}
		input.append(output)
		corrector.didWrite(frames: written, for: written == frames ? .pass : action)
	}
	input.markAsFinished()
	let done = DispatchSemaphore(value: 0)
	writer.finishWriting { done.signal() }
	done.wait()
	let asset = AVURLAsset(url: url)
	let track = asset.tracks(withMediaType: .audio).first!
	return CMTimeGetSeconds(CMTimeMultiplyByFloat64(track.timeRange.duration, multiplier: 1))
}
do {
	// 10 minutes at 1000 ppm slow: 0.6 s of drift, easy to see in a short test.
	let expected = 600.0
	let uncorrected = writeDriftingTake(seconds: expected, ppm: 1000, correct: false)
	let corrected = writeDriftingTake(seconds: expected, ppm: 1000, correct: true)
	check(uncorrected < expected - 0.5, "uncorrected writer loses the drift (\(uncorrected) s for \(expected) s)")
	check(abs(corrected - expected) < 0.06, "corrected writer stays on the clock (\(corrected) s for \(expected) s)")
}

if failures > 0 {
	print("\(failures) check(s) failed")
	exit(1)
}
print("all checks passed")
