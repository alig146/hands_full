import Foundation
import HandsFullCore

/// `--record PATH`: saves the tracked hand landmarks (no images) of every processed frame as
/// JSON lines, so gestures can be tuned and regression-tested against real movement.
/// Line 1: {"aspect": w/h}. Then per frame: {"t": seconds, "h": [[x0,y0,x1,y1,…], …]}.
final class Recorder {
    private let handle: FileHandle
    private(set) var frames = 0

    init?(path: String, aspect: Double) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: path, contents: nil),
              let h = FileHandle(forWritingAtPath: path) else { return nil }
        handle = h
        write(String(format: "{\"aspect\":%.5f}", aspect))
    }

    func record(t: Double, hands: [HandObservation]) {
        let hs = hands.map { h in
            "[" + h.points.map { String(format: "%.4f,%.4f", $0.x, $0.y) }.joined(separator: ",") + "]"
        }.joined(separator: ",")
        write(String(format: "{\"t\":%.4f,\"h\":[", t) + hs + "]}")
        frames += 1
    }

    private func write(_ line: String) { handle.write((line + "\n").data(using: .utf8)!) }

    deinit { try? handle.close() }
}

/// `--replay PATH [--trace]`: runs the gesture engine over a recording and prints what it
/// would have done. No camera, no input sent.
func runReplay(path: String, trace: Bool, leftHanded: Bool) {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("cannot read \(path)"); return
    }
    var config = EngineConfig()
    config.dominantHand = leftHanded ? .left : .right
    var engine: GestureEngine?
    var counts: [String: Int] = [:]
    var lastMode = ""
    var t0: Double?
    for line in text.split(separator: "\n") {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
        if let aspect = obj["aspect"] as? Double {
            config.imageAspect = aspect
            engine = GestureEngine(config: config)
            continue
        }
        guard let t = obj["t"] as? Double, let hs = obj["h"] as? [[Double]] else { continue }
        if engine == nil { engine = GestureEngine(config: config) }
        let start = t0 ?? t
        t0 = start
        let hands = hs.compactMap { flat -> HandObservation? in
            guard flat.count == 42 else { return nil }
            return HandObservation(points: (0..<21).map { Vec2(flat[2 * $0], flat[2 * $0 + 1]) })
        }
        let actions = engine!.process(hands: hands, time: t)
        let rel = String(format: "%7.2f", t - start)
        for a in actions where !a.isContinuous {
            print("[\(rel)] → \(a)")
            counts[a.description.components(separatedBy: "(").first!, default: 0] += 1
        }
        if trace {
            let s = engine!.status
            let mode = "\(s.pose.rawValue)/\(s.mode)"
            if mode != lastMode {
                print(String(format: "[%@]   %@  twirl %.0f°", rel, mode, s.twirl))
                lastMode = mode
            }
        }
    }
    print("summary: " + counts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
}
