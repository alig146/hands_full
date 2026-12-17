import Foundation

public typealias Vec2 = SIMD2<Double>

@inline(__always) public func length(_ v: Vec2) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
@inline(__always) public func distance(_ a: Vec2, _ b: Vec2) -> Double { length(a - b) }

/// The 21 hand landmarks, same layout as Apple Vision / MediaPipe.
public enum Joint: Int, CaseIterable, Sendable {
    case wrist = 0
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case littleMCP, littlePIP, littleDIP, littleTip
}

public enum Finger: Int, CaseIterable, Sendable {
    case thumb = 0, index, middle, ring, little

    /// Base joint (CMC for the thumb, MCP for the others).
    public var base: Joint { Joint(rawValue: 1 + rawValue * 4)! }
    /// Second joint (MP for the thumb, PIP for the others).
    public var pip: Joint { Joint(rawValue: 2 + rawValue * 4)! }
    public var dip: Joint { Joint(rawValue: 3 + rawValue * 4)! }
    public var tip: Joint { Joint(rawValue: 4 + rawValue * 4)! }

    public static let fingers: [Finger] = [.index, .middle, .ring, .little]
}

public enum Chirality: Sendable { case left, right, unknown }

/// One detected hand in a single frame.
///
/// Coordinates are in an isotropic "image height" space as seen by the USER (mirrored):
/// x grows to the user's right, in [0, imageAspect]; y grows upward, in [0, 1].
public struct HandObservation: Sendable {
    public var points: [Vec2]
    public var confidence: Double
    public var chirality: Chirality

    public init(points: [Vec2], confidence: Double = 1, chirality: Chirality = .unknown) {
        precondition(points.count == Joint.allCases.count, "need 21 points")
        self.points = points
        self.confidence = confidence
        self.chirality = chirality
    }

    @inline(__always) public subscript(_ j: Joint) -> Vec2 { points[j.rawValue] }
}

/// Scale-invariant features derived from one HandObservation.
public struct HandFeatures: Sendable {
    /// Hand scale: roughly wrist-to-middle-knuckle length.
    public let size: Double
    /// Mean of wrist and the four knuckles; stable while fingers move.
    public let palm: Vec2
    /// d(wrist, tip) / d(wrist, pip) per finger (thumb included).
    public let extensionRatio: [Double]
    public let extended: [Bool]
    /// d(wrist, tip) / size per finger.
    public let reach: [Double]
    /// d(thumbTip, fingerTip) / size; index 0 (thumb) is +inf.
    public let pinchRatio: [Double]
    /// Mean distance of thumb/index/middle/ring tips from their centroid, / size.
    public let spread: Double

    public init(_ h: HandObservation, extensionThreshold: Double) {
        let wrist = h[.wrist]
        let lengthEstimate = distance(wrist, h[.middleMCP])
        let widthEstimate = distance(h[.indexMCP], h[.littleMCP]) * 1.45
        size = max(lengthEstimate, widthEstimate, 1e-4)

        palm = (wrist + h[.indexMCP] + h[.middleMCP] + h[.ringMCP] + h[.littleMCP]) / 5

        var ext = [Double](repeating: 0, count: 5)
        var reach = [Double](repeating: 0, count: 5)
        var pinch = [Double](repeating: .infinity, count: 5)
        let thumbTip = h[.thumbTip]
        for f in Finger.allCases {
            let dTip = distance(wrist, h[f.tip])
            let dPip = max(distance(wrist, h[f.pip]), 1e-4)
            ext[f.rawValue] = dTip / dPip
            reach[f.rawValue] = dTip / size
            if f != .thumb { pinch[f.rawValue] = distance(thumbTip, h[f.tip]) / size }
        }
        extensionRatio = ext
        self.reach = reach
        pinchRatio = pinch

        var ex = ext.map { $0 >= extensionThreshold }
        // Thumb: "extended" when its tip is well away from the index knuckle.
        ex[0] = distance(thumbTip, h[.indexMCP]) / size > 0.6
        extended = ex

        let tips = [h[.thumbTip], h[.indexTip], h[.middleTip], h[.ringTip]]
        let c = tips.reduce(Vec2.zero, +) / Double(tips.count)
        spread = tips.map { distance($0, c) }.reduce(0, +) / Double(tips.count) / size
    }

    public func isExtended(_ f: Finger) -> Bool { extended[f.rawValue] }
}

/// Coarse static hand shapes (by which non-thumb fingers are extended).
public enum HandPose: String, Sendable {
    case none, fist, point, two, three, open, other

    public static func classify(_ f: HandFeatures) -> HandPose {
        switch (f.isExtended(.index), f.isExtended(.middle), f.isExtended(.ring), f.isExtended(.little)) {
        case (false, false, false, false): return .fist
        case (true, false, false, false): return .point
        // "V": the little finger is ignored; it is hard to hold curled and often misread.
        case (true, true, false, _): return .two
        case (true, true, true, false): return .three
        case (true, true, true, true): return .open
        default: return .other
        }
    }
}
