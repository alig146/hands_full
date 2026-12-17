import AVFoundation
import CoreMedia

/// Low-resolution capture with an adjustable frame rate (camera hardware is throttled
/// when idle, not just frames dropped, which is where most of the power goes).
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "handsfull.camera", qos: .userInteractive)
    private(set) var device: AVCaptureDevice?
    private(set) var dimensions = CMVideoDimensions(width: 640, height: 480)
    /// Frames per second actually processed (software rate limit, changes instantly).
    private(set) var processFPS: Double = 0
    /// Frames per second the camera hardware delivers (reconfiguring it can stall briefly).
    private(set) var hardwareFPS: Double = 0
    private var minInterval: Double = 0
    private let configQueue = DispatchQueue(label: "handsfull.camera.config")
    private var lastDelivered: Double = 0

    /// Called on `queue` with each frame that passes the rate limiter.
    var onFrame: ((CVPixelBuffer, Double) -> Void)?

    static func availableDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video, position: .unspecified
        ).devices
    }

    func configure(cameraName: String?) throws {
        let devices = Self.availableDevices()
        let chosen: AVCaptureDevice?
        if let name = cameraName?.lowercased() {
            chosen = devices.first { $0.localizedName.lowercased().contains(name) }
        } else {
            chosen = devices.first { $0.deviceType == .builtInWideAngleCamera } ?? devices.first
        }
        guard let dev = chosen else { throw HandsFullError.noCamera(devices.map(\.localizedName)) }
        device = dev

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        let input = try AVCaptureDeviceInput(device: dev)
        guard session.canAddInput(input) else { throw HandsFullError.camera("cannot add input") }
        session.addInput(input)

        // Pick the camera's own smallest format that is still ≥ ~640 px wide, so the sensor
        // pipeline produces small frames natively (a session preset alone may leave it at 1080p).
        let format = Self.smallFormat(of: dev)
        if let format {
            try dev.lockForConfiguration()
            dev.activeFormat = format
            dev.unlockForConfiguration()
        } else if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        }
        let active = format ?? dev.activeFormat
        dimensions = CMVideoFormatDescriptionGetDimensions(active.formatDescription)

        let output = AVCaptureVideoDataOutput()
        // Deliver exactly the native pixel format and size: no conversion, no scaling.
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: CMFormatDescriptionGetMediaSubType(active.formatDescription),
            kCVPixelBufferWidthKey as String: Int(dimensions.width),
            kCVPixelBufferHeightKey as String: Int(dimensions.height),
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw HandsFullError.camera("cannot add output") }
        session.addOutput(output)
    }

    /// Smallest landscape format with width ≥ 600 (e.g. 640x480 on the FaceTime HD camera).
    static func smallFormat(of dev: AVCaptureDevice) -> AVCaptureDevice.Format? {
        dev.formats
            .filter {
                let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
                return d.width >= 600 && d.width >= d.height
                    && $0.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
            }
            .min { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
    }

    func start() { if !session.isRunning { session.startRunning() } }
    func stop() { if session.isRunning { session.stopRunning() } }

    /// Call on `queue`. The processing rate changes immediately (frames are just skipped);
    /// the hardware rate is reconfigured asynchronously so frame processing never waits on it.
    func setRates(process: Double, hardware: Double) {
        if process != processFPS {
            processFPS = process
            minInterval = 0.9 / process
        }
        guard hardware != hardwareFPS, let dev = device else { return }
        hardwareFPS = hardware
        configQueue.async {
            let ranges = dev.activeFormat.videoSupportedFrameRateRanges
            let lo = ranges.map(\.minFrameRate).min() ?? hardware
            let hi = ranges.map(\.maxFrameRate).max() ?? hardware
            let target = min(max(hardware, lo), hi)
            do {
                try dev.lockForConfiguration()
                let duration = CMTime(value: 1000, timescale: CMTimeScale(target * 1000))
                dev.activeVideoMinFrameDuration = duration
                dev.activeVideoMaxFrameDuration = duration
                dev.unlockForConfiguration()
            } catch {
                log("camera: could not set \(hardware) fps: \(error.localizedDescription)")
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard t - lastDelivered >= minInterval, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDelivered = t
        onFrame?(pb, t)
    }
}

enum HandsFullError: Error, CustomStringConvertible {
    case noCamera([String])
    case camera(String)

    var description: String {
        switch self {
        case let .noCamera(names): return "no matching camera (available: \(names.joined(separator: ", ")))"
        case let .camera(s): return "camera: \(s)"
        }
    }
}

func log(_ s: String) {
    let ts = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write("[\(ts)] \(s)\n".data(using: .utf8)!)
}
