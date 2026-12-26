import CoreVideo
import Foundation
import Testing
@testable import StreamApp

struct PrivacyMotionBenchmark {
    let rect = CGRect(x: 0, y: 464, width: 640, height: 32)

    // Repeated rows at specified origins, clipped to the plane. All other pixels are flat.
    func frame(_ origins: [Int], width: Int = 1920, x: Int = 0, sequence: UInt64 = 2) throws -> ScreenFrame {
        var made: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &made)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(made)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let pitch = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let pixels = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        memset(pixels, 16, pitch * 1080)
        for origin in origins {
            var seed: UInt64 = 29
            for row in 0..<32 {
                for col in 0..<640 {
                    seed = seed &* 6364136223846793005 &+ 1
                    if (0..<1080).contains(origin + row) {
                        pixels[(origin + row) * pitch + x + col] = UInt8(truncatingIfNeeded: seed >> 43)
                    }
                }
            }
        }
        return ScreenFrame(sequence: sequence, captured: 0, buffer: buffer, windows: nil,
            geometry: CaptureGeometry(size: CGSize(width: width, height: 1080), globalRect: .zero, tracksWindows: false), epoch: 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STREAMAPP_MOTION_BENCH"] != nil))
    func measure() throws {
        let source = try frame([464], sequence: 1)
        let tracker = PrivacyMotionTracker()
        func prepare() -> ScanResult {
            ScanResult(frame: source, rects: [PrivacyScanner.normalized(rect, source.geometry.size)])
        }
        let scan = prepare()
        func time(_ label: String, _ iterations: Int, _ run: () -> Bool) {
            var samples = [Double]()
            for _ in 0..<9 {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<iterations { precondition(run()) }
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(iterations) / 1000)
            }
            print("motion us", label, samples.sorted()[4])
        }
        time("prepare", 500) { prepare().detections[0].patch != nil }
        for shift: Int? in [0, 6, 37, 400, nil] {
            let target = try frame(shift.map { [464 + $0] } ?? [])
            let label = shift.map(String.init) ?? "miss"
            func match(_ s: ScanResult) -> Bool {
                tracker.place(s.detections[0], from: s, in: target, previous: nil, next: nil,
                              predict: false).shift == shift.map { CGFloat($0) }
            }
            let loops = abs(shift ?? 400) > 48 ? 60 : 500
            time("reuse " + label, loops) { match(scan) }
            time("prepare+place " + label, loops) { match(prepare()) }
        }
    }
}
