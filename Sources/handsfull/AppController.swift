import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import HandsFullCore
import QuartzCore

struct Options {
    var preview = false
    var dryRun = false
    var verbose = false
    var stats = false
    var listCameras = false
    var camera: String?
    var device: ComputeChoice = .neuralEngine
    var deviceGiven = false
    var activeFPS = 30.0
    var idleFPS = 5.0
    var idleAfter = 2.0
    /// Hand in view but still (no gesture, not moving): the camera's minimum rate.
    var calmFPS = 15.0
    var calmAfter = 1.5
    var leftHanded = false
    var gestureSynthesis = true
    var benchImage: String?
    var recordPath: String?
    var replayPath: String?
    var trace = false
    var probe = false

    static let usage = """
    handsfull — control macOS with hand gestures seen by the camera.

      --preview          show camera preview with skeleton + gesture state
      --dry-run          recognize gestures but don't send any input to macOS
      --verbose          log every discrete gesture
      --stats            log fps / inference time / CPU every 5 s
      --camera NAME      pick camera by (partial) name; --list-cameras to see them
      --left-handed      left hand drives the cursor when both are visible
      --fps N            active frame rate (default 30)
      --idle-fps N       frame rate while no hand is visible (default 5)
      --calm-fps N       frame rate while a hand is visible but still (default 15)
      --no-ane           let Vision choose the compute device instead of the Neural Engine
      --device NAME      run the hand model on ane, gpu, cpu or auto
      --no-gesture-synth use keyboard fallbacks for zoom instead of synthesized pinch events
      --probe            check which synthesized input events macOS delivers (no camera)
      --record FILE      save tracked hand landmarks (no images) to FILE for tuning
      --replay FILE      run the gesture engine over a recording and print the result
      --trace            with --replay: also print every mode change
      --bench IMAGE      (dev) run hand detection on an image file, print landmarks + timing
    Toggle on/off at any time with ⌃⌥H (Control-Option-H) or the menu bar hand icon.
    """

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--preview": o.preview = true
            case "--dry-run": o.dryRun = true
            case "--verbose", "-v": o.verbose = true
            case "--stats": o.stats = true
            case "--list-cameras": o.listCameras = true
            case "--camera": o.camera = it.next()
            case "--left-handed": o.leftHanded = true
            case "--fps": o.activeFPS = Double(it.next() ?? "") ?? o.activeFPS
            case "--idle-fps": o.idleFPS = Double(it.next() ?? "") ?? o.idleFPS
            case "--calm-fps": o.calmFPS = Double(it.next() ?? "") ?? o.calmFPS
            case "--no-ane": o.device = .auto; o.deviceGiven = true
            case "--device":
                guard let d = it.next().flatMap(ComputeChoice.init(rawValue:)) else {
                    print("--device needs one of: \(ComputeChoice.allCases.map(\.rawValue).joined(separator: ", "))"); exit(2)
                }
                o.device = d; o.deviceGiven = true
            case "--no-gesture-synth": o.gestureSynthesis = false
            case "--bench": o.benchImage = it.next()
            case "--probe": o.probe = true
            case "--record": o.recordPath = it.next()
            case "--replay": o.replayPath = it.next()
            case "--trace": o.trace = true
            case "--help", "-h": print(usage); exit(0)
            default: print("unknown option \(a)\n\n\(usage)"); exit(2)
            }
        }
        return o
    }
}

final class AppController: NSObject, NSApplicationDelegate {
    private let opts: Options
    private let camera = Camera()
    private var tracker: HandTracker!
    private let engine: GestureEngine
    private let executor: ActionExecutor
    private var preview: PreviewWindow?
    private var menu: StatusMenu!
    private var hotKey: HotKey?
    private var signalSources: [DispatchSourceSignal] = []
    private var activity: NSObjectProtocol?
    private let sessionQueue = DispatchQueue(label: "handsfull.session")

    // Owned by camera.queue
    private var paused = false
    private var previewVisible = false
    private var lastHandTime = 0.0
    private var frameSize = (w: 0, h: 0)
    private var recorder: Recorder?
    private var lastFrameTime = 0.0
    private var lastMotionTime = 0.0
    private var stats = Stats()

    // Owned by main
    private var active = true

    init(options: Options) {
        opts = options
        var cfg = EngineConfig()
        cfg.dominantHand = options.leftHanded ? .left : .right
        engine = GestureEngine(config: cfg)
        executor = ActionExecutor(dryRun: options.dryRun, verbose: options.verbose,
                                  useGestureSynthesis: options.gestureSynthesis)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Without this, macOS App Nap throttles us whenever the launching terminal isn't
        // visible (e.g. after switching to a full-screen app's Space) and gestures stall.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Real-time hand gesture input")
        menu = StatusMenu()
        menu.onToggle = { [weak self] in self?.toggleActive() }
        menu.onPreview = { [weak self] in self?.showPreview() }
        hotKey = HotKey(keyCode: UInt32(Key.h), modifiers: UInt32(controlKey | optionKey), id: 1) { [weak self] in
            self?.toggleActive()
        }
        installSignalHandlers()
        Keynote.watchFrontmostApp()
        if !opts.dryRun { checkAccessibility() }
        requestCameraThenStart()
    }

    func applicationWillTerminate(_ notification: Notification) { shutdown() }

    // MARK: - Startup

    private func checkAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if AXIsProcessTrustedWithOptions([key: true] as CFDictionary) { return }
        log("""
        Accessibility permission is needed to move the pointer and send clicks/keys.
          System Settings → Privacy & Security → Accessibility → enable the app you launched
          handsfull from (e.g. Terminal), then gestures start working (no restart needed).
        """)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            if AXIsProcessTrusted() { log("Accessibility permission granted."); t.invalidate() }
        }
    }

    private func requestCameraThenStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startPipeline()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { self.startPipeline() } else { self.fail("camera access denied") }
                }
            }
        default:
            fail("camera access denied — enable it in System Settings → Privacy & Security → Camera")
        }
    }

    private func startPipeline() {
        do {
            try camera.configure(cameraName: opts.camera)
        } catch {
            fail("\(error)")
        }
        let dims = camera.dimensions
        let aspect = Double(dims.width) / Double(max(dims.height, 1))
        engine.config.imageAspect = aspect
        tracker = HandTracker(maxHands: 2, device: opts.device, imageAspect: aspect)
        log("camera: \(camera.device?.localizedName ?? "?") \(dims.width)x\(dims.height); vision on \(tracker.computeDeviceDescription)"
            + (opts.dryRun ? "; DRY RUN (no input sent)" : ""))

        camera.onFrame = { [weak self] pb, t in self?.handleFrame(pb, t) }
        sessionQueue.async {
            self.camera.start()
            self.camera.queue.async { self.camera.setRates(process: self.opts.activeFPS, hardware: self.opts.activeFPS) }
        }
        if opts.preview { showPreview() }
        log("running — ⌃⌥H toggles, Ctrl-C quits")
    }

    private func fail(_ msg: String) -> Never {
        log("error: \(msg)")
        exit(1)
    }

    // MARK: - Frame loop (camera.queue)

    private func handleFrame(_ pb: CVPixelBuffer, _ t: Double) {
        guard !paused else { return }
        if lastFrameTime > 0, t - lastFrameTime > 1.5 {
            log(String(format: "warning: no camera frames for %.1f s", t - lastFrameTime))
        }
        lastFrameTime = t
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if w != frameSize.w || h != frameSize.h {
            // Trust the frames over the format description for the coordinate aspect.
            frameSize = (w, h)
            let aspect = Double(w) / Double(max(h, 1))
            tracker.imageAspect = aspect
            engine.config.imageAspect = aspect
            log("frames: \(w)x\(h) \(fourCC(CVPixelBufferGetPixelFormatType(pb)))")
            if let path = opts.recordPath, recorder == nil {
                recorder = Recorder(path: path, aspect: aspect)
                log(recorder == nil ? "error: cannot write \(path)" : "recording hand landmarks to \(path)")
            }
        }
        let t0 = CACurrentMediaTime()
        let hands = tracker.detect(pb)
        let t1 = CACurrentMediaTime()
        recorder?.record(t: t, hands: hands)
        executor.perform(engine.process(hands: hands, time: t))
        stats.record(visionMs: (t1 - t0) * 1000, hands: hands.count)

        // Adaptive frame rate. With a hand in view the camera always runs at full speed (so
        // starting to move again never waits for the camera); while the hand is held still we
        // just process every other frame. Only with no hand in view is the camera slowed down.
        let status = engine.status
        if !hands.isEmpty {
            lastHandTime = t
            if status.busy || status.speed > 0.03 { lastMotionTime = t }
            let process = t - lastMotionTime > opts.calmAfter ? opts.calmFPS : opts.activeFPS
            camera.setRates(process: process, hardware: opts.activeFPS)
        } else if t - lastHandTime > opts.idleAfter {
            camera.setRates(process: opts.idleFPS, hardware: opts.idleFPS)
        }

        if let line = stats.reportIfDue(fps: camera.hardwareFPS) {
            if opts.stats { log(line) }
            DispatchQueue.main.async { self.menu.setInfo(line) }
        }
        if previewVisible {
            let line = stats.lastLine
            DispatchQueue.main.async { self.preview?.update(hands: hands, status: status, stats: line) }
        }
    }

    // MARK: - Controls (main)

    private func toggleActive() {
        active.toggle()
        let nowActive = active
        menu.setActive(nowActive)
        log(nowActive ? "resumed" : "paused (camera off)")
        camera.queue.async {
            self.paused = !nowActive
            self.lastFrameTime = 0  // a pause is not a stall
            if !nowActive { self.executor.perform(self.engine.reset()) }
        }
        sessionQueue.async {
            if nowActive {
                self.camera.start()
                self.camera.queue.async { self.camera.setRates(process: self.opts.activeFPS, hardware: self.opts.activeFPS) }
            } else {
                self.camera.stop()
            }
        }
    }

    private func showPreview() {
        guard tracker != nil else { return }
        if preview == nil {
            let p = PreviewWindow(session: camera.session, aspect: engine.config.imageAspect)
            p.onVisibilityChange = { [weak self] v in self?.camera.queue.async { self?.previewVisible = v } }
            preview = p
        }
        preview?.show()
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.shutdown()
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    /// Never leave a mouse button held down.
    private func shutdown() {
        camera.queue.sync {
            self.paused = true
            self.executor.perform(self.engine.reset())
        }
        camera.stop()
    }
}

/// Rolling performance numbers.
struct Stats {
    private var frames = 0
    private var visionTotal = 0.0
    private var visionMax = 0.0
    private var windowStart = CACurrentMediaTime()
    private var cpuStart = Stats.cpuSeconds()
    private(set) var lastLine = ""

    mutating func record(visionMs: Double, hands: Int) {
        frames += 1
        visionTotal += visionMs
        visionMax = max(visionMax, visionMs)
    }

    mutating func reportIfDue(fps: Double) -> String? {
        let now = CACurrentMediaTime()
        let wall = now - windowStart
        guard wall >= 5 else { return nil }
        let cpu = Stats.cpuSeconds()
        let cpuPct = (cpu - cpuStart) / wall * 100
        lastLine = String(format: "%.1f fps (cam %.0f)  vision %.1f ms avg / %.1f max  CPU %.1f%%",
                          Double(frames) / wall, fps, frames > 0 ? visionTotal / Double(frames) : 0,
                          visionMax, cpuPct)
        frames = 0; visionTotal = 0; visionMax = 0
        windowStart = now; cpuStart = cpu
        return lastLine
    }

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
}

func fourCC(_ v: OSType) -> String {
    String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }, encoding: .ascii) ?? "\(v)"
}
