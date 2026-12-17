import Foundation

/// Every gesture tunable in one place. Distances are in "image height" units
/// (1.0 = full camera frame height) unless the name says "ratio" (hand-size units).
public struct EngineConfig: Sendable {
    public enum Handedness: Sendable { case right, left }

    public init() {}

    // Hand association / dominance
    public var dominantHand: Handedness = .right
    public var trackLostTimeout = 0.30
    public var trackMaxJump = 0.35
    /// Camera frame width / height; set by the app from the capture format.
    public var imageAspect = 4.0 / 3.0

    // Pose classification
    /// d(wrist,tip)/d(wrist,pip) above this counts as an extended finger.
    public var extensionThreshold = 1.15
    /// A new pose must persist this long before it becomes the active mode.
    public var poseStableTime = 0.08

    // Pinch (thumb tip to fingertip, in hand-size ratios)
    public var pinchEngageRatio = 0.30
    /// Right-click by holding a click pinch still (true), or by a thumb+middle pinch (false).
    /// The camera can't reliably tell index from middle when they touch the thumb, so by
    /// default both count as the click finger and right-click is a long press.
    public var rightClickByLongPress = true
    /// Hold a tight click pinch still this long for a right-click.
    public var longPressTime = 1.2
    /// Thumb + little pinch = smart zoom. Off: it misfired during open-hand swipes.
    public var smartZoomEnabled = false
    /// Ring / little pinches must be clearly closer than index/middle (ratio × this).
    public var secondaryFingerMargin = 0.7
    public var pinchReleaseRatio = 0.40
    /// The pinching finger's tip must be at least this far from the wrist (rejects a
    /// thumb resting on a curled finger).
    public var pinchMinReach = 1.0
    public var thumbMinReach = 0.8
    /// On pinch, undo the cursor motion of the last N seconds (pinching jiggles the hand).
    public var clickRewindWindow = 0.10
    /// Hold a thumb-index pinch this long, or move this far, to start a drag.
    /// A thumb-index pinch becomes a drag only once the hand moves this far (in hand sizes)
    /// while pinched. Holding still never drags, so slow taps stay clicks.
    public var dragMoveRatio = 0.2
    /// Pinches held longer than this without dragging do not fire a tap action.
    public var tapMaxDuration = 1.5
    /// Freeze the cursor briefly after a pinch release.
    /// Long enough that a quick second/third tap lands on the same spot (double/triple click).
    public var releaseFreeze = 0.3
    /// Tips must stay apart this many consecutive frames to count as a release
    /// (a one-frame flicker would otherwise turn one pinch into a double-click).
    public var pinchReleaseConfirmFrames = 2
    /// On drag release, undo pointer motion made while the fingers were already opening
    /// (it shifts the hand and would move the end of a text selection), up to this long.
    public var releaseRewindMax = 0.2
    /// A pinch must be seen this many consecutive frames before it engages (anti-flicker).
    public var pinchConfirmFrames = 2
    /// After a release: block re-pinching the same finger / a different finger this long.
    public var pinchRefractorySame = 0.08
    public var pinchRefractoryOther = 0.30
    /// No new pinch while the hand moves faster than this (motion blur garbles fingertips).
    public var pinchMaxSpeed = 1.2

    // Cursor (relative, like a trackpad)
    public var cursorGain = 2200.0          // screen points per image-height unit
    public var cursorAccelMin = 0.6
    public var cursorAccelMax = 2.2
    public var cursorAccelSpeedLow = 0.05   // image heights / second
    public var cursorAccelSpeedHigh = 0.8
    // Pointer smoothing (One Euro filter). Measured at 30 fps: ~57 ms lag for slow moves,
    // ~38 ms medium, 33 ms to start moving, still-hand jitter < 1 pt.
    public var filterMinCutoff = 2.0
    public var filterBeta = 10.0
    public var filterDCutoff = 2.0

    // Scroll (two-finger "V" pose)
    public var scrollGain = 4500.0          // pixels per image-height unit
    /// Faster hand motion scrolls proportionally further (like trackpad acceleration).
    public var scrollAccelMin = 0.8
    public var scrollAccelMax = 2.0
    public var scrollAccelSpeedLow = 0.08
    public var scrollAccelSpeedHigh = 0.8
    /// While scrolling, a different pose must persist this long to end the scroll
    /// (rides out a finger flickering for a few frames).
    public var scrollPoseExitTime = 0.2
    public var scrollDeadband = 0.0008
    public var axisLockDistance = 0.015
    public var stillSpeed = 0.03
    public var stillResetTime = 0.35

    // Flicks (V pose, horizontal) and swipes (3/4-finger pose)
    public var flickDistance = 0.11
    public var flickWindow = 0.35
    public var flickAxisRatio = 2.0
    /// Flick-left that starts right of this fraction of frame width = Notification Center.
    /// (A right hand rests on the right of the frame, so this must be well past it.)
    public var notificationEdge = 0.90
    public var swipeDistance = 0.13
    public var swipeWindow = 0.35
    public var swipeAxisRatio = 1.5
    public var discreteCooldown = 0.4
    /// After a swipe/flick, the hand must come to rest before another one can fire.
    public var rearmRestSpeed = 0.25
    public var rearmRestTime = 0.12
    /// After a swipe/flick the hand usually travels back. That first stroke the opposite way
    /// (moving back at least `returnDistance`) is ignored, unless the hand first paused for
    /// `deliberatePause` (then an opposite swipe is meant) or `returnWatchTime` passed.
    public var returnDistance = 0.07
    /// "The faster stroke wins": a stroke counts only if the stroke right after it, the other
    /// way, is not this much faster. Winding up before a swipe (and the return after it) is
    /// slower than the swipe itself.
    public var windUpRatio = 1.2
    /// A swipe fires this long after it slows down, once no faster opposite stroke followed.
    public var swipeDecisionDelay = 0.12
    /// After a left/right swipe, up/down swipes are ignored this long (and vice versa): the hand
    /// is usually just being repositioned.
    public var perpendicularBlockTime = 0.8
    /// Leaving the 3/4-finger swipe pose must last this long (rides out finger flicker).
    public var swipePoseExitTime = 0.15
    public var deliberatePause = 0.45
    public var returnWatchTime = 1.5
    /// A newly appeared hand gets this long to settle before pinches and swipes count
    /// (raising a hand into view looks like a swipe up / a pinch).
    public var trackSettleTime = 0.4

    // Thumb + 3 fingers pinch / spread (Show Desktop / Apps)
    public var coneMaxSpread = 0.25
    public var coneMinReach = 1.1
    public var openMinSpread = 0.38
    public var bloomWindow = 0.6
    /// Show Desktop / Apps toggle, so a repeat soon after would undo them.
    public var bloomCooldown = 1.5
    /// The beak must be held this long, with the hand nearly still, to count
    /// (fast swipes blur the fingertips together and look like a beak).
    public var coneMinHold = 0.15
    public var coneMaxSpeed = 0.35

    // Volume: twirl the pointing index finger (clockwise = up). Measured as the fingertip
    // moving *relative to the hand*, so moving the whole hand always stays pointer motion.
    // Turning = change in the fingertip's direction of travel, summed over a sliding window.
    public var volumeCirclesEnabled = true
    /// Sliding window for judging a twirl.
    public var circleWindow = 1.0
    /// Net turning within the window that starts volume mode (about half a circle)...
    public var circleActivateDegrees = 180.0
    /// ...provided it is this consistently one way (net / total turning; 1 = perfect circle).
    /// Tracking jitter and back-and-forth wiggles score near 0.
    public var circleConsistency = 0.7
    /// From this much consistent turning on, the pointer holds still and pinches are ignored
    /// (the fingertip often sweeps past the thumb while twirling).
    public var circleHoldDegrees = 90.0
    /// Each further turn of this many degrees is one volume step (120° = 3 steps per circle).
    public var circleStepDegrees = 120.0
    /// Fingertip must move (relative to the hand) at least this fast, in hand sizes / s, for
    /// its direction to count. Low enough for small, gentle twirls.
    public var circleMinSpeed = 0.35
    /// Volume mode ends once the last this-many seconds turned less than 45°.
    public var circleEndTime = 0.5
    /// A twirling finger can briefly stop looking like "pointing"; keep going through that.
    public var twirlPoseGrace = 0.4
    /// Twirls move the finger, not the hand: ignore fingertip turning while the palm moves
    /// faster than this (image heights / s), e.g. during swipes and quick pointer moves.
    public var twirlMaxPalmSpeed = 0.5
    /// No pinch right after a twirl (the fingertip is often still near the thumb).
    public var twirlPinchRefractory = 0.4
    /// On activation, undo the pointer motion made while starting the twirl.
    public var circleRewindWindow = 1.0

    // Two-hand pinch zoom / rotate
    public var zoomStartLogScale = 0.06
    public var rotateStartDegrees = 10.0
}
