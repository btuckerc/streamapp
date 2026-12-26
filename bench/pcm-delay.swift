// Synthetic CPU microbenchmark. Run from the repository root with Bash.
//
// tmp=$(mktemp -d)
// git show d8e4f5f:Sources/StreamApp/PCMDelayRing.swift > "$tmp/before.swift"
// for version in before after; do
//   sourceFile=Sources/StreamApp/PCMDelayRing.swift
//   if [[ $version == before ]]; then sourceFile="$tmp/before.swift"; fi
//   swiftc -O -whole-module-optimization "$sourceFile" bench/pcm-delay.swift -o "$tmp/$version"
//   "$tmp/$version"
// done
// rm -r "$tmp"
//
// Measures the ring alone with unique storage, excluding setup, mixer, scheduling
// and I/O. CPU time per minute of enabled audio is not elapsed playback time.
// Swift 6.4.1 on Linux x86_64, median of five runs (21 minutes each):
// 17.892 ms before, 0.561 ms after, saving 17.331 CPU ms per audio minute.
// Host load and CPU frequency vary. Recheck on target hardware.
import Foundation

@main
enum PCMDelayBenchmark {
    @inline(never)
    static func minute() -> Double {
        let block = 1920
        let delay = 48_000
        let blocks = 3000
        var ring = PCMDelayRing(delaySamples: delay, blockSamples: block)
        var input = (0..<block).map { Float($0) }
        var output = [Float](repeating: 0, count: block)
        var emitted = 0
        let start = clock()
        for i in 0..<(blocks + delay / block) {
            input[0] = Float(i)
            let count = output.withUnsafeMutableBufferPointer { destination in
                if i >= blocks { return ring.flush(into: destination) }
                return input.withUnsafeBufferPointer { ring.append($0, output: destination) }
            }
            if i < delay / block {
                precondition(count == 0)
            } else {
                precondition(count == block && output[0] == Float(i - delay / block))
            }
            emitted += count
        }
        precondition(emitted == block * blocks && ring.bufferedSamples == 0)
        return Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC)
    }

    static func main() {
        _ = minute()
        let times = (0..<21).map { _ in minute() }.sorted()
        print("Median CPU ms per 60 s of stereo PCM", times[10])
    }
}
