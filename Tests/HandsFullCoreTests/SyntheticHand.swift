import Foundation
@testable import HandsFullCore

/// Procedural 2D hand skeleton for driving the engine without a camera.
/// Local coordinates: wrist at origin, y up, wrist→middle knuckle ≈ 1.
struct SynthHand {
    enum State { case extended, curled, semi }
    enum Thumb { case out, tucked, pinch(Finger), near(Finger, Vec2), at(Vec2), cone }

    var index: State = .curled
    var middle: State = .curled
    var ring: State = .curled
    var little: State = .curled
    var thumb: Thumb = .tucked
    var center = Vec2(0.75, 0.45)  // image-height units, user's view
    /// Shifts the index fingertip (local units) relative to the hand, e.g. to twirl it.
    var indexTipOffset = Vec2.zero
    var scale = 0.12

    static let mcp: [Finger: Vec2] = [
        .index: Vec2(-0.28, 0.95), .middle: Vec2(0, 1.0), .ring: Vec2(0.24, 0.93), .little: Vec2(0.42, 0.8),
    ]
    static let dir: [Finger: Vec2] = [
        .index: norm(Vec2(-0.15, 1)), .middle: Vec2(0, 1), .ring: norm(Vec2(0.12, 1)), .little: norm(Vec2(0.3, 1)),
    ]
    static let conePoint = Vec2(-0.15, 1.45)

    static func norm(_ v: Vec2) -> Vec2 { v / length(v) }
    /// Where the extended index fingertip sits (local units) before any offset.
    static var indexTipRest: Vec2 { mcp[.index]! + dir[.index]! * 0.97 }

    static var point: SynthHand { SynthHand(index: .extended) }
    static var fist: SynthHand { SynthHand() }
    static var vee: SynthHand { SynthHand(index: .extended, middle: .extended) }
    static var open: SynthHand {
        SynthHand(index: .extended, middle: .extended, ring: .extended, little: .extended, thumb: .out)
    }
    static var cone: SynthHand {
        SynthHand(index: .semi, middle: .semi, ring: .semi, little: .curled, thumb: .cone)
    }
    static func pinch(_ f: Finger) -> SynthHand {
        var h = SynthHand.point
        switch f {
        case .index: h.index = .semi
        case .middle: h.middle = .semi
        case .ring: h.ring = .semi
        case .little: h.little = .semi
        case .thumb: break
        }
        h.thumb = .pinch(f)
        return h
    }

    func moved(_ d: Vec2) -> SynthHand { var h = self; h.center += d; return h }

    private func state(_ f: Finger) -> State {
        switch f {
        case .index: return index
        case .middle: return middle
        case .ring: return ring
        case .little: return little
        case .thumb: return .extended
        }
    }

    private func fingerJoints(_ f: Finger, coneTip: Bool) -> [Vec2] {
        let m = Self.mcp[f]!, d = Self.dir[f]!
        switch state(f) {
        case .extended:
            let pip = m + d * 0.45, dip = pip + d * 0.28, tip = dip + d * 0.24
            return [m, pip, dip, tip]
        case .curled:
            return [m, m + d * 0.3, m + d * 0.1 + Vec2(0, -0.05), m - d * 0.25]
        case .semi:
            let tip = coneTip ? Self.conePoint : m + d * 0.55 + Vec2(-0.25, -0.05)
            return [m, m + (tip - m) * 0.45, m + (tip - m) * 0.75, tip]
        }
    }

    func observation() -> HandObservation {
        let isCone: Bool = { if case .cone = thumb { return true }; return false }()
        var local = [Vec2](repeating: .zero, count: 21)
        local[Joint.wrist.rawValue] = .zero
        for f in Finger.fingers {
            let j = fingerJoints(f, coneTip: isCone)
            local[f.base.rawValue] = j[0]; local[f.pip.rawValue] = j[1]
            local[f.dip.rawValue] = j[2]; local[f.tip.rawValue] = j[3]
        }
        local[Joint.indexTip.rawValue] += indexTipOffset
        local[Joint.indexDIP.rawValue] += indexTipOffset * 0.5
        let thumbTip: Vec2
        switch thumb {
        case .out: thumbTip = Vec2(-0.95, 0.85)
        case .tucked: thumbTip = Vec2(-0.05, 0.65)
        case let .pinch(f): thumbTip = local[f.tip.rawValue] + Vec2(0.03, -0.03)
        case let .near(f, offset): thumbTip = local[f.tip.rawValue] + offset
        case let .at(p): thumbTip = p
        case .cone: thumbTip = Self.conePoint + Vec2(-0.02, -0.02)
        }
        let cmc = Vec2(-0.2, 0.2)
        local[Joint.thumbCMC.rawValue] = cmc
        local[Joint.thumbMP.rawValue] = cmc + (thumbTip - cmc) * 0.4
        local[Joint.thumbIP.rawValue] = cmc + (thumbTip - cmc) * 0.7
        local[Joint.thumbTip.rawValue] = thumbTip
        return HandObservation(points: local.map { center + $0 * scale })
    }
}

/// Feeds frames at a fixed rate and collects every emitted action.
final class Driver {
    let engine: GestureEngine
    var t = 100.0
    let dt = 1.0 / 30.0
    var actions: [Action] = []

    /// `settle: false` (default) turns off the new-hand settle period so tests can start
    /// gestures right away; pass true to test arrival behaviour.
    init(_ config: EngineConfig = EngineConfig(), settle: Bool = false) {
        var c = config
        if !settle { c.trackSettleTime = 0 }
        engine = GestureEngine(config: c)
    }

    private(set) var lastHands: [SynthHand] = []

    /// Keep the last hands in view, still, for a moment (swipes fire just after they slow down).
    @discardableResult
    func hold(frames: Int = 12) -> [Action] { feed(lastHands, frames: frames) }

    @discardableResult
    func feed(_ hands: [SynthHand], frames: Int = 1) -> [Action] {
        lastHands = hands
        var got: [Action] = []
        for _ in 0..<frames {
            got += engine.process(hands: hands.map { $0.observation() }, time: t)
            t += dt
        }
        actions += got
        return got
    }

    /// Move a hand by `total` over `frames` frames.
    @discardableResult
    func move(_ hand: SynthHand, by total: Vec2, frames: Int) -> [Action] {
        var got: [Action] = []
        for i in 1...frames { got += feed([hand.moved(total * (Double(i) / Double(frames)))]) }
        return got
    }

    func count(_ a: Action) -> Int { actions.filter { $0 == a }.count }

    var discrete: [Action] { actions.filter { !$0.isContinuous } }
}
