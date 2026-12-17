import AppKit
import CoreGraphics
import HandsFullCore

/// Maps engine actions onto real macOS input events / system features.
/// Used only from the camera queue.
final class ActionExecutor {
    var dryRun: Bool
    var verbose: Bool
    var useGestureSynthesis: Bool

    private let source = CGEventSource(stateID: .hidSystemState)
    private var cursor: CGPoint?
    private var leftIsDown = false
    private var clickCount = 0
    private var pressCount = 1
    private var lastClickTime = 0.0
    private var lastClickPos = CGPoint.zero
    private var scrollRemainder = (x: 0.0, y: 0.0)
    private var keyZoomAccum = 0.0
    private let naturalScrolling: Bool
    private let systemQueue = DispatchQueue(label: "handsfull.system", qos: .userInitiated)

    init(dryRun: Bool, verbose: Bool, useGestureSynthesis: Bool) {
        self.dryRun = dryRun
        self.verbose = verbose
        self.useGestureSynthesis = useGestureSynthesis
        // "Natural" scrolling is the macOS default (key absent = true).
        naturalScrolling = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
    }

    func perform(_ actions: [Action]) {
        for a in actions { perform(a) }
    }

    func perform(_ a: Action) {
        if (verbose || dryRun) && !a.isContinuous { log("→ \(a)") }
        if dryRun { return }

        switch a {
        case let .moveCursor(dx, dy): moveCursor(dx, dy)
        case .leftClick: click()
        case .leftDown:
            // Counts toward double/triple click, so double-tap-then-drag selects by word.
            pressCount = nextClickCount()
            mouseButton(.leftMouseDown, .left, clickState: pressCount)
            leftIsDown = true
        case .leftUp:
            mouseButton(.leftMouseUp, .left, clickState: pressCount)
            leftIsDown = false
        case .rightClick:
            mouseButton(.rightMouseDown, .right)
            mouseButton(.rightMouseUp, .right)
        case let .scroll(dx, dy, phase): scroll(dx, dy, phase)
        case .navigateBack: key(Key.leftBracket, .maskCommand)
        case .navigateForward: key(Key.rightBracket, .maskCommand)
        case .lookUp: key(Key.d, [.maskCommand, .maskControl])
        // In Keynote, open-hand swipe up / down = next / previous slide (presenting or editing).
        case .missionControl:
            if Keynote.isFrontmost { Keynote.step(forward: true, log: verbose) } else { system { SystemActions.missionControl() } }
        case .appExpose:
            if Keynote.isFrontmost { Keynote.step(forward: false, log: verbose) } else { system { SystemActions.appExpose() } }
        case .showDesktop: system { SystemActions.showDesktop() }
        case .showApps: system { SystemActions.showApps() }
        case .volumeUp: mediaKey(Self.soundUp)
        case .volumeDown: mediaKey(Self.soundDown)
        case .notificationCenter: system { SystemActions.toggleNotificationCenter() }
        case .spaceLeft: key(Key.left, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .spaceRight: key(Key.right, [.maskControl, .maskSecondaryFn, .maskNumericPad])
        case .smartZoom:
            if useGestureSynthesis { GestureSynth.smartZoom() } else { key(Key.equal, .maskCommand) }
        case let .magnify(m, phase):
            if useGestureSynthesis {
                GestureSynth.magnify(m, phase)
            } else {
                keyZoomAccum += m
                if keyZoomAccum > 0.15 { key(Key.equal, .maskCommand); keyZoomAccum = 0 }
                if keyZoomAccum < -0.15 { key(Key.minus, .maskCommand); keyZoomAccum = 0 }
                if phase == .ended { keyZoomAccum = 0 }
            }
        case let .rotate(r, phase):
            if useGestureSynthesis { GestureSynth.rotate(r, phase) }
        }
    }

    // MARK: - Pointer

    private func currentLocation() -> CGPoint {
        let real = CGEvent(source: nil)?.location ?? .zero
        // Keep sub-point precision unless the user moved the real mouse/trackpad meanwhile.
        if let c = cursor, abs(c.x - real.x) < 1.5, abs(c.y - real.y) < 1.5 { return c }
        return real
    }

    private func moveCursor(_ dx: Double, _ dy: Double) {
        let from = currentLocation()
        let to = clampToDisplays(CGPoint(x: from.x + dx, y: from.y + dy), from: from)
        cursor = to
        let type: CGEventType = leftIsDown ? .leftMouseDragged : .mouseMoved
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: to,
                              mouseButton: .left) else { return }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        e.flags = []
        e.post(tap: .cghidEventTap)
    }

    private func clampToDisplays(_ p: CGPoint, from: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        let rects = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        if rects.contains(where: { $0.contains(p) }) { return p }
        let home = rects.first { $0.contains(from) } ?? rects.first ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return CGPoint(x: min(max(p.x, home.minX), home.maxX - 1), y: min(max(p.y, home.minY), home.maxY - 1))
    }

    private func click() {
        let n = nextClickCount()
        mouseButton(.leftMouseDown, .left, clickState: n)
        mouseButton(.leftMouseUp, .left, clickState: n)
    }

    /// Mid-air taps are slower and less precise than finger taps, so the multi-click window
    /// is a little more generous than the system's (but never shorter).
    private func nextClickCount() -> Int {
        let pos = currentLocation()
        let now = ProcessInfo.processInfo.systemUptime
        let window = max(NSEvent.doubleClickInterval, 0.6)
        let near = hypot(pos.x - lastClickPos.x, pos.y - lastClickPos.y) < 12
        clickCount = (now - lastClickTime < window && near) ? min(clickCount + 1, 3) : 1
        lastClickTime = now
        lastClickPos = pos
        return clickCount
    }

    private func mouseButton(_ type: CGEventType, _ button: CGMouseButton, clickState: Int = 1) {
        let pos = currentLocation()
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pos,
                              mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        // Explicitly no modifiers: otherwise a click can inherit ⌘/⌃ from an earlier shortcut
        // (⌘-click = background tab in Safari, ⌃-click = right-click).
        e.flags = []
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Scroll

    private func scroll(_ dx: Double, _ dy: Double, _ phase: Phase) {
        let sign = naturalScrolling ? 1.0 : -1.0
        let fy = dy * sign + scrollRemainder.y
        let fx = dx * sign + scrollRemainder.x
        let iy = Int32(fy.rounded(.towardZero)), ix = Int32(fx.rounded(.towardZero))
        scrollRemainder = (fx - Double(ix), fy - Double(iy))
        if phase == .ended { scrollRemainder = (0, 0) }
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: iy, wheel2: ix, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let bits: Int64 = phase == .began ? 1 : phase == .changed ? 2 : 4
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: bits)
        e.flags = []
        e.post(tap: .cghidEventTap)
    }

    // MARK: - Keys / system

    /// Press a shortcut like a person would: modifier keys down, the key, modifiers up.
    /// Posting only the key with modifier flags leaves the system believing ⌘/⌃ are still
    /// held, and every later click then becomes ⌘-click / ⌃-click.
    private func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
        let modifierKeys: [(CGEventFlags, CGKeyCode)] = [
            (.maskCommand, 0x37), (.maskControl, 0x3B), (.maskAlternate, 0x3A), (.maskShift, 0x38),
        ]
        let used = modifierKeys.filter { flags.contains($0.0) }
        let extra = flags.subtracting([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        var held: CGEventFlags = []
        func post(_ k: CGKeyCode, _ down: Bool, _ f: CGEventFlags) {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: k, keyDown: down) else { return }
            e.flags = f
            e.post(tap: .cghidEventTap)
        }
        for (flag, k) in used { held.insert(flag); post(k, true, held) }
        post(code, true, held.union(extra))
        post(code, false, held.union(extra))
        for (flag, k) in used.reversed() { held.remove(flag); post(k, false, held) }
    }

    // NX_KEYTYPE_SOUND_UP / NX_KEYTYPE_SOUND_DOWN from IOKit's ev_keymap.h.
    private static let soundUp: Int = 0
    private static let soundDown: Int = 1

    /// Same "system defined" event the keyboard's volume keys send: changes the output volume
    /// in the normal steps and shows the system volume overlay.
    private func mediaKey(_ key: Int) {
        DispatchQueue.main.async {
            for down in [true, false] {
                let state = down ? 0xA : 0xB
                guard let e = NSEvent.otherEvent(
                    with: .systemDefined, location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                    timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 8, data1: (key << 16) | (state << 8), data2: -1)
                else { continue }
                e.cgEvent?.post(tap: .cghidEventTap)
            }
        }
    }

    private func system(_ work: @escaping () -> Void) {
        systemQueue.async(execute: work)
    }
}

enum Key {
    static let d: CGKeyCode = 0x02
    static let equal: CGKeyCode = 0x18
    static let minus: CGKeyCode = 0x1B
    static let rightBracket: CGKeyCode = 0x1E
    static let leftBracket: CGKeyCode = 0x21
    static let left: CGKeyCode = 0x7B
    static let right: CGKeyCode = 0x7C
    static let down: CGKeyCode = 0x7D
    static let up: CGKeyCode = 0x7E
    static let h: CGKeyCode = 0x04
}
