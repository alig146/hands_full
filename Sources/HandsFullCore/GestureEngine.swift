import Foundation

/// Debug snapshot of what the engine currently sees (for the preview overlay / logs).
public struct EngineStatus: Sendable {
    public var handCount = 0
    public var pose: HandPose = .none
    public var mode = "idle"
    public var pinchFinger: Finger?
    public var dragging = false
    public var pinchRatios: [Double] = []
    public var reach: [Double] = []
    public var spread = 0.0
    public var lastAction = ""
    /// Dominant palm speed (image heights / s) and whether a gesture is in progress.
    public var speed = 0.0
    public var busy = false
    /// Net fingertip turning in the twirl window (degrees, clockwise negative).
    public var twirl = 0.0
    public var lastActionTime = 0.0
}

/// Turns a stream of hand observations into trackpad-like actions.
///
/// Gesture map (default):
/// - point (index up)          → move cursor; fist = "lift finger" (clutch)
/// - pinch thumb+index         → click (tap), double-click (two taps), drag (hold)
/// - pinch thumb+middle        → secondary click
/// - pinch thumb+ring          → look up & data detectors
/// - pinch thumb+little        → smart zoom
/// - "V" (index+middle) move   → scroll; horizontal flick → back/forward;
///                               flick left from the right edge → Notification Center
/// - 3/4 fingers swipe         → up: Mission Control, down: App Exposé, left/right: spaces
/// - thumb+3 fingers spread    → Show Desktop; pinch together → Apps
/// - both hands pinching       → move apart/together = zoom, twist = rotate
public final class GestureEngine {
    public var config: EngineConfig {
        didSet { for t in tracks { t.applyFilterConfig(config) } }
    }
    public private(set) var status = EngineStatus()
    /// For tests: the current dominant track.
    var debugDominant: Track? { tracks.first { $0.id == dominantID } }

    private var tracks: [Track] = []
    private var nextID = 0
    private var dominantID: Int?
    private var zoom: ZoomState?
    private var cooldownUntil = -Double.infinity
    private var lastTime = 0.0
    private var out: [Action] = []

    public init(config: EngineConfig = EngineConfig()) {
        self.config = config
    }

    // MARK: - Public API

    public func process(hands: [HandObservation], time t: Double) -> [Action] {
        out.removeAll(keepingCapacity: true)
        lastTime = t
        associate(hands, t)
        let dominant = chooseDominant()
        status.handCount = tracks.filter { $0.seenThisFrame }.count

        guard let d = dominant, d.seenThisFrame else {
            if dominant == nil { status.pose = .none; status.mode = "idle"; status.pinchFinger = nil }
            return finish(t)
        }

        updateTwirl(d, t)
        updatePinch(d, t, dominant: true)
        // The other hand may have missed a frame; keep using its last pose until it times out.
        let other = tracks.first { $0 !== d }
        if let o = other, o.seenThisFrame { updatePinch(o, t, dominant: false) }

        if let o = other, let pd = d.pinch, let po = o.pinch, pd.finger == .index, po.finger == .index {
            handleTwoHand(d, o, t)
            fillStatus(d, mode: "zoom/rotate")
            return finish(t)
        } else if zoom != nil {
            endZoom()
        }

        updateRest(d, t)
        updateReturnWatch(d, t)
        resolvePending(d, t)
        updateConeAndOpen(d, t)
        updatePose(d, t)
        let mode = runMode(d, t)
        fillStatus(d, mode: mode)
        return finish(t)
    }

    /// Release everything (mouse button, scroll, zoom) and forget all hands.
    public func reset() -> [Action] {
        out.removeAll()
        for t in tracks { release(t, firePending: false) }
        endZoom()
        tracks.removeAll()
        dominantID = nil
        status = EngineStatus()
        return out
    }

    // MARK: - Tracks

    private func associate(_ hands: [HandObservation], _ t: Double) {
        for tr in tracks { tr.seenThisFrame = false }
        let feats = hands.map { HandFeatures($0, extensionThreshold: config.extensionThreshold) }

        var pairs: [(d: Double, ti: Int, hi: Int)] = []
        for (ti, tr) in tracks.enumerated() {
            for hi in hands.indices {
                let d = distance(tr.features.palm, feats[hi].palm)
                if d < config.trackMaxJump { pairs.append((d, ti, hi)) }
            }
        }
        pairs.sort { $0.d < $1.d }
        var usedT = Set<Int>(), usedH = Set<Int>()
        for p in pairs where !usedT.contains(p.ti) && !usedH.contains(p.hi) {
            usedT.insert(p.ti); usedH.insert(p.hi)
            tracks[p.ti].update(hands[p.hi], feats[p.hi], t)
        }
        for hi in hands.indices where !usedH.contains(hi) {
            let tr = Track(id: nextID, hand: hands[hi], features: feats[hi], time: t, config: config)
            nextID += 1
            tracks.append(tr)
        }

        let stale = tracks.filter { t - $0.lastSeen > config.trackLostTimeout }
        for tr in stale {
            release(tr)
            if zoom != nil { endZoom() }
        }
        if !stale.isEmpty {
            tracks.removeAll { t - $0.lastSeen > config.trackLostTimeout }
            if let id = dominantID, !tracks.contains(where: { $0.id == id }) { dominantID = nil }
        }
    }

    private func chooseDominant() -> Track? {
        guard !tracks.isEmpty else { return nil }
        let current = tracks.first { $0.id == dominantID }
        if let c = current, c.isBusy || tracks.count == 1 { return c }
        let visible = tracks.filter { $0.seenThisFrame }
        let candidates = visible.isEmpty ? tracks : visible
        let preferred: Track
        if candidates.count == 1 {
            preferred = candidates[0]
        } else {
            // Prefer the hand on the user's dominant side of the frame.
            let sorted = candidates.sorted { $0.features.palm.x < $1.features.palm.x }
            preferred = config.dominantHand == .right ? sorted.last! : sorted.first!
        }
        if let c = current, c !== preferred { release(c) }
        dominantID = preferred.id
        return preferred
    }

    /// Emit whatever is needed so nothing stays "held" when a hand goes away.
    private func release(_ tr: Track, firePending: Bool = true) {
        // Swiping out of view is common: decide the pending swipe now rather than drop it.
        if let p = tr.pendingSwipe {
            tr.pendingSwipe = nil
            if firePending { tryFireDirectional(p.action, tr, lastTime, peak: p.peak, extreme: p.extreme) }
        }
        if let p = tr.pinch, p.dragging { emit(.leftUp) }
        tr.pinch = nil
        if tr.scrollActive { emit(.scroll(dx: 0, dy: 0, phase: .ended)); tr.scrollActive = false }
        tr.axis = nil
    }

    // MARK: - Pinch

    private func updatePinch(_ tr: Track, _ t: Double, dominant: Bool) {
        let f = tr.features
        if var p = tr.pinch {
            // Released when the tips part, or when the finger curls back into the palm
            // (the thumb often comes to rest on a curled finger, which looks like a pinch).
            let live = pinchFingers(p.finger).filter { f.reach[$0.rawValue] >= config.pinchMinReach * 0.85 }
            let r = live.map { f.pinchRatio[$0.rawValue] }.min() ?? .infinity
            let curledAway = live.isEmpty
            let opening = r > config.pinchReleaseRatio || curledAway
            tr.releaseFrames = opening ? tr.releaseFrames + 1 : 0
            if r > config.pinchEngageRatio {
                if tr.openingSince == nil { tr.openingSince = t }
                p.tightSince = nil  // loosened: a long press must be held tight throughout
            } else {
                tr.openingSince = nil
                if p.tightSince == nil { p.tightSince = t }
            }
            if tr.releaseFrames >= config.pinchReleaseConfirmFrames {
                if dominant {
                    if p.dragging {
                        let since = tr.openingSince ?? t
                        rewindCursor(tr, t, window: min(t - since + 1e-3, config.releaseRewindMax))
                        emit(.leftUp)
                    } else if !p.cancelled, !p.consumed, t - p.start <= config.tapMaxDuration {
                        emit(tapAction(p.finger))
                    }
                }
                tr.pinch = nil
                tr.releaseFrames = 0
                tr.openingSince = nil
                tr.freezeUntil = t + config.releaseFreeze
                tr.lastReleasedFinger = p.finger
                tr.lastReleaseTime = t
                return
            }
            // The fingertip swept past the thumb while twirling: not a click.
            if dominant, tr.twirlEvident || tr.volumeActive, !p.dragging { p.cancelled = true }
            if !opening, dominant, !p.cancelled, !p.consumed, !p.dragging, p.finger == .index {
                let moved = distance(tr.filteredPalm, p.startPalm) / tr.features.size
                if moved >= config.dragMoveRatio {
                    p.dragging = true
                    emit(.leftDown)
                } else if config.rightClickByLongPress, let tight = p.tightSince,
                          t - tight >= config.longPressTime {
                    // Held still: right-click now (the menu appears while still pinched).
                    p.consumed = true
                    emit(.rightClick)
                }
            }
            tr.pinch = p
            return
        }

        let choice = choosePinchFinger(f)
        let thumbTucked = f.reach[Finger.thumb.rawValue] < config.thumbMinReach
        if thumbTucked || (choice?.1 ?? .infinity) > config.pinchReleaseRatio { tr.seenOpen = true }
        guard !tr.scrollActive, t >= cooldownUntil, tr.speed <= config.pinchMaxSpeed, !thumbTucked,
              !tr.isSettling(t, config), !tr.twirlEvident, !tr.volumeActive,
              t - tr.lastTwirlEnd >= config.twirlPinchRefractory
        else { tr.pinchCandidate = nil; return }
        // A pinch must start from visibly open fingers: a hand that enters the frame (or is
        // first detected) with thumb and finger already together is not a click.
        guard tr.seenOpen, let (b, bestR) = choice, bestR < config.pinchEngageRatio
        else { tr.pinchCandidate = nil; return }
        if let last = tr.lastReleasedFinger {
            let block = last == b ? config.pinchRefractorySame : config.pinchRefractoryOther
            if t - tr.lastReleaseTime < block { tr.pinchCandidate = nil; return }
        }
        // Require the same pinch on consecutive frames so one bad frame can't click.
        let n = tr.pinchCandidate?.finger == b ? tr.pinchCandidate!.frames + 1 : 1
        tr.pinchCandidate = (b, n)
        guard n >= config.pinchConfirmFrames else { return }
        tr.pinchCandidate = nil
        tr.seenOpen = false
        tr.pinch = Pinch(finger: b, start: t, startPalm: tr.filteredPalm, cancelled: !dominant)
        if dominant { rewindCursor(tr, t, window: config.clickRewindWindow) }
    }

    /// Fingers whose distance to the thumb decides this pinch.
    private func pinchFingers(_ f: Finger) -> [Finger] {
        config.rightClickByLongPress && f == .index ? [.index, .middle] : [f]
    }

    /// Which finger is pinching, if any. With long-press right-click, index and middle are one
    /// "click finger"; ring / little only win when clearly closer than both.
    private func choosePinchFinger(_ f: HandFeatures) -> (Finger, Double)? {
        func ratio(_ x: Finger) -> Double {
            if x == .little && !config.smartZoomEnabled { return .infinity }
            return f.reach[x.rawValue] >= config.pinchMinReach ? f.pinchRatio[x.rawValue] : .infinity
        }
        if config.rightClickByLongPress {
            let primary = min(ratio(.index), ratio(.middle))
            let ring = ratio(.ring), little = ratio(.little)
            let secondary = ring <= little ? (Finger.ring, ring) : (Finger.little, little)
            if secondary.1 < primary * config.secondaryFingerMargin { return secondary }
            return primary.isFinite ? (.index, primary) : nil
        }
        let best = Finger.fingers.map { ($0, ratio($0)) }.min { $0.1 < $1.1 }!
        return best.1.isFinite ? best : nil
    }

    private func tapAction(_ f: Finger) -> Action {
        switch f {
        case .index: return .leftClick
        case .middle: return config.rightClickByLongPress ? .leftClick : .rightClick
        case .ring: return .lookUp
        case .little, .thumb: return .smartZoom
        }
    }

    /// Pinching moves the hand a little; put the cursor back where it was just before.
    private func rewindCursor(_ tr: Track, _ t: Double, window: Double) {
        var sum = Vec2.zero
        for h in tr.cursorHistory where t - h.t <= window { sum += h.d }
        tr.cursorHistory.removeAll()
        if length(sum) > 0.5 { emit(.moveCursor(dx: -sum.x, dy: -sum.y)) }
    }

    // MARK: - Two hands

    private func handleTwoHand(_ d: Track, _ o: Track, _ t: Double) {
        let pd = (d.hand[.thumbTip] + d.hand[.indexTip]) / 2
        let po = (o.hand[.thumbTip] + o.hand[.indexTip]) / 2
        let v = pd - po
        let rawDist = max(length(v), 1e-4)
        let rawAngle = atan2(v.y, v.x) * 180 / .pi

        if zoom == nil {
            // Entering: whatever the dominant hand was doing is no longer a click/drag.
            if var p = d.pinch {
                if p.dragging { emit(.leftUp); p.dragging = false }
                p.cancelled = true
                d.pinch = p
            }
            if d.scrollActive { emit(.scroll(dx: 0, dy: 0, phase: .ended)); d.scrollActive = false }
            zoom = ZoomState(dist: rawDist, angle: rawAngle, time: t, config: config)
            return
        }
        guard var z = zoom else { return }
        let dist = z.distFilter.filter(rawDist, time: t)
        var dA = rawAngle - z.lastRawAngle
        if dA > 180 { dA -= 360 } else if dA < -180 { dA += 360 }
        z.lastRawAngle = rawAngle
        z.unwrappedAngle += dA
        let angle = z.angleFilter.filter(z.unwrappedAngle, time: t)
        let dAngle = angle - z.lastAngle
        z.lastAngle = angle

        if !z.magnifying, abs(log(dist / z.startDist)) > config.zoomStartLogScale {
            z.magnifying = true
            emit(.magnify(0, .began))
        }
        if z.magnifying { emit(.magnify(dist / z.lastDist - 1, .changed)) }
        z.lastDist = dist

        if !z.rotating, abs(angle - z.startAngle) > config.rotateStartDegrees {
            z.rotating = true
            emit(.rotate(0, .began))
        }
        if z.rotating { emit(.rotate(dAngle, .changed)) }
        zoom = z
    }

    private func endZoom() {
        guard let z = zoom else { return }
        if z.magnifying { emit(.magnify(0, .ended)) }
        if z.rotating { emit(.rotate(0, .ended)) }
        zoom = nil
    }

    // MARK: - Thumb + 3 fingers (Show Desktop / Apps)

    private func updateConeAndOpen(_ tr: Track, _ t: Double) {
        let f = tr.features
        let midRingReach = (f.reach[Finger.middle.rawValue] + f.reach[Finger.ring.rawValue]) / 2
        let isCone = f.spread < config.coneMaxSpread && midRingReach >= config.coneMinReach
        let isOpen = f.isExtended(.index) && f.isExtended(.middle) && f.isExtended(.ring)
            && f.spread >= config.openMinSpread

        if isCone { tr.coneStreak += 1 } else { tr.coneStreak = 0; tr.coneLatched = false }
        if !isOpen { tr.openLatched = false }

        // A beak is never a click (fast check, any speed).
        if tr.coneStreak >= 2, var p = tr.pinch, !p.dragging { p.cancelled = true; tr.pinch = p }

        // For Show Desktop / Apps the beak must be deliberate: held, hand nearly still.
        if isCone, tr.speed <= config.coneMaxSpeed {
            if tr.coneSince == nil { tr.coneSince = t }
        } else {
            tr.coneSince = nil
        }
        let heldCone = tr.coneSince.map { t - $0 >= config.coneMinHold } ?? false
        // Nothing is remembered while a swipe is cooling down / the hand hasn't settled.
        let armed = t >= cooldownUntil && !tr.awaitingRest && !tr.isSettling(t, config)
        if !armed { tr.lastCone = -.infinity; tr.lastOpen = -.infinity; return }

        if heldCone, !tr.coneLatched {
            if t - tr.lastOpen <= config.bloomWindow {
                fireDiscrete(.showApps, tr, t)
                tr.coneLatched = true
            } else {
                tr.lastCone = t
            }
        }
        if isOpen, !tr.openLatched {
            if t - tr.lastCone <= config.bloomWindow {
                fireDiscrete(.showDesktop, tr, t)
                tr.openLatched = true
            } else {
                tr.lastOpen = t
            }
        }
    }

    /// Fire a one-shot gesture and disarm until the hand settles.
    private func fireDiscrete(_ a: Action, _ tr: Track, _ t: Double, peak: Double = 0) {
        emit(a)
        tr.lastFireTime = t
        let toggles = a == .showDesktop || a == .showApps
        cooldownUntil = t + (toggles ? config.bloomCooldown : config.discreteCooldown)
        tr.awaitingRest = true
        tr.restSince = nil
        tr.motionHistory.removeAll()
        tr.lastCone = -.infinity
        tr.lastOpen = -.infinity
        tr.lastFiredDir = motionDirection(a)
        if let dir = tr.lastFiredDir {
            tr.returnWatch = ReturnWatch(dir: dir, extreme: dot(tr.filteredPalm, dir),
                                         deadline: t + config.returnWatchTime, firedPeak: peak)
        } else {
            tr.returnWatch = nil
        }
    }

    /// Direction the hand moved (user's view) to produce a directional gesture.
    private func motionDirection(_ a: Action) -> Vec2? {
        switch a {
        case .navigateBack, .spaceLeft: return Vec2(1, 0)
        case .navigateForward, .notificationCenter, .spaceRight: return Vec2(-1, 0)
        case .missionControl: return Vec2(0, 1)
        case .appExpose: return Vec2(0, -1)
        default: return nil
        }
    }

    /// Fire a swipe/flick unless it is the hand travelling back after the previous one, or the
    /// previous swipe's own motion still going.
    private func tryFireDirectional(_ a: Action, _ tr: Track, _ t: Double, peak: Double, extreme: Double? = nil) {
        guard t >= cooldownUntil, !tr.isSettling(t, config), let d = motionDirection(a) else { return }
        if var w = tr.returnWatch, dot(d, w.dir) < -0.5 {
            if w.firedPeak > 0, peak >= config.windUpRatio * w.firedPeak {
                tr.returnWatch = nil  // clearly faster than the swipe before it: meant, not a return
            } else {
                // This is the hand coming back. Track it from here so "heading out again" works.
                if !w.returning {
                    w.returning = true
                    w.lowest = dot(tr.filteredPalm, w.dir)
                    w.lowestTime = t
                }
                tr.returnWatch = w
                tr.motionHistory.removeAll()
                return
            }
        }
        if tr.awaitingRest, let last = tr.lastFiredDir, dot(d, last) > 0.5 { return }
        fireDiscrete(a, tr, t, peak: peak)
        // Measure the coming return from where the swipe actually ended, not from where the
        // hand is now (it may already be on its way back when the swipe is confirmed).
        if let e = extreme, tr.returnWatch != nil { tr.returnWatch!.extreme = max(tr.returnWatch!.extreme, e) }
    }

    /// A stroke qualified as a swipe/flick. Don't fire yet: if a clearly faster stroke the
    /// other way follows, this one was only the wind-up for it.
    private func proposeDirectional(_ a: Action, _ tr: Track, _ t: Double) {
        guard let d = motionDirection(a), !tr.isSettling(t, config) else { return }
        if let p = tr.pendingSwipe {
            let c = dot(d, p.dir)
            if c > 0.5 { return }  // the same stroke, still going
            guard c < -0.5 else { return }  // perpendicular while undecided: ignore
            tr.pendingSwipe = nil
            if p.oppositePeak < config.windUpRatio * p.peak {
                // Slower the other way: the pending swipe was real; this is its return.
                tryFireDirectional(p.action, tr, t, peak: p.peak, extreme: p.extreme)
            }
        }
        if tr.awaitingRest, let last = tr.lastFiredDir, dot(d, last) > 0.5 { return }
        if let last = tr.lastFiredDir, abs(dot(d, last)) < 0.5,
           t - tr.lastFireTime < config.perpendicularBlockTime { return }
        tr.pendingSwipe = PendingSwipe(action: a, dir: d, peak: max(dot(tr.velocity, d), 0), lastAlong: t,
                                       extreme: dot(tr.filteredPalm, d))
    }

    /// Decide a pending swipe: fire it shortly after it slows down, or drop it as a wind-up
    /// when a clearly faster stroke the other way starts.
    private func resolvePending(_ tr: Track, _ t: Double) {
        guard var p = tr.pendingSwipe else { return }
        let along = dot(tr.velocity, p.dir)
        p.peak = max(p.peak, along)
        p.oppositePeak = max(p.oppositePeak, -along)
        p.extreme = max(p.extreme, dot(tr.filteredPalm, p.dir))
        if along >= 0.3 * p.peak { p.lastAlong = t }
        if p.oppositePeak >= config.windUpRatio * p.peak {
            tr.pendingSwipe = nil
            // Measure the real swipe from the turnaround on.
            let since = p.lastAlong
            tr.motionHistory.removeAll { $0.t < since }
            return
        }
        if t - p.lastAlong >= config.swipeDecisionDelay, t >= cooldownUntil {
            tr.pendingSwipe = nil
            tryFireDirectional(p.action, tr, t, peak: p.peak, extreme: p.extreme)
            return
        }
        tr.pendingSwipe = p
    }

    /// The return stroke is over: a pending stroke in the return direction was that return,
    /// unless it was clearly faster than the swipe (then it is a deliberate swipe back).
    private func dropPendingReturn(_ tr: Track, _ w: ReturnWatch) {
        guard let p = tr.pendingSwipe, dot(p.dir, w.dir) < -0.5 else { return }
        if w.firedPeak > 0, p.peak >= config.windUpRatio * w.firedPeak { return }
        tr.pendingSwipe = nil
    }

    /// Follow the hand after a swipe to recognise its return stroke and when it is over.
    private func updateReturnWatch(_ tr: Track, _ t: Double) {
        guard var w = tr.returnWatch else { return }
        if t > w.deadline { tr.returnWatch = nil; return }
        let p = dot(tr.filteredPalm, w.dir)
        if !w.returning {
            w.extreme = max(w.extreme, p)
            if w.extreme - p >= config.returnDistance {
                w.returning = true
                w.lowest = p
                w.lowestTime = t
            }
        } else {
            if p < w.lowest { w.lowest = p; w.lowestTime = t }
            // Heading out again: the return is over and this is the next swipe starting.
            if p - w.lowest >= config.returnDistance * 0.5 {
                let since = w.lowestTime
                tr.motionHistory.removeAll { $0.t < since }
                dropPendingReturn(tr, w)
                tr.returnWatch = nil
                tr.awaitingRest = false
                return
            }
        }
        if let stopped = tr.stillStart {
            let still = t - stopped
            if w.returning, still >= config.rearmRestTime {
                dropPendingReturn(tr, w)
                tr.returnWatch = nil
                tr.awaitingRest = false
                tr.motionHistory.removeAll()
                return
            }
            // Paused instead of coming back: an opposite swipe now is deliberate.
            if !w.returning, still >= config.deliberatePause { tr.returnWatch = nil; return }
        }
        tr.returnWatch = w
    }

    /// Re-arm one-shot gestures once the hand has been still briefly.
    private func updateRest(_ tr: Track, _ t: Double) {
        // When the hand last came to a stop (pauses are timed from the actual stop).
        if tr.speed < config.rearmRestSpeed {
            if tr.stillStart == nil { tr.stillStart = t }
        } else {
            tr.stillStart = nil
        }
        guard tr.awaitingRest else { return }
        guard tr.speed < config.rearmRestSpeed else { tr.restSince = nil; return }
        guard let s = tr.restSince else { tr.restSince = t; return }
        if t - s >= config.rearmRestTime {
            tr.awaitingRest = false
            tr.motionHistory.removeAll()
        }
    }

    // MARK: - Pose + modes

    private func updatePose(_ tr: Track, _ t: Double) {
        let raw = tr.pinch != nil ? tr.stablePose : HandPose.classify(tr.features)
        if raw != tr.candidatePose { tr.candidatePose = raw; tr.candidateSince = t }
        let swipePoses: Set<HandPose> = [.three, .open]
        var hold = tr.stablePose == .two && tr.scrollActive ? config.scrollPoseExitTime : config.poseStableTime
        if swipePoses.contains(tr.stablePose), !swipePoses.contains(raw) { hold = max(hold, config.swipePoseExitTime) }
        if raw != tr.stablePose, t - tr.candidateSince >= hold {
            // 3 ↔ 4 fingers (the little finger flickers) is the same swipe: keep its motion.
            if swipePoses.contains(tr.stablePose), swipePoses.contains(raw) {
                tr.stablePose = raw
                return
            }
            if tr.stablePose == .two, tr.scrollActive {
                emit(.scroll(dx: 0, dy: 0, phase: .ended))
                tr.scrollActive = false
            }
            tr.stablePose = raw
            // Keep motion from while the new pose was already visible: people form a "V" and
            // flick in one movement, and the start of the flick happens before it is "stable".
            let since = tr.candidateSince
            tr.motionHistory.removeAll { $0.t < since }
            tr.axis = nil
            tr.axisAccum = .zero
            tr.stillSince = nil
        }
    }

    private func runMode(_ tr: Track, _ t: Double) -> String {
        // Motion while a hand is still arriving in view must not count toward a swipe.
        if tr.isSettling(t, config) { tr.motionHistory.removeAll() }
        tr.motionHistory.append((t, tr.filteredPalm))
        if let first = tr.motionHistory.first, t - first.t > 1.0 {
            tr.motionHistory.removeAll { t - $0.t > 1.0 }
        }
        guard let prev = tr.prevFilteredPalm else { return "acquire" }
        let delta = tr.filteredPalm - prev
        let dt = max(t - tr.prevTime, 1e-3)
        let speed = length(delta) / dt

        // Twirling: the pointer holds still and no other mode runs, even if the finger
        // briefly stops looking like "pointing".
        if tr.pinch == nil, tr.volumeActive || tr.twirlEvident { return "volume" }
        if let p = tr.pinch {
            if p.dragging {
                // Fingers are opening: hold the pointer so the drag ends where it was aimed.
                if tr.releaseFrames == 0 { moveCursor(tr, delta, speed, t) }
                return "drag"
            }
            return "pinch:\(p.finger)"
        }

        switch tr.stablePose {
        case .point:
            moveCursor(tr, delta, speed, t)
            return "pointer"
        case .two:
            return scrollMode(tr, delta, speed, t)
        case .three, .open:
            swipeMode(tr, t)
            return "swipe"
        case .fist:
            return "clutch"
        case .none, .other:
            return "idle"
        }
    }

    /// Follow the index fingertip relative to the hand. Sustained, consistent turning of its
    /// direction of travel is a twirl → volume steps (clockwise = up).
    private func updateTwirl(_ tr: Track, _ t: Double) {
        guard config.volumeCirclesEnabled else { return }
        let pointing = tr.stablePose == .point || tr.candidatePose == .point
        if pointing { tr.lastPointingTime = t }
        if t - tr.lastPointingTime > config.twirlPoseGrace {
            if tr.volumeActive || !tr.twirlSamples.isEmpty { endTwirl(tr, t) }
            return
        }

        let f = tr.features
        let rel = tr.tipFilter.filter((tr.hand[.indexTip] - f.palm) / f.size, time: t)
        tr.tipHistory.append((t, rel))
        if tr.tipHistory.count > 3 { tr.tipHistory.removeFirst(tr.tipHistory.count - 3) }
        guard tr.tipHistory.count == 3, tr.tipHistory[2].t > tr.tipHistory[0].t else { return }
        // Velocity over two frames: smoother than frame-to-frame.
        let v = (tr.tipHistory[2].p - tr.tipHistory[0].p) / (tr.tipHistory[2].t - tr.tipHistory[0].t)

        var turn: Double?
        if length(v) >= config.circleMinSpeed {
            let heading = atan2(v.y, v.x) * 180 / .pi
            if let ph = tr.prevAngle {
                var d = heading - ph
                if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                if abs(d) < 45 { turn = d }  // bigger jumps are tracking noise, not drawing
            }
            tr.prevAngle = heading
        } else {
            tr.prevAngle = nil
        }
        if let d = turn, tr.speed <= config.twirlMaxPalmSpeed { tr.twirlSamples.append((t, d)) }
        tr.twirlSamples.removeAll { t - $0.t > config.circleWindow }

        let net = tr.twirlSamples.reduce(0.0) { $0 + $1.d }
        let total = tr.twirlSamples.reduce(0.0) { $0 + abs($1.d) }
        let consistency = total > 0 ? abs(net) / total : 0
        let n = tr.twirlSamples.count
        tr.twirlNet = net
        let wasEvident = tr.twirlEvident
        tr.twirlEvident = abs(net) >= config.circleHoldDegrees && consistency >= config.circleConsistency - 0.1
            && n >= 5
        if wasEvident, !tr.twirlEvident { tr.lastTwirlEnd = t }

        if !tr.volumeActive {
            guard pointing, abs(net) >= config.circleActivateDegrees,
                  consistency >= config.circleConsistency, n >= 8 else { return }
            tr.volumeActive = true
            tr.volumeSince = t
            // y is up, so clockwise turning is negative.
            emit(net < 0 ? .volumeUp : .volumeDown)
            tr.circleStepAccum = 0
            rewindCursor(tr, t, window: config.circleRewindWindow)
            return
        }
        if let d = turn { tr.circleStepAccum += d }
        while tr.circleStepAccum <= -config.circleStepDegrees {
            emit(.volumeUp); tr.circleStepAccum += config.circleStepDegrees
        }
        while tr.circleStepAccum >= config.circleStepDegrees {
            emit(.volumeDown); tr.circleStepAccum -= config.circleStepDegrees
        }
        let recent = tr.twirlSamples.filter { t - $0.t <= config.circleEndTime }.reduce(0.0) { $0 + $1.d }
        if abs(recent) < 45, t - tr.volumeSince > config.circleEndTime { endTwirl(tr, t) }
    }

    private func endTwirl(_ tr: Track, _ t: Double) {
        if tr.volumeActive { tr.freezeUntil = t + config.releaseFreeze }  // no lurch afterwards
        if tr.volumeActive || tr.twirlEvident { tr.lastTwirlEnd = t }
        tr.volumeActive = false
        tr.twirlEvident = false
        tr.twirlNet = 0
        tr.twirlSamples.removeAll()
        tr.tipHistory.removeAll()
        tr.prevAngle = nil
        tr.circleStepAccum = 0
        tr.tipFilter.reset()
    }

    private func moveCursor(_ tr: Track, _ delta: Vec2, _ speed: Double, _ t: Double) {
        guard t >= tr.freezeUntil else { return }
        let accel = lerp(config.cursorAccelMin, config.cursorAccelMax,
                         smoothstep(config.cursorAccelSpeedLow, config.cursorAccelSpeedHigh, speed))
        let sd = Vec2(delta.x, -delta.y) * (config.cursorGain * accel)
        guard length(sd) > 0.05 else { return }
        emit(.moveCursor(dx: sd.x, dy: sd.y))
        tr.cursorHistory.append((t, sd))
        if tr.cursorHistory.count > 64 { tr.cursorHistory.removeFirst(tr.cursorHistory.count - 64) }
    }

    private func scrollMode(_ tr: Track, _ delta: Vec2, _ speed: Double, _ t: Double) -> String {
        // The hand currently reads as something else (a flicker, or turning into a fist to
        // ratchet back): hold the scroll without moving until the pose settles.
        if tr.candidatePose != .two { return "scroll (hold)" }
        tr.axisAccum += delta
        if speed < config.stillSpeed {
            if let s = tr.stillSince {
                if t - s > config.stillResetTime {
                    if tr.scrollActive { emit(.scroll(dx: 0, dy: 0, phase: .ended)); tr.scrollActive = false }
                    tr.axis = nil
                    tr.axisAccum = .zero
                    tr.motionHistory.removeAll()
                }
            } else {
                tr.stillSince = t
            }
        } else {
            tr.stillSince = nil
        }
        // Bias toward scrolling: only a clearly sideways start counts as a flick, and a
        // sideways start that turns into vertical motion becomes a scroll.
        let acc = tr.axisAccum
        if tr.axis == nil, length(acc) > config.axisLockDistance {
            tr.axis = abs(acc.x) > config.flickAxisRatio * abs(acc.y) ? .horizontal : .vertical
        } else if tr.axis == .horizontal, abs(acc.y) > 2 * config.axisLockDistance,
                  abs(acc.y) * config.flickAxisRatio > abs(acc.x) {
            tr.axis = .vertical
        }

        // A clear, fast sideways flick wins even if this V already started scrolling.
        if let (d, start) = displacement(tr, window: config.flickWindow, t),
           abs(d.x) >= config.flickDistance, abs(d.x) >= config.flickAxisRatio * abs(d.y) {
            let a: Action
            if d.x > 0 {
                a = .navigateBack
            } else if start.x / config.imageAspect >= config.notificationEdge {
                a = .notificationCenter
            } else {
                a = .navigateForward
            }
            if tr.scrollActive { emit(.scroll(dx: 0, dy: 0, phase: .ended)); tr.scrollActive = false }
            tr.axis = .horizontal
            proposeDirectional(a, tr, t)
            return "flick"
        }

        switch tr.axis {
        case .vertical:
            let dy = abs(delta.y) < config.scrollDeadband ? 0 : delta.y
            // Natural scrolling: content follows the hand. Hand up → reveal content below.
            let accel = lerp(config.scrollAccelMin, config.scrollAccelMax,
                             smoothstep(config.scrollAccelSpeedLow, config.scrollAccelSpeedHigh, speed))
            let wheel = -dy * config.scrollGain * accel
            emit(.scroll(dx: 0, dy: wheel, phase: tr.scrollActive ? .changed : .began))
            tr.scrollActive = true
            return "scroll"
        case .horizontal, .none:
            return tr.axis == nil ? "scroll?" : "flick"
        }
    }

    private func swipeMode(_ tr: Track, _ t: Double) {
        guard let (d, _) = displacement(tr, window: config.swipeWindow, t) else { return }
        let ax = abs(d.x), ay = abs(d.y)
        let a: Action
        if ay >= config.swipeDistance, ay >= config.swipeAxisRatio * ax {
            a = d.y > 0 ? .missionControl : .appExpose
        } else if ax >= config.swipeDistance, ax >= config.swipeAxisRatio * ay {
            // Fingers left → the space to the right slides in (like the trackpad).
            a = d.x < 0 ? .spaceRight : .spaceLeft
        } else {
            return
        }
        proposeDirectional(a, tr, t)
    }

    /// Net palm displacement over the last `window` seconds (and the starting point).
    private func displacement(_ tr: Track, window: Double, _ t: Double) -> (Vec2, Vec2)? {
        guard let last = tr.motionHistory.last,
              let first = tr.motionHistory.first(where: { t - $0.t <= window }),
              last.t > first.t else { return nil }
        return (last.p - first.p, first.p)
    }

    // MARK: - Helpers

    private func emit(_ a: Action) {
        out.append(a)
    }

    private func finish(_ t: Double) -> [Action] {
        if let a = out.last(where: { !$0.isContinuous }) {
            status.lastAction = a.description
            status.lastActionTime = t
        }
        return out
    }

    private func fillStatus(_ d: Track, mode: String) {
        status.pose = d.stablePose
        status.mode = mode
        status.pinchFinger = d.pinch?.finger
        status.dragging = d.pinch?.dragging ?? false
        status.pinchRatios = d.features.pinchRatio
        status.reach = d.features.reach
        status.spread = d.features.spread
        status.speed = d.speed
        status.twirl = d.twirlNet
        status.busy = d.isBusy || zoom != nil
    }
}

// MARK: - Internal state

enum Axis { case horizontal, vertical }

@inline(__always) func dot(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.x + a.y * b.y }

struct PendingSwipe {
    var action: Action
    var dir: Vec2
    var peak: Double
    var oppositePeak = 0.0
    var lastAlong: Double
    /// Farthest the palm got along `dir` (the swipe's end point, for the return watch).
    var extreme: Double
}

struct ReturnWatch {
    var dir: Vec2
    var extreme: Double
    var deadline: Double
    var firedPeak = 0.0
    var returning = false
    var lowest = 0.0
    var lowestTime = 0.0
}

struct Pinch {
    var finger: Finger
    var start: Double
    var startPalm: Vec2
    var dragging = false
    var cancelled = false
    /// A long-press already fired; the release does nothing.
    var consumed = false
    var tightSince: Double?

    init(finger: Finger, start: Double, startPalm: Vec2, cancelled: Bool) {
        self.finger = finger
        self.start = start
        self.startPalm = startPalm
        self.cancelled = cancelled
    }
}

struct ZoomState {
    var startDist: Double
    var lastDist: Double
    var startAngle: Double
    var lastAngle: Double
    var lastRawAngle: Double
    var unwrappedAngle: Double
    var magnifying = false
    var rotating = false
    var distFilter: OneEuroFilter
    var angleFilter: OneEuroFilter

    init(dist: Double, angle: Double, time: Double, config: EngineConfig) {
        startDist = dist; lastDist = dist
        startAngle = angle; lastAngle = angle; lastRawAngle = angle; unwrappedAngle = angle
        distFilter = OneEuroFilter(minCutoff: 1.5, beta: 4.0)
        angleFilter = OneEuroFilter(minCutoff: 1.5, beta: 0.05)
        _ = distFilter.filter(dist, time: time)
        _ = angleFilter.filter(angle, time: time)
    }
}

final class Track {
    let id: Int
    var hand: HandObservation
    var features: HandFeatures
    var lastSeen: Double
    var seenThisFrame = true

    var palmFilter: OneEuroFilter2D
    var filteredPalm: Vec2
    var prevFilteredPalm: Vec2?
    var prevTime: Double

    var stablePose: HandPose = .none
    var candidatePose: HandPose = .none
    var candidateSince = 0.0

    var pinch: Pinch?
    var freezeUntil = -Double.infinity
    var cursorHistory: [(t: Double, d: Vec2)] = []
    var motionHistory: [(t: Double, p: Vec2)] = []

    var coneStreak = 0
    var coneSince: Double?
    var awaitingRest = false
    // Volume twirl
    var tipFilter = OneEuroFilter2D(minCutoff: 3.0, beta: 1.0)
    var tipHistory: [(t: Double, p: Vec2)] = []
    var prevAngle: Double?
    var twirlSamples: [(t: Double, d: Double)] = []
    var twirlNet = 0.0
    var twirlEvident = false
    var circleStepAccum = 0.0
    var volumeActive = false
    var volumeSince = 0.0
    var lastPointingTime = -Double.infinity
    var lastFiredDir: Vec2?
    var lastFireTime = -Double.infinity
    var returnWatch: ReturnWatch?
    var pendingSwipe: PendingSwipe?
    var stillStart: Double?
    /// Filtered palm velocity (image heights / s).
    var velocity = Vec2.zero
    var lastTwirlEnd = -Double.infinity
    let createdAt: Double
    func isSettling(_ t: Double, _ c: EngineConfig) -> Bool { t - createdAt < c.trackSettleTime }
    var restSince: Double?
    var speed = 0.0
    var pinchCandidate: (finger: Finger, frames: Int)?
    var releaseFrames = 0
    var seenOpen = false
    var openingSince: Double?
    var lastReleasedFinger: Finger?
    var lastReleaseTime = -Double.infinity
    var lastCone = -Double.infinity
    var lastOpen = -Double.infinity
    var coneLatched = false
    var openLatched = false

    var scrollActive = false
    var axis: Axis?
    var axisAccum = Vec2.zero
    var stillSince: Double?

    var isBusy: Bool { pinch != nil || scrollActive || volumeActive || twirlEvident }

    init(id: Int, hand: HandObservation, features: HandFeatures, time: Double, config: EngineConfig) {
        self.id = id
        createdAt = time
        self.hand = hand
        self.features = features
        lastSeen = time
        prevTime = time
        palmFilter = OneEuroFilter2D(minCutoff: config.filterMinCutoff, beta: config.filterBeta,
                                     dCutoff: config.filterDCutoff)
        filteredPalm = palmFilter.filter(features.palm, time: time)
    }

    func applyFilterConfig(_ c: EngineConfig) {
        palmFilter = OneEuroFilter2D(minCutoff: c.filterMinCutoff, beta: c.filterBeta, dCutoff: c.filterDCutoff)
        prevFilteredPalm = nil
    }

    func update(_ h: HandObservation, _ f: HandFeatures, _ t: Double) {
        let gap = t - lastSeen
        hand = h
        features = f
        seenThisFrame = true
        if gap > 0.2 {
            palmFilter.reset()
            prevFilteredPalm = nil
            motionHistory.removeAll()
        } else {
            prevFilteredPalm = filteredPalm
        }
        prevTime = lastSeen
        lastSeen = t
        filteredPalm = palmFilter.filter(f.palm, time: t)
        if let prev = prevFilteredPalm, t > prevTime {
            velocity = (filteredPalm - prev) / (t - prevTime)
        } else {
            velocity = .zero
        }
        speed = length(velocity)
    }
}
