import AppKit

let options = Options.parse(CommandLine.arguments)

if options.listCameras {
    for d in Camera.availableDevices() { print("\(d.localizedName)\t(\(d.deviceType.rawValue))") }
    exit(0)
}

if let path = options.benchImage {
    runBench(imagePath: path, only: options.deviceGiven ? options.device : nil)
    exit(0)
}

if let path = options.replayPath {
    runReplay(path: path, trace: options.trace, leftHanded: options.leftHanded)
    exit(0)
}

if options.probe {
    runProbe()
    exit(0)
}

let app = NSApplication.shared
let controller = AppController(options: options)
app.delegate = controller
app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
app.run()
