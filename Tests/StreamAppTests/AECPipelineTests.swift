import AVFoundation
import CoreMedia
import Testing
import EchoCancellation
@testable import StreamApp

struct AECPipelineTests {
    @Test func echoBlockMatchesAbsolutePositionsAcrossWrapAndGaps() {
        let capacity = 997
        let samples = (0..<(capacity * 2)).map { Float($0 + 1) }
        var block = [Float](repeating: -1, count: 960)
        for slot in [0, 137, capacity - 480, capacity - 479, capacity - 1] {
            let start = Int64(capacity * 10 + slot)
            for gaps in [[], [0], [479], [1, 137, 478], Array(0..<480)] {
                var positions = [Int64](repeating: -1, count: capacity)
                var expected = [Float](repeating: 0, count: 960)
                for frame in 0..<480 {
                    let position = start + Int64(frame)
                    let index = Int(position % Int64(capacity))
                    if gaps.contains(frame) {
                        positions[index] = position - Int64(capacity)
                    } else {
                        positions[index] = position
                        expected[2 * frame] = samples[2 * index]
                        expected[2 * frame + 1] = samples[2 * index + 1]
                    }
                }
                let complete = AudioMixer.readEchoBlock(at: start, samples: samples, positions: positions, into: &block)
                #expect(complete == gaps.isEmpty)
                #expect(block == expected)
            }
        }
    }

    @Test func echoBlockMatchesScalarBitsForRandomRings() {
        var seed: UInt64 = 0x748c_fab1_2309_87de
        func random() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 16
        }
        for trial in 0..<1000 {
            let capacity = trial.isMultiple(of: 5) ? 480 : 480 + Int(random() % 521)
            let start = trial == 0 ? Int64.max - 479 : Int64(random())
            var samples = (0..<(2 * capacity)).map { _ in Float(bitPattern: UInt32(truncatingIfNeeded: random())) }
            samples[0] = Float(bitPattern: 0x7fa1_2345)
            samples[1] = -0.0
            var positions = [Int64](repeating: -1, count: capacity)
            var expected = [UInt32](repeating: 0, count: 960)
            var complete = true
            for frame in 0..<480 {
                let absolute = start + Int64(frame)
                let slot = Int(absolute % Int64(capacity))
                switch trial % 4 {
                case 0: positions[slot] = absolute
                case 1: positions[slot] = absolute - Int64(capacity)
                default:
                    switch random() % 8 {
                    case 0: positions[slot] = absolute + Int64(capacity)
                    case 1: positions[slot] = absolute ^ (1 << 48)
                    case 2: break
                    default: positions[slot] = absolute
                    }
                }
                if positions[slot] == absolute {
                    expected[2 * frame] = samples[2 * slot].bitPattern
                    expected[2 * frame + 1] = samples[2 * slot + 1].bitPattern
                } else {
                    complete = false
                }
            }
            // Exercise copy-on-write when the input and destination share storage.
            var block = capacity == 480 ? samples : [Float](repeating: .nan, count: 960)
            let result = AudioMixer.readEchoBlock(at: start, samples: samples, positions: positions, into: &block)
            #expect(result == complete, "trial \(trial)")
            #expect(block.map(\.bitPattern) == expected, "trial \(trial)")
        }
    }

    @Test func deviceResetDiscardsReferenceAndResumesAtPartialPull() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        let mixer = AudioMixer()
        mixer.reset(configuration: configuration(), synthetic: false, epoch: time.seconds)
        try mixer.appendReference(sample(time: time, frames: 1440, left: 0, right: 0))
        try mixer.append(sample(time: time, frames: 1440, left: 0.3, right: -0.2), microphone: true)
        var partial = [Float](repeating: 0, count: 274)
        partial.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(mixer.echoCancellationStatus == "Active")
        mixer.silenceMicrophone()
        let resumed = CMTimeAdd(time, CMTime(value: 137, timescale: 48_000))
        try mixer.append(sample(time: resumed, frames: 960, left: 0.2, right: -0.1), microphone: true)
        var block = [Float](repeating: 0, count: 960)
        block.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(block[0] == 0.2 && block[1] == -0.1)
        #expect(mixer.echoCancellationStatus == "Bypassed: playback reference missing or stale")
        let next = CMTimeAdd(resumed, CMTime(value: 480, timescale: 48_000))
        try mixer.appendReference(sample(time: next, frames: 480, left: 0, right: 0))
        block.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(mixer.echoCancellationStatus == "Active")
    }

    @Test func referenceNeverLeaksIntoSystemMixAndMissingReferencePreservesStereo() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        let mic = try sample(time: time, frames: 960, left: 0.2, right: -0.1)
        let reference = try sample(time: time, frames: 480, left: 0.5, right: 0.4)
        var c = configuration()
        let mixer = AudioMixer()
        mixer.reset(configuration: c, synthetic: false, epoch: time.seconds)
        try mixer.appendReference(reference)
        // Reference-only capture cannot be audible, even with system gain enabled.
        var output = [Float](repeating: 1, count: 960)
        output.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(output.allSatisfy { $0 == 0 })
        mixer.reset(configuration: c, synthetic: false, epoch: time.seconds)
        try mixer.append(mic, microphone: true)
        output.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(output[0] == 0.2 && output[1] == -0.1)
        c.microphoneEchoCancellationEnabled = false
        mixer.configure(c)
        output.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(output[0] == 0.2 && output[1] == -0.1)
        #expect(mixer.echoCancellationStatus == nil)
    }

    @Test func processingIsIndependentOfPullBoundariesAndReferenceTailBypasses() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        let mic = try sample(time: time, frames: 1440, left: 0.2, right: -0.1)
        let reference = try sample(time: time, frames: 960, left: 0, right: 0)
        let whole = AudioMixer(), split = AudioMixer()
        for mixer in [whole, split] {
            mixer.reset(configuration: configuration(), synthetic: false, epoch: time.seconds)
            try mixer.append(mic, microphone: true)
            try mixer.appendReference(reference)
        }
        var expected = [Float](repeating: 0, count: 2880)
        expected.withUnsafeMutableBufferPointer { whole.pull(into: $0) }
        var actual: [Float] = []
        for frames in [137, 481, 22, 320, 480] {
            var part = [Float](repeating: 0, count: frames * 2)
            part.withUnsafeMutableBufferPointer { split.pull(into: $0) }
            actual.append(contentsOf: part)
        }
        #expect(actual == expected)
        #expect(actual[1918] == actual[1919]) // Cleaned microphone is mono.
        #expect(actual[1920] == 0.2 && actual[1921] == -0.1) // Expired reference is not replayed.
    }

    @Test func mixedPullAcrossRingWrapMatchesSplitPullsAndClearsBothBuses() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        let prefix = 96_000 - 137 // Wrap inside the first echo block.
        let mic = try sample(time: time, frames: 4800, left: 0.8, right: -0.3)
        let system = try sample(time: time, frames: 4800, left: 0.6, right: 0.1)
        let reference = try sample(time: time, frames: 960, left: 0.1, right: -0.1)
        var settings = configuration()
        settings.microphoneEchoCancellationEnabled = false
        let whole = AudioMixer(), split = AudioMixer()
        for mixer in [whole, split] {
            mixer.reset(configuration: settings, synthetic: false, epoch: time.seconds - Double(prefix) / 48_000)
            var silence = [Float](repeating: 0, count: prefix * 2)
            silence.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
            var active = settings
            active.microphoneEchoCancellationEnabled = true
            active.microphoneCompressionEnabled = true
            active.systemAudioDucking = .medium
            mixer.configure(active)
            try mixer.append(mic, microphone: true)
            try mixer.append(system, microphone: false)
            try mixer.appendReference(reference)
        }

        var expected = [Float](repeating: 0, count: 9600)
        var actual = expected
        expected.withUnsafeMutableBufferPointer { whole.pull(into: $0) }
        actual.withUnsafeMutableBufferPointer { buffer in
            split.pull(into: UnsafeMutableBufferPointer(rebasing: buffer[..<274]))
            #expect(split.echoCancellationStatus == "Active")
            split.pull(into: UnsafeMutableBufferPointer(rebasing: buffer[274...]))
        }
        #expect(actual.map(\.bitPattern) == expected.map(\.bitPattern))
        #expect(whole.echoCancellationStatus == "Bypassed: playback reference missing or stale")
        let a = whole.levels, b = split.levels
        #expect(a == b)
        #expect(a.microphone.peak > 0 && a.system.peak > 0 && a.gainReduction > 0)

        whole.configure(settings)
        var nextLap = [Float](repeating: 1, count: 96_000 * 2)
        nextLap.withUnsafeMutableBufferPointer { whole.pull(into: $0) }
        #expect(nextLap.allSatisfy { $0 == 0 })
    }

    @Test func toggleCannotReuseOldReference() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        let mic = try sample(time: time, frames: 960, left: 0.2, right: -0.1)
        let reference = try sample(time: time, frames: 960, left: 0, right: 0)
        var c = configuration()
        let mixer = AudioMixer()
        mixer.reset(configuration: c, synthetic: false, epoch: time.seconds)
        try mixer.append(mic, microphone: true)
        try mixer.appendReference(reference)
        var block = [Float](repeating: 0, count: 960)
        block.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(block[0] == block[1])
        c.microphoneEchoCancellationEnabled = false; mixer.configure(c)
        c.microphoneEchoCancellationEnabled = true; mixer.configure(c)
        block.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        #expect(block[0] == 0.2 && block[1] == -0.1)
    }

    @Test func noiseReductionWithoutReferenceAndDisablingItRestoresRawStereo() throws {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        var c = configuration()
        c.microphoneEchoCancellationEnabled = false
        c.microphoneNoiseReductionEnabled = true
        let mixer = AudioMixer()
        mixer.reset(configuration: c, synthetic: false, epoch: time.seconds)
        try mixer.append(sample(time: time, frames: 960, left: 0.2, right: -0.1), microphone: true)
        var output = [Float](repeating: 0, count: 960)
        output.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        // No playback reference was supplied: NS must still process the mic,
        // rather than taking the asymmetric raw-stereo fallback used by AEC.
        for frame in 0..<480 {
            #expect(output[frame * 2].isFinite)
            #expect(output[frame * 2] == output[frame * 2 + 1])
        }
        #expect(output.contains { $0 != 0 })
        #expect(mixer.echoCancellationStatus == nil)
        c.microphoneNoiseReductionEnabled = false
        mixer.configure(c)
        output.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
        for frame in 0..<480 {
            #expect(output[frame * 2] == 0.2)
            #expect(output[frame * 2 + 1] == -0.1)
        }
        #expect(mixer.echoCancellationStatus == nil)
    }

    @Test func noiseTogglePreservesLearnedEchoCancellation() throws {
        let control = try #require(sa_aec_create(1, 0))
        defer { sa_aec_destroy(control) }
        let toggled = try #require(sa_aec_create(1, 0))
        defer { sa_aec_destroy(toggled) }
        var reference = [Float](repeating: 0, count: 960)
        var microphone = reference, expected = reference, actual = reference
        var seed: UInt32 = 4829
        for block in 0..<1500 {
            if block == 1000 { #expect(sa_aec_set_noise_reduction(toggled, 1) == 0) }
            if block == 1200 { #expect(sa_aec_set_noise_reduction(toggled, 0) == 0) }
            for frame in 0..<480 {
                seed = 1664525 &* seed &+ 1013904223
                let playback = (Float(seed >> 8) / 16_777_216 - 0.5) * 0.15
                let voice = Float(sin(Double(block * 480 + frame) * 0.047)) * 0.008
                // The speaker echo arrives one block (10 ms) after its reference.
                microphone[2 * frame] = 0.3 * reference[2 * frame] + voice
                microphone[2 * frame + 1] = microphone[2 * frame]
                reference[2 * frame] = playback; reference[2 * frame + 1] = playback
            }
            #expect(sa_aec_process(control, reference, microphone, &expected) == 0)
            #expect(sa_aec_process(toggled, reference, microphone, &actual) == 0)
            // Once optional cleanup is off, cancellation must match uninterrupted
            // AEC—not restart its room-learning/convergence phase. Block 1200
            // still carries the last NS block's band-synthesis filter tail.
            if block < 1000 || block > 1200 { #expect(actual == expected) }
        }
    }

    @Test func playbackBeyondFullScaleIsStillCancelled() throws {
        // System audio can exceed ±1; the reference must not bypass AEC then.
        let canceller = try #require(sa_aec_create(1, 0))
        defer { sa_aec_destroy(canceller) }
        var reference = [Float](repeating: 0, count: 960)
        var microphone = reference, output = reference
        var microphoneEnergy = 0.0, outputEnergy = 0.0
        var seed: UInt32 = 9173
        for block in 0..<1000 {
            for frame in 0..<480 {
                seed = 1664525 &* seed &+ 1013904223
                let playback = (Float(seed >> 8) / 16_777_216 - 0.5) * 2.8
                // Speakers clip the playback; its echo arrives one block later.
                microphone[2 * frame] = 0.3 * min(max(reference[2 * frame], -1), 1)
                microphone[2 * frame + 1] = microphone[2 * frame]
                reference[2 * frame] = playback; reference[2 * frame + 1] = playback
            }
            #expect(sa_aec_process(canceller, reference, microphone, &output) == 0)
            guard block >= 500 else { continue }
            for frame in 0..<480 {
                microphoneEnergy += Double(microphone[2 * frame] * microphone[2 * frame])
                outputEnergy += Double(output[2 * frame] * output[2 * frame])
            }
        }
        #expect(10 * log10(microphoneEnergy / outputEnergy) > 20)
    }

    private func configuration() -> StudioConfiguration {
        var c = StudioConfiguration()
        c.microphoneEnabled = true; c.microphoneMuted = false; c.microphoneGain = 1
        c.microphoneCompressionEnabled = false; c.microphoneEchoCancellationEnabled = true
        c.microphoneNoiseReductionEnabled = false
        c.systemAudioEnabled = true; c.systemAudioMuted = false; c.systemAudioGain = 1
        return c
    }

    private func sample(time: CMTime, frames: Int, left: Float, right: Float) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        pcm.frameLength = AVAudioFrameCount(frames)
        let values = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)[0].mData!.assumingMemoryBound(to: Float.self)
        for frame in 0..<frames { values[frame * 2] = left; values[frame * 2 + 1] = right }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                         formatDescription: format.formatDescription, sampleCount: frames,
                                         sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &result)
        #expect(status == noErr)
        let buffer = try #require(result)
        #expect(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                             flags: 0, bufferList: pcm.audioBufferList) == noErr)
        CMSampleBufferSetDataReady(buffer)
        return buffer
    }
}
