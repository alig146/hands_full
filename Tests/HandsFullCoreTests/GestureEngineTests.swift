import Foundation
import Testing
@testable import HandsFullCore

@Suite struct FeatureTests {
    @Test func poseClassification() {
        let th = EngineConfig().extensionThreshold
        func pose(_ h: SynthHand) -> HandPose { HandPose.classify(HandFeatures(h.observation(), extensionThreshold: th)) }
        #expect(pose(.fist) == .fist)
        #expect(pose(.point) == .point)
        #expect(pose(.vee) == .two)
        #expect(pose(.open) == .open)
    }

    @Test func coneAndOpenSpread() {
        let th = EngineConfig().extensionThreshold
        let cone = HandFeatures(SynthHand.cone.observation(), extensionThreshold: th)
        let open = HandFeatures(SynthHand.open.observation(), extensionThreshold: th)
        #expect(cone.spread < EngineConfig().coneMaxSpread)
        #expect(open.spread > EngineConfig().openMinSpread)
    }

    @Test func oneEuroSmoothsJitter() {
        var f = OneEuroFilter(minCutoff: 1.0, beta: 0.0)
        var maxDev = 0.0
        for i in 0..<90 {
            let v = f.filter(0.5 + (i % 2 == 0 ? 0.01 : -0.01), time: Double(i) / 30)
            if i > 30 { maxDev = max(maxDev, abs(v - 0.5)) }
        }
        #expect(maxDev < 0.005)
    }
}

@Suite struct GestureEngineTests {
    @Test func pointMovesCursor() {
        let d = Driver()
        d.feed([.point], frames: 6)
        d.move(.point, by: Vec2(0.1, 0), frames: 10)
        let dx = d.actions.reduce(0.0) { if case let .moveCursor(x, _) = $1 { return $0 + x }; return $0 }
        #expect(dx > 50)
    }

    @Test func fistDoesNotMoveCursor() {
        let d = Driver()
        d.feed([.fist], frames: 6)
        d.move(.fist, by: Vec2(0.1, 0), frames: 10)
        #expect(!d.actions.contains { if case .moveCursor = $0 { return true }; return false })
    }

    @Test func quickPinchIsOneClick() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 4)
        d.feed([.point], frames: 6)
        #expect(d.count(.leftClick) == 1)
        #expect(d.count(.leftDown) == 0)
    }

    @Test func twoQuickPinchesAreTwoClicks() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 3)
        d.feed([.point], frames: 3)
        d.feed([.pinch(.index)], frames: 3)
        d.feed([.point], frames: 3)
        #expect(d.count(.leftClick) == 2)
    }

    @Test func heldPinchDrags() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 15)
        d.move(.pinch(.index), by: Vec2(0.05, 0), frames: 5)
        d.feed([.point], frames: 4)
        #expect(d.discrete == [.leftDown, .leftUp])
    }

    @Test func otherFingerPinches() {
        // Middle counts as the click finger (index/middle are hard to tell apart on camera).
        // Smart zoom (little finger) is off by default.
        for (finger, expected) in [(Finger.middle, [Action.leftClick]), (.ring, [.lookUp]), (.little, [])] {
            let d = Driver()
            d.feed([.point], frames: 8)
            d.feed([.pinch(finger)], frames: 4)
            d.feed([.point], frames: 6)
            #expect(d.discrete == expected, "finger \(finger)")
        }
        var c = EngineConfig()
        c.smartZoomEnabled = true
        let d = Driver(c)
        d.feed([.point], frames: 8)
        d.feed([.pinch(.little)], frames: 4)
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.smartZoom])
    }

    @Test func thumbOnCurledFingerIsNotAPinch() {
        var h = SynthHand.point
        h.thumb = .pinch(.middle)  // middle is curled: thumb rests on it
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([h], frames: 6)
        d.feed([.point], frames: 6)
        #expect(d.discrete.isEmpty)
    }

    @Test func veeScrollsNaturally() {
        let d = Driver()
        d.feed([.vee], frames: 6)
        d.move(.vee, by: Vec2(0, 0.1), frames: 10)
        let scrolls = d.actions.compactMap { a -> (Double, Phase)? in
            if case let .scroll(_, dy, p) = a { return (dy, p) }; return nil
        }
        #expect(scrolls.first?.1 == .began)
        #expect(scrolls.reduce(0) { $0 + $1.0 } < -100)  // hand up → content up → negative wheel
        d.feed([.fist], frames: 10)
        // Turning into a fist and moving back down must not scroll back.
        #expect(!d.actions.contains { if case let .scroll(_, dy, _) = $0 { return dy > 0 }; return false })
        #expect(d.actions.contains(.scroll(dx: 0, dy: 0, phase: .ended)))
    }

    @Test func veeFlicks() {
        let back = Driver()
        back.feed([.vee], frames: 6)
        back.move(.vee, by: Vec2(0.2, 0), frames: 6)
        back.hold()
        #expect(back.discrete == [.navigateBack])

        let fwd = Driver()
        fwd.feed([.vee.moved(Vec2(-0.3, 0))], frames: 6)
        fwd.move(.vee.moved(Vec2(-0.3, 0)), by: Vec2(-0.2, 0), frames: 6)
        fwd.hold()
        #expect(fwd.discrete == [.navigateForward])

        let nc = Driver()
        let edge = SynthHand.vee.moved(Vec2(0.5, 0))  // x ≈ 1.25 of 1.33 → right edge
        nc.feed([edge], frames: 6)
        nc.move(edge, by: Vec2(-0.2, 0), frames: 6)
        nc.hold()
        #expect(nc.discrete == [.notificationCenter])
    }

    @Test func openHandSwipes() {
        let cases: [(Vec2, Action)] = [
            (Vec2(0, 0.2), .missionControl), (Vec2(0, -0.2), .appExpose),
            (Vec2(-0.2, 0), .spaceRight), (Vec2(0.2, 0), .spaceLeft),
        ]
        for (dir, expected) in cases {
            let d = Driver()
            d.feed([.open], frames: 6)
            d.move(.open, by: dir, frames: 6)
            d.hold()
            #expect(d.discrete == [expected], "dir \(dir)")
        }
    }

    @Test func spreadShowsDesktopAndGrabShowsApps() {
        let spread = Driver()
        spread.feed([.point], frames: 4)
        spread.feed([.cone], frames: 6)
        spread.feed([.open], frames: 6)
        #expect(spread.discrete == [.showDesktop])

        let grab = Driver()
        grab.feed([.open], frames: 6)
        grab.feed([.cone], frames: 6)
        grab.feed([.point], frames: 6)
        #expect(grab.discrete == [.showApps])
    }

    @Test func twoHandPinchZooms() {
        let left = SynthHand.pinch(.index).moved(Vec2(-0.35, 0))
        let right = SynthHand.pinch(.index)
        let d = Driver()
        d.feed([left.moved(Vec2(0, 0)), right], frames: 1)
        d.feed([SynthHand.point.moved(Vec2(-0.35, 0)), .point], frames: 6)
        d.feed([left, right], frames: 3)
        for i in 1...12 {
            let s = Double(i) * 0.015
            d.feed([left.moved(Vec2(-s, 0)), right.moved(Vec2(s, 0))])
        }
        d.feed([SynthHand.point.moved(Vec2(-0.5, 0)), SynthHand.point.moved(Vec2(0.18, 0))], frames: 4)
        let mags = d.actions.compactMap { a -> Double? in if case let .magnify(m, .changed) = a { return m }; return nil }
        #expect(d.actions.contains(.magnify(0, .began)))
        #expect(d.actions.contains(.magnify(0, .ended)))
        #expect(mags.reduce(0, +) > 0.2)
        #expect(!d.actions.contains(.leftClick))
        #expect(!d.actions.contains(.leftDown))
    }

    @Test func losingHandReleasesDrag() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 4)
        d.move(.pinch(.index), by: Vec2(0.06, 0), frames: 6)
        #expect(d.count(.leftDown) == 1)
        d.feed([], frames: 15)
        #expect(d.count(.leftUp) == 1)
    }

    @Test func resetReleasesEverything() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 4)
        d.move(.pinch(.index), by: Vec2(0.06, 0), frames: 6)
        #expect(d.engine.reset() == [.leftUp])
    }

}

/// Regressions from the first live test (2026-12-06 log).
@Suite struct LiveRegressionTests {
    @Test func returnSwipeIsIgnored() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        d.move(.open.moved(Vec2(-0.2, 0)), by: Vec2(0.2, 0), frames: 10)
        d.feed([.open], frames: 30)
        #expect(d.discrete == [.spaceRight])
    }

    @Test func longSwipeFiresOnce() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(0, -0.6), frames: 40)
        d.hold()
        #expect(d.discrete == [.appExpose])
    }

    @Test func sameSwipeAgainAfterRest() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        d.feed([.open.moved(Vec2(-0.2, 0))], frames: 30)
        d.move(.open.moved(Vec2(-0.2, 0)), by: Vec2(-0.2, 0), frames: 6)
        d.hold()
        #expect(d.discrete == [.spaceRight, .spaceRight])
    }

    @Test func flickBackAndForthIsOneFlick() {
        let d = Driver()
        d.feed([.vee], frames: 6)
        d.move(.vee, by: Vec2(0.2, 0), frames: 6)
        d.move(.vee.moved(Vec2(0.2, 0)), by: Vec2(-0.2, 0), frames: 8)
        d.feed([.vee], frames: 30)
        #expect(d.discrete == [.navigateBack])
    }

    @Test func blurredBeakDuringSwipeIsNotShowDesktop() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        // Motion blur: fingertips collapse together for a few frames while moving fast.
        let base = SynthHand.cone.moved(Vec2(-0.2, 0))
        d.move(base, by: Vec2(-0.1, 0), frames: 3)
        d.feed([.open.moved(Vec2(-0.3, 0))], frames: 40)
        #expect(d.discrete == [.spaceRight])
    }

    @Test func showDesktopRearmsAfterPointing() {
        let d = Driver()
        d.feed([.cone], frames: 8)
        d.feed([.open], frames: 6)
        d.feed([.point], frames: 45)
        d.feed([.cone], frames: 8)
        d.feed([.open], frames: 6)
        #expect(d.discrete == [.showDesktop, .showDesktop])
    }

    @Test func singleFramePinchIsNotAClick() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 1)
        d.feed([.point], frames: 8)
        #expect(d.discrete.isEmpty)
    }

    @Test func differentFingerRightAfterReleaseIsBlocked() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 4)
        d.feed([.pinch(.middle)], frames: 3)
        d.feed([.point], frames: 8)
        #expect(d.discrete == [.leftClick])
    }

    @Test func veeWithLittleFingerUpStillScrolls() {
        var h = SynthHand.vee
        h.little = .extended
        let d = Driver()
        d.feed([h], frames: 6)
        d.move(h, by: Vec2(0, -0.1), frames: 10)
        let total = d.actions.reduce(0.0) { if case let .scroll(_, dy, _) = $1 { return $0 + dy }; return $0 }
        #expect(total > 100)  // hand down → content down → positive wheel
    }

    @Test func diagonalStartStillScrolls() {
        let d = Driver()
        d.feed([.vee], frames: 6)
        d.move(.vee, by: Vec2(0.03, 0.02), frames: 3)          // drifts sideways first
        d.move(.vee.moved(Vec2(0.03, 0.02)), by: Vec2(0, 0.12), frames: 10)
        let total = d.actions.reduce(0.0) { if case let .scroll(_, dy, _) = $1 { return $0 + dy }; return $0 }
        #expect(total < -100)
        #expect(d.discrete.isEmpty)
    }

    @Test func briefFingerFlickerDoesNotEndScroll() {
        let d = Driver()
        d.feed([.vee], frames: 6)
        d.move(.vee, by: Vec2(0, 0.05), frames: 5)
        let up = SynthHand.vee.moved(Vec2(0, 0.05))
        var three = up
        three.ring = .extended
        d.feed([three], frames: 3)                              // ~0.1 s misread
        d.move(up, by: Vec2(0, 0.05), frames: 5)
        let ends = d.actions.filter { if case .scroll(_, _, .ended) = $0 { return true }; return false }
        #expect(ends.isEmpty)
    }

}

/// Regressions from the click / highlight test (2026-12-06, second log).
@Suite struct ClickRegressionTests {
    @Test func slowStillPinchIsAClickNotADrag() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 18)   // ~0.6 s, hand still (under long-press)
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.leftClick])
    }

    @Test func oneFrameOpeningDoesNotSplitThePinch() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 4)
        d.feed([.point], frames: 1)            // tracker glitch: tips look apart for a frame
        d.feed([.pinch(.index)], frames: 4)
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.leftClick])
    }

    @Test func tripleTapIsThreeClicks() {
        let d = Driver()
        d.feed([.point], frames: 8)
        for _ in 0..<3 {
            d.feed([.pinch(.index)], frames: 3)
            d.feed([.point], frames: 3)
        }
        #expect(d.discrete == [.leftClick, .leftClick, .leftClick])
    }

    @Test func cursorStaysPutBetweenQuickTaps() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 3)
        d.feed([.point], frames: 2)
        let before = d.actions.count
        d.move(.point, by: Vec2(0.01, 0), frames: 3)  // drift while re-aiming the 2nd tap
        let drift = d.actions[before...].contains { if case .moveCursor = $0 { return true }; return false }
        #expect(!drift)
    }

    @Test func dragEndDoesNotJumpWhenFingersOpen() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 3)
        d.move(.pinch(.index), by: Vec2(0.1, 0), frames: 8)
        let dragged = d.actions.count
        // Opening the fingers shifts the palm upward-left.
        d.move(SynthHand.point.moved(Vec2(0.1, 0)), by: Vec2(-0.02, 0.02), frames: 3)
        let tail = d.actions[dragged...]
        let net = tail.reduce(Vec2.zero) { if case let .moveCursor(x, y) = $1 { return $0 + Vec2(x, y) }; return $0 }
        #expect(tail.contains(.leftUp))
        #expect(length(net) < 40)
    }

    @Test func longPressIsRightClick() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 40)   // 1.3 s, still
        #expect(d.discrete == [.rightClick])   // fires while still held
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.rightClick])   // release adds nothing
    }

    @Test func middleFingerMisreadIsStillALeftClick() {
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 2)
        d.feed([.pinch(.middle)], frames: 2)   // tracker flips which finger touches
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.leftClick])
    }

    @Test func legacyMiddleRightClickStillAvailable() {
        var c = EngineConfig()
        c.rightClickByLongPress = false
        let d = Driver(c)
        d.feed([.point], frames: 8)
        d.feed([.pinch(.middle)], frames: 4)
        d.feed([.point], frames: 6)
        #expect(d.discrete == [.rightClick])
    }

    @Test func handEnteringAlreadyPinchedDoesNotClick() {
        let d = Driver()
        d.feed([.pinch(.index)], frames: 50)   // raised into view with fingers together
        d.feed([.point], frames: 6)
        #expect(d.discrete.isEmpty)
    }

    @Test func looseHoldIsNotARightClick() {
        // Thumb resting near the index tip: inside the hold band (ratio ≈ 0.35), not tight.
        var loose = SynthHand.pinch(.index)
        loose.thumb = .near(.index, Vec2(0.26, -0.26))
        let d = Driver()
        d.feed([.point], frames: 8)
        d.feed([.pinch(.index)], frames: 3)
        for i in 0..<45 { d.feed([i % 10 < 2 ? .pinch(.index) : loose]) }  // brief touches only
        #expect(!d.discrete.contains(.rightClick))
    }

    @Test func showDesktopDoesNotRetriggerImmediately() {
        let d = Driver()
        d.feed([.cone], frames: 8)
        d.feed([.open], frames: 6)
        d.feed([.cone], frames: 8)
        d.feed([.open], frames: 6)
        #expect(d.discrete == [.showDesktop])
    }

}

/// Regressions from the back/forward test (2026-12-06): flicks came out as "forward".
@Suite struct FlickRegressionTests {
    @Test func flickWhileTheVIsStillFormingGoesBack() {
        let d = Driver()
        d.feed([.fist], frames: 6)
        // Form the V and flick right in one motion, then let the hand swing back.
        d.move(.vee, by: Vec2(0.2, 0), frames: 6)
        d.move(.vee.moved(Vec2(0.2, 0)), by: Vec2(-0.2, 0), frames: 8)
        d.feed([.vee], frames: 20)
        #expect(d.discrete == [.navigateBack])
    }

    @Test func flickAfterAVerticalStartStillCounts() {
        let d = Driver()
        d.feed([.vee], frames: 6)
        d.move(.vee, by: Vec2(0, 0.03), frames: 4)             // a little scroll first
        let up = SynthHand.vee.moved(Vec2(0, 0.03))
        d.move(up, by: Vec2(0.2, 0), frames: 6)
        d.hold()
        #expect(d.discrete == [.navigateBack])
    }

    @Test func handRestingOnTheRightFlicksForwardNotNotificationCenter() {
        let d = Driver()
        let right = SynthHand.vee.moved(Vec2(0.35, 0))          // ≈ 0.83 of frame width
        d.feed([right], frames: 6)
        d.move(right, by: Vec2(-0.2, 0), frames: 6)
        d.hold()
        #expect(d.discrete == [.navigateForward])
    }

}

/// Regressions from the desktop-switching test (2026-12-06): repeat swipes needed the hand
/// to leave the frame; Mission Control fired when raising a hand.
@Suite struct SwipeRearmTests {
    @Test func swipeReturnAndSwipeAgainWithoutPausing() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)                         // swipe left
        d.move(.open.moved(Vec2(-0.2, 0)), by: Vec2(0.2, 0), frames: 6)      // bring hand back
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)                         // swipe left again
        d.hold()
        #expect(d.discrete == [.spaceRight, .spaceRight])
    }

    @Test func oppositeSwipeAfterAPauseIsDeliberate() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        d.feed([.open.moved(Vec2(-0.2, 0))], frames: 20)                    // look at the new desktop
        d.move(.open.moved(Vec2(-0.2, 0)), by: Vec2(0.2, 0), frames: 6)      // and go back
        d.hold()
        #expect(d.discrete == [.spaceRight, .spaceLeft])
    }

    @Test func swipeUpThenHandDropsIsNotAppExpose() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(0, 0.2), frames: 6)
        d.move(.open.moved(Vec2(0, 0.2)), by: Vec2(0, -0.25), frames: 8)
        d.feed([.open.moved(Vec2(0, -0.05))], frames: 20)
        #expect(d.discrete == [.missionControl])
    }

    @Test func raisingAnOpenHandIntoViewIsNotMissionControl() {
        let d = Driver(settle: true)
        d.move(SynthHand.open.moved(Vec2(0, -0.25)), by: Vec2(0, 0.25), frames: 10)
        d.feed([.open], frames: 20)
        #expect(d.discrete.isEmpty)
    }

    @Test func handArrivingPinchedOrMovingDoesNothing() {
        let d = Driver(settle: true)
        d.feed([.point], frames: 2)
        d.feed([.pinch(.ring)], frames: 4)
        d.feed([.point], frames: 10)
        #expect(d.discrete.isEmpty)
    }

}

/// Volume: twirl the index finger (clockwise = up). Whole-hand motion stays pointer motion.
@Suite struct VolumeCircleTests {
    /// Deterministic noise so tests are repeatable.
    struct Jitter {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next(_ amplitude: Double) -> Vec2 {
            func u(_ s: inout UInt64) -> Double {
                s = s &* 6364136223846793005 &+ 1442695040888963407
                return Double(s >> 11) / Double(1 << 53) * 2 - 1
            }
            return Vec2(u(&state), u(&state)) * amplitude
        }
    }

    /// Twirl the fingertip relative to the hand (radius in local hand units, hand ≈ 1.04).
    /// `edit` can alter each frame's hand (e.g. thumb placement, pose glitches).
    func twirl(_ d: Driver, clockwise: Bool, revolutions: Double, radius: Double = 0.25,
               period: Double = 0.8, jitter: Double = 0, seed: UInt64 = 1,
               edit: (Int, inout SynthHand) -> Void = { _, _ in }) {
        var j = Jitter(state: seed)
        let frames = Int(revolutions * period * 30)
        for i in 0...frames {
            let a = 2 * Double.pi * Double(i) / (period * 30) * (clockwise ? -1 : 1)
            var h = SynthHand.point
            h.indexTipOffset = Vec2(cos(a) - 1, sin(a)) * radius + j.next(jitter)
            edit(i, &h)
            d.feed([h])
        }
    }

    /// Move the whole pointing hand around a circle (image-height units).
    func handCircle(_ d: Driver, revolutions: Double, radius: Double = 0.04, period: Double = 1.0) {
        let frames = Int(revolutions * period * 30)
        for i in 0...frames {
            let a = -2 * Double.pi * Double(i) / (period * 30)
            d.feed([SynthHand.point.moved(Vec2(cos(a) - 1, sin(a)) * radius)])
        }
    }

    func netCursor(_ actions: ArraySlice<Action>) -> Vec2 {
        actions.reduce(Vec2.zero) { if case let .moveCursor(x, y) = $1 { return $0 + Vec2(x, y) }; return $0 }
    }

    func pathLength(_ actions: ArraySlice<Action>) -> Double {
        actions.reduce(0.0) { if case let .moveCursor(x, y) = $1 { return $0 + length(Vec2(x, y)) }; return $0 }
    }

    func clicks(_ d: Driver) -> [Action] {
        d.discrete.filter { [.leftClick, .leftDown, .rightClick, .lookUp].contains($0) }
    }

    @Test func clockwiseTwirlRaisesVolume() {
        let d = Driver()
        d.feed([.point], frames: 10)
        twirl(d, clockwise: true, revolutions: 2)
        #expect(d.count(.volumeUp) >= 3)
        #expect(d.count(.volumeDown) == 0)
        #expect(clicks(d).isEmpty)
    }

    @Test func counterClockwiseTwirlLowersVolume() {
        let d = Driver()
        d.feed([.point], frames: 10)
        twirl(d, clockwise: false, revolutions: 2)
        #expect(d.count(.volumeDown) >= 3)
        #expect(d.count(.volumeUp) == 0)
    }

    @Test func volumeStartsWithinAboutHalfACircle() {
        let d = Driver()
        d.feed([.point], frames: 10)
        twirl(d, clockwise: true, revolutions: 0.75)
        #expect(d.count(.volumeUp) >= 1)
    }

    @Test func smallGentleTwirlWorks() {
        let d = Driver()
        d.feed([.point], frames: 10)
        twirl(d, clockwise: true, revolutions: 2.5, radius: 0.1, period: 1.1, jitter: 0.01)
        #expect(d.count(.volumeUp) >= 2)
        #expect(d.count(.volumeDown) == 0)
    }

    @Test func noisyTwirlStillWorks() {
        for seed in 1...5 as ClosedRange<UInt64> {
            let d = Driver()
            d.feed([.point], frames: 10)
            twirl(d, clockwise: true, revolutions: 2, jitter: 0.03, seed: seed)
            #expect(d.count(.volumeUp) >= 3, "seed \(seed)")
            #expect(d.count(.volumeDown) == 0, "seed \(seed)")
        }
    }

    @Test func twirlSweepingPastTheThumbDoesNotClick() {
        let r = 0.25
        let thumb = SynthHand.indexTipRest + Vec2(-2 * r, 0)  // on the fingertip's path
        let d = Driver()
        var start = SynthHand.point
        start.thumb = .at(thumb)
        d.feed([start], frames: 10)
        twirl(d, clockwise: true, revolutions: 2.5, radius: r) { _, h in h.thumb = .at(thumb) }
        #expect(clicks(d).isEmpty)
        #expect(d.count(.volumeUp) >= 3)
    }

    @Test func briefPoseGlitchMidTwirlKeepsGoing() {
        let d = Driver()
        d.feed([.point], frames: 10)
        // Finger misread as curled for 3 frames (0.1 s) in the middle of the twirl.
        twirl(d, clockwise: true, revolutions: 2.5) { i, h in if (30...32).contains(i) { h.index = .curled } }
        #expect(d.count(.volumeUp) >= 4)
        #expect(clicks(d).isEmpty)
    }

    @Test func twirlingBarelyMovesThePointer() {
        let d = Driver()
        d.feed([.point], frames: 10)
        let start = d.actions.count
        twirl(d, clockwise: true, revolutions: 2)
        d.feed([.point], frames: 20)
        #expect(pathLength(d.actions[start...]) < 40)
    }

    @Test func circlingTheWholeHandIsJustPointerMotion() {
        let d = Driver()
        d.feed([.point], frames: 10)
        let start = d.actions.count
        handCircle(d, revolutions: 2)
        #expect(d.count(.volumeUp) == 0 && d.count(.volumeDown) == 0)
        #expect(pathLength(d.actions[start...]) > 300)
    }

    @Test func pointerResumesAfterTwirling() {
        let d = Driver()
        d.feed([.point], frames: 10)
        twirl(d, clockwise: true, revolutions: 2)
        d.feed([.point], frames: 20)
        let before = d.actions.count
        d.move(.point, by: Vec2(0.1, 0), frames: 10)
        #expect(netCursor(d.actions[before...]).x > 50)
    }

    @Test func stillPointingFingerNeverChangesVolume() {
        for seed in 1...5 as ClosedRange<UInt64> {
            var j = Jitter(state: seed)
            let d = Driver()
            d.feed([.point], frames: 10)
            for _ in 0..<150 {  // 5 s of tracking jitter on a still fingertip
                var h = SynthHand.point
                h.indexTipOffset = j.next(0.03)
                d.feed([h])
            }
            #expect(d.count(.volumeUp) == 0 && d.count(.volumeDown) == 0, "seed \(seed)")
        }
    }

    @Test func fingerCirclingWhileTheHandMovesFastIsNotATwirl() {
        let d = Driver()
        d.feed([.point], frames: 10)
        // e.g. the fingertip wobbling during quick back-and-forth pointer moves
        twirl(d, clockwise: true, revolutions: 2) { i, h in
            h.center.x += 0.15 * sin(2 * Double.pi * Double(i) / 18)
        }
        #expect(d.count(.volumeUp) == 0 && d.count(.volumeDown) == 0)
    }

    @Test func wigglingOrTiltingTheFingerIsNotATwirl() {
        let d = Driver()
        d.feed([.point], frames: 10)
        // Finger tapping up/down and swaying side to side.
        for i in 0..<120 {
            var h = SynthHand.point
            let s = sin(2 * Double.pi * Double(i) / 20)
            h.indexTipOffset = i < 60 ? Vec2(0, 0.25 * s) : Vec2(0.25 * s, 0)
            d.feed([h])
        }
        #expect(d.count(.volumeUp) == 0 && d.count(.volumeDown) == 0)
    }

}

/// Regressions from the desktop-switching log (2026-12-06): trying to go left gave
/// `spaceRight` ×6 — the wind-up before each right swipe fired, and the real swipe was then
/// ignored as its "return". Plus stray Mission Control while repositioning.
@Suite struct WindUpTests {
    static var three: SynthHand {
        SynthHand(index: .extended, middle: .extended, ring: .extended, little: .curled, thumb: .out)
    }

    @Test func windUpThenSwipeGoesTheIntendedWay() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.15, 0), frames: 10)                        // make room (slow)
        d.move(.open.moved(Vec2(-0.15, 0)), by: Vec2(0.3, 0), frames: 6)     // swipe right (fast)
        d.hold(frames: 20)
        #expect(d.discrete == [.spaceLeft])
    }

    @Test func goingLeftThreeTimesWithWindUps() {
        let d = Driver()
        var at = SynthHand.open
        d.feed([at], frames: 6)
        for _ in 0..<3 {
            d.move(at, by: Vec2(-0.15, 0), frames: 10)                       // wind up (slow)
            at = at.moved(Vec2(-0.15, 0))
            d.move(at, by: Vec2(0.3, 0), frames: 6)                          // swipe right (fast)
            at = at.moved(Vec2(0.3, 0))
            d.move(at, by: Vec2(-0.15, 0), frames: 10)                       // drift back (slow)
            at = at.moved(Vec2(-0.15, 0))
        }
        d.hold(frames: 20)
        #expect(d.discrete == [.spaceLeft, .spaceLeft, .spaceLeft])
    }

    @Test func swipingOutOfViewStillCounts() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        d.feed([], frames: 15)                                                // hand left the frame
        #expect(d.discrete == [.spaceRight])
    }

    @Test func movingTheHandUpRightAfterASideSwipeIsNotMissionControl() {
        let d = Driver()
        d.feed([.open], frames: 6)
        d.move(.open, by: Vec2(-0.2, 0), frames: 6)
        d.move(.open.moved(Vec2(-0.2, 0)), by: Vec2(0, 0.2), frames: 8)       // reposition upward
        d.hold(frames: 20)
        #expect(d.discrete == [.spaceRight])
    }

    @Test func littleFingerFlickerMidSwipeIsStillOneSwipe() {
        let d = Driver()
        d.feed([Self.three], frames: 6)
        for i in 1...6 {
            let h = (i % 2 == 0 ? SynthHand.open : Self.three).moved(Vec2(-0.2 * Double(i) / 6, 0))
            d.feed([h])
        }
        d.hold(frames: 20)
        #expect(d.discrete == [.spaceRight])
    }
}
