import Testing
@testable import StreamApp

struct PrivacyMotionDenseTests {
    // Independent scalar reference for the original integer moments and ordered Float residuals.
    private func scalar(_ a: [UInt8], _ w: Int, _ b: [UInt8], _ pitch: Int, _ origin: Int, _ rows: Range<Int>) -> Bool {
        guard !rows.isEmpty else { return false }
        var sa = 0, sb = 0, aa = 0, bb = 0, ab = 0
        for row in rows {
            for column in stride(from: 0, to: w, by: 2) {
                let u = Int(a[row * w + column]), v = Int(b[origin + row * pitch + column])
                sa += u; sb += v; aa += u * u; bb += v * v; ab += u * v
            }
        }
        let count = Double(((w + 1) / 2) * rows.count)
        let va = Double(aa) - Double(sa) * Double(sa) / count, vb = Double(bb) - Double(sb) * Double(sb) / count
        let cov = Double(ab) - Double(sa) * Double(sb) / count
        guard va > count, vb > count, cov > 0, cov / (va * vb).squareRoot() >= Double(Float(0.9)) else { return false }
        let gain = Float(cov / va), offset = Float((Double(sb) - cov / va * Double(sa)) / count)
        let limit = Float(0.35) * Float((vb / count).squareRoot())
        for start in stride(from: 0, to: w, by: 32) {
            let stop = min(w, start + 32)
            var residual: Float = 0
            for row in rows {
                for column in stride(from: start, to: stop, by: 2) {
                    residual += abs(Float(b[origin + row * pitch + column]) - gain * Float(a[row * w + column]) - offset)
                }
            }
            if residual > limit * Float(((stop - start + 1) / 2) * rows.count) { return false }
        }
        return true
    }

    @Test func denseMatchesScalar() {
        var seed: UInt64 = 391
        func random(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % upper
        }
        for w in [2, 3, 15, 16, 17, 31, 32, 33, 63, 79, 123, 512, 1103, 140_001] {
            for trial in 0..<(w > 2000 ? 8 : 80) {
                let h = w > 2000 ? 2 : 2 + random(18)
                let first = random(h), end = trial % 3 == 0 ? h : first + random(h - first + 1)
                let x = random(16), y = random(4), pitch = x + w + random(29)
                let origin = y * pitch + x
                var a = [UInt8](repeating: 0, count: h * w)
                var b = [UInt8](repeating: 91, count: origin + (h - 1) * pitch + w)
                let noise = 36 + random(25)
                for row in 0..<h {
                    for col in 0..<w {
                        var u = random(256)
                        let v: Int
                        switch trial % 8 {
                        case 0: u = random(32) == 0 ? 0 : 255; v = u
                        case 1: v = 255 - u
                        case 2: v = random(256)
                        case 3: v = 255
                        case 4: v = col < 8 ? 255 - u : u
                        case 5: v = u
                        default: v = u + random(2 * noise + 1) - noise
                        }
                        a[row * w + col] = UInt8(u)
                        b[origin + row * pitch + col] = col.isMultiple(of: 2) ? UInt8(clamping: v) : UInt8(random(256))
                    }
                }
                let expected = scalar(a, w, b, pitch, origin, first..<end)
                let actual = PrivacyMotionTracker.verify(a, width: w, b, pitch, x: x, y: y, rows: first, end)
                #expect(actual == expected, "width \(w), trial \(trial), rows \(first)..<\(end), pitch \(pitch)")
            }
        }
    }

    @Test func equidistantMatchesPreserveSearchOrder() throws {
        let fixture = PrivacyMotionBenchmark()
        let source = try fixture.frame([464], sequence: 1)
        let scan = ScanResult(frame: source, rects: [PrivacyScanner.normalized(fixture.rect, source.geometry.size)])
        let target = try fixture.frame([427, 501])
        let placement = PrivacyMotionTracker().place(scan.detections[0], from: scan, in: target,
                                                     previous: nil, next: nil, predict: false)
        #expect(placement.shift == -37)
    }

    @Test func thresholdTies() {
        // Balanced signs, two opposite errors out of 40 give correlation 0.9.
        for count in [38, 40, 42] {
            let a: [UInt8] = (0..<(2 * count)).map { $0 % 4 < 2 ? 0 : 255 }
            var b = a
            b[0] = 255; b[34] = 0
            let accepted = PrivacyMotionTracker.verify(a, width: a.count, b, a.count, x: 0, y: 0, rows: 0, 1)
            #expect(accepted == (count >= 40))
        }
        // Balanced independent noise straddles the per-block residual limit while
        // whole-patch correlation stays above 0.9 in both cases.
        let signal = (0..<32).map { UInt8($0 % 4 < 2 ? 48 : 208) }
        for noise in [29, 30] {
            let candidate = signal.enumerated().map { index, value in
                UInt8(clamping: Int(value) + (index % 8 < 4 ? noise : -noise))
            }
            let accepted = PrivacyMotionTracker.verify(signal, width: 32, candidate, 32, x: 0, y: 0, rows: 0, 1)
            #expect(accepted == (noise == 29))
        }
        let flat = (0..<32).map { UInt8($0 % 4 < 2 ? 127 : 129) }
        // Variance exactly one fails the strict contrast gate.
        #expect(!PrivacyMotionTracker.verify(flat, width: 32, flat, 32, x: 0, y: 0, rows: 0, 1))
    }
}
