import CoreVideo
import Foundation
import Testing
@testable import StreamApp

struct PrivacySparseScoreTests {
    private struct Sample {
        let row: Int, column: Int, value: Int
    }

    // Regenerate the original signature from dense bytes, independently of cached offsets and sums.
    private func samples(_ patch: PrivacyRowPatch) -> [Sample] {
        var result = [Sample]()
        let w = patch.width, h = patch.height, step = max(2, h / 4)
        for cy in stride(from: 0, to: h, by: step) {
            for cx in stride(from: 0, to: w - 1, by: 16) {
                var strongest = 8, best: Int?
                for y in cy..<min(h, cy + step) {
                    for x in cx..<min(w - 1, cx + 16) {
                        let i = y * w + x
                        let g = abs(Int(patch.bytes[i]) - Int(patch.bytes[i + 1]))
                        if g > strongest { strongest = g; best = i }
                    }
                }
                if let best {
                    for i in best...best + 1 {
                        result.append(Sample(row: i / w, column: i % w, value: Int(patch.bytes[i])))
                    }
                }
            }
        }
        return result
    }

    private func reference(_ samples: [Sample], _ pixels: [UInt8], pitch: Int, x: Int, y: Int, clip: Range<Int>) -> Float {
        var used = 0, sa = 0, aa = 0, sb = 0, bb = 0, ab = 0
        for sample in samples where clip.contains(y + sample.row) {
            let a = sample.value, b = Int(pixels[(y + sample.row) * pitch + x + sample.column])
            used += 1; sa += a; aa += a * a; sb += b; bb += b * b; ab += a * b
        }
        guard used >= 16 else { return -1 }
        let count = Float(used), ma = Float(sa) / count, mb = Float(sb) / count
        let va = Float(aa) / count - ma * ma, vb = Float(bb) / count - mb * mb
        guard va > 4, vb > 4 else { return -1 }
        return (Float(ab) / count - ma * mb) / (va * vb).squareRoot()
    }

    @Test func exactEdgeSignatures() throws {
        let frame = try PrivacyMotionBenchmark().frame([], width: 352)
        let pitch = CVPixelBufferGetBytesPerRowOfPlane(frame.buffer, 0)
        func check(_ width: Int, _ height: Int, pixel: (Int, Int) -> UInt8) throws {
            try #require(CVPixelBufferLockBaseAddress(frame.buffer, []) == kCVReturnSuccess)
            do {
                defer { CVPixelBufferUnlockBaseAddress(frame.buffer, []) }
                let pixels = CVPixelBufferGetBaseAddressOfPlane(frame.buffer, 0)!.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width { pixels[(y + 7) * pitch + x + 3] = pixel(x, y) }
                }
            }
            let rect = CGRect(x: 3, y: 7, width: width, height: height)
            let patch = try #require(PrivacyRowPatch(frame: frame, rect: rect))
            let expected = samples(patch)
            #expect(patch.bounds == rect)
            #expect(patch.sourceStride == pitch)
            #expect(patch.rows.elementsEqual(expected.map(\.row)))
            #expect(patch.offsets.elementsEqual(expected.map { $0.row * pitch + $0.column }))
            #expect(patch.values.elementsEqual(expected.map(\.value)))
            #expect(patch.sum == expected.reduce(0) { $0 + $1.value })
            #expect(patch.sumSquares == expected.reduce(0) { $0 + $1.value * $1.value })
        }

        for width in [2, 16, 17, 18, 32, 33, 117] {
            for step: UInt8 in [0, 8, 9, 255] {
                try check(width, 11) { x, _ in x.isMultiple(of: 2) ? 0 : step }
            }
        }
        // The fourth lane wins ties against the first lane in a later group or row.
        try check(17, 2) { x, y in y == 0 ? (x == 4 ? 255 : 0) : (x == 0 ? 255 : 0) }
        var seed: UInt32 = 9
        for k in 0..<512 {
            try check(2 + (k * 37) % 313, 2 + (k * 11) % 97) { _, _ in
                seed = seed &* 1664525 &+ 1013904223
                let value = UInt8(seed >> 24)
                return k.isMultiple(of: 2) ? value : value % 33
            }
        }
    }

    @Test func exactScores() throws {
        let fixture = PrivacyMotionBenchmark()
        let frame = try fixture.frame([464])
        let pitch = CVPixelBufferGetBytesPerRowOfPlane(frame.buffer, 0)
        for (width, height, origin) in [(640, 32, 464), (179, 19, 464), (2, 2, 464), (200, 20, 0)] {
            let rect = CGRect(x: 0, y: origin, width: width, height: height)
            let patch = try #require(PrivacyRowPatch(frame: frame, rect: rect))
            let signature = samples(patch)
            for stride in [pitch, width, pitch + 37] {
                var pixels = [UInt8](repeating: 16, count: stride * 1080)
                for i in 0..<(stride * 800) { pixels[i] = UInt8(truncatingIfNeeded: (i * 7919) ^ (i >> 7)) }
                for x in [0, stride - width] {
                    for clip in [0..<1080, 451..<489] {
                        for dy in (clip.lowerBound - 464 - height)...(clip.upperBound - 464) {
                            let expected = reference(signature, pixels, pitch: stride, x: x, y: 464 + dy, clip: clip)
                            let actual = pixels.withUnsafeBufferPointer {
                                PrivacyMotionTracker.score(patch, $0.baseAddress!, stride, x: x, y: 464, dy: dy,
                                                           top: clip.lowerBound, bottom: clip.upperBound)
                            }
                            #expect(actual.bitPattern == expected.bitPattern)
                        }
                    }
                }
            }
        }
    }

    @Test func placementAtEdgesAndEqualPeaks() throws {
        let fixture = PrivacyMotionBenchmark()
        let source = try fixture.frame([464], sequence: 1)
        let scan = ScanResult(frame: source, rects: [PrivacyScanner.normalized(fixture.rect, source.geometry.size)])
        for (origins, expected) in [([470], 6), ([424, 504], -40), ([900], 436), ([-10], -474), ([1060], 596)] {
            for width in [1920, 800] {
                let target = try fixture.frame(origins, width: width, x: width - 640)
                var detection = scan.detections[0]
                detection.absolute.origin.x = CGFloat(width - 640)
                let tracker = PrivacyMotionTracker()
                func place() -> PrivacyMotionTracker.Placement {
                    tracker.place(detection, from: scan, in: target, previous: nil, next: nil, predict: false)
                }
                #expect(place().shift == CGFloat(expected))
                detection.absolute.origin.x += 1
                #expect(place().unresolved)
                detection.absolute.origin.x = -1
                #expect(place().unresolved)
            }
        }
    }
}
