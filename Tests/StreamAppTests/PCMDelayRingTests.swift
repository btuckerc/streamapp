import Testing
@testable import StreamApp

struct PCMDelayRingTests {
    // Linear FIFO oracle, independent of the ring's indexing and wrap boundaries.
    private struct Session {
        let delay: Int
        var ring: PCMDelayRing
        var samples: [UInt32] = []
        var emitted = 0
        var pending: Int { samples.count - emitted }

        init(delay: Int, block: Int) {
            self.delay = delay
            ring = PCMDelayRing(delaySamples: delay, blockSamples: block)
        }

        // A nil input means flush. An empty append can still release overdue samples.
        mutating func step(_ input: [UInt32]?, limit: Int) throws {
            let sentinel: UInt32 = 0xdeadbeef
            var output = [Float](repeating: Float(bitPattern: sentinel), count: limit + 1)
            let actual = output.withUnsafeMutableBufferPointer { buffer in
                let target = UnsafeMutableBufferPointer<Float>(
                    start: limit == 0 ? nil : buffer.baseAddress, count: limit)
                guard let input else { return ring.flush(into: target) }
                samples.append(contentsOf: input)
                return input.map(Float.init(bitPattern:)).withUnsafeBufferPointer { source in
                    ring.append(input.isEmpty ? UnsafeBufferPointer(start: nil, count: 0) : source,
                                output: target)
                }
            }
            let expected = min(limit, max(0, pending - (input == nil ? 0 : delay)))
            try #require(actual == expected)
            let matches = output.prefix(actual).map(\.bitPattern).elementsEqual(samples[emitted...].prefix(expected))
            try #require(matches)
            try #require(output.dropFirst(actual).allSatisfy { $0.bitPattern == sentinel })
            emitted += expected
            try #require(ring.bufferedSamples == pending)
        }

        mutating func finish() throws {
            try step(nil, limit: 0)
            for limit in [1, 17, 1919, 1920, 37] { try step(nil, limit: limit) }
            while pending > 0 { try step(nil, limit: 1920) }
            try step(nil, limit: 1920)
        }
    }

    @Test func productionCadenceAndShortSessions() throws {
        for blocks in [0, 1, 25, 160] {
            var session = Session(delay: 48_000, block: 1920)
            for i in 0..<blocks {
                try session.step((0..<1920).map { Float(i * 1920 + $0).bitPattern }, limit: 1920)
                #expect(session.emitted == max(0, i + 1 - 25) * 1920)
            }
            try session.step([0, 0x80000000, 0x7f800000, 0xff800000, 0x7fc01234, 0x7f800001], limit: 1920)
            try session.finish()
        }
    }

    @Test(arguments: [0, 1, 959, 1920, 1921, 48_000, 96_000])
    func randomTransfers(delay: Int) throws {
        var state: UInt64 = 12345
        func next() -> UInt32 {
            state = state &* 6364136223846793005 &+ 1
            return UInt32(state >> 32)
        }
        var session = Session(delay: delay, block: 1920)
        for i in 0..<600 {
            let available = min(1920, delay + 1920 - session.pending)
            let size = i.isMultiple(of: 19) ? 0 : Int(next()) % (available + 1)
            let limit = i.isMultiple(of: 11) ? 0 : Int(next()) % 1921
            try session.step((0..<size).map { _ in next() }, limit: limit)
        }
        try session.finish()
    }
}
