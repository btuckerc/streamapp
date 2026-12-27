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
}
