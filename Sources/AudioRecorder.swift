import AVFoundation
import CoreMedia
import CoreAudio
import Foundation
import IOKit
import os.log

private let recordingLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "Recording")

struct AudioDevice: Identifiable {
    let id: String
    let uid: String
    let name: String

    fileprivate static func captureDevices() -> [AVCaptureDevice] {
        let deviceTypes: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            deviceTypes = [.microphone, .external]
        } else {
            deviceTypes = [.builtInMicrophone, .externalUnknown]
        }

        return AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .audio,
            position: .unspecified
        ).devices
    }

    static func availableInputDevices() -> [AudioDevice] {
        var seenUIDs = Set<String>()
        return captureDevices()
            .compactMap { device in
                let uid = device.uniqueID.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = device.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !uid.isEmpty, !name.isEmpty, seenUIDs.insert(uid).inserted else {
                    return nil
                }
                return AudioDevice(id: uid, uid: uid, name: name)
            }
            .sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    /// Capture devices in the order «Automático» should try them.
    fileprivate static func automaticCaptureDevices() -> [AVCaptureDevice] {
        let devices = captureDevices()
        let candidates = devices.map { device in
            MicrophoneSelectionCore.Candidate(
                uid: device.uniqueID,
                name: device.localizedName,
                transport: MicrophoneSelectionCore.transport(
                    coreAudioTransportType: coreAudioTransportType(forUID: device.uniqueID)
                )
            )
        }
        let lidClosed = isLidClosed()
        let ordered = MicrophoneSelectionCore.automaticOrder(candidates, isLidClosed: lidClosed)
        os_log(
            .info,
            log: recordingLog,
            "automatic microphone order (lid closed=%{public}@): %{public}@",
            String(lidClosed),
            ordered.map(\.name).joined(separator: ", ")
        )
        return ordered.compactMap { candidate in
            devices.first { $0.uniqueID == candidate.uid }
        }
    }

    fileprivate static func isBluetooth(_ device: AVCaptureDevice) -> Bool {
        MicrophoneSelectionCore.transport(
            coreAudioTransportType: coreAudioTransportType(forUID: device.uniqueID)
        ) == .bluetooth
    }

    private static func coreAudioTransportType(forUID uid: String) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPointer,
                &size,
                &deviceID
            )
        }
        guard status == noErr, deviceID != kAudioObjectUnknown else { return 0 }

        address.mSelector = kAudioDevicePropertyTransportType
        var transportType: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transportType) == noErr else {
            return 0
        }
        return transportType
    }

    /// True when a MacBook lid is closed (external-display mode). Macs without a lid report false.
    private static func isLidClosed() -> Bool {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(rootDomain) }
        let value = IORegistryEntryCreateCFProperty(
            rootDomain,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue()
        return (value as? Bool) ?? false
    }
}

enum AudioRecorderError: LocalizedError {
    case invalidInputFormat(String)
    case missingInputDevice
    case noAudioBuffersReceived
    case silentMicrophone(String)
    case noAutomaticMicrophoneDeliveredAudio
    case failedToCreateCaptureInput(String)
    case failedToStartCaptureSession(String)
    case failedToBeginFileRecording(String)

    var errorDescription: String? {
        switch self {
        case .invalidInputFormat(let details):
            return "Invalid input format: \(details)"
        case .missingInputDevice:
            return "No audio input device available."
        case .noAudioBuffersReceived:
            return "No audio buffers were received from the selected microphone."
        case .silentMicrophone(let name):
            return "«\(name)» no da sonido. Elige otro micrófono en Ajustes."
        case .noAutomaticMicrophoneDeliveredAudio:
            return "Ningún micrófono da sonido. Conecta unos auriculares o abre la tapa."
        case .failedToCreateCaptureInput(let details):
            return "Could not open the selected microphone: \(details)"
        case .failedToStartCaptureSession(let details):
            return "Could not start the capture session: \(details)"
        case .failedToBeginFileRecording(let details):
            return "Could not begin recording audio: \(details)"
        }
    }
}

final class AudioRecorder: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private static let sessionQueueKey = DispatchSpecificKey<UInt8>()
    private var captureSession: AVCaptureSession?
    private var currentInput: AVCaptureDeviceInput?
    private var audioDataOutput: AVCaptureAudioDataOutput?
    private var sessionObservers: [NSObjectProtocol] = []
    private var tempFileURL: URL?
    private var recordingStartTime: CFAbsoluteTime = 0
    private let _bufferCount = OSAllocatedUnfairLock(initialState: 0)
    private let fileWriteErrorLock = OSAllocatedUnfairLock(initialState: ())
    private var watchdogTimer: DispatchSourceTimer?
    private var bluetoothRestartTimer: DispatchSourceTimer?
    private let sessionQueue = DispatchQueue(label: "com.zachlatta.freeflow.capture.session")
    private let sampleBufferQueue = DispatchQueue(label: "com.zachlatta.freeflow.capture.samples")
    private var activeAudioFile: AVAudioFile?
    private var activeAudioFormat: AVAudioFormat?
    private var recordedFrameCount: AVAudioFramePosition = 0
    private var loggedCaptureFormat = false
    private var fileWriteError: Error?
    private var isSessionInterrupted = false
    /// Remaining devices «Automático» may switch to if the current one stays silent.
    private var fallbackDevices: [AVCaptureDevice] = []
    private var isAutomaticSelection = false
    private var currentDeviceName = ""
    private let receivedNonSilentAudio = OSAllocatedUnfairLock(initialState: false)

    @Published var isRecording = false
    private let _recording = OSAllocatedUnfairLock(initialState: false)
    @Published var audioLevel: Float = 0.0
    private let liveLevelNormalizerLock = OSAllocatedUnfairLock(initialState: LiveAudioLevelNormalizer())

    /// Delivered on the main queue only while the capture generation is current.
    var onRecordingReady: ((ContinuousClock.Instant) -> Void)?
    var onRecordingFailure: ((Error) -> Void)?
    /// Fires on the sample-buffer queue with a 24 kHz mono PCM16 chunk for
    /// each incoming audio buffer (matching OpenAI Realtime's default PCM
    /// input rate). Set before ``startRecording`` to stream audio out-of-band
    /// to a realtime transcription socket. The recorder writes a normalized
    /// 16 kHz mono PCM16 WAV file independently for upload-based transcription.
    var onPCM16Samples: ((Data) -> Void)?
    /// Recibe en la cola de captura cada bloque de 16 kHz mono PCM16 tal como se
    /// escribe en el WAV, en orden, para transcribir por trozos mientras se habla.
    var onRecordedSamples: (([Int16]) -> Void)?
    /// Recibe el RMS de cada bloque de audio en la cola de captura (para el indicador de puntos).
    /// The closure lives inside a struct: stored directly as the lock's generic
    /// state, every read re-wrapped it in another thunk, so each audio block
    /// made the next call one level deeper until a long dictation overflowed
    /// the capture thread's stack.
    private struct RMSHandler: Sendable { let call: @Sendable (Float) -> Void }
    private let rmsHandlerLock = OSAllocatedUnfairLock<RMSHandler?>(initialState: nil)

    func setRMSHandler(_ handler: (@Sendable (Float) -> Void)?) {
        rmsHandlerLock.withLock { $0 = handler.map(RMSHandler.init) }
    }

    /// Recibe el sonido de cada trozo; solo lo usa la isla de ondas.
    private struct WaveHandler: Sendable { let call: @Sendable ([Float], Double) -> Void }
    private let waveHandlerLock = OSAllocatedUnfairLock<WaveHandler?>(initialState: nil)

    func setWaveHandler(_ handler: (@Sendable ([Float], Double) -> Void)?) {
        waveHandlerLock.withLock { $0 = handler.map(WaveHandler.init) }
    }
    private let recordingConverterLock = OSAllocatedUnfairLock<AVAudioConverter?>(initialState: nil)
    private let pcm16ConverterLock = OSAllocatedUnfairLock<AVAudioConverter?>(initialState: nil)
    private let recordingTargetFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        )!
    }()
    private let pcm16TargetFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: true
        )!
    }()
    private let captureTiming = OSAllocatedUnfairLock(initialState: RecordingCaptureTiming())
    private var failureReported = false
    /// Time a microphone gets to deliver non-silent audio before it is treated as dead.
    private static let watchdogTimeout: TimeInterval = 3.0
    /// When a silent Bluetooth headset is started again. If another device owns it (AirPods last
    /// used by the iPhone), macOS ignores the first start, takes the headset about 0.5 s later and
    /// never opens its microphone by itself. A normal start delivers sound within 0.8 s.
    private static let bluetoothRestartInterval: TimeInterval = 0.9
    /// Leaves the last attempt enough time before the watchdog gives up on the headset.
    private static let maxBluetoothRestarts = 2
    private static let sampleRateLogLimit = 40

    override init() {
        super.init()
        sessionQueue.setSpecific(key: Self.sessionQueueKey, value: 1)
    }

    deinit {
        let cleanup = {
            self.cancelWatchdog()
            self.teardownSessionLocked()
        }

        if DispatchQueue.getSpecific(key: Self.sessionQueueKey) != nil {
            cleanup()
        } else {
            sessionQueue.sync(execute: cleanup)
        }
    }

    private static func captureDevice(forUID uid: String) -> AVCaptureDevice? {
        AudioDevice.captureDevices().first(where: { $0.uniqueID == uid })
    }

    private static func defaultCaptureDevice() -> AVCaptureDevice? {
        AVCaptureDevice.default(for: .audio) ?? AudioDevice.captureDevices().first
    }

    private func preferredCaptureDevice(
        for requestedDeviceUID: String?,
        reason: String
    ) throws -> AVCaptureDevice {
        fallbackDevices = []
        isAutomaticSelection = false
        if let requestedDeviceUID, MicrophoneSelectionCore.isAutomatic(requestedDeviceUID) {
            var ordered = AudioDevice.automaticCaptureDevices()
            guard !ordered.isEmpty else {
                throw AudioRecorderError.missingInputDevice
            }
            let device = ordered.removeFirst()
            isAutomaticSelection = true
            fallbackDevices = ordered
            os_log(.info, log: recordingLog, "%{public}@ — automatic selection: %{public}@ [uid=%{public}@]", reason, device.localizedName, device.uniqueID)
            return device
        }

        guard let requestedDeviceUID, !requestedDeviceUID.isEmpty, requestedDeviceUID != MicrophoneSelectionCore.systemDefaultID else {
            guard let device = Self.defaultCaptureDevice() else {
                throw AudioRecorderError.missingInputDevice
            }
            os_log(.info, log: recordingLog, "%{public}@ — using system default device: %{public}@", reason, device.localizedName)
            return device
        }

        if let device = Self.captureDevice(forUID: requestedDeviceUID) {
            os_log(.info, log: recordingLog, "%{public}@ — keeping selected device: %{public}@ [uid=%{public}@]", reason, device.localizedName, device.uniqueID)
            return device
        }

        guard let fallbackDevice = Self.defaultCaptureDevice() else {
            throw AudioRecorderError.missingInputDevice
        }

        os_log(
            .info,
            log: recordingLog,
            "%{public}@ — selected device unavailable [uid=%{public}@], falling back to system default: %{public}@ [uid=%{public}@]",
            reason,
            requestedDeviceUID,
            fallbackDevice.localizedName,
            fallbackDevice.uniqueID
        )
        return fallbackDevice
    }

    private func installSessionObservers(for session: AVCaptureSession) {
        removeSessionObservers()

        let runtimeObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let wrapped = error.map { AudioRecorderError.failedToStartCaptureSession($0.localizedDescription) }
                ?? AudioRecorderError.failedToStartCaptureSession("Unknown runtime error")
            self?.reportRecordingFailure(wrapped)
        }
        sessionObservers.append(runtimeObserver)

        let interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            self?.handleSessionInterrupted(notification)
        }
        sessionObservers.append(interruptionObserver)

        let interruptionEndedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            self?.handleSessionInterruptionEnded(notification)
        }
        sessionObservers.append(interruptionEndedObserver)
    }

    private func removeSessionObservers() {
        for observer in sessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        sessionObservers.removeAll()
    }

    private func teardownSessionLocked() {
        removeSessionObservers()
        isSessionInterrupted = false

        audioDataOutput?.setSampleBufferDelegate(nil, queue: nil)
        if let session = captureSession, session.isRunning {
            session.stopRunning()
        }

        captureSession = nil
        currentInput = nil
        audioDataOutput = nil
    }

    private func reportRecordingFailure(_ error: Error, completion: ((URL?) -> Void)? = nil) {
        captureTiming.withLock { $0.invalidate() }
        sessionQueue.async {
            guard !self.failureReported else { return }
            self.failureReported = true
            self.cancelWatchdog()
            self._recording.withLock { $0 = false }

            let completion = completion
            _ = self.finishAudioFileLocked(discard: true)
            self.teardownSessionLocked()
            self.liveLevelNormalizerLock.withLock { $0.reset() }

            DispatchQueue.main.async {
                self.isRecording = false
                self.audioLevel = 0.0
                self.onRecordingFailure?(error)
                completion?(nil)
            }
        }
    }

    private func startBufferWatchdog() {
        let baselineCount = _bufferCount.withLock { $0 }
        cancelWatchdog()

        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now() + Self.watchdogTimeout)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard self._recording.withLock({ $0 }) else { return }
            guard !self.isSessionInterrupted else {
                os_log(.info, log: recordingLog, "watchdog suspended while capture session is interrupted")
                return
            }

            let count = self._bufferCount.withLock { $0 }
            let isSilent = !self.receivedNonSilentAudio.withLock { $0 }
            if count != baselineCount, !isSilent {
                os_log(.info, log: recordingLog, "watchdog: %d new buffers after %.1fs — healthy", count - baselineCount, Self.watchdogTimeout)
                return
            }

            os_log(
                .error,
                log: recordingLog,
                "watchdog: %{public}@ after %.1fs on %{public}@",
                count == baselineCount ? "no new buffers" : "only silent buffers",
                Self.watchdogTimeout,
                self.currentDeviceName
            )
            if self.switchToNextFallbackDeviceLocked() { return }

            let error: AudioRecorderError
            if self.isAutomaticSelection {
                error = .noAutomaticMicrophoneDeliveredAudio
            } else if count == baselineCount {
                error = .noAudioBuffersReceived
            } else {
                error = .silentMicrophone(self.currentDeviceName)
            }
            self.reportRecordingFailure(error)
        }
        timer.resume()
        watchdogTimer = timer
        scheduleBluetoothRestarts()
    }

    /// Starts a silent Bluetooth headset again on the same session, which keeps the output file.
    private func scheduleBluetoothRestarts() {
        guard !receivedNonSilentAudio.withLock({ $0 }),
              let device = currentInput?.device, AudioDevice.isBluetooth(device) else { return }
        var baselineCount = _bufferCount.withLock { $0 }
        var restarts = 0
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(
            deadline: .now() + Self.bluetoothRestartInterval,
            repeating: Self.bluetoothRestartInterval
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            guard restarts < Self.maxBluetoothRestarts,
                  !self.isSessionInterrupted,
                  self.captureTiming.withLock({ $0.isActive }),
                  // No buffers at all is a headset still opening: leave it alone.
                  self._bufferCount.withLock({ $0 }) != baselineCount,
                  !self.receivedNonSilentAudio.withLock({ $0 }),
                  let session = self.captureSession else {
                self.cancelBluetoothRestarts()
                return
            }
            restarts += 1
            os_log(.info, log: recordingLog, "Bluetooth microphone still silent, starting it again (%d)", restarts)
            session.stopRunning()
            baselineCount = self._bufferCount.withLock { $0 }
            session.startRunning()
        }
        timer.resume()
        bluetoothRestartTimer = timer
    }

    private func cancelBluetoothRestarts() {
        bluetoothRestartTimer?.cancel()
        bluetoothRestartTimer = nil
    }

    /// Moves an automatic recording to the next candidate microphone. Runs on the session queue.
    private func switchToNextFallbackDeviceLocked() -> Bool {
        guard let outputURL = tempFileURL else { return false }
        while !fallbackDevices.isEmpty {
            // Stop or cancel already invalidated this recording; let its queued teardown finish.
            guard captureTiming.withLock({ $0.isActive }) else { return true }
            let device = fallbackDevices.removeFirst()
            os_log(.info, log: recordingLog, "switching to next microphone: %{public}@ [uid=%{public}@]", device.localizedName, device.uniqueID)
            // Stop the silent device first so no buffer arrives without an output file,
            // then drop the silent audio captured so far; the new session rewrites the file.
            teardownSessionLocked()
            _ = finishAudioFileLocked(discard: true)
            receivedNonSilentAudio.withLock { $0 = false }
            // Before starting: the new device may deliver sound inside startRunning().
            captureTiming.withLock { $0.restartBeforeReady(at: .now) }
            do {
                try makeSession(device: device, outputURL: outputURL)
            } catch {
                os_log(.error, log: recordingLog, "could not open %{public}@: %{public}@", device.localizedName, error.localizedDescription)
                continue
            }
            startBufferWatchdog()
            return true
        }
        // A stop or cancel during the last attempt must not surface an error afterwards.
        return !captureTiming.withLock { $0.isActive }
    }

    private func cancelWatchdog() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        cancelBluetoothRestarts()
    }

    private func finishAudioFileLocked(discard: Bool) -> URL? {
        var finalizedURL: URL?
        var shouldKeepFile = false

        // Drain all queued sample-buffer callbacks before releasing the writer.
        sampleBufferQueue.sync {
            finalizedURL = self.tempFileURL
            shouldKeepFile = !discard && self.recordedFrameCount > 0 && self.fileWriteErrorLock.withLock { _ in
                self.fileWriteError == nil
            }
            self.activeAudioFile = nil
            self.activeAudioFormat = nil
        }

        defer {
            self.recordedFrameCount = 0
            self.fileWriteErrorLock.withLock { _ in
                self.fileWriteError = nil
            }
            if !shouldKeepFile {
                if let finalizedURL { try? FileManager.default.removeItem(at: finalizedURL) }
                self.tempFileURL = nil
            }
        }

        return shouldKeepFile ? finalizedURL : nil
    }

    private func handleSessionInterrupted(_ notification: Notification) {
        _ = notification
        sessionQueue.async {
            guard self._recording.withLock({ $0 }) else { return }
            self.isSessionInterrupted = true
            self.cancelWatchdog()
            os_log(.info, log: recordingLog, "capture session interrupted — waiting for recovery")
        }
    }

    private func handleSessionInterruptionEnded(_ notification: Notification) {
        _ = notification
        sessionQueue.async {
            guard self._recording.withLock({ $0 }) else { return }
            self.isSessionInterrupted = false
            os_log(.info, log: recordingLog, "capture session interruption ended — restarting watchdog")
            self.startBufferWatchdog()
        }
    }

    private func appendSampleBufferToFile(_ sampleBuffer: CMSampleBuffer) throws {
        if let fileWriteError = fileWriteErrorLock.withLock({ _ in
            self.fileWriteError
        }) {
            throw fileWriteError
        }

        guard let outputURL = tempFileURL else {
            throw AudioRecorderError.failedToBeginFileRecording("Missing temporary output URL.")
        }

        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            throw AudioRecorderError.invalidInputFormat("Could not determine audio format from sample buffer.")
        }
        let rawSourceFormat = AVAudioFormat(cmAudioFormatDescription: formatDescription)
        let sourceFormat = try validatedPCMBufferFormat(
            rawSourceFormat,
            context: "capture sample buffer"
        )

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0 else { return }
        let inputBuffer = try makePCMBuffer(from: sampleBuffer, format: sourceFormat, frameCount: frameCount)

        let targetFormat = recordingTargetFormat
        if !loggedCaptureFormat {
            loggedCaptureFormat = true
            os_log(
                .info,
                log: recordingLog,
                "capture audio format source=%{public}@ %.0fHz %u ch interleaved=%{public}@ target=%{public}@ %.0fHz %u ch interleaved=%{public}@ conversion=%{public}@",
                String(describing: sourceFormat.commonFormat),
                sourceFormat.sampleRate,
                sourceFormat.channelCount,
                String(sourceFormat.isInterleaved),
                String(describing: targetFormat.commonFormat),
                targetFormat.sampleRate,
                targetFormat.channelCount,
                String(targetFormat.isInterleaved),
                String(sourceFormat != targetFormat)
            )
        }
        if activeAudioFile == nil {
            let settings = pcmFileSettings(for: targetFormat)
            let audioFile = try AVAudioFile(
                forWriting: outputURL,
                settings: settings,
                commonFormat: targetFormat.commonFormat,
                interleaved: targetFormat.isInterleaved
            )
            activeAudioFile = audioFile
            activeAudioFormat = targetFormat
            os_log(.info, log: recordingLog, "audio file writer created at %{public}@", outputURL.path)
        }

        guard let activeAudioFile else {
            throw AudioRecorderError.failedToBeginFileRecording("Audio file writer was not initialized.")
        }

        if sourceFormat == targetFormat {
            try activeAudioFile.write(from: inputBuffer)
            recordedFrameCount += AVAudioFramePosition(inputBuffer.frameLength)
            emitRecordedSamples(inputBuffer)
            return
        }

        let outputBuffer = try convertRecordingBuffer(
            inputBuffer,
            from: sourceFormat,
            to: targetFormat
        )
        guard outputBuffer.frameLength > 0 else { return }
        try activeAudioFile.write(from: outputBuffer)
        recordedFrameCount += AVAudioFramePosition(outputBuffer.frameLength)
        emitRecordedSamples(outputBuffer)
    }

    private func emitRecordedSamples(_ buffer: AVAudioPCMBuffer) {
        guard let handler = onRecordedSamples, let samples = buffer.int16ChannelData?[0] else { return }
        handler(Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength))))
    }

    private func validatedPCMBufferFormat(
        _ format: AVAudioFormat,
        context: String
    ) throws -> AVAudioFormat {
        let isPCM = format.commonFormat == .pcmFormatFloat32
            || format.commonFormat == .pcmFormatFloat64
            || format.commonFormat == .pcmFormatInt16
            || format.commonFormat == .pcmFormatInt32

        guard isPCM else {
            throw AudioRecorderError.invalidInputFormat(
                "\(context) is not PCM (commonFormat=\(String(describing: format.commonFormat)), settings=\(format.settings))."
            )
        }

        guard format.channelCount > 0 else {
            throw AudioRecorderError.invalidInputFormat(
                "\(context) reported zero channels."
            )
        }

        guard format.sampleRate > 0 else {
            throw AudioRecorderError.invalidInputFormat(
                "\(context) reported an invalid sample rate (\(format.sampleRate))."
            )
        }

        return format
    }

    private func pcmFileSettings(for format: AVAudioFormat) -> [String: Any] {
        let isFloat = isFloatFormat(format.commonFormat)
        let bitDepth = bitDepth(for: format.commonFormat)

        return [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !format.isInterleaved,
        ]
    }

    private func isFloatFormat(_ commonFormat: AVAudioCommonFormat) -> Bool {
        commonFormat == .pcmFormatFloat32 || commonFormat == .pcmFormatFloat64
    }

    private func bitDepth(for commonFormat: AVAudioCommonFormat) -> Int {
        switch commonFormat {
        case .pcmFormatFloat64:
            64
        case .pcmFormatFloat32, .pcmFormatInt32:
            32
        case .pcmFormatInt16:
            16
        default:
            0
        }
    }

    private func makePCMBuffer(
        from sampleBuffer: CMSampleBuffer,
        format: AVAudioFormat,
        frameCount: AVAudioFrameCount
    ) throws -> AVAudioPCMBuffer {
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw AudioRecorderError.failedToBeginFileRecording("Could not allocate PCM buffer for format \(format.settings).")
        }
        inputBuffer.frameLength = frameCount
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: inputBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else {
            throw AudioRecorderError.failedToBeginFileRecording("Could not copy sample buffer data (OSStatus \(copyStatus)).")
        }
        return inputBuffer
    }

    private struct ConversionResult {
        let buffer: AVAudioPCMBuffer
        let status: String
    }

    private func convertRecordingBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        from sourceFormat: AVAudioFormat,
        to targetFormat: AVAudioFormat
    ) throws -> AVAudioPCMBuffer {
        let converter = recordingConverterLock.withLock { existing -> AVAudioConverter? in
            if let existing, existing.inputFormat == sourceFormat {
                return existing
            }
            let new = AVAudioConverter(from: sourceFormat, to: targetFormat)
            existing = new
            return new
        }
        guard let converter else {
            throw AudioRecorderError.failedToBeginFileRecording("Could not create recording converter.")
        }

        return try convertBuffer(
            inputBuffer,
            from: sourceFormat,
            using: converter,
            to: targetFormat
        ).buffer
    }

    private func convertBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        from sourceFormat: AVAudioFormat,
        using converter: AVAudioConverter,
        to targetFormat: AVAudioFormat
    ) throws -> ConversionResult {
        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputCapacity
        ) else {
            throw AudioRecorderError.failedToBeginFileRecording("Could not allocate converted audio buffer.")
        }

        var suppliedInput = false
        var converterError: NSError?
        let status = converter.convert(to: outputBuffer, error: &converterError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }

        if let converterError {
            throw AudioRecorderError.failedToBeginFileRecording("Audio conversion failed: \(converterError.localizedDescription)")
        }
        guard status != .error, outputBuffer.frameLength > 0 else {
            throw AudioRecorderError.failedToBeginFileRecording("Audio conversion produced no data.")
        }
        return ConversionResult(buffer: outputBuffer, status: String(describing: status))
    }

    private func makeSession(deviceUID: String?, outputURL: URL) throws {
        let device = try preferredCaptureDevice(for: deviceUID, reason: "initial start")
        do {
            try makeSession(device: device, outputURL: outputURL)
        } catch {
            guard isAutomaticSelection else { throw error }
            os_log(.error, log: recordingLog, "could not open %{public}@: %{public}@", device.localizedName, error.localizedDescription)
            while !fallbackDevices.isEmpty {
                let next = fallbackDevices.removeFirst()
                do {
                    try makeSession(device: next, outputURL: outputURL)
                    return
                } catch {
                    os_log(.error, log: recordingLog, "could not open %{public}@: %{public}@", next.localizedName, error.localizedDescription)
                }
            }
            throw AudioRecorderError.noAutomaticMicrophoneDeliveredAudio
        }
    }

    private func makeSession(device: AVCaptureDevice, outputURL: URL) throws {
        teardownSessionLocked()

        let session = AVCaptureSession()
        let dataOutput = AVCaptureAudioDataOutput()
        dataOutput.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: recordingTargetFormat.sampleRate,
            AVNumberOfChannelsKey: Int(recordingTargetFormat.channelCount),
            AVLinearPCMBitDepthKey: bitDepth(for: recordingTargetFormat.commonFormat),
            AVLinearPCMIsFloatKey: isFloatFormat(recordingTargetFormat.commonFormat),
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !recordingTargetFormat.isInterleaved,
        ]
        dataOutput.setSampleBufferDelegate(self, queue: sampleBufferQueue)

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw AudioRecorderError.failedToCreateCaptureInput(error.localizedDescription)
        }

        session.beginConfiguration()
        var needsCommitConfiguration = true
        defer {
            if needsCommitConfiguration {
                session.commitConfiguration()
            }
        }

        guard session.canAddInput(input) else {
            throw AudioRecorderError.failedToCreateCaptureInput("Session rejected device input for \(device.localizedName).")
        }
        session.addInput(input)

        guard session.canAddOutput(dataOutput) else {
            throw AudioRecorderError.failedToStartCaptureSession("Session rejected audio data output.")
        }
        session.addOutput(dataOutput)

        session.commitConfiguration()
        needsCommitConfiguration = false

        captureSession = session
        currentInput = input
        audioDataOutput = dataOutput
        isSessionInterrupted = false
        activeAudioFile = nil
        activeAudioFormat = nil
        recordingConverterLock.withLock { $0 = nil }
        pcm16ConverterLock.withLock { $0 = nil }
        recordedFrameCount = 0
        loggedCaptureFormat = false
        fileWriteErrorLock.withLock { _ in
            fileWriteError = nil
        }
        installSessionObservers(for: session)
        currentDeviceName = device.localizedName
        // Set before starting: a fallback switch receives buffers while already recording.
        tempFileURL = outputURL

        os_log(.info, log: recordingLog, "configured capture session with device %{public}@ [uid=%{public}@]", device.localizedName, device.uniqueID)

        session.startRunning()
        guard session.isRunning else {
            throw AudioRecorderError.failedToStartCaptureSession("Session failed to enter running state.")
        }

        os_log(.info, log: recordingLog, "capture session running with device %{public}@ [uid=%{public}@]", device.localizedName, device.uniqueID)
    }

    /// Called before scheduling capture setup so cancellation also invalidates pending starts.
    func prepareRecordingTiming() -> UInt64 {
        captureTiming.withLock { $0.prepare() }
    }

    func startRecording(deviceUID: String? = nil, timingGeneration: UInt64? = nil) throws {
        let timingGeneration = timingGeneration ?? prepareRecordingTiming()
        let t0 = CFAbsoluteTimeGetCurrent()
        recordingStartTime = t0
        _bufferCount.withLock { $0 = 0 }
        failureReported = false
        receivedNonSilentAudio.withLock { $0 = false }
        liveLevelNormalizerLock.withLock { $0.reset() }

        os_log(.info, log: recordingLog, "startRecording() entered")

        let tempDir = FileManager.default.temporaryDirectory
        let outputURL = tempDir.appendingPathComponent(UUID().uuidString + ".wav")

        do {
            let startedActive: Bool = try sessionQueue.sync {
                guard self.captureTiming.withLock({ $0.isCurrentGeneration(timingGeneration) }) else {
                    return false
                }
                try self.makeSession(deviceUID: deviceUID, outputURL: outputURL)
                let active = self.captureTiming.withLock { timing -> Bool in
                    guard timing.isCurrentGeneration(timingGeneration) else { return false }
                    timing.start(at: .now, generation: timingGeneration)
                    return timing.isActive
                }
                guard active else {
                    // Stop or cancel invalidated this recording while makeSession/startRunning was executing.
                    self.teardownSessionLocked()
                    _ = self.finishAudioFileLocked(discard: true)
                    return false
                }
                self._recording.withLock { $0 = true }
                self.startBufferWatchdog()
                return true
            }
            guard startedActive else { return }
        } catch {
            if DispatchQueue.getSpecific(key: Self.sessionQueueKey) != nil {
                tempFileURL = nil
            } else {
                sessionQueue.sync {
                    tempFileURL = nil
                }
            }
            throw error
        }

        DispatchQueue.main.async {
            self.isRecording = true
            self.audioLevel = 0.0
        }
        os_log(.info, log: recordingLog, "startRecording() complete: %.3fms total", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }

    func stopRecording(completion: @escaping (URL?) -> Void) {
        captureTiming.withLock { $0.invalidate() }
        let count = _bufferCount.withLock { $0 }
        let elapsed = (CFAbsoluteTimeGetCurrent() - recordingStartTime) * 1000
        os_log(.info, log: recordingLog, "stopRecording() called: %.3fms after start, %d buffers received", elapsed, count)

        sessionQueue.async {
            self.cancelWatchdog()
            // Detach the delegate first so no new buffers arrive, then drain all
            // already-queued sampleBufferQueue blocks into the file before disabling
            // _recording. CoreAudio stopRunning() runs right after delivering outputURL.
            self.audioDataOutput?.setSampleBufferDelegate(nil, queue: nil)
            let outputURL = self.finishAudioFileLocked(discard: false)
            self._recording.withLock { $0 = false }
            self.liveLevelNormalizerLock.withLock { $0.reset() }
            DispatchQueue.main.async {
                self.isRecording = false
                self.audioLevel = 0.0
                completion(outputURL)
            }
            // Teardown stays serialized on sessionQueue so a subsequent
            // startRecording() always sees a clean session.
            self.teardownSessionLocked()
        }
    }

    func cancelRecording(recover: ((URL?) -> Void)? = nil) {
        captureTiming.withLock { $0.invalidate() }
        sessionQueue.async {
            self.cancelWatchdog()
            self.audioDataOutput?.setSampleBufferDelegate(nil, queue: nil)
            let audio = self.finishAudioFileLocked(discard: recover == nil)
            self.tempFileURL = nil
            self._recording.withLock { $0 = false }
            self.liveLevelNormalizerLock.withLock { $0.reset() }
            DispatchQueue.main.async {
                self.isRecording = false
                self.audioLevel = 0.0
                recover?(audio)
            }
            self.teardownSessionLocked()
        }
    }

    func cleanup() {
        let cleanup = {
            if let url = self.tempFileURL {
                try? FileManager.default.removeItem(at: url)
                self.tempFileURL = nil
            }
        }

        if DispatchQueue.getSpecific(key: Self.sessionQueueKey) != nil {
            cleanup()
        } else {
            sessionQueue.sync(execute: cleanup)
        }
    }

    private func updateAudioLevel(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return 0 }
        guard let sourceFormat = try? validatedPCMBufferFormat(
            AVAudioFormat(cmAudioFormatDescription: formatDescription),
            context: "audio level sample buffer"
        ) else { return 0 }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0 else { return 0 }
        guard let inputBuffer = try? makePCMBuffer(
            from: sampleBuffer,
            format: sourceFormat,
            frameCount: frameCount
        ) else { return 0 }

        let rms = rmsLevel(for: inputBuffer)
        let normalizedDisplayLevel = liveLevelNormalizerLock.withLock {
            $0.normalizedLevel(forRMS: rms)
        }

        if let handler = waveHandlerLock.withLock({ $0 }) {
            handler.call(monoSamples(of: inputBuffer), inputBuffer.format.sampleRate)
        }

        DispatchQueue.main.async {
            self.audioLevel = normalizedDisplayLevel
        }
        return rms
    }

    /// El primer canal del trozo, en coma flotante.
    private func monoSamples(of buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength), stride = buffer.stride
        if let data = buffer.floatChannelData?[0] { return (0..<frames).map { data[$0 * stride] } }
        if let data = buffer.int16ChannelData?[0] { return (0..<frames).map { Float(data[$0 * stride]) / 32768 } }
        if let data = buffer.int32ChannelData?[0] { return (0..<frames).map { Float(data[$0 * stride]) / 2147483648 } }
        return []
    }

    private func rmsLevel(for buffer: AVAudioPCMBuffer) -> Float {
        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)

        var totalSamples = 0
        var sumOfSquares: Double = 0

        for audioBuffer in audioBuffers {
            guard let baseAddress = audioBuffer.mData, audioBuffer.mDataByteSize > 0 else {
                continue
            }

            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                let samples = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
                let pointer = baseAddress.assumingMemoryBound(to: Float.self)
                totalSamples += samples
                for index in 0..<samples {
                    let sample = Double(pointer[index])
                    sumOfSquares += sample * sample
                }
            case .pcmFormatFloat64:
                let samples = Int(audioBuffer.mDataByteSize) / MemoryLayout<Double>.size
                let pointer = baseAddress.assumingMemoryBound(to: Double.self)
                totalSamples += samples
                for index in 0..<samples {
                    let sample = pointer[index]
                    sumOfSquares += sample * sample
                }
            case .pcmFormatInt16:
                let samples = Int(audioBuffer.mDataByteSize) / MemoryLayout<Int16>.size
                let pointer = baseAddress.assumingMemoryBound(to: Int16.self)
                totalSamples += samples
                for index in 0..<samples {
                    let sample = Double(pointer[index]) / 32768.0
                    sumOfSquares += sample * sample
                }
            case .pcmFormatInt32:
                let samples = Int(audioBuffer.mDataByteSize) / MemoryLayout<Int32>.size
                let pointer = baseAddress.assumingMemoryBound(to: Int32.self)
                totalSamples += samples
                for index in 0..<samples {
                    let sample = Double(pointer[index]) / 2147483648.0
                    sumOfSquares += sample * sample
                }
            default:
                continue
            }
        }

        guard totalSamples > 0 else { return 0 }
        return Float(sqrt(sumOfSquares / Double(totalSamples)))
    }

    private func emitPCM16IfNeeded(from sampleBuffer: CMSampleBuffer) {
        guard let handler = onPCM16Samples else { return }
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return
        }
        guard let validatedSourceFormat = try? validatedPCMBufferFormat(
            AVAudioFormat(cmAudioFormatDescription: formatDescription),
            context: "realtime transcription sample buffer"
        ) else {
            return
        }
        let sourceFormat = validatedSourceFormat
        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0 else { return }

        guard let inputBuffer = try? makePCMBuffer(
            from: sampleBuffer,
            format: sourceFormat,
            frameCount: frameCount
        ) else { return }

        let converter = pcm16ConverterLock.withLock { existing -> AVAudioConverter? in
            if let existing, existing.inputFormat == sourceFormat {
                return existing
            }
            let new = AVAudioConverter(from: sourceFormat, to: pcm16TargetFormat)
            existing = new
            return new
        }
        guard let converter else { return }

        guard let conversion = try? convertBuffer(
            inputBuffer,
            from: sourceFormat,
            using: converter,
            to: pcm16TargetFormat
        ) else { return }
        let outputBuffer = conversion.buffer

        let outputFrames = Int(outputBuffer.frameLength)
        guard outputFrames > 0, let int16Ptr = outputBuffer.int16ChannelData?[0] else {
            return
        }
        let byteCount = outputFrames * MemoryLayout<Int16>.size
        let data = Data(bytes: int16Ptr, count: byteCount)
        handler(data)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard _recording.withLock({ $0 }) else { return }

        do {
            try appendSampleBufferToFile(sampleBuffer)
        } catch {
            fileWriteErrorLock.withLock { _ in
                fileWriteError = error
            }
            os_log(.error, log: recordingLog, "audio file write failed: %{public}@", error.localizedDescription)
            reportRecordingFailure(error)
            return
        }

        emitPCM16IfNeeded(from: sampleBuffer)

        let count = _bufferCount.withLock { value -> Int in
            value += 1
            return value
        }

        let rms = updateAudioLevel(from: sampleBuffer)
        if rms > 0 {
            receivedNonSilentAudio.withLock { $0 = true }
        }
        rmsHandlerLock.withLock { $0 }?.call(rms)
        if count <= Self.sampleRateLogLimit {
            let elapsed = (CFAbsoluteTimeGetCurrent() - recordingStartTime) * 1000
            os_log(.info, log: recordingLog, "buffer #%d at %.3fms, rms=%.6f", count, elapsed, rms)
        }

        if let readyEvent = captureTiming.withLock({ $0.recordingStartIfReady(rms: rms) }) {
            let elapsed = (CFAbsoluteTimeGetCurrent() - recordingStartTime) * 1000
            os_log(.info, log: recordingLog, "FIRST non-silent buffer at %.3fms — recording ready", elapsed)
            DispatchQueue.main.async {
                guard self.captureTiming.withLock({ $0.isCurrent(readyEvent) }) else { return }
                self.onRecordingReady?(readyEvent.instant)
            }
        }
    }
}
