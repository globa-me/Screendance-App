import {
	ArrowClockwiseIcon,
	ArrowsInSimpleIcon,
	ArrowsOutSimpleIcon,
	CaretUpIcon,
	DotsThreeVerticalIcon,
	MicrophoneIcon,
	MicrophoneSlashIcon,
	MinusIcon,
	MonitorIcon,
	TimerIcon,
	VideoCameraIcon,
	VideoCameraSlashIcon,
	XIcon,
} from "@phosphor-icons/react";
import { AnimatePresence, motion } from "motion/react";
import { toast } from "sonner";
import { useCallback, useEffect, useRef, useState } from "react";
import { RxDragHandleDots2 } from "react-icons/rx";
import { Separator } from "@/components/ui/separator";
import { useScopedT } from "../../contexts/I18nContext";
import { useMicrophoneDevices } from "../../hooks/useMicrophoneDevices";
import { useScreenRecorder } from "../../hooks/useScreenRecorder";
import { useVideoDevices } from "../../hooks/useVideoDevices";
import {
	loadWebcamResolutionId,
	saveWebcamResolutionId,
	type WebcamResolutionId,
} from "../../hooks/webcamConstraints";
import { Button } from "../ui/button";
import { useRecorderAutomation } from "./automation/useRecorderAutomation";
import { HudInteractionContext } from "./contexts/HudInteractionContext";
import {
	canToggleFloatingWebcamPreview,
	WEBCAM_PREVIEW_SIZE_PX,
} from "./floatingWebcamPreview";
import { useHudBarDrag } from "./hooks/useHudBarDrag";
import { useLaunchHudInteractionState } from "./hooks/useLaunchHudInteractionState";
import { useLaunchWindowActions } from "./hooks/useLaunchWindowActions";
import { useLaunchWindowSystemState } from "./hooks/useLaunchWindowSystemState";
import { useRecordingTimer } from "./hooks/useRecordingTimer";
import { useWebcamPreviewOverlay } from "./hooks/useWebcamPreviewOverlay";
import styles from "./LaunchWindow.module.css";
import { CountdownPopover } from "./popovers/CountdownPopover";
import {
	LaunchPopoverCoordinatorProvider,
	useLaunchPopoverCoordinator,
} from "./popovers/LaunchPopoverCoordinator";
import { MicPopover } from "./popovers/MicPopover";
import { MorePopover } from "./popovers/MorePopover";
import { ProjectPopover } from "./popovers/ProjectPopover";
import { SourcePopover } from "./popovers/SourcePopover";
import { WebcamPopover } from "./popovers/WebcamPopover";
import { RecordingControls } from "./RecordingControls";
import { MarqueeText } from "./SourceSelector";

const SHOW_DEV_UPDATE_PREVIEW = import.meta.env.DEV;

export function LaunchWindow() {
	return (
		<LaunchPopoverCoordinatorProvider>
			<LaunchWindowContent />
		</LaunchPopoverCoordinatorProvider>
	);
}

function LaunchWindowContent() {
	const t = useScopedT("launch");
	const { openId, requestClose, requestOpen } = useLaunchPopoverCoordinator();
	const [automationControlled] = useState(
		() => new URLSearchParams(window.location.search).get("automation") === "1",
	);
	const recorder = useScreenRecorder();

	const {
		recording,
		paused,
		finalizing,
		countdownActive,
		toggleRecording,
		pauseRecording,
		resumeRecording,
		cancelRecording,
		microphoneEnabled,
		setMicrophoneEnabled,
		microphoneDeviceId,
		setMicrophoneDeviceId,
		systemAudioEnabled,
		setSystemAudioEnabled,
		recordingAudioSources,
		recordingAudioLevels,
		webcamEnabled,
		setWebcamEnabled,
		webcamDeviceId,
		setWebcamDeviceId,
		countdownDelay,
		setCountdownDelay,
		preparePermissions,
		liveCapture,
	} = recorder;

	const { elapsed, formatTime } = useRecordingTimer(recording, paused);
	const hudContentRef = useRef<HTMLDivElement>(null);
	const hudBarRef = useRef<HTMLDivElement>(null);

	const {
		selectedSource,
		selectedSourceId,
		hasSelectedSource,
		projectLibraryEntries,
		handleSourceSelect,
		openVideoFile,
		openProjectFromLibrary,
		syncSelectedSource,
		refreshProjectLibrary,
	} = useLaunchWindowActions();

	useRecorderAutomation({
		recorder,
		onSelectedSource: syncSelectedSource,
		controlledInitially: automationControlled,
	});
	const prepareLaunchPermissions = useCallback(
		(options: { startup?: boolean }) =>
			automationControlled ? Promise.resolve(true) : preparePermissions(options),
		[automationControlled, preparePermissions],
	);
	const showWebcamControls = webcamEnabled && !recording && !automationControlled;
	const { devices, selectedDeviceId, setSelectedDeviceId } = useMicrophoneDevices(
		!automationControlled && (microphoneEnabled || openId === "mic"),
		microphoneDeviceId,
	);
	const {
		devices: videoDevices,
		selectedDeviceId: selectedVideoDeviceId,
		setSelectedDeviceId: setSelectedVideoDeviceId,
	} = useVideoDevices(!automationControlled && (webcamEnabled || openId === "webcam"));

	const {
		hudOverlayMousePassthroughSupported,
		platform,
		appVersion,
		hideHudFromCapture,
		chooseRecordingsDirectory,
		toggleHudCaptureProtection,
	} = useLaunchWindowSystemState(prepareLaunchPermissions);

	const supportsHudCaptureProtection = platform !== "linux";

	useEffect(() => {
		if (automationControlled || !selectedDeviceId) {
			return;
		}

		setMicrophoneDeviceId(selectedDeviceId === "default" ? undefined : selectedDeviceId);
	}, [automationControlled, selectedDeviceId, setMicrophoneDeviceId]);

	useEffect(() => {
		if (!automationControlled && selectedVideoDeviceId && selectedVideoDeviceId !== "default") {
			setWebcamDeviceId(selectedVideoDeviceId);
		}
	}, [automationControlled, selectedVideoDeviceId, setWebcamDeviceId]);

	// Remembered across launches; read again by the recorder when a take starts.
	const [webcamResolutionId, setWebcamResolutionIdState] =
		useState<WebcamResolutionId>(loadWebcamResolutionId);
	const setWebcamResolutionId = useCallback((id: WebcamResolutionId) => {
		saveWebcamResolutionId(id);
		setWebcamResolutionIdState(id);
	}, []);
	const {
		showFloatingWebcamPreview,
		setShowFloatingWebcamPreview,
		showRecordingWebcamPreview,
		webcamPreviewOffset,
		recordingWebcamPreviewContainerRef,
		isWebcamPreviewDraggingRef,
		webcamPreviewDragStartRef,
		handleWebcamPreviewPointerDown,
		handleWebcamPreviewPointerMove,
		handleWebcamPreviewPointerUp,
		setWebcamPreviewNode,
		setRecordingWebcamPreviewNode,
		webcamPreviewSize,
		cycleWebcamPreviewSize,
		webcamPreviewCollapsed,
		setWebcamPreviewCollapsed,
		wasWebcamPreviewJustDragged,
	} = useWebcamPreviewOverlay({
		webcamEnabled: webcamEnabled && !automationControlled,
		webcamDeviceId,
		showWebcamControls,
		webcamPopoverOpen: openId === "webcam",
		hudOverlayMousePassthroughSupported,
	});

	// With the floating camera visible, "hide" folds only the control bar into a
	// small pill so the camera stays on screen. Without it, the whole HUD window
	// is minimized as before.
	const [hudBarCollapsed, setHudBarCollapsed] = useState(false);
	const handleHideHud = useCallback(() => {
		if (showRecordingWebcamPreview) {
			if (openId) requestClose(openId);
			setHudBarCollapsed(true);
			return;
		}
		window.electronAPI?.hudOverlayHide?.();
	}, [openId, requestClose, showRecordingWebcamPreview]);

	useEffect(() => {
		return window.electronAPI?.onHudOverlayExpandBar?.(() => setHudBarCollapsed(false));
	}, []);

	useEffect(() => {
		if (!showRecordingWebcamPreview) setHudBarCollapsed(false);
	}, [showRecordingWebcamPreview]);

	const {
		recordingHudOffset,
		isHudDragging,
		hudBarTransformRef,
		isHudDraggingRef,
		handleHudBarPointerDown,
		handleHudBarPointerMove,
		handleHudBarPointerUp,
	} = useHudBarDrag({
		hudContentRef,
		hudBarRef,
		recordingWebcamPreviewContainerRef,
	});

	const { handleHudMouseEnter, handleHudMouseLeave, beginInteractiveHudAction } =
		useLaunchHudInteractionState({
			openId,
			isHudDraggingRef,
			isWebcamPreviewDraggingRef,
			webcamPreviewDragStartRef,
		});

	useEffect(() => {
		let mounted = true;

		void window.electronAPI.getSelectedSource().then((source) => {
			if (mounted) syncSelectedSource(source);
		});

		const cleanup = window.electronAPI.onSelectedSourceChanged((source) => {
			if (mounted) syncSelectedSource(source);
		});

		return () => {
			mounted = false;
			cleanup?.();
		};
	}, [syncSelectedSource]);

	useEffect(() => {
		const cleanupSelect = window.electronAPI.onGlobalShortcutSelectSource?.(() => {
			beginInteractiveHudAction();
			requestOpen("sources");
		});
		const cleanupToggle = window.electronAPI.onGlobalShortcutToggleRecording?.(() => {
			if (recording || hasSelectedSource || platform === "linux") {
				void toggleRecording();
				return;
			}

			beginInteractiveHudAction();
			requestOpen("sources");
		});

		return () => {
			cleanupSelect?.();
			cleanupToggle?.();
		};
	}, [
		beginInteractiveHudAction,
		hasSelectedSource,
		platform,
		recording,
		requestOpen,
		toggleRecording,
	]);

	const hudStateTransition = {
		duration: 0.24,
		ease: [0.22, 1, 0.36, 1] as const,
	};

	const applyLiveCaptureChange = useCallback(
		async (change: () => Promise<{ success: boolean; message?: string }>) => {
			const result = await change();
			if (!result.success) {
				toast.error(t("recording.liveChangeFailed"), {
					description: result.message,
				});
			}
			return result.success;
		},
		[t],
	);

	// The recorded window closed and the take was paused: offer another source.
	const needsReplacementSource = liveCapture.available && liveCapture.sourceUnavailable;
	useEffect(() => {
		if (!needsReplacementSource) return;
		beginInteractiveHudAction();
		requestOpen("sources");
	}, [beginInteractiveHudAction, needsReplacementSource, requestOpen]);

	// While a macOS recording is paused, the source, microphone and webcam can
	// change without ending the take (see useScreenRecorder.liveCapture).
	const pausedCaptureControls = liveCapture.available ? (
		<>
			<SourcePopover
				selectedSource={selectedSource}
				selectedSourceId={selectedSourceId}
				onSourceSelect={async (source) => {
					const switched = await applyLiveCaptureChange(() =>
						liveCapture.switchSource(source),
					);
					if (switched) {
						toast.success(t("recording.liveChangeSwitchedSource"), {
							description: source.appName
								? `${source.appName} — ${source.name}`
								: source.name,
						});
					}
				}}
				onOpen={beginInteractiveHudAction}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={t("recording.switchSourceWhilePaused")}
						aria-label={t("recording.switchSourceWhilePaused")}
					>
						<MonitorIcon size={18} />
					</Button>
				}
			/>
			<MicPopover
				systemAudioEnabled={systemAudioEnabled}
				microphoneEnabled={microphoneEnabled}
				onDisableMicrophone={() => {
					void applyLiveCaptureChange(() => liveCapture.setMicrophone(false));
				}}
				devices={devices}
				microphoneDeviceId={microphoneDeviceId}
				selectedDeviceId={selectedDeviceId}
				onSelectDevice={(deviceId) => {
					setSelectedDeviceId(deviceId);
					void applyLiveCaptureChange(() => liveCapture.setMicrophone(true, deviceId));
				}}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={
							microphoneEnabled
								? t("recording.disableMicrophone")
								: t("recording.enableMicrophone")
						}
						className={microphoneEnabled ? styles.ibActive : ""}
					>
						{microphoneEnabled ? (
							<MicrophoneIcon size={18} />
						) : (
							<MicrophoneSlashIcon size={18} />
						)}
					</Button>
				}
			/>
			<WebcamPopover
				webcamEnabled={webcamEnabled}
				onDisableWebcam={() => {
					void applyLiveCaptureChange(() => liveCapture.setWebcam(false));
				}}
				canToggleFloatingPreview={false}
				showFloatingWebcamPreview={showFloatingWebcamPreview}
				onToggleFloatingPreview={() => setShowFloatingWebcamPreview((current) => !current)}
				showWebcamControls={false}
				setWebcamPreviewNode={setWebcamPreviewNode}
				videoDevices={videoDevices}
				webcamDeviceId={webcamDeviceId}
				selectedVideoDeviceId={selectedVideoDeviceId}
				onSelectVideoDevice={(deviceId) => {
					setSelectedVideoDeviceId(deviceId);
					void applyLiveCaptureChange(() => liveCapture.setWebcam(true, deviceId));
				}}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={
							webcamEnabled
								? t("recording.disableWebcam")
								: t("recording.enableWebcam")
						}
						className={webcamEnabled ? styles.ibActive : ""}
					>
						{webcamEnabled ? (
							<VideoCameraIcon size={18} />
						) : (
							<VideoCameraSlashIcon size={18} />
						)}
					</Button>
				}
			/>
		</>
	) : null;

	const recordingControls = (
		<RecordingControls
			pausedCaptureControls={pausedCaptureControls}
			paused={paused}
			microphoneEnabled={microphoneEnabled}
			systemAudioEnabled={systemAudioEnabled}
			recordingAudioSources={recordingAudioSources}
			recordingAudioLevels={recordingAudioLevels}
			elapsed={elapsed}
			onToggleMicrophone={() => setMicrophoneEnabled(!microphoneEnabled)}
			onPauseResume={paused ? resumeRecording : pauseRecording}
			onStopRecording={toggleRecording}
			onHideHud={handleHideHud}
			onCancelRecording={cancelRecording}
			formatTime={formatTime}
		/>
	);

	const idleControls = (
		<>
			{platform !== "linux" && (
				<>
					<SourcePopover
						selectedSource={selectedSource}
						selectedSourceId={selectedSourceId}
						onSourceSelect={handleSourceSelect}
						onOpen={beginInteractiveHudAction}
						trigger={
							<Button
								variant="outline"
								size="lg"
								className={`${styles.electronNoDrag} group gap-2 px-3 min-w-0 max-w-[180px] rounded-[11px] font-medium text-[12px] shrink-0 border-[var(--launch-border)] bg-[var(--launch-surface)] text-[var(--launch-text)] hover:border-[var(--launch-border-strong)] hover:bg-[var(--launch-hover)] transition-all ${openId === "sources" ? "border-[var(--launch-border-strong)] bg-[var(--launch-hover)]" : ""}`}
								title={selectedSource}
							>
								<MonitorIcon size={16} className="shrink-0" />
								<div className="flex-1 min-w-0 overflow-hidden">
									<MarqueeText text={selectedSource} />
								</div>
								<CaretUpIcon
									size={10}
									className={`text-[#6b6b78] ml-0.5 shrink-0 transition-transform duration-200 ${
										openId === "sources" ? "" : "rotate-180"
									}`}
								/>
							</Button>
						}
					/>

					<Separator orientation="vertical" className="mx-[5px] h-6" />
				</>
			)}

			<MicPopover
				disabled={recording}
				systemAudioEnabled={systemAudioEnabled}
				onToggleSystemAudio={() => setSystemAudioEnabled(!systemAudioEnabled)}
				microphoneEnabled={microphoneEnabled}
				onDisableMicrophone={() => setMicrophoneEnabled(false)}
				devices={devices}
				microphoneDeviceId={microphoneDeviceId}
				selectedDeviceId={selectedDeviceId}
				onSelectDevice={(deviceId) => {
					setMicrophoneEnabled(true);
					setSelectedDeviceId(deviceId);
					setMicrophoneDeviceId(deviceId === "default" ? undefined : deviceId);
				}}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={
							microphoneEnabled
								? t("recording.disableMicrophone")
								: t("recording.enableMicrophone")
						}
						className={microphoneEnabled ? styles.ibActive : ""}
					>
						{microphoneEnabled ? (
							<MicrophoneIcon size={18} />
						) : (
							<MicrophoneSlashIcon size={18} />
						)}
					</Button>
				}
			/>

			<WebcamPopover
				disabled={recording}
				webcamEnabled={webcamEnabled}
				onDisableWebcam={() => setWebcamEnabled(false)}
				canToggleFloatingPreview={canToggleFloatingWebcamPreview(
					hudOverlayMousePassthroughSupported,
				)}
				showFloatingWebcamPreview={showFloatingWebcamPreview}
				onToggleFloatingPreview={() => setShowFloatingWebcamPreview((current) => !current)}
				showWebcamControls={showWebcamControls}
				setWebcamPreviewNode={setWebcamPreviewNode}
				videoDevices={videoDevices}
				webcamDeviceId={webcamDeviceId}
				selectedVideoDeviceId={selectedVideoDeviceId}
				onSelectVideoDevice={(deviceId) => {
					setWebcamEnabled(true);
					setSelectedVideoDeviceId(deviceId);
					setWebcamDeviceId(deviceId);
				}}
				webcamResolution={
					recording
						? undefined
						: { value: webcamResolutionId, onChange: setWebcamResolutionId }
				}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={
							webcamEnabled
								? t("recording.disableWebcam")
								: t("recording.enableWebcam")
						}
						className={webcamEnabled ? styles.ibActive : ""}
					>
						{webcamEnabled ? (
							<VideoCameraIcon size={18} />
						) : (
							<VideoCameraSlashIcon size={18} />
						)}
					</Button>
				}
			/>

			<CountdownPopover
				countdownDelay={countdownDelay}
				onSelectDelay={setCountdownDelay}
				trigger={
					<Button
						variant="ghost"
						size="icon"
						iconSize="lg"
						title={t("recording.countdownDelay")}
						className={countdownDelay > 0 ? styles.ibActive : ""}
					>
						<TimerIcon size={18} />
					</Button>
				}
			/>

			<button
				type="button"
				className={`${styles.recBtn} ${styles.electronNoDrag}`}
				onClick={
					hasSelectedSource || platform === "linux"
						? toggleRecording
						: () => {
								beginInteractiveHudAction();
								requestOpen("sources");
							}
				}
				disabled={countdownActive}
				title={t("recording.record")}
			>
				<div className={styles.recDot} />
			</button>

			<Separator orientation="vertical" className="mx-[5px] h-6" />

			<div className="relative w-0 h-0">
				<ProjectPopover
					entries={projectLibraryEntries}
					onOpenProject={openProjectFromLibrary}
					trigger={<div className="absolute inset-0 pointer-events-none opacity-0" />}
				/>
			</div>

			<MorePopover
				supportsHudCaptureProtection={supportsHudCaptureProtection}
				hideHudFromCapture={hideHudFromCapture}
				onToggleHudCaptureProtection={() => {
					void toggleHudCaptureProtection();
				}}
				onChooseRecordingsDirectory={() => {
					void chooseRecordingsDirectory();
				}}
				onOpenVideoFile={() => {
					void openVideoFile();
				}}
				onOpenProjectBrowser={() => {
					refreshProjectLibrary().then(() => {
						requestOpen("projects");
					});
				}}
				showDevUpdatePreview={SHOW_DEV_UPDATE_PREVIEW}
				onPreviewUpdateUi={() => {
					if (openId) requestClose(openId);
					void window.electronAPI.previewUpdateToast().catch((error) => {
						console.warn("Failed to preview update toast:", error);
					});
				}}
				appVersion={appVersion}
				trigger={
					<Button variant="ghost" size="icon" iconSize="lg" title={t("recording.more")}>
						<DotsThreeVerticalIcon size={18} />
					</Button>
				}
			/>

			<Button
				variant="ghost"
				size="icon"
				iconSize="lg"
				onClick={handleHideHud}
				title={t("recording.hideHud")}
			>
				<MinusIcon size={16} />
			</Button>

			<Button
				variant="ghost"
				size="icon"
				iconSize="lg"
				onClick={() => window.electronAPI?.hudOverlayClose?.()}
				title={t("recording.closeApp")}
			>
				<XIcon size={16} />
			</Button>
		</>
	);

	const finalizingControls = (
		<div className={styles.finalizingState}>
			<ArrowClockwiseIcon size={15} className={styles.finalizingSpin} />
			<div className={styles.finalizingCopy}>
				<span>{t("recording.preparing", "Preparing recording")}</span>
				<small>{t("recording.preparingSubtitle", "Opening the editor in a moment")}</small>
			</div>
		</div>
	);

	const hudMode = finalizing ? "finalizing" : recording ? "recording" : "idle";

	const collapsedBar = (
		<div
			className={`${styles.collapsedBar} launch-theme mb-2 pointer-events-auto`}
			data-hud-interactive
			data-testid="hud-collapsed-bar"
			onMouseEnter={handleHudMouseEnter}
			onMouseLeave={handleHudMouseLeave}
		>
			{recording && (
				<span className={styles.collapsedRecording}>
					<span className={paused ? styles.collapsedDotPaused : styles.collapsedDot} />
					<span className={styles.collapsedTime}>{formatTime(elapsed)}</span>
				</span>
			)}
			<button
				type="button"
				className={styles.collapsedExpand}
				onClick={() => setHudBarCollapsed(false)}
				title={t("recording.showHud", "Show controls")}
				aria-label={t("recording.showHud", "Show controls")}
			>
				<CaretUpIcon size={14} />
			</button>
		</div>
	);

	const webcamPreviewPx = WEBCAM_PREVIEW_SIZE_PX[webcamPreviewSize];
	const webcamSizeLabel =
		webcamPreviewSize === "small" ? "S" : webcamPreviewSize === "medium" ? "M" : "L";

	return (
		<HudInteractionContext.Provider
			value={{ onMouseEnter: handleHudMouseEnter, onMouseLeave: handleHudMouseLeave }}
		>
			<div
				className="w-full flex justify-center bg-transparent overflow-visible items-end pb-5 pointer-events-none"
				style={{ height: "100vh" }}
			>
				<div
					ref={hudContentRef}
					className="flex items-center overflow-visible flex-col-reverse pointer-events-none"
				>
					{/*
					 * The wrapper stays put while the bar is translated during a
					 * recording drag, so it must not capture the mouse: otherwise its
					 * original footprint becomes an invisible click-eating zone. Only the
					 * (translated) bar and the webcam preview are interactive.
					 */}
					<div className="flex flex-col items-center pointer-events-none p-2">
						<div
							ref={hudBarTransformRef}
							data-testid="hud-bar-transform"
							style={{
								transform: `translate3d(${recordingHudOffset.x}px, ${recordingHudOffset.y}px, 0)`,
							}}
						>
							{hudBarCollapsed ? collapsedBar : null}
							<motion.div
								style={hudBarCollapsed ? { display: "none" } : undefined}
								ref={hudBarRef}
								layout={!showRecordingWebcamPreview && !isHudDragging}
								transition={hudStateTransition}
								className={`${styles.bar} launch-theme mb-2 pointer-events-auto`}
								data-hud-interactive
								onMouseEnter={handleHudMouseEnter}
								onMouseLeave={handleHudMouseLeave}
							>
								<div
									// On Linux (especially Wayland) the compositor owns window
									// placement, so BrowserWindow.setBounds() is silently ignored.
									// Fall back to a native OS drag via -webkit-app-region on the
									// handle.  We still need JS pointer handlers in webcam-preview
									// mode (which translates via CSS inside the window), so only
									// mark the handle as a native drag region for the IPC path.
									className={`flex items-center px-0.5 cursor-grab active:cursor-grabbing ${
										platform === "linux" && !showRecordingWebcamPreview
											? styles.electronDrag
											: ""
									}`}
									onPointerDown={handleHudBarPointerDown}
									onPointerMove={handleHudBarPointerMove}
									onPointerUp={handleHudBarPointerUp}
									onPointerCancel={handleHudBarPointerUp}
								>
									<RxDragHandleDots2 size={14} className="text-[#6b6b78]" />
								</div>

								<div className={styles.barStateViewport}>
									<AnimatePresence initial={false} mode="wait">
										<motion.div
											key={hudMode}
											layout={!showRecordingWebcamPreview && !isHudDragging}
											className={styles.barState}
											initial={{
												opacity: 0,
												y: 10,
												scale: 0.985,
												filter: "blur(8px)",
											}}
											animate={{
												opacity: 1,
												y: 0,
												scale: 1,
												filter: "blur(0px)",
											}}
											exit={{
												opacity: 0,
												y: -10,
												scale: 0.985,
												filter: "blur(6px)",
											}}
											transition={hudStateTransition}
										>
											{finalizing
												? finalizingControls
												: recording
													? recordingControls
													: idleControls}
										</motion.div>
									</AnimatePresence>
								</div>
							</motion.div>
						</div>
						{showRecordingWebcamPreview && (
							<div
								ref={recordingWebcamPreviewContainerRef}
								className={`${styles.recordingWebcamPreview} launch-theme ${
									webcamPreviewCollapsed ? styles.recordingWebcamPreviewCollapsed : ""
								} ${styles.electronNoDrag} pointer-events-auto`}
								data-hud-interactive
								data-testid="hud-webcam-preview"
								title={
									webcamPreviewCollapsed
										? t("recording.expandWebcamPreview", "Show camera preview")
										: t("recording.webcam")
								}
								style={{
									transform: `translate(${webcamPreviewOffset.x}px, ${webcamPreviewOffset.y}px)`,
									...(webcamPreviewCollapsed
										? null
										: { width: webcamPreviewPx, height: webcamPreviewPx }),
								}}
								onClick={() => {
									if (webcamPreviewCollapsed && !wasWebcamPreviewJustDragged()) {
										setWebcamPreviewCollapsed(false);
									}
								}}
								onMouseEnter={handleHudMouseEnter}
								onMouseLeave={handleHudMouseLeave}
								onPointerDown={handleWebcamPreviewPointerDown}
								onPointerMove={handleWebcamPreviewPointerMove}
								onPointerUp={handleWebcamPreviewPointerUp}
								onPointerCancel={handleWebcamPreviewPointerUp}
							>
								{webcamPreviewCollapsed ? (
									<VideoCameraIcon size={20} className={styles.recordingWebcamPreviewIcon} />
								) : (
									<>
										<video
											ref={setRecordingWebcamPreviewNode}
											className={styles.recordingWebcamPreviewVideo}
											muted
											playsInline
											style={{ transform: "scaleX(-1)" }}
										/>
										<div className={styles.recordingWebcamPreviewTools}>
											<button
												type="button"
												className={styles.recordingWebcamPreviewTool}
												onPointerDown={(event) => event.stopPropagation()}
												onClick={(event) => {
													event.stopPropagation();
													cycleWebcamPreviewSize();
												}}
												title={t("recording.webcamPreviewSize", "Preview size")}
												aria-label={t("recording.webcamPreviewSize", "Preview size")}
											>
												{webcamPreviewSize === "large" ? (
													<ArrowsInSimpleIcon size={12} />
												) : (
													<ArrowsOutSimpleIcon size={12} />
												)}
												<span>{webcamSizeLabel}</span>
											</button>
											<button
												type="button"
												className={styles.recordingWebcamPreviewTool}
												onPointerDown={(event) => event.stopPropagation()}
												onClick={(event) => {
													event.stopPropagation();
													setWebcamPreviewCollapsed(true);
												}}
												title={t("recording.collapseWebcamPreview", "Collapse camera preview")}
												aria-label={t(
													"recording.collapseWebcamPreview",
													"Collapse camera preview",
												)}
											>
												<MinusIcon size={12} />
											</button>
										</div>
									</>
								)}
							</div>
						)}
					</div>
				</div>
			</div>
		</HudInteractionContext.Provider>
	);
}
