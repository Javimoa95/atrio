import Foundation
import Combine
import UIKit
import MWDATCore
import MWDATCamera

@MainActor
class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: - FrameSource Protocol

    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0

    let sourceType: FrameSourceType = .rayBan

    // MARK: - State

    @Published var glassesName: String = "Not Connected"
    @Published var hasActiveDevice: Bool = false
    @Published var registrationState: String = "unregistered"
    @Published var isRegistered: Bool = false

    // DAT SDK
    private var streamSession: StreamSession?
    private var deviceSelector: AutoDeviceSelector?
    private var stateToken: AnyListenerToken?
    private var frameToken: AnyListenerToken?
    private var errorToken: AnyListenerToken?
    private var photoToken: AnyListenerToken?
    private var pendingPhoto: CheckedContinuation<Data?, Never>?
    private var deviceMonitorTask: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?

    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var lastCaptureTime: Date = .distantPast

    // MARK: - Configuration

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    // MARK: - Registration (MUST complete before streaming)

    func startMonitoringRegistration() {
        let wearables = Wearables.shared
        registrationTask = Task { @MainActor in
            for await state in wearables.registrationStateStream() {
                switch state {
                case .registered:
                    self.registrationState = "registered"
                    self.isRegistered = true
                    NSLog("%@", "[RayBan] Registration complete")
                case .registering:
                    self.registrationState = "registering"
                    NSLog("%@", "[RayBan] Registration in progress...")
                case .available, .unavailable:
                    self.registrationState = "unregistered"
                    self.isRegistered = false
                    NSLog("%@", "[RayBan] Not registered")
                @unknown default:
                    break
                }
            }
        }

        // Check current state
        let currentState = wearables.registrationState
        switch currentState {
        case .registered:
            isRegistered = true
            registrationState = "registered"
        case .registering:
            registrationState = "registering"
        case .available, .unavailable:
            registrationState = "unregistered"
        @unknown default:
            break
        }
    }

    func register() async {
        guard !isRegistered else {
            NSLog("%@", "[RayBan] Already registered")
            return
        }

        do {
            NSLog("%@", "[RayBan] Starting registration with Meta AI...")
            connectionStatus = .connecting
            try await Wearables.shared.startRegistration()
        } catch {
            NSLog("%@", "[RayBan] Registration error: \(error)")
            connectionStatus = .error("Registration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - FrameSource Implementation

    func start() throws {
        guard !isRunning else { return }

        // Re-check registration state directly from SDK
        let currentState = Wearables.shared.registrationState
        if currentState == .registered {
            isRegistered = true
            registrationState = "registered"
        }

        guard isRegistered else {
            NSLog("%@", "[RayBan] Not registered (state: \(currentState)) — starting registration first")
            connectionStatus = .error("Tap 'Connect Glasses' in Settings to register with Meta AI first")
            Task { await register() }
            return
        }

        connectionStatus = .connecting
        NSLog("%@", "[RayBan] Starting stream session...")

        let wearables = Wearables.shared
        let selector = AutoDeviceSelector(wearables: wearables)
        self.deviceSelector = selector

        // Stream at 30fps, high resolution (720x1280)
        let config = StreamSessionConfig(
            videoCodec: .raw,
            resolution: .high,
            frameRate: 30
        )
        let session = StreamSession(streamSessionConfig: config, deviceSelector: selector)
        self.streamSession = session

        // Monitor device availability
        deviceMonitorTask = Task { @MainActor in
            for await device in selector.activeDeviceStream() {
                self.hasActiveDevice = device != nil
                if device != nil {
                    self.glassesName = "Ray-Ban Meta"
                    NSLog("%@", "[RayBan] Device active")
                } else {
                    self.glassesName = "No Device"
                    NSLog("%@", "[RayBan] No active device")
                }
            }
        }

        // State changes
        stateToken = session.statePublisher.listen { [weak self] (state: StreamSessionState) in
            Task { @MainActor [weak self] in
                guard let self else { return }
                NSLog("%@", "[RayBan] State: \(state)")
                switch state {
                case .streaming:
                    self.isRunning = true
                    self.connectionStatus = .connected
                case .stopped:
                    self.isRunning = false
                    self.connectionStatus = .disconnected
                case .waitingForDevice:
                    self.connectionStatus = .connecting
                case .starting:
                    self.connectionStatus = .connecting
                case .stopping:
                    self.connectionStatus = .connecting
                case .paused:
                    self.connectionStatus = .connecting
                @unknown default:
                    break
                }
            }
        }

        // Video frames
        frameToken = session.videoFramePublisher.listen { [weak self] (videoFrame: VideoFrame) in
            Task { @MainActor [weak self] in
                guard let self else { return }

                guard let uiImage = videoFrame.makeUIImage() else { return }

                // Always update preview
                self.latestImage = uiImage
                self.frameCount += 1

                // Throttle JPEG for Claude
                let now = Date()
                if now.timeIntervalSince(self.lastCaptureTime) >= self.frameInterval {
                    self.lastCaptureTime = now
                    if let jpegData = uiImage.jpegData(compressionQuality: self.jpegQuality) {
                        self.latestFrame = jpegData
                        NSLog("%@", "[RayBan] Captured JPEG frame (\(jpegData.count) bytes)")
                    }
                }
            }
        }

        // Full-resolution photos (requested by captureHighResPhoto)
        photoToken = session.photoDataPublisher.listen { [weak self] (photo: PhotoData) in
            Task { @MainActor [weak self] in
                guard let self, let cont = self.pendingPhoto else { return }
                self.pendingPhoto = nil
                cont.resume(returning: Self.prepareForClaude(photo.data))
            }
        }

        // Errors
        errorToken = session.errorPublisher.listen { [weak self] (error: StreamSessionError) in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let msg = self.formatError(error)
                NSLog("%@", "[RayBan] Error: \(msg)")
                self.connectionStatus = .error(msg)
            }
        }

        // Request camera permission THEN start (matches VisionClaw pattern)
        Task {
            do {
                let wearables = Wearables.shared
                NSLog("%@", "[RayBan] Checking camera permission...")
                let status = try await wearables.checkPermissionStatus(.camera)
                NSLog("%@", "[RayBan] Camera permission status: \(status)")
                if status == .granted {
                    NSLog("%@", "[RayBan] Camera permission already granted — starting session")
                    await session.start()
                    NSLog("%@", "[RayBan] Session start() returned, state: \(session.state)")
                    return
                }

                NSLog("%@", "[RayBan] Requesting camera permission (will open Meta AI)...")
                let result = try await wearables.requestPermission(.camera)
                NSLog("%@", "[RayBan] Permission result: \(result)")
                if result == .granted {
                    NSLog("%@", "[RayBan] Camera permission granted — starting session")
                    await session.start()
                    NSLog("%@", "[RayBan] Session start() returned, state: \(session.state)")
                } else {
                    NSLog("%@", "[RayBan] Camera permission denied by user")
                    self.connectionStatus = .error("Camera permission denied. Grant in Meta AI app.")
                }
            } catch {
                NSLog("%@", "[RayBan] Permission error: \(error)")
                // Try starting anyway — Developer Mode may bypass permissions
                NSLog("%@", "[RayBan] Attempting session start despite permission error...")
                await session.start()
                NSLog("%@", "[RayBan] Fallback session start() returned, state: \(session.state)")
            }
        }
    }

    func stop() {
        Task { await streamSession?.stop() }
        stateToken = nil
        frameToken = nil
        errorToken = nil
        photoToken = nil
        if let cont = pendingPhoto { pendingPhoto = nil; cont.resume(returning: nil) }
        deviceMonitorTask?.cancel()
        deviceMonitorTask = nil
        streamSession = nil
        deviceSelector = nil
        isRunning = false
        connectionStatus = .disconnected
        latestFrame = nil
        latestImage = nil
        glassesName = "Not Connected"
        hasActiveDevice = false
    }

    func consumeFrame() -> Data? {
        return latestFrame
    }

    /// Takes a full-resolution photo with the glasses camera (much sharper than a video-stream frame).
    /// Returns nil if the glasses aren't streaming or the photo doesn't arrive within `timeout`.
    func captureHighResPhoto(timeout: TimeInterval = 5) async -> Data? {
        guard let session = streamSession, isRunning, pendingPhoto == nil else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            pendingPhoto = cont
            guard session.capturePhoto(format: .jpeg) else {
                pendingPhoto = nil
                cont.resume(returning: nil)
                return
            }
            NSLog("%@", "[RayBan] Capturing full-resolution photo...")
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let late = self.pendingPhoto else { return }
                self.pendingPhoto = nil
                NSLog("%@", "[RayBan] Photo capture timed out — using stream frame")
                late.resume(returning: nil)
            }
        }
    }

    /// Scales a glasses photo so its long edge is at most 2048 px (Claude's useful maximum) and re-encodes as JPEG.
    private static func prepareForClaude(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let maxEdge: CGFloat = 2048
        let size = image.size
        let scale = min(1, maxEdge / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        let jpeg = resized.jpegData(compressionQuality: 0.85)
        NSLog("%@", "[RayBan] Full-resolution photo: \(Int(size.width))x\(Int(size.height)) → \(Int(target.width))x\(Int(target.height)), \(jpeg?.count ?? 0) bytes")
        return jpeg
    }

    func cleanup() {
        stop()
        registrationTask?.cancel()
        registrationTask = nil
    }

    // MARK: - Error Formatting

    private func formatError(_ error: StreamSessionError) -> String {
        switch error {
        case .deviceNotFound: return "Glasses not found. Power on and open hinges."
        case .deviceNotConnected: return "Glasses disconnected. Check Bluetooth."
        case .permissionDenied: return "Camera permission denied. Grant in Meta AI app Settings."
        case .hingesClosed: return "Open the glasses hinges to stream."
        case .thermalCritical: return "Glasses overheating. Streaming paused."
        case .timeout: return "Connection timed out. Try again."
        case .videoStreamingError: return "Video stream failed. Restart app."
        case .internalError: return "Internal SDK error. Restart app."
        @unknown default: return "Unknown glasses error."
        }
    }
}
