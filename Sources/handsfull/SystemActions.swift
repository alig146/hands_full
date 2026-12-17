import AppKit
import ApplicationServices
import CoreGraphics
import HandsFullCore

/// System features that have no public "send this gesture" API.
enum SystemActions {
    // What the "Mission Control" app does internally (verified by disassembly): it calls the
    // private CoreDockSendNotification with one of these names. Works regardless of keyboard
    // shortcut settings and needs no extra permission.
    static func missionControl() { dock("com.apple.expose.awake") }
    static func showDesktop() { dock("com.apple.showdesktop.awake") }
    static func appExpose() { dock("com.apple.expose.front.awake") }

    private typealias CoreDockSend = @convention(c) (CFString, Int32) -> Void
    private static let coreDockSend: CoreDockSend? = {
        _ = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW)
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else {
            log("CoreDockSendNotification unavailable; Mission Control gestures disabled")
            return nil
        }
        return unsafeBitCast(sym, to: CoreDockSend.self)
    }()

    private static func dock(_ name: String) {
        coreDockSend?(name as CFString, 0)
    }

    /// macOS 26 "Apps" (successor to Launchpad); falls back to Launchpad on older systems.
    static func showApps() {
        for path in ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"]
        where FileManager.default.fileExists(atPath: path) {
            DispatchQueue.main.async {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path),
                                                   configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
    }

    /// Notification Center opens from the menu-bar clock; press it via Accessibility.
    @discardableResult
    static func toggleNotificationCenter() -> Bool {
        guard let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first
        else { log("ControlCenter not running"); return false }
        let app = AXUIElementCreateApplication(cc.processIdentifier)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &barRef) == .success,
              let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
            log("Notification Center: menu bar not accessible (Accessibility permission?)")
            return false
        }
        let bar = barRef as! AXUIElement
        var childrenRef: CFTypeRef?
        AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenRef)
        for child in childrenRef as? [AXUIElement] ?? [] {
            var ident: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXIdentifierAttribute as CFString, &ident)
            if let s = ident as? String, s.contains("clock") {
                return AXUIElementPerformAction(child, kAXPressAction as CFString) == .success
            }
        }
        log("Notification Center: clock item not found")
        return false
    }
}

/// Synthesizes trackpad gesture events (pinch / rotate / smart zoom) the way the
/// Multi-Touch driver does. These CGEvent fields are undocumented (the same technique
/// Mac Mouse Fix and similar tools use), so treat this as best effort.
enum GestureSynth {
    private static let fType = CGEventField(rawValue: 55)!             // event type
    private static let fSubtype = CGEventField(rawValue: 110)!         // IOHIDEventType
    private static let fMagnification = CGEventField(rawValue: 113)!
    private static let fRotation = CGEventField(rawValue: 114)!
    private static let fPhase = CGEventField(rawValue: 132)!

    private static let gestureType: Int64 = 29    // NSEventTypeGesture
    private static let hidRotation: Int64 = 5     // kIOHIDEventTypeRotation
    private static let hidZoom: Int64 = 8         // kIOHIDEventTypeZoom
    private static let hidZoomToggle: Int64 = 22  // kIOHIDEventTypeZoomToggle (smart zoom)

    private static func phaseBits(_ p: Phase) -> Int64 {
        switch p { case .began: return 1; case .changed: return 2; case .ended: return 4 }
    }

    private static func post(subtype: Int64, _ configure: (CGEvent) -> Void) {
        guard let e = CGEvent(source: nil) else { return }
        e.setIntegerValueField(fType, value: gestureType)
        e.setIntegerValueField(fSubtype, value: subtype)
        configure(e)
        e.flags = []
        e.post(tap: .cghidEventTap)
    }

    static func magnify(_ m: Double, _ phase: Phase) {
        post(subtype: hidZoom) {
            $0.setIntegerValueField(fPhase, value: phaseBits(phase))
            $0.setDoubleValueField(fMagnification, value: m)
        }
    }

    static func rotate(_ degrees: Double, _ phase: Phase) {
        post(subtype: hidRotation) {
            $0.setIntegerValueField(fPhase, value: phaseBits(phase))
            $0.setDoubleValueField(fRotation, value: degrees)
        }
    }

    static func smartZoom() {
        post(subtype: hidZoomToggle) { _ in }
    }
}

/// Keynote slide control via its AppleScript interface. While a slideshow plays, this is the
/// same as a presentation clicker (builds step too); while editing, it selects the next or
/// previous slide. The first use asks once for permission to control Keynote.
enum Keynote {
    static let bundleID = "com.apple.iWork.Keynote"

    /// Cached on the main thread, so the frame queue never has to wait for the main thread
    /// (which may be busy running a Keynote command) just to ask which app is in front.
    static var isFrontmost: Bool {
        frontLock.lock(); defer { frontLock.unlock() }
        return front
    }
    private static let frontLock = NSLock()
    private static var front = false

    /// Call once on the main thread.
    static func watchFrontmostApp() {
        func set(_ app: NSRunningApplication?) {
            frontLock.lock(); front = app?.bundleIdentifier == bundleID; frontLock.unlock()
        }
        set(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { n in set(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) }
    }

    // NSAppleScript is used on the main thread only.
    private static let next = NSAppleScript(source: source(forward: true))
    private static let previous = NSAppleScript(source: source(forward: false))

    static func step(forward: Bool, log verbose: Bool) {
        DispatchQueue.main.async {
            if verbose { log(forward ? "  Keynote: next slide" : "  Keynote: previous slide") }
            var error: NSDictionary?
            (forward ? next : previous)?.executeAndReturnError(&error)
            if let e = error {
                let msg = e[NSAppleScript.errorMessage] as? String ?? "\(e)"
                log("Keynote: \(msg) (allow control in System Settings → Privacy & Security → Automation)")
            }
        }
    }

    private static func source(forward: Bool) -> String {
        """
        tell application id "\(bundleID)"
            if playing then
                \(forward ? "show next" : "show previous")
            else if (count of documents) > 0 then
                tell front document
                    set target to (slide number of current slide) \(forward ? "+" : "-") 1
                    if target >= 1 and target <= (count of slides) then set current slide to slide target
                end tell
            end if
        end tell
        """
    }
}
