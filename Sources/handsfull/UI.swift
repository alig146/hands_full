import AppKit
import AVFoundation
import Carbon
import HandsFullCore

/// Camera preview with the tracked skeleton and engine state; for tuning gestures.
final class PreviewWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let bones = CAShapeLayer()
    private let joints = CAShapeLayer()
    private let label = NSTextField(labelWithString: "")
    private let aspect: Double
    var onVisibilityChange: ((Bool) -> Void)?

    private static let chains: [[Joint]] = [
        [.wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip],
        [.wrist, .indexMCP, .indexPIP, .indexDIP, .indexTip],
        [.wrist, .middleMCP, .middlePIP, .middleDIP, .middleTip],
        [.wrist, .ringMCP, .ringPIP, .ringDIP, .ringTip],
        [.wrist, .littleMCP, .littlePIP, .littleDIP, .littleTip],
        [.indexMCP, .middleMCP, .ringMCP, .littleMCP],
    ]

    init(session: AVCaptureSession, aspect: Double) {
        self.aspect = aspect
        let h = 420.0
        window = NSWindow(contentRect: NSRect(x: 80, y: 120, width: h * aspect, height: h),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init()

        window.title = "HandsFull — preview"
        window.contentAspectRatio = NSSize(width: aspect, height: 1)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self

        let view = NSView(frame: NSRect(x: 0, y: 0, width: h * aspect, height: h))
        view.wantsLayer = true
        let root = view.layer!
        root.backgroundColor = NSColor.black.cgColor

        previewLayer.videoGravity = .resize
        if let c = previewLayer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        for l in [previewLayer, bones, joints] as [CALayer] {
            l.frame = root.bounds
            l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            root.addSublayer(l)
        }
        bones.strokeColor = NSColor.systemGreen.cgColor
        bones.fillColor = nil
        bones.lineWidth = 2.5
        joints.fillColor = NSColor.systemYellow.cgColor

        label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        label.drawsBackground = true
        label.maximumNumberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
        ])
        window.contentView = view
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        onVisibilityChange?(true)
    }

    func windowWillClose(_ notification: Notification) { onVisibilityChange?(false) }

    func update(hands: [HandObservation], status: EngineStatus, stats: String) {
        let b = bones.bounds
        func map(_ p: Vec2) -> CGPoint { CGPoint(x: p.x / aspect * b.width, y: p.y * b.height) }
        let bonePath = CGMutablePath(), jointPath = CGMutablePath()
        for h in hands {
            for chain in Self.chains {
                bonePath.addLines(between: chain.map { map(h[$0]) })
            }
            for p in h.points {
                let c = map(p)
                jointPath.addEllipse(in: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bones.path = bonePath
        joints.path = jointPath
        CATransaction.commit()

        func f(_ a: [Double], _ i: Int) -> String { a.count > i ? String(format: "%.2f", a[i]) : "-" }
        let pr = status.pinchRatios, re = status.reach
        label.stringValue = """
         hands \(status.handCount)  pose \(status.pose.rawValue)  mode \(status.mode)\(status.dragging ? " [DRAG]" : "")
         pinch  i \(f(pr, 1))  m \(f(pr, 2))  r \(f(pr, 3))  l \(f(pr, 4))   spread \(String(format: "%.2f", status.spread))
         reach  t \(f(re, 0))  i \(f(re, 1))  m \(f(re, 2))  r \(f(re, 3))  l \(f(re, 4))
         twirl  \(String(format: "%+.0f°", status.twirl))  (volume starts at ±180°, clockwise = −)
         last   \(status.lastAction)
         \(stats)
        """
    }
}

/// Menu bar item: shows state, pause/resume, preview, quit.
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggleItem = NSMenuItem(title: "Pause", action: #selector(toggle), keyEquivalent: "")
    private let infoItem = NSMenuItem(title: "starting…", action: nil, keyEquivalent: "")
    var onToggle: (() -> Void)?
    var onPreview: (() -> Void)?

    override init() {
        super.init()
        let menu = NSMenu()
        infoItem.isEnabled = false
        menu.addItem(infoItem)
        menu.addItem(.separator())
        toggleItem.target = self
        menu.addItem(toggleItem)
        let previewItem = NSMenuItem(title: "Show Preview", action: #selector(preview), keyEquivalent: "p")
        previewItem.target = self
        menu.addItem(previewItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit HandsFull", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        setActive(true)
    }

    func setActive(_ active: Bool) {
        let name = active ? "hand.raised.fill" : "hand.raised.slash"
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "HandsFull")
        toggleItem.title = active ? "Pause  (⌃⌥H)" : "Resume  (⌃⌥H)"
    }

    func setInfo(_ s: String) { infoItem.title = s }

    @objc private func toggle() { onToggle?() }
    @objc private func preview() { onPreview?() }
}

/// System-wide hotkey via Carbon (needs no extra permission).
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false

    init(keyCode: UInt32, modifiers: UInt32, id: UInt32, handler: @escaping () -> Void) {
        Self.handlers[id] = handler
        if !Self.installed {
            Self.installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                HotKey.handlers[hk.id]?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        let hkID = EventHotKeyID(signature: OSType(0x4846_4C4C), id: id)  // 'HFLL'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
    }

    deinit { if let ref { UnregisterEventHotKey(ref) } }
}
