import AppKit
import ApplicationServices
import HandsFullCore

/// `handsfull --probe`: checks which synthesized input events macOS actually delivers,
/// without needing the camera. Opens a window, aims events at it, reports what arrived.
final class ProbeView: NSView {
    var received: [String: Int] = [:]
    override var acceptsFirstResponder: Bool { true }
    private func note(_ k: String) { received[k, default: 0] += 1 }
    override func scrollWheel(with e: NSEvent) { note(e.hasPreciseScrollingDeltas ? "scroll(continuous)" : "scroll") }
    override func magnify(with e: NSEvent) { note("magnify") }
    override func rotate(with e: NSEvent) { note("rotate") }
    override func smartMagnify(with e: NSEvent) { note("smartZoom") }
    var clickModifiers: NSEvent.ModifierFlags = []
    override func mouseDown(with e: NSEvent) {
        note("leftClick")
        clickModifiers.formUnion(e.modifierFlags.intersection([.command, .control, .option, .shift]))
    }
    override func rightMouseDown(with e: NSEvent) { note("rightClick") }
    override func draw(_ r: NSRect) {
        NSColor.windowBackgroundColor.setFill(); r.fill()
        ("HandsFull probe — keep the pointer still for a second…" as NSString)
            .draw(at: NSPoint(x: 20, y: bounds.midY), withAttributes: [.font: NSFont.systemFont(ofSize: 15)])
    }
}

final class ProbeController: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let view = ProbeView(frame: NSRect(x: 0, y: 0, width: 520, height: 260))

    func applicationDidFinishLaunching(_ n: Notification) {
        guard AXIsProcessTrusted() else {
            print("""
            ✗ Accessibility permission missing: macOS will silently drop synthesized input.
              System Settings → Privacy & Security → Accessibility → enable your terminal app, then rerun.
            """)
            exit(1)
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "HandsFull probe"
        window.contentView = view
        window.center()
        window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.fire() }
    }

    private func fire() {
        // Window center in global (top-left origin) coordinates.
        let f = window.frame
        let mainH = NSScreen.screens.first?.frame.height ?? f.maxY
        let center = CGPoint(x: f.midX, y: mainH - f.midY)
        let exec = ActionExecutor(dryRun: false, verbose: false, useGestureSynthesis: true)
        CGWarpMouseCursorPosition(center)
        exec.perform(.moveCursor(dx: 1, dy: 0))
        let steps: [Action] = [
            .navigateBack,  // a ⌘[ shortcut first: the click after it must not inherit ⌘
            .leftClick, .rightClick,
            .scroll(dx: 0, dy: -20, phase: .began), .scroll(dx: 0, dy: -20, phase: .changed),
            .scroll(dx: 0, dy: 0, phase: .ended),
            .magnify(0, .began), .magnify(0.05, .changed), .magnify(0.05, .changed), .magnify(0, .ended),
            .rotate(0, .began), .rotate(5, .changed), .rotate(5, .changed), .rotate(0, .ended),
            .smartZoom,
        ]
        for (i, a) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(i)) {
                // A right-click opens no menu here, but dismiss focus quirks by re-keying.
                self.window.makeKeyAndOrderFront(nil)
                exec.perform(a)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(steps.count) + 0.6) { self.report() }
    }

    private func report() {
        let r = view.received
        func line(_ name: String, _ key: String, _ use: String) {
            print("\(r[key] ?? 0 > 0 ? "✓" : "✗") \(name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(use)")
        }
        print("Synthesized input delivered to a test window:")
        line("left click", "leftClick", "tap to click / drag")
        let stray = view.clickModifiers
        print("\(stray.isEmpty ? "✓" : "✗") clean click after ⌘[   \(stray.isEmpty ? "no leftover modifiers" : "click carried \(stray) (⌘-click / ⌃-click bug)")")
        line("right click", "rightClick", "secondary click")
        line("continuous scroll", "scroll(continuous)", "two-finger scroll")
        line("pinch (magnify)", "magnify", "two-hand zoom  (else run with --no-gesture-synth)")
        line("rotate", "rotate", "two-hand rotate")
        line("smart zoom", "smartZoom", "thumb+little pinch")
        print("raw: \(r)")
        exit(0)
    }
}

func runProbe() {
    let app = NSApplication.shared
    let c = ProbeController()
    app.delegate = c
    app.setActivationPolicy(.regular)
    withExtendedLifetime(c) { app.run() }
}
