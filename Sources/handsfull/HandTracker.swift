import CoreML
import CoreVideo
import HandsFullCore
import Vision

/// Which chip runs the hand model.
enum ComputeChoice: String, CaseIterable {
    case auto, neuralEngine = "ane", gpu, cpu
}

/// Apple Vision 21-point hand pose on a chosen compute device.
final class HandTracker {
    private let request = VNDetectHumanHandPoseRequest()
    private let handler = VNSequenceRequestHandler()
    var imageAspect: Double
    private(set) var computeDeviceDescription = "default"

    private static let joints: [VNHumanHandPoseObservation.JointName] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    private static let anchors: Set<VNHumanHandPoseObservation.JointName> = [
        .wrist, .indexMCP, .middleMCP, .littleMCP,
    ]

    /// - Parameter minJointConfidence: points below this are treated as missing.
    init(maxHands: Int, device: ComputeChoice, imageAspect: Double, minJointConfidence: Float = 0.25) {
        request.maximumHandCount = maxHands
        self.imageAspect = imageAspect
        self.minJointConfidence = minJointConfidence
        if device != .auto { pin(to: device) }
    }

    private let minJointConfidence: Float

    private func pin(to choice: ComputeChoice) {
        guard let stages = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            let match = devices.first { d in
                switch (choice, d) {
                case (.neuralEngine, .neuralEngine), (.gpu, .gpu), (.cpu, .cpu): return true
                default: return false
                }
            }
            if let m = match {
                request.setComputeDevice(m, for: stage)
                computeDeviceDescription = choice.rawValue
            }
        }
    }

    func detect(_ pixelBuffer: CVPixelBuffer) -> [HandObservation] {
        do {
            try handler.perform([request], on: pixelBuffer, orientation: .up)
        } catch {
            return []
        }
        guard let results = request.results else { return [] }
        var hands: [HandObservation] = []
        hands.reserveCapacity(results.count)
        for obs in results {
            guard let pts = try? obs.recognizedPoints(.all) else { continue }
            var points = [Vec2](repeating: .zero, count: 21)
            var ok = true
            for (i, name) in Self.joints.enumerated() {
                // Occluded joints (e.g. curled fingertips) come back with low confidence but a
                // sensible location, so only the palm anchors must be confident.
                guard let p = pts[name], p.confidence > 0,
                      !Self.anchors.contains(name) || p.confidence >= minJointConfidence
                else { ok = false; break }
                // Vision: normalized, origin bottom-left, camera's view. Mirror x to the user's
                // view and scale to isotropic image-height units.
                points[i] = Vec2((1 - Double(p.location.x)) * imageAspect, Double(p.location.y))
            }
            guard ok else { continue }
            let chirality: HandsFullCore.Chirality
            switch obs.chirality {
            case .left: chirality = .left
            case .right: chirality = .right
            default: chirality = .unknown
            }
            hands.append(HandObservation(points: points, confidence: Double(obs.confidence), chirality: chirality))
        }
        return hands
    }
}
