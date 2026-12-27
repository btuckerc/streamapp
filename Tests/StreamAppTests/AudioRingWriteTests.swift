import Testing
@testable import StreamApp

struct AudioRingWriteTests {
    enum Tracking: CaseIterable { case system, rawMicrophone, processed }

    @Test(arguments: Tracking.allCases)
    func matchesScalarWritesAcrossDiscontinuities(tracking: Tracking) {
        // Keep prior contents across gaps, out-of-order input and reuse of old slots.
        let writes: [(first: Int64, frames: Int, boundary: Int64)] = [
            (-9, 4, 0), (-3, 8, 0), (9, 0, 0), (11, 9, 0), (17, 3, 0),
            (15, 6, 7), (4, 3, 7), (6, 5, 7), (23, 2, 7), (12, 40, 16),
            (34, 17, 34), (16, 17, 34), (103, 2, 102), (119, 0, 103)
        ]
        checkWrites(writes, capacity: 17, tracking: tracking)
    }

    @Test func randomizedTimestampSpansMatchScalarWrites() {
        var seed: UInt64 = 228
        func draw(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % limit
        }
        for _ in 0..<100 {
            let capacity = 1 + draw(2048)
            var writes: [(Int64, Int, Int64)] = []
            for _ in 0..<10 {
                let boundary = Int64(draw(1_000_000)) << 20
                let first = boundary + Int64(draw(3 * capacity) - capacity)
                writes.append((first, draw(2 * capacity + 1), boundary))
            }
            // Fill a whole ring with the largest representable exclusive end.
            let last = Int64.max - Int64(capacity)
            writes.append((last, capacity, last))
            checkWrites(writes, capacity: capacity, tracking: .processed)
        }
    }

    private func checkWrites(_ writes: [(Int64, Int, Int64)], capacity: Int, tracking: Tracking) {
        var samples = [Float](repeating: -1, count: capacity * 2)
        var positions = [Int64](repeating: -1, count: tracking == .processed ? capacity : 0)
        var expected = samples
        var expectedPositions = positions
        for (index, write) in writes.enumerated() {
            let (first, frames, boundary) = write
            let source = (0..<max(1, frames * 2)).map { Float(index * 100 + $0) }
            for frame in 0..<frames {
                let position = first + Int64(frame)
                guard position >= boundary, position < boundary + Int64(capacity) else { continue }
                let slot = Int(position % Int64(capacity))
                expected[slot * 2] = source[frame * 2]
                expected[slot * 2 + 1] = source[frame * 2 + 1]
                if !expectedPositions.isEmpty { expectedPositions[slot] = position }
            }
            source.withUnsafeBufferPointer { input in
                positions.withUnsafeMutableBufferPointer { tags in
                    AudioMixer.writeStereo(input.baseAddress!, frames: frames, first: first, boundary: boundary,
                                           into: &samples, positions: tracking == .system ? nil : tags)
                }
            }
            #expect(samples == expected, "write \(index)")
            #expect(positions == expectedPositions, "write \(index)")
        }
    }
}
