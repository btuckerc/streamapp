/// Preallocated interleaved PCM storage. Startup withholds samples, not leading silence.
struct PCMDelayRing {
    private var storage: [Float]
    private var readIndex = 0
    private var count = 0
    private let delaySamples: Int
    init(delaySamples: Int, blockSamples: Int) {
        self.delaySamples = max(0, delaySamples)
        storage = [Float](repeating: 0, count: max(1, delaySamples + blockSamples))
    }
    var bufferedSamples: Int { count }
    mutating func append(_ input: UnsafeBufferPointer<Float>, output: UnsafeMutableBufferPointer<Float>) -> Int {
        precondition(count + input.count <= storage.count)
        if !input.isEmpty {
            let writeIndex = (readIndex + count) % storage.count
            let first = min(input.count, storage.count - writeIndex)
            storage.withUnsafeMutableBufferPointer { buffer in
                let destination = buffer.baseAddress!
                let source = input.baseAddress!
                (destination + writeIndex).update(from: source, count: first)
                if first < input.count {
                    destination.update(from: source + first, count: input.count - first)
                }
            }
            count += input.count
        }
        return drain(into: output, maximum: max(0, count - delaySamples))
    }
    mutating func flush(into output: UnsafeMutableBufferPointer<Float>) -> Int { drain(into: output, maximum: count) }
    private mutating func drain(into output: UnsafeMutableBufferPointer<Float>, maximum: Int) -> Int {
        let amount = min(output.count, maximum)
        guard amount > 0 else { return 0 }
        let first = min(amount, storage.count - readIndex)
        storage.withUnsafeBufferPointer { buffer in
            let destination = output.baseAddress!
            let source = buffer.baseAddress!
            destination.update(from: source + readIndex, count: first)
            if first < amount {
                (destination + first).update(from: source, count: amount - first)
            }
        }
        readIndex = (readIndex + amount) % storage.count
        count -= amount
        return amount
    }
}
