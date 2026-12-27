import Foundation
import Testing
@testable import StreamApp

struct LoudnessContinuityTests {
    @Test func independentResetsAcrossPartialBlocksAndWindowWrap() {
        let mixer = AudioMixer()
        var settings = StudioConfiguration()
        settings.microphoneEnabled = true
        settings.microphoneCompressionEnabled = false
        settings.systemAudioEnabled = true
        settings.systemAudioDucking = .off
        mixer.reset(configuration: settings, synthetic: true)

        let mic = LoudnessMeter(), system = LoudnessMeter(), output = LoudnessMeter()
        var cursor = 0
        func pull(_ frames: Int) {
            var samples = [Float](repeating: 0, count: frames * 2)
            samples.withUnsafeMutableBufferPointer { mixer.pull(into: $0) }
            for frame in 0..<frames {
                let time = Double(cursor + frame) * 2 * .pi
                let m = settings.microphoneMuted ? 0 : Float(sin(time * 440 / 48_000) * 0.12)
                let s = settings.systemAudioMuted ? 0 : Float(sin(time * 880 / 48_000) * 0.08)
                if samples[frame * 2].bitPattern != (m + s).bitPattern ||
                    samples[frame * 2 + 1].bitPattern != (m + s).bitPattern {
                    Issue.record("Unexpected stereo PCM at frame \(cursor + frame)")
                    return
                }
                mic.process(left: m, right: m)
                system.process(left: s, right: s)
                output.process(left: samples[frame * 2], right: samples[frame * 2 + 1])
            }
            cursor += frames
            let levels = mixer.levels
            for (level, reference) in [(levels.microphone, mic), (levels.system, system), (levels.output, output)] {
                #expect(level.momentary == reference.momentary)
                #expect(level.shortTerm == reference.shortTerm)
            }
        }

        pull(4_799)
        #expect(mixer.levels.output.momentary == -.infinity)
        pull(1)
        #expect(mixer.levels.output.momentary.isFinite)
        pull(257)
        settings.microphoneMuted = true
        mixer.configure(settings)
        mic.reset()
        pull(480)
        settings.microphoneMuted = false
        settings.systemAudioMuted = true
        mixer.configure(settings)
        system.reset()
        pull(1_024)
        settings.systemAudioMuted = false
        mixer.configure(settings)
        for _ in 0..<16 {
            pull(9_601)
            pull(257)
        }
    }

    @Test func asymmetricStereoMatchesScalarFiltersAfterReset() {
        // Preserve the original scalar recurrence as an independent reference.
        struct Channel {
            var shelf1 = 0.0, shelf2 = 0.0, pass1 = 0.0, pass2 = 0.0

            mutating func filter(_ sample: Float) -> Double {
                let x = Double(sample)
                let shelf = 1.53512485958697 * x + shelf1
                shelf1 = -2.69169618940638 * x + 1.69065929318241 * shelf + shelf2
                shelf2 = 1.19839281085285 * x - 0.73248077421585 * shelf
                let y = shelf + pass1
                pass1 = -2 * shelf + 1.99004745483398 * y + pass2
                pass2 = shelf - 0.99007225036621 * y
                return y
            }
        }

        let meter = LoudnessMeter()
        for _ in 0..<257 { meter.process(left: 1, right: 0) }
        meter.reset()
        var left = Channel(), right = Channel()
        var blocks = [Double]()
        for block in 0..<32 {
            var sum = 0.0
            for frame in 0..<4_800 {
                let l = Float((frame + block) % 37 - 18) / 32
                let r: Float = frame % 173 == 0 ? -0.75 : 0
                meter.process(left: l, right: r)
                let a = left.filter(l), b = right.filter(r)
                sum += a * a + b * b
            }
            blocks.append(sum / 4_800)
            func expected(_ count: Int) -> Double {
                let window = blocks.suffix(count)
                return -0.691 + 10 * log10(window.reversed().reduce(0, +) / Double(window.count))
            }
            #expect(meter.momentary.bitPattern == expected(4).bitPattern)
            #expect(meter.shortTerm.bitPattern == expected(30).bitPattern)
        }
    }
}
