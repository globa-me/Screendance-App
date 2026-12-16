import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreGraphics

struct CaptureConfig: Codable {
	let fps: Int?
	let displayId: CGDirectDisplayID?
	let windowId: UInt32?
	let outputPath: String?
	let capturesSystemAudio: Bool?
	let capturesMicrophone: Bool?
	let systemAudioOutputPath: String?
	let microphoneDeviceId: String?
	let microphoneLabel: String?
	let microphoneOutputPath: String?
}

/// Paused-only command: point the running stream at another window or display.
struct SourceSwitchConfig: Codable {
	let displayId: CGDirectDisplayID?
	let windowId: UInt32?
}

/// Paused-only command: enable, mute or re-route the native microphone.
struct MicrophoneUpdateConfig: Codable {
	let enabled: Bool
	let microphoneDeviceId: String?
	let microphoneLabel: String?
	let microphoneOutputPath: String?
}

struct NormalizedViewport: Codable {
	let x: Double
	let y: Double
	let width: Double
	let height: Double
}

let targetCaptureFPS = 60
let maxInlineAudioTailExtension = CMTime(seconds: 2.0, preferredTimescale: 600)

final class ScreenCaptureRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
	private let queue = DispatchQueue(label: "recordly.screencapturekit.video")
	private var assetWriter: AVAssetWriter?
	private var videoInput: AVAssetWriterInput?
	private var systemAudioWriter: AVAssetWriter?
	private var systemAudioInput: AVAssetWriterInput?
	private var microphoneOnlyWriter: AVAssetWriter?
	private var microphoneOnlyInput: AVAssetWriterInput?
	private var stream: SCStream?
	private var firstSampleTime: CMTime = .zero
	private var firstSystemAudioSampleTime: CMTime?
	private var firstMicrophoneSampleTime: CMTime?
	/// One per audio writer input; see AudioTimelineCorrector.swift.
	private var audioTimelineCorrectors: [ObjectIdentifier: AudioTimelineCorrector] = [:]
	private var audioTimelineLabels: [ObjectIdentifier: String] = [:]
	private var lastSampleBuffer: CMSampleBuffer?
	private var lastVideoPresentationTime: CMTime = .zero
	private var lastVideoDuration: CMTime = .zero
	private var lastInlineAudioPresentationTime: CMTime = .invalid
	private var lastInlineAudioDuration: CMTime = .zero
	private var isRecording = false
	private var isPaused = false
	private var pauseStartedHostTime: CMTime?
	private var pendingResumeAdjustment = false
	private var accumulatedPausedDuration: CMTime = .zero
	private var sessionStarted = false
	private var frameCount = 0
	private var outputURL: URL?
	private var microphoneOutputURL: URL?
	private var trackedWindowId: UInt32?
	private var windowValidationTask: Task<Void, Never>?
	/// The recorded window disappeared; the take is paused until another source is chosen.
	private var sourceUnavailable = false
	/// ScreenCaptureKit stopped the stream on its own (e.g. its window closed).
	private var streamStoppedBySystem = false
	private var inlineAudioInput: AVAssetWriterInput?
	private var firstInlineAudioSampleTime: CMTime?
	private var capturesSystemAudio = false
	private var capturesMicrophone = false
	private var writesSystemAudioToSeparateTrack = false
	private var writesMicrophoneToSeparateTrack = false
	private var latestSystemAudioLevel = 0.0
	private var latestMicrophoneAudioLevel = 0.0
	private var lastAudioLevelEmitTime = CFAbsoluteTimeGetCurrent()
	private var streamConfiguration: SCStreamConfiguration?
	private var outputPixelWidth = 0
	private var outputPixelHeight = 0
	private var microphoneMuted = false
	private var activeMicrophoneDeviceId: String?
	private var reportedMicrophoneWriterFailure = false

	private let microphoneOutputTypeRawValue = 2

	func startCapture(configJSON: String) async throws {
		guard !isRecording else {
			throw NSError(domain: "RecordlyCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Recording is already in progress"])
		}

		guard let data = configJSON.data(using: .utf8) else {
			throw NSError(domain: "RecordlyCapture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON input"])
		}

		let config = try JSONDecoder().decode(CaptureConfig.self, from: data)
		let availableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
		let streamConfig = SCStreamConfiguration()
		capturesSystemAudio = config.capturesSystemAudio ?? false
		capturesMicrophone = config.capturesMicrophone ?? false
		if capturesMicrophone && !supportsNativeMicrophoneCapture(streamConfig: streamConfig) {
			fputs("MICROPHONE_CAPTURE_UNAVAILABLE\n", stderr)
			fflush(stderr)
			capturesMicrophone = false
		}
		let requestedSpecificMicrophone =
			!(config.microphoneDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ||
			!(config.microphoneLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
		let resolvedMicrophoneDeviceId: String?
		if capturesMicrophone {
			resolvedMicrophoneDeviceId = Self.resolveMicrophoneCaptureDeviceID(config: config)
		} else {
			resolvedMicrophoneDeviceId = nil
		}
		if capturesMicrophone && requestedSpecificMicrophone && resolvedMicrophoneDeviceId == nil {
			fputs("MICROPHONE_CAPTURE_DEVICE_NOT_FOUND\n", stderr)
			fflush(stderr)
			capturesMicrophone = false
		}
		writesSystemAudioToSeparateTrack = capturesSystemAudio
		writesMicrophoneToSeparateTrack = capturesSystemAudio && capturesMicrophone
		if capturesMicrophone && !capturesSystemAudio {
			writesMicrophoneToSeparateTrack = true
		}
		let requestedFPS = max(targetCaptureFPS, config.fps ?? targetCaptureFPS)
		streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(requestedFPS))
		streamConfig.queueDepth = 6
		streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
		streamConfig.showsCursor = false
		streamConfig.capturesAudio = capturesSystemAudio || capturesMicrophone
		streamConfig.sampleRate = 48000
		streamConfig.channelCount = 2
		streamConfig.excludesCurrentProcessAudio = true

		if capturesMicrophone {
			streamConfig.setValue(true, forKey: "captureMicrophone")
			if let microphoneDeviceId = resolvedMicrophoneDeviceId {
				streamConfig.setValue(microphoneDeviceId, forKey: "microphoneCaptureDeviceID")
			}
		}

		let filter: SCContentFilter
		let outputWidth: Int
		let outputHeight: Int

		if let windowId = config.windowId {
			trackedWindowId = windowId
			guard let window = availableContent.windows.first(where: { $0.windowID == windowId }) else {
				throw NSError(domain: "RecordlyCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Window not found"])
			}

			filter = SCContentFilter(desktopIndependentWindow: window)

			let candidateDisplay = availableContent.displays.first(where: {
				$0.frame.intersects(window.frame) || $0.frame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
			})
			let scaleFactor = ScreenCaptureRecorder.scaleFactor(for: candidateDisplay?.displayID ?? CGMainDisplayID())
			outputWidth = max(2, Int(window.frame.width) * scaleFactor)
			outputHeight = max(2, Int(window.frame.height) * scaleFactor)
			if #available(macOS 14.0, *) {
				streamConfig.ignoreShadowsSingleWindow = true
			}
			streamConfig.width = outputWidth
			streamConfig.height = outputHeight
		} else {
			trackedWindowId = nil
			let displayId = config.displayId ?? CGMainDisplayID()
			guard let display = availableContent.displays.first(where: { $0.displayID == displayId }) else {
				throw NSError(domain: "RecordlyCapture", code: 4, userInfo: [NSLocalizedDescriptionKey: "Display not found"])
			}

			filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
			let displayBounds = CGDisplayBounds(display.displayID)
			let scaleFactor = ScreenCaptureRecorder.scaleFactor(for: display.displayID)
			outputWidth = max(2, Int(displayBounds.width) * scaleFactor)
			outputHeight = max(2, Int(displayBounds.height) * scaleFactor)
			streamConfig.width = outputWidth
			streamConfig.height = outputHeight
		}

		let destinationURL: URL
		if let outputPath = config.outputPath, !outputPath.isEmpty {
			destinationURL = URL(fileURLWithPath: outputPath)
		} else {
			destinationURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
				.appendingPathComponent("output_\(Int(Date().timeIntervalSince1970)).mp4")
		}

		outputURL = destinationURL
		let outputFileType: AVFileType = destinationURL.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
		assetWriter = try AVAssetWriter(url: destinationURL, fileType: outputFileType)
		microphoneOutputURL = nil
		firstSystemAudioSampleTime = nil
		firstMicrophoneSampleTime = nil
		audioTimelineCorrectors = [:]
		audioTimelineLabels = [:]

		guard let assistant = AVOutputSettingsAssistant(preset: .preset3840x2160) else {
			throw NSError(domain: "RecordlyCapture", code: 5, userInfo: [NSLocalizedDescriptionKey: "Unable to create output settings assistant"])
		}

		assistant.sourceVideoFormat = try CMVideoFormatDescription(
			videoCodecType: .h264,
			width: outputWidth,
			height: outputHeight
		)

		guard var outputSettings = assistant.videoSettings else {
			throw NSError(domain: "RecordlyCapture", code: 6, userInfo: [NSLocalizedDescriptionKey: "Output settings unavailable"])
		}

		outputSettings[AVVideoWidthKey] = outputWidth
		outputSettings[AVVideoHeightKey] = outputHeight

		let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
		videoInput.expectsMediaDataInRealTime = true

		guard let assetWriter = assetWriter, assetWriter.canAdd(videoInput) else {
			throw NSError(domain: "RecordlyCapture", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unable to add video writer input"])
		}

		assetWriter.add(videoInput)
		self.videoInput = videoInput

		// Keep microphone-only captures out of the inline video track when the
		// same microphone is already written as a dedicated companion track.
		let writesInlineAudio = capturesSystemAudio || (capturesMicrophone && !writesMicrophoneToSeparateTrack)
		if writesInlineAudio {
			let inlineAudio = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioOutputSettings(bitRate: 192_000))
			inlineAudio.expectsMediaDataInRealTime = true
			if assetWriter.canAdd(inlineAudio) {
				assetWriter.add(inlineAudio)
				self.inlineAudioInput = inlineAudio
			}
		}

		if writesSystemAudioToSeparateTrack {
			guard let systemAudioOutputPath = config.systemAudioOutputPath, !systemAudioOutputPath.isEmpty else {
				throw NSError(domain: "RecordlyCapture", code: 11, userInfo: [NSLocalizedDescriptionKey: "Missing system audio output path for audio capture"])
			}

			let systemAudioURL = URL(fileURLWithPath: systemAudioOutputPath)
			let systemAudioWriter = try AVAssetWriter(url: systemAudioURL, fileType: .m4a)
			let systemAudioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioOutputSettings(bitRate: 160_000))
			systemAudioInput.expectsMediaDataInRealTime = true

			guard systemAudioWriter.canAdd(systemAudioInput) else {
				throw NSError(domain: "RecordlyCapture", code: 12, userInfo: [NSLocalizedDescriptionKey: "Unable to add system audio writer input"])
			}

			systemAudioWriter.add(systemAudioInput)
			self.systemAudioWriter = systemAudioWriter
			self.systemAudioInput = systemAudioInput

			guard systemAudioWriter.startWriting() else {
				throw NSError(domain: "RecordlyCapture", code: 13, userInfo: [NSLocalizedDescriptionKey: systemAudioWriter.error?.localizedDescription ?? "Unable to start system audio writing"])
			}

			systemAudioWriter.startSession(atSourceTime: .zero)
		}

		if writesMicrophoneToSeparateTrack {
			guard let microphoneOutputPath = config.microphoneOutputPath, !microphoneOutputPath.isEmpty else {
				throw NSError(domain: "RecordlyCapture", code: 14, userInfo: [NSLocalizedDescriptionKey: "Missing microphone output path for microphone capture"])
			}

			let microphoneURL = URL(fileURLWithPath: microphoneOutputPath)
			microphoneOutputURL = microphoneURL
			let microphoneWriter = try AVAssetWriter(url: microphoneURL, fileType: .m4a)
			let microphoneInput = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioOutputSettings(bitRate: 128_000))
			microphoneInput.expectsMediaDataInRealTime = true

			guard microphoneWriter.canAdd(microphoneInput) else {
				throw NSError(domain: "RecordlyCapture", code: 15, userInfo: [NSLocalizedDescriptionKey: "Unable to add microphone writer input"])
			}

			microphoneWriter.add(microphoneInput)
			self.microphoneOnlyWriter = microphoneWriter
			self.microphoneOnlyInput = microphoneInput

			guard microphoneWriter.startWriting() else {
				throw NSError(domain: "RecordlyCapture", code: 16, userInfo: [NSLocalizedDescriptionKey: microphoneWriter.error?.localizedDescription ?? "Unable to start microphone audio writing"])
			}

			microphoneWriter.startSession(atSourceTime: .zero)
		}

		let stream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
		self.stream = stream
		streamConfiguration = streamConfig
		outputPixelWidth = outputWidth
		outputPixelHeight = outputHeight
		microphoneMuted = false
		activeMicrophoneDeviceId = resolvedMicrophoneDeviceId
		reportedMicrophoneWriterFailure = false
		try addStreamOutputs(to: stream)
		try await stream.startCapture()

		guard assetWriter.startWriting() else {
			throw NSError(domain: "RecordlyCapture", code: 8, userInfo: [NSLocalizedDescriptionKey: assetWriter.error?.localizedDescription ?? "Unable to start video writing"])
		}

		assetWriter.startSession(atSourceTime: .zero)
		sessionStarted = true
		isRecording = true
		isPaused = false
		sourceUnavailable = false
		streamStoppedBySystem = false
		pauseStartedHostTime = nil
		pendingResumeAdjustment = false
		accumulatedPausedDuration = .zero
		frameCount = 0
		firstSampleTime = .zero
		lastVideoPresentationTime = .zero
		lastVideoDuration = .zero
		startWindowValidationIfNeeded()
		print("Recording started")
		fflush(stdout)
	}

	func stopCapture() async throws -> String {
		guard isRecording else {
			throw NSError(domain: "RecordlyCapture", code: 9, userInfo: [NSLocalizedDescriptionKey: "No recording in progress"])
		}

		return try await finishCapture()
	}

	private func addStreamOutputs(to stream: SCStream) throws {
		try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
		if capturesSystemAudio {
			try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
		}
		if capturesMicrophone {
			guard let microphoneOutputType = SCStreamOutputType(rawValue: microphoneOutputTypeRawValue) else {
				throw NSError(
					domain: "RecordlyCapture",
					code: 17,
					userInfo: [NSLocalizedDescriptionKey: "Microphone stream output type is unavailable"]
				)
			}
			try stream.addStreamOutput(self, type: microphoneOutputType, sampleHandlerQueue: queue)
		}
	}

	func pauseCapture() {
		guard isRecording, !isPaused else { return }
		isPaused = true
		pauseStartedHostTime = CMClockGetTime(CMClockGetHostTimeClock())
		pendingResumeAdjustment = false
	}

	func resumeCapture() {
		guard isRecording, isPaused else { return }
		// Resuming without a source would freeze the video on the closed window.
		guard !sourceUnavailable else {
			print("RESUME_REFUSED_SOURCE_UNAVAILABLE")
			fflush(stdout)
			return
		}
		isPaused = false
		pendingResumeAdjustment = true
	}

	/// Fits a content size into the fixed output frame, centered, preserving
	/// aspect ratio. Returns the rect in output pixels.
	static func letterboxRect(contentWidth: Double, contentHeight: Double, outputWidth: Double, outputHeight: Double) -> CGRect {
		guard contentWidth > 0, contentHeight > 0, outputWidth > 0, outputHeight > 0 else {
			return CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight)
		}
		let scale = min(outputWidth / contentWidth, outputHeight / contentHeight)
		let width = (contentWidth * scale).rounded()
		let height = (contentHeight * scale).rounded()
		return CGRect(
			x: ((outputWidth - width) / 2).rounded(),
			y: ((outputHeight - height) / 2).rounded(),
			width: width,
			height: height
		)
	}

	/// Points the running stream at another window or display while paused.
	/// The output resolution stays fixed; the new content is letterboxed into it.
	func switchSource(configJSON: String) async throws -> NormalizedViewport {
		guard isRecording, isPaused, let stream, let streamConfiguration else {
			throw NSError(domain: "RecordlyCapture", code: 30, userInfo: [NSLocalizedDescriptionKey: "Source can only be switched while the recording is paused"])
		}
		guard let data = configJSON.data(using: .utf8) else {
			throw NSError(domain: "RecordlyCapture", code: 31, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON input"])
		}
		let config = try JSONDecoder().decode(SourceSwitchConfig.self, from: data)
		let availableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

		let filter: SCContentFilter
		let contentWidth: Double
		let contentHeight: Double
		let nextTrackedWindowId: UInt32?
		if let windowId = config.windowId {
			guard let window = availableContent.windows.first(where: { $0.windowID == windowId }) else {
				throw NSError(domain: "RecordlyCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Window not found"])
			}
			filter = SCContentFilter(desktopIndependentWindow: window)
			let candidateDisplay = availableContent.displays.first(where: {
				$0.frame.intersects(window.frame) || $0.frame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
			})
			let scaleFactor = Double(ScreenCaptureRecorder.scaleFactor(for: candidateDisplay?.displayID ?? CGMainDisplayID()))
			contentWidth = Double(window.frame.width) * scaleFactor
			contentHeight = Double(window.frame.height) * scaleFactor
			nextTrackedWindowId = windowId
		} else {
			let displayId = config.displayId ?? CGMainDisplayID()
			guard let display = availableContent.displays.first(where: { $0.displayID == displayId }) else {
				throw NSError(domain: "RecordlyCapture", code: 4, userInfo: [NSLocalizedDescriptionKey: "Display not found"])
			}
			filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
			let displayBounds = CGDisplayBounds(display.displayID)
			let scaleFactor = Double(ScreenCaptureRecorder.scaleFactor(for: display.displayID))
			contentWidth = Double(displayBounds.width) * scaleFactor
			contentHeight = Double(displayBounds.height) * scaleFactor
			nextTrackedWindowId = nil
		}

		let outputWidth = Double(outputPixelWidth)
		let outputHeight = Double(outputPixelHeight)
		let destination = Self.letterboxRect(
			contentWidth: contentWidth,
			contentHeight: contentHeight,
			outputWidth: outputWidth,
			outputHeight: outputHeight
		)
		streamConfiguration.width = outputPixelWidth
		streamConfiguration.height = outputPixelHeight
		streamConfiguration.scalesToFit = true
		streamConfiguration.destinationRect = destination
		if #available(macOS 14.0, *) {
			streamConfiguration.preservesAspectRatio = true
			streamConfiguration.ignoreShadowsSingleWindow = nextTrackedWindowId != nil
		}

		if streamStoppedBySystem {
			// The old stream died with its window: continue the same take on a new one.
			let replacement = SCStream(filter: filter, configuration: streamConfiguration, delegate: self)
			try addStreamOutputs(to: replacement)
			try await replacement.startCapture()
			self.stream = replacement
			streamStoppedBySystem = false
		} else {
			try await stream.updateContentFilter(filter)
			try await stream.updateConfiguration(streamConfiguration)
		}

		sourceUnavailable = false
		trackedWindowId = nextTrackedWindowId
		startWindowValidationIfNeeded()

		return NormalizedViewport(
			x: destination.origin.x / outputWidth,
			y: destination.origin.y / outputHeight,
			width: destination.width / outputWidth,
			height: destination.height / outputHeight
		)
	}

	/// Enables, mutes or re-routes the native microphone while paused. A muted
	/// microphone keeps writing silence so the companion track stays aligned.
	func updateMicrophone(configJSON: String) async throws -> (enabled: Bool, path: String?) {
		guard isRecording, isPaused, let stream, let streamConfiguration else {
			throw NSError(domain: "RecordlyCapture", code: 40, userInfo: [NSLocalizedDescriptionKey: "Microphone can only be changed while the recording is paused"])
		}
		guard let data = configJSON.data(using: .utf8) else {
			throw NSError(domain: "RecordlyCapture", code: 41, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON input"])
		}
		let config = try JSONDecoder().decode(MicrophoneUpdateConfig.self, from: data)

		guard config.enabled else {
			microphoneMuted = true
			return (false, microphoneOutputURL?.path)
		}

		guard supportsNativeMicrophoneCapture(streamConfig: streamConfiguration) else {
			throw NSError(domain: "RecordlyCapture", code: 42, userInfo: [NSLocalizedDescriptionKey: "MICROPHONE_CAPTURE_UNAVAILABLE"])
		}

		let requestedDeviceId = Self.resolveMicrophoneCaptureDeviceID(
			config: CaptureConfig(
				fps: nil,
				displayId: nil,
				windowId: nil,
				outputPath: nil,
				capturesSystemAudio: nil,
				capturesMicrophone: true,
				systemAudioOutputPath: nil,
				microphoneDeviceId: config.microphoneDeviceId,
				microphoneLabel: config.microphoneLabel,
				microphoneOutputPath: nil
			)
		)

		if !capturesMicrophone {
			guard let microphoneOutputPath = config.microphoneOutputPath, !microphoneOutputPath.isEmpty else {
				throw NSError(domain: "RecordlyCapture", code: 43, userInfo: [NSLocalizedDescriptionKey: "Missing microphone output path for microphone capture"])
			}
			guard let microphoneOutputType = SCStreamOutputType(rawValue: microphoneOutputTypeRawValue) else {
				throw NSError(domain: "RecordlyCapture", code: 17, userInfo: [NSLocalizedDescriptionKey: "Microphone stream output type is unavailable"])
			}

			let microphoneURL = URL(fileURLWithPath: microphoneOutputPath)
			let microphoneWriter = try AVAssetWriter(url: microphoneURL, fileType: .m4a)
			let microphoneInput = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioOutputSettings(bitRate: 128_000))
			microphoneInput.expectsMediaDataInRealTime = true
			guard microphoneWriter.canAdd(microphoneInput) else {
				throw NSError(domain: "RecordlyCapture", code: 15, userInfo: [NSLocalizedDescriptionKey: "Unable to add microphone writer input"])
			}
			microphoneWriter.add(microphoneInput)
			guard microphoneWriter.startWriting() else {
				throw NSError(domain: "RecordlyCapture", code: 16, userInfo: [NSLocalizedDescriptionKey: microphoneWriter.error?.localizedDescription ?? "Unable to start microphone audio writing"])
			}
			// Same time base as the video: the first sample lands at the current
			// recording position, leaving leading silence before it.
			microphoneWriter.startSession(atSourceTime: .zero)

			streamConfiguration.capturesAudio = true
			streamConfiguration.setValue(true, forKey: "captureMicrophone")
			if let requestedDeviceId {
				streamConfiguration.setValue(requestedDeviceId, forKey: "microphoneCaptureDeviceID")
			}
			try stream.addStreamOutput(self, type: microphoneOutputType, sampleHandlerQueue: queue)
			try await stream.updateConfiguration(streamConfiguration)

			queue.sync {
				self.microphoneOnlyWriter = microphoneWriter
				self.microphoneOnlyInput = microphoneInput
				self.microphoneOutputURL = microphoneURL
				self.firstMicrophoneSampleTime = nil
				self.capturesMicrophone = true
				self.writesMicrophoneToSeparateTrack = true
				self.microphoneMuted = false
				self.activeMicrophoneDeviceId = requestedDeviceId
			}
			return (true, microphoneURL.path)
		}

		if let requestedDeviceId, requestedDeviceId != activeMicrophoneDeviceId {
			streamConfiguration.setValue(requestedDeviceId, forKey: "microphoneCaptureDeviceID")
			try await stream.updateConfiguration(streamConfiguration)
			activeMicrophoneDeviceId = requestedDeviceId
		}
		microphoneMuted = false
		return (true, microphoneOutputURL?.path)
	}

	/// Copy of an LPCM audio buffer with identical format/timing and zeroed samples.
	private static func silencedAudioCopy(of sampleBuffer: CMSampleBuffer) -> CMSampleBuffer? {
		guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
		      let sourceBlock = CMSampleBufferGetDataBuffer(sampleBuffer) else {
			return nil
		}
		let length = CMBlockBufferGetDataLength(sourceBlock)
		guard length > 0 else { return nil }

		var silentBlock: CMBlockBuffer?
		guard CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault,
			memoryBlock: nil,
			blockLength: length,
			blockAllocator: kCFAllocatorDefault,
			customBlockSource: nil,
			offsetToData: 0,
			dataLength: length,
			flags: kCMBlockBufferAssureMemoryNowFlag,
			blockBufferOut: &silentBlock
		) == kCMBlockBufferNoErr, let silentBlock else {
			return nil
		}
		guard CMBlockBufferFillDataBytes(with: 0, blockBuffer: silentBlock, offsetIntoDestination: 0, dataLength: length) == kCMBlockBufferNoErr else {
			return nil
		}

		var silentBuffer: CMSampleBuffer?
		guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
			allocator: kCFAllocatorDefault,
			dataBuffer: silentBlock,
			formatDescription: formatDescription,
			sampleCount: CMSampleBufferGetNumSamples(sampleBuffer),
			presentationTimeStamp: sampleBuffer.presentationTimeStamp,
			packetDescriptions: nil,
			sampleBufferOut: &silentBuffer
		) == noErr else {
			return nil
		}
		return silentBuffer
	}

	func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
		guard sessionStarted, sampleBuffer.isValid, isRecording else { return }
		guard let presentationTime = adjustedPresentationTime(for: sampleBuffer, outputType: outputType) else { return }

		if outputType == .screen {
			guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
					  let attachment = attachments.first,
					  let statusRawValue = attachment[SCStreamFrameInfo.status] as? Int,
					  let status = SCFrameStatus(rawValue: statusRawValue),
					  status == .complete else {
				return
			}

			guard let videoInput = videoInput, videoInput.isReadyForMoreMediaData else { return }

			if firstSampleTime == .zero {
				firstSampleTime = sampleBuffer.presentationTimeStamp
			}

			lastSampleBuffer = sampleBuffer
			let timing = CMSampleTimingInfo(duration: sampleBuffer.duration, presentationTimeStamp: presentationTime, decodeTimeStamp: sampleBuffer.decodeTimeStamp)
			if let retimedSampleBuffer = try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: [timing]) {
				videoInput.append(retimedSampleBuffer)
				lastVideoPresentationTime = presentationTime
				lastVideoDuration = sampleBuffer.duration
				frameCount += 1
			}
			return
		}

		if outputType == .audio {
			latestSystemAudioLevel = Self.normalizedAudioLevel(for: sampleBuffer)
			emitAudioLevelsIfNeeded()
			guard let systemAudioInput else { return }
			appendAudioSampleBuffer(sampleBuffer, to: systemAudioInput, firstSampleTime: &firstSystemAudioSampleTime, presentationTime: presentationTime)
			// Also write system audio to the inline video track
			if let inlineAudioInput, inlineAudioInput.isReadyForMoreMediaData {
				appendAudioSampleBuffer(sampleBuffer, to: inlineAudioInput, firstSampleTime: &firstInlineAudioSampleTime, presentationTime: presentationTime)
			}
			return
		}

		if outputType.rawValue == microphoneOutputTypeRawValue {
			// A muted microphone keeps a continuous, silent track so later
			// unmuted speech stays in sync with the video timeline.
			let microphoneBuffer = microphoneMuted ? (Self.silencedAudioCopy(of: sampleBuffer) ?? sampleBuffer) : sampleBuffer
			latestMicrophoneAudioLevel = microphoneMuted ? 0 : Self.normalizedAudioLevel(for: sampleBuffer)
			emitAudioLevelsIfNeeded()
			if microphoneMuted && microphoneBuffer === sampleBuffer {
				return
			}
			if let microphoneOnlyInput {
				appendAudioSampleBuffer(microphoneBuffer, to: microphoneOnlyInput, firstSampleTime: &firstMicrophoneSampleTime, presentationTime: presentationTime)
				if microphoneOnlyWriter?.status == .failed && !reportedMicrophoneWriterFailure {
					reportedMicrophoneWriterFailure = true
					fputs("MICROPHONE_WRITER_FAILED \(microphoneOnlyWriter?.error?.localizedDescription ?? "unknown")\n", stderr)
					fflush(stderr)
				}
			}
			if !writesMicrophoneToSeparateTrack, let inlineAudioInput, inlineAudioInput.isReadyForMoreMediaData {
				appendAudioSampleBuffer(microphoneBuffer, to: inlineAudioInput, firstSampleTime: &firstInlineAudioSampleTime, presentationTime: presentationTime)
			}
			return
		}

		return
	}

	func stream(_ stream: SCStream, didStopWithError error: Error) {
		fputs("Error: \(error.localizedDescription)\n", stderr)
		fflush(stderr)
		queue.async { [weak self] in
			guard let self, stream === self.stream else { return }
			self.streamStoppedBySystem = true
		}
	}

	private func finishCapture() async throws -> String {
		windowValidationTask?.cancel()
		windowValidationTask = nil
		trackedWindowId = nil

		if let activeStream = stream {
			do {
				try await activeStream.stopCapture()
			} catch {
				// Stream may have already been stopped by the system — continue with file finalization
			}
		}
		stream = nil
		isRecording = false

		if let originalBuffer = lastSampleBuffer, let videoInput = videoInput {
			let additionalTime = lastVideoPresentationTime + frameDuration(for: originalBuffer)
			let timing = CMSampleTimingInfo(duration: originalBuffer.duration, presentationTimeStamp: additionalTime, decodeTimeStamp: originalBuffer.decodeTimeStamp)
			if let additionalSampleBuffer = try? CMSampleBuffer(copying: originalBuffer, withNewTiming: [timing]) {
				videoInput.append(additionalSampleBuffer)
			}
		}

		let videoEndTime = lastVideoPresentationTime + (lastSampleBuffer.map { frameDuration(for: $0) } ?? .zero)
		let endTime = resolvedCaptureEndTime(videoEndTime: videoEndTime)
		assetWriter?.endSession(atSourceTime: endTime)
		videoInput?.markAsFinished()
		inlineAudioInput?.markAsFinished()
		await assetWriter?.finishWriting()

		systemAudioInput?.markAsFinished()
		await systemAudioWriter?.finishWriting()

		microphoneOnlyInput?.markAsFinished()
		await microphoneOnlyWriter?.finishWriting()

		reportAudioTimelineCorrections()

		let path = outputURL?.path ?? ""
		assetWriter = nil
		videoInput = nil
		systemAudioWriter = nil
		systemAudioInput = nil
		microphoneOnlyWriter = nil
		microphoneOnlyInput = nil
		inlineAudioInput = nil
		outputURL = nil
		microphoneOutputURL = nil
		sessionStarted = false
		firstSampleTime = .zero
		firstSystemAudioSampleTime = nil
		firstMicrophoneSampleTime = nil
		firstInlineAudioSampleTime = nil
		audioTimelineCorrectors = [:]
		audioTimelineLabels = [:]
		lastSampleBuffer = nil
		lastVideoPresentationTime = .zero
		lastVideoDuration = .zero
		lastInlineAudioPresentationTime = .invalid
		lastInlineAudioDuration = .zero
		frameCount = 0
		isPaused = false
		sourceUnavailable = false
		streamStoppedBySystem = false
		pauseStartedHostTime = nil
		pendingResumeAdjustment = false
		accumulatedPausedDuration = .zero
		capturesSystemAudio = false
		capturesMicrophone = false
		streamConfiguration = nil
		outputPixelWidth = 0
		outputPixelHeight = 0
		microphoneMuted = false
		activeMicrophoneDeviceId = nil
		writesSystemAudioToSeparateTrack = false
		writesMicrophoneToSeparateTrack = false
		latestSystemAudioLevel = 0
		latestMicrophoneAudioLevel = 0
		lastAudioLevelEmitTime = CFAbsoluteTimeGetCurrent()
		return path
	}

	private func emitAudioLevelsIfNeeded() {
		let now = CFAbsoluteTimeGetCurrent()
		guard now - lastAudioLevelEmitTime >= 0.08 else { return }
		lastAudioLevelEmitTime = now

		let systemLevel = Int((min(max(latestSystemAudioLevel, 0), 1) * 100).rounded())
		let microphoneLevel = Int((min(max(latestMicrophoneAudioLevel, 0), 1) * 100).rounded())
		print("AUDIO_LEVEL {\"system\":\(systemLevel),\"microphone\":\(microphoneLevel)}")
		fflush(stdout)
	}

	private static func normalizedAudioLevel(for sampleBuffer: CMSampleBuffer) -> Double {
		guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
			return 0
		}

		let byteLength = CMBlockBufferGetDataLength(blockBuffer)
		guard byteLength >= MemoryLayout<Float32>.size else {
			return 0
		}

		var bytes = [UInt8](repeating: 0, count: byteLength)
		let status = CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: byteLength, destination: &bytes)
		guard status == kCMBlockBufferNoErr else {
			return 0
		}

		let sumSquares = bytes.withUnsafeBytes { rawBuffer -> Double in
			let samples = rawBuffer.bindMemory(to: Float32.self)
			guard !samples.isEmpty else {
				return 0
			}

			var total = 0.0
			for sample in samples {
				let value = Double(sample)
				if value.isFinite {
					total += value * value
				}
			}
			return total / Double(samples.count)
		}

		guard sumSquares > 0 else {
			return 0
		}

		return min(1, sqrt(sumSquares) * 8)
	}

	private func adjustedPresentationTime(for sampleBuffer: CMSampleBuffer, outputType: SCStreamOutputType) -> CMTime? {
		if isPaused {
			return nil
		}

		let sampleTime = sampleBuffer.presentationTimeStamp
		if pendingResumeAdjustment, let pauseStartedHostTime {
			let pauseGap = sampleTime - pauseStartedHostTime
			if pauseGap > .zero {
				accumulatedPausedDuration = accumulatedPausedDuration + pauseGap
			}
			self.pauseStartedHostTime = nil
			pendingResumeAdjustment = false
		}

		if outputType == .screen {
			if firstSampleTime == .zero {
				firstSampleTime = sampleTime
			}
		}

		// Use video's first sample time as the common time base for ALL tracks.
		// This ensures audio files contain leading silence when audio hardware
		// delivers its first sample after the first video frame (e.g. iPhone mic
		// over Continuity Camera can lag 1-2 seconds behind).
		if firstSampleTime == .zero {
			// Video hasn't started yet — drop this audio sample to avoid
			// negative timestamps.
			return nil
		}

		return max(.zero, sampleTime - firstSampleTime - accumulatedPausedDuration)
	}

	private func frameDuration(for sampleBuffer: CMSampleBuffer) -> CMTime {
		if sampleBuffer.duration.isValid && sampleBuffer.duration > .zero {
			return sampleBuffer.duration
		}

		if lastVideoDuration.isValid && lastVideoDuration > .zero {
			return lastVideoDuration
		}

		return CMTime(value: 1, timescale: CMTimeScale(targetCaptureFPS))
	}

	private func latestInlineAudioEndTime() -> CMTime {
		guard lastInlineAudioPresentationTime.isValid else {
			return .invalid
		}

		if lastInlineAudioDuration.isValid && lastInlineAudioDuration > .zero {
			return lastInlineAudioPresentationTime + lastInlineAudioDuration
		}

		return lastInlineAudioPresentationTime
	}

	private func resolvedCaptureEndTime(videoEndTime: CMTime) -> CMTime {
		let inlineAudioEndTime = latestInlineAudioEndTime()
		guard inlineAudioEndTime.isValid else {
			return videoEndTime
		}

		if CMTimeCompare(inlineAudioEndTime, videoEndTime) <= 0 {
			return videoEndTime
		}

		// Prevent a stray inline-audio timestamp from forcing finishWriting
		// to finalize an arbitrarily long tail.
		let tailExtension = CMTimeSubtract(inlineAudioEndTime, videoEndTime)
		return videoEndTime + CMTimeMinimum(tailExtension, maxInlineAudioTailExtension)
	}

	private func appendAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput, firstSampleTime: inout CMTime?, presentationTime: CMTime) {
		let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
		guard frameCount > 0 else { return }

		if firstSampleTime == nil {
			firstSampleTime = presentationTime
		}

		// presentationTime is relative to the video's first frame (computed by
		// adjustedPresentationTime) and follows the host clock. AVAssetWriter
		// ignores timestamp gaps and writes samples back to back, so the
		// corrector keeps the written sample count on that clock.
		let key = ObjectIdentifier(input)
		let sampleRate = Self.sampleRate(of: sampleBuffer)
		var corrector = audioTimelineCorrectors[key] ?? AudioTimelineCorrector(sampleRate: sampleRate)
		if audioTimelineLabels[key] == nil {
			audioTimelineLabels[key] = audioTimelineLabel(for: input)
		}
		defer { audioTimelineCorrectors[key] = corrector }

		guard input.isReadyForMoreMediaData else {
			// Lost buffer: the next one is planned against the unchanged
			// written end, so its gap is filled with silence.
			return
		}

		let action = corrector.plan(bufferStartSeconds: presentationTime.seconds, frameCount: frameCount)
		let outputTime = CMTime(seconds: corrector.nextOutputSeconds, preferredTimescale: CMTimeScale(sampleRate.rounded()))
		let layout = AudioTimelineBuffers.layout(of: sampleBuffer)

		var buffers: [CMSampleBuffer] = []
		switch action {
		case .skip:
			corrector.didSkip(frames: frameCount)
			return
		case .pass:
			if let retimed = AudioTimelineBuffers.retimed(sampleBuffer, at: outputTime) { buffers = [retimed] }
		case .insertSilence(let silenceFrames):
			if let layout,
			   let silence = AudioTimelineBuffers.makeSilence(frames: silenceFrames, layout: layout, like: sampleBuffer, at: outputTime) {
				buffers.append(silence)
			}
			let afterSilence = CMTime(seconds: corrector.nextOutputSeconds + Double(buffers.isEmpty ? 0 : silenceFrames) / sampleRate, preferredTimescale: CMTimeScale(sampleRate.rounded()))
			if let retimed = AudioTimelineBuffers.retimed(sampleBuffer, at: afterSilence) { buffers.append(retimed) }
		case .stretch(let delta):
			if let layout, let channels = AudioTimelineBuffers.channels(of: sampleBuffer, layout: layout) {
				let stretched = channels.map { AudioTimelineCorrector.resample($0, to: frameCount + delta) }
				if let buffer = AudioTimelineBuffers.makeBuffer(channels: stretched, layout: layout, like: sampleBuffer, at: outputTime) {
					buffers = [buffer]
				}
			}
			if buffers.isEmpty, let retimed = AudioTimelineBuffers.retimed(sampleBuffer, at: outputTime) { buffers = [retimed] }
		case .dropLeading(let dropFrames):
			if let layout, let channels = AudioTimelineBuffers.channels(of: sampleBuffer, layout: layout) {
				let trimmed = channels.map { Array($0.dropFirst(dropFrames)) }
				if let buffer = AudioTimelineBuffers.makeBuffer(channels: trimmed, layout: layout, like: sampleBuffer, at: outputTime) {
					buffers = [buffer]
				}
			}
			if buffers.isEmpty, let retimed = AudioTimelineBuffers.retimed(sampleBuffer, at: outputTime) { buffers = [retimed] }
		}

		var writtenFrames = 0
		var lastAppended: CMSampleBuffer?
		for buffer in buffers {
			guard input.isReadyForMoreMediaData, input.append(buffer) else { break }
			writtenFrames += CMSampleBufferGetNumSamples(buffer)
			lastAppended = buffer
		}
		// Record what was really written; a planned action that fell back to
		// the unchanged buffer only counts as written frames.
		let effectiveAction: AudioTimelineCorrector.Action
		switch action {
		case .insertSilence(let silence) where buffers.count == 2 && writtenFrames == silence + frameCount:
			effectiveAction = action
		case .stretch(let delta) where writtenFrames == frameCount + delta:
			effectiveAction = action
		case .dropLeading(let drop) where writtenFrames == frameCount - drop:
			effectiveAction = action
		default:
			effectiveAction = .pass
		}
		corrector.didWrite(frames: writtenFrames, for: effectiveAction)

		if let lastAppended, input === inlineAudioInput {
			lastInlineAudioPresentationTime = lastAppended.presentationTimeStamp
			lastInlineAudioDuration = CMTime(value: CMTimeValue(CMSampleBufferGetNumSamples(lastAppended)), timescale: CMTimeScale(sampleRate.rounded()))
		}
	}

	private static func sampleRate(of sampleBuffer: CMSampleBuffer) -> Double {
		if let format = CMSampleBufferGetFormatDescription(sampleBuffer),
		   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
		   asbd.mSampleRate > 0 {
			return asbd.mSampleRate
		}
		return 48_000
	}

	private func audioTimelineLabel(for input: AVAssetWriterInput) -> String {
		if input === microphoneOnlyInput { return "microphone" }
		if input === systemAudioInput { return "system" }
		if input === inlineAudioInput { return "inline" }
		return "audio"
	}

	/// Prints what the correctors changed, for diagnostics (see recording.ts).
	private func reportAudioTimelineCorrections() {
		for (key, corrector) in audioTimelineCorrectors {
			let stats = corrector.stats
			let rate = corrector.sampleRate
			let label = audioTimelineLabels[key] ?? "audio"
			let json = "{\"track\":\"\(label)\",\"sampleRate\":\(Int(rate)),\"writtenSeconds\":\(String(format: "%.3f", Double(stats.writtenFrames) / rate)),\"stretchedInFrames\":\(stats.stretchedInFrames),\"stretchedOutFrames\":\(stats.stretchedOutFrames),\"silenceSeconds\":\(String(format: "%.3f", Double(stats.silenceFrames) / rate)),\"trimmedSeconds\":\(String(format: "%.3f", Double(stats.trimmedFrames) / rate))}"
			print("AUDIO_TIMELINE \(json)")
		}
		fflush(stdout)
	}

	private static func audioOutputSettings(bitRate: Int) -> [String: Any] {
		[
			AVFormatIDKey: kAudioFormatMPEG4AAC,
			AVSampleRateKey: 48_000,
			AVNumberOfChannelsKey: 2,
			AVEncoderBitRateKey: bitRate,
		]
	}

	private static func resolveMicrophoneCaptureDeviceID(config: CaptureConfig) -> String? {
		let audioDevices = AVCaptureDevice.devices(for: .audio)

		if let microphoneLabel = config.microphoneLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !microphoneLabel.isEmpty {
			if let matchedDevice = audioDevices.first(where: { $0.localizedName == microphoneLabel }) {
				return matchedDevice.uniqueID
			}

			let normalizedRequestedLabel = Self.normalizedMicrophoneLabel(microphoneLabel)
			if !normalizedRequestedLabel.isEmpty {
				if let matchedDevice = audioDevices.first(where: {
					let normalizedDeviceLabel = Self.normalizedMicrophoneLabel($0.localizedName)
					return normalizedDeviceLabel == normalizedRequestedLabel ||
						normalizedRequestedLabel.hasPrefix("\(normalizedDeviceLabel) ") ||
						normalizedDeviceLabel.hasPrefix("\(normalizedRequestedLabel) ") ||
						normalizedRequestedLabel.contains(normalizedDeviceLabel) ||
						normalizedDeviceLabel.contains(normalizedRequestedLabel)
				}) {
					return matchedDevice.uniqueID
				}
			}
		}

		if let microphoneDeviceId = config.microphoneDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines), !microphoneDeviceId.isEmpty {
			if audioDevices.contains(where: { $0.uniqueID == microphoneDeviceId }) {
				return microphoneDeviceId
			}
		}

		return nil
	}

	private static func normalizedMicrophoneLabel(_ label: String) -> String {
		let withoutSuffix = label
			.replacingOccurrences(of: #"\s+\([^)]*\)\s*$"#, with: "", options: .regularExpression)
			.trimmingCharacters(in: .whitespacesAndNewlines)
		let folded = withoutSuffix.folding(
			options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
			locale: .current
		)
		return folded
			.replacingOccurrences(of: #"[^[:alnum:]]+"#, with: " ", options: .regularExpression)
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private func supportsNativeMicrophoneCapture(streamConfig: SCStreamConfiguration) -> Bool {
		let supportsConfigSelector = streamConfig.responds(to: Selector(("setCaptureMicrophone:")))
		let supportsDeviceSelector = streamConfig.responds(to: Selector(("setMicrophoneCaptureDeviceID:")))
		let supportsOutputType = SCStreamOutputType(rawValue: microphoneOutputTypeRawValue) != nil
		return supportsConfigSelector && supportsDeviceSelector && supportsOutputType
	}

	private func startWindowValidationIfNeeded() {
		guard let trackedWindowId else {
			windowValidationTask?.cancel()
			windowValidationTask = nil
			return
		}

		windowValidationTask?.cancel()
		windowValidationTask = Task.detached(priority: .utility) { [weak self] in
			guard let self else { return }
			while !Task.isCancelled {
				try? await Task.sleep(nanoseconds: 500_000_000)
				if Task.isCancelled { return }
				guard self.isRecording else { return }

				do {
					let availableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
					let windowStillAvailable = availableContent.windows.contains(where: { $0.windowID == trackedWindowId })
					if !windowStillAvailable {
						// Keep the take: pause it and let the app offer another source.
						self.queue.sync {
							self.pauseCapture()
							self.sourceUnavailable = true
							self.trackedWindowId = nil
						}
						print("SOURCE_UNAVAILABLE_PAUSED")
						fflush(stdout)
						return
					}
				} catch {
					continue
				}
			}
		}
	}

	private static func scaleFactor(for displayId: CGDirectDisplayID) -> Int {
		guard let mode = CGDisplayCopyDisplayMode(displayId) else {
			return 1
		}
		return max(1, mode.pixelWidth / max(1, mode.width))
	}
}

final class RecorderService {
	private let recorder = ScreenCaptureRecorder()
	private let queue = DispatchQueue(label: "recordly.screencapturekit.commands")
	private let completionGroup = DispatchGroup()

	func start(configJSON: String) {
		completionGroup.enter()
		queue.async {
			Task {
				do {
					try await self.recorder.startCapture(configJSON: configJSON)
				} catch {
					fputs("Error starting capture: \(error.localizedDescription)\n", stderr)
					fflush(stderr)
					self.completionGroup.leave()
				}
			}
		}
	}

	func stop() {
		queue.async {
			Task {
				do {
					let outputPath = try await self.recorder.stopCapture()
					print("Recording stopped. Output path: \(outputPath)")
					fflush(stdout)
					self.completionGroup.leave()
				} catch {
					fputs("Error stopping capture: \(error.localizedDescription)\n", stderr)
					fflush(stderr)
					self.completionGroup.leave()
				}
			}
		}
	}

	func pause() {
		queue.async {
			self.recorder.pauseCapture()
		}
	}

	func resume() {
		queue.async {
			self.recorder.resumeCapture()
		}
	}

	func switchSource(configJSON: String) {
		queue.async {
			Task {
				do {
					let viewport = try await self.recorder.switchSource(configJSON: configJSON)
					let data = try JSONEncoder().encode(["viewport": viewport])
					print("SOURCE_SWITCHED \(String(data: data, encoding: .utf8) ?? "{}")")
				} catch {
					print("SOURCE_SWITCH_FAILED \(error.localizedDescription)")
				}
				fflush(stdout)
			}
		}
	}

	func updateMicrophone(configJSON: String) {
		queue.async {
			Task {
				do {
					let result = try await self.recorder.updateMicrophone(configJSON: configJSON)
					var payload: [String: String] = ["enabled": result.enabled ? "true" : "false"]
					if let path = result.path {
						payload["path"] = path
					}
					let data = try JSONEncoder().encode(payload)
					print("MICROPHONE_UPDATED \(String(data: data, encoding: .utf8) ?? "{}")")
				} catch {
					print("MICROPHONE_UPDATE_FAILED \(error.localizedDescription)")
				}
				fflush(stdout)
			}
		}
	}

	func waitUntilFinished() {
		completionGroup.wait()
	}
}

guard CommandLine.arguments.count >= 2 else {
	fputs("Missing config JSON\n", stderr)
	fflush(stderr)
	exit(1)
}

// Force CoreGraphics Services initialization on the main thread.
// Without this, SCContentFilter(desktopIndependentWindow:) crashes with
// CGS_REQUIRE_INIT because CGS is never initialised in a CLI tool.
let _ = CGMainDisplayID()

// Pre-flight check: ensure screen recording permission is granted before
// attempting capture. On macOS 15+, a one-session grant may expire after the
// parent app restarts.  CGRequestScreenCaptureAccess() will trigger the
// system-level permission dialog (or open System Settings) when not yet granted.
if !CGPreflightScreenCaptureAccess() {
	let granted = CGRequestScreenCaptureAccess()
	if !granted {
		fputs("SCREEN_RECORDING_PERMISSION_DENIED\n", stderr)
		fflush(stderr)
		exit(1)
	}
}

// Pre-flight check for microphone access when mic capture is requested.
if let configData = CommandLine.arguments[1].data(using: .utf8),
   let config = try? JSONDecoder().decode(CaptureConfig.self, from: configData),
   config.capturesMicrophone == true {
	switch AVCaptureDevice.authorizationStatus(for: .audio) {
	case .authorized:
		break
	case .notDetermined:
		let sem = DispatchSemaphore(value: 0)
		AVCaptureDevice.requestAccess(for: .audio) { _ in sem.signal() }
		sem.wait()
		if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
			fputs("MICROPHONE_PERMISSION_DENIED\n", stderr)
			fflush(stderr)
			exit(1)
		}
	default:
		fputs("MICROPHONE_PERMISSION_DENIED\n", stderr)
		fflush(stderr)
		exit(1)
	}
}

let service = RecorderService()
service.start(configJSON: CommandLine.arguments[1])

DispatchQueue.global(qos: .utility).async {
	while let rawInput = readLine(strippingNewline: true) {
		let input = rawInput.lowercased()
		// JSON payload commands keep their original case (paths, device ids).
		if input.hasPrefix("switch_source ") {
			service.switchSource(configJSON: String(rawInput.dropFirst("switch_source ".count)))
			continue
		}

		if input.hasPrefix("set_microphone ") {
			service.updateMicrophone(configJSON: String(rawInput.dropFirst("set_microphone ".count)))
			continue
		}

		if input == "pause" {
			service.pause()
			continue
		}

		if input == "resume" {
			service.resume()
			continue
		}

		if input == "stop" {
			service.stop()
			break
		}
	}
}

service.waitUntilFinished()
