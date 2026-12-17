import Foundation

/// One Euro filter (Casiez et al., CHI 2012): low jitter when still, low lag when moving.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double

    private var x: Double?
    private var dx: Double = 0
    private var lastTime: Double?

    public init(minCutoff: Double, beta: Double, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    @inline(__always) private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    public mutating func filter(_ value: Double, time: Double) -> Double {
        guard let prev = x, let lt = lastTime, time > lt else {
            x = value; dx = 0; lastTime = time
            return value
        }
        let dt = time - lt
        lastTime = time
        let rawD = (value - prev) / dt
        let aD = Self.alpha(dCutoff, dt)
        dx = dx + aD * (rawD - dx)
        let cutoff = minCutoff + beta * abs(dx)
        let a = Self.alpha(cutoff, dt)
        let out = prev + a * (value - prev)
        x = out
        return out
    }

    public mutating func reset() { x = nil; dx = 0; lastTime = nil }
}

public struct OneEuroFilter2D: Sendable {
    private var fx: OneEuroFilter
    private var fy: OneEuroFilter

    public init(minCutoff: Double, beta: Double, dCutoff: Double = 1.0) {
        fx = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        fy = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
    }

    public mutating func filter(_ v: Vec2, time: Double) -> Vec2 {
        Vec2(fx.filter(v.x, time: time), fy.filter(v.y, time: time))
    }

    public mutating func reset() { fx.reset(); fy.reset() }
}

@inline(__always) func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = min(max((x - e0) / (e1 - e0), 0), 1)
    return t * t * (3 - 2 * t)
}

@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
