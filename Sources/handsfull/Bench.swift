import AppKit
import CoreImage
import CoreVideo
import HandsFullCore
import QuartzCore

/// Dev tool: run the tracker on a still image to check landmarks and latency.
func runBench(imagePath: String, only: ComputeChoice?) {
    let paths = imagePath.split(separator: ",").map(String.init)
    let w = 640, h = 480
    let ci = CIContext()
    var buffers: [CVPixelBuffer] = []
    for p in paths {
        guard let img = NSImage(contentsOfFile: p),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("cannot read \(p)"); continue }
        // Same as live capture: 640x480 bi-planar video-range YUV, a fresh buffer per frame.
        for shift in 0..<8 {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            guard let buffer = pb else { continue }
            let src = CIImage(cgImage: cg)
            let scale = max(Double(w) / src.extent.width, Double(h) / src.extent.height)
            let moved = src.transformed(by: CGAffineTransform(scaleX: scale, y: scale)
                .translatedBy(x: Double(shift) * 2, y: Double(shift)))
            ci.render(moved, to: buffer)
            buffers.append(buffer)
        }
    }
    guard !buffers.isEmpty else { return }

    // Paced like the live camera (30 fps): per-frame delay is what decides dropped frames.
    let choices: [ComputeChoice] = only.map { [$0] } ?? [.neuralEngine, .gpu, .cpu, .auto]
    for choice in choices {
        let tracker = HandTracker(maxHands: 2, device: choice, imageAspect: 4.0 / 3.0)
        for i in 0..<10 { _ = tracker.detect(buffers[i % buffers.count]) }  // warm-up
        let n = 240
        var lat: [Double] = []
        var found = 0
        let cpu0 = Stats.cpuSeconds(), start = CACurrentMediaTime()
        for i in 0..<n {
            let due = start + Double(i) / 30
            let now = CACurrentMediaTime()
            if due > now { Thread.sleep(forTimeInterval: due - now) }
            let a = CACurrentMediaTime()
            found += tracker.detect(buffers[i % buffers.count]).count
            lat.append((CACurrentMediaTime() - a) * 1000)
        }
        let cpu = Stats.cpuSeconds() - cpu0
        lat.sort()
        func q(_ p: Double) -> Double { lat[min(lat.count - 1, Int(Double(lat.count) * p))] }
        let over = lat.filter { $0 > 33.3 }.count
        print(String(format: "%-6@ at 30 fps: delay median %5.1f ms, p95 %5.1f, max %5.1f, >33ms %3d/%d | CPU %4.1f ms/frame = %4.1f%% | hands %.2f",
                     choice.rawValue, q(0.5), q(0.95), lat.last!, over, n, cpu / Double(n) * 1000,
                     cpu / Double(n) * 30 * 100, Double(found) / Double(n)))
    }

}
