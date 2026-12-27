import Foundation
import AVFoundation
import CoreMedia
import EchoCancellation

/// Level of one mixer channel, read at the UI poll: sample peak for headroom, and ITU-R BS.1770
/// loudness (LUFS) as EBU Tech 3341 meters it — momentary is the last 400 ms, short-term 3 s.
struct AudioLevel: Equatable, Sendable {
    var peak: Float = 0
    var momentary = -Double.infinity
    var shortTerm = -Double.infinity
    static let silent = AudioLevel()
}

/// Fixed-capacity, host-clock aligned audio. Late samples never replay later.
final class AudioMixer: @unchecked Sendable {
    typealias Levels = (microphone: AudioLevel, system: AudioLevel, output: AudioLevel, gainReduction: Float, limiterReduction: Float)
    private static let capacity = 96_000
    private let lock = NSLock()
    private var microphone = [Float](repeating: 0, count: capacity * 2)
    private var system = [Float](repeating: 0, count: capacity * 2)
    private var configuration = StudioConfiguration()
    /// The newest configuration requested while a session runs; every applied one is masked by it.
    private var requested: StudioConfiguration?
    private var cursor: Int64 = 0
    private var epoch = 0.0
    private var synthetic = false
    private var meters: (microphone: Float, system: Float, output: Float, gainReduction: Float, limiterReduction: Float) = (0, 0, 0, 0, 0)
    private var pendingMeters: (microphone: Float, system: Float, output: Float, gainReduction: Float, limiterReduction: Float) = (0, 0, 0, 0, 0)
    private var microphoneCompressor = StereoCompressor()
    private var ducker = Ducker()
    private var outputProtectionGain: Float = 1
    private let meterReleasePerSample = exp(log(0.01) / (0.15 * 48_000))
    private let outputProtectionRelease: Float = Float(1 - exp(-1 / (0.150 * 48_000)))
    private let microphoneLoudness = LoudnessMeter()
    private let systemLoudness = LoudnessMeter()
    private let outputLoudness = LoudnessMeter()
    private let microphoneConverter = PCMConverter()
    private let systemConverter = PCMConverter()
    private let referenceConverter = PCMConverter()
    private var reference: [Float] = []
    private var referencePositions: [Int64] = []
    private var microphonePositions: [Int64] = []
    private var referenceBlock = [Float](repeating: 0, count: 960)
    private var microphoneBlock = [Float](repeating: 0, count: 960)
    private var cleanedBlock = [Float](repeating: 0, count: 960)
    private var cleanedStart: Int64 = -1
    private var nextBlock: Int64 = 0
    private var canceller: OpaquePointer?
    private var nextMicrophonePosition: Int64?
    private var nextReferencePosition: Int64?
    private var echoStatus: String?
    private var revision: UInt64 = 0

    deinit { if let canceller { sa_aec_destroy(canceller) } }

    var echoCancellationStatus: String? {
        lock.lock(); defer { lock.unlock() }
        return configuration.microphoneEchoCancellationEnabled ? echoStatus : nil
    }

    /// A vanished device must not leave queued speech or DSP history audible.
    /// The program cursor keeps advancing; returning host timestamps rejoin it.
    func silenceMicrophone() {
        // Never acquire a converter lock while holding the mixer lock: conversion
        // calls its consumer with that lock held in the opposite order.
        microphoneConverter.reset()
        lock.lock(); defer { lock.unlock() }
        microphone.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        microphoneCompressor.reset()
        meters.microphone = 0; pendingMeters.microphone = 0
        meters.gainReduction = 0; pendingMeters.gainReduction = 0
        microphoneLoudness.reset()
        resetEcho()
    }
    private func resetEcho() {
        revision &+= 1
        let echo = configuration.microphoneEchoCancellationEnabled
        let noise = configuration.microphoneNoiseReductionEnabled
        let processing = echo || noise
        referencePositions.removeAll(keepingCapacity: echo)
        microphonePositions.removeAll(keepingCapacity: processing)
        reference.removeAll(keepingCapacity: echo)
        cleanedStart = -1; nextBlock = max(0, cursor - AudioSync.frames(configuration.microphoneSyncOffsetMs))
        nextMicrophonePosition = nil; nextReferencePosition = nil
        if let canceller { sa_aec_destroy(canceller); self.canceller = nil }
        echoStatus = nil
        guard processing else { return }
        guard configuration.microphoneEnabled else {
            if echo { echoStatus = "Waiting for microphone" }
            return
        }
        if echo {
            reference = [Float](repeating: 0, count: Self.capacity * 2)
            referencePositions = [Int64](repeating: -1, count: Self.capacity)
        }
        microphonePositions = [Int64](repeating: -1, count: Self.capacity)
        canceller = sa_aec_create(echo ? 1 : 0, noise ? 1 : 0)
        if echo { echoStatus = canceller == nil ? "Bypassed: echo processor unavailable" : "Waiting for playback reference" }
    }

    /// The converter supplies interleaved stereo. Clip in absolute frame time so
    /// even an oversized input touches each live slot at most once.
    static func writeStereo(_ pointer: UnsafePointer<Float>, frames: Int, first: Int64, boundary: Int64,
                            into samples: inout [Float], positions: UnsafeMutableBufferPointer<Int64>? = nil) {
        precondition(boundary >= 0)
        let capacity = samples.count / 2
        let start = max(first, boundary)
        let end = min(first + Int64(frames), boundary + Int64(capacity))
        guard start < end else { return }

        let source = pointer + 2 * Int(start - first)
        let slot = Int(start % Int64(capacity))
        let count = Int(end - start)
        let head = min(count, capacity - slot)
        samples.withUnsafeMutableBufferPointer { buffer in
            let destination = buffer.baseAddress!
            (destination + 2 * slot).update(from: source, count: 2 * head)
            if head < count {
                destination.update(from: source + 2 * head, count: 2 * (count - head))
            }
        }
        guard let positions, !positions.isEmpty else { return }
        // The wrapped tail ends at or before slot because count <= capacity.
        precondition(slot + head <= positions.count)
        let base = positions.baseAddress!
        let destination = base + slot
        // The checked end above bounds every timestamp, so the loops can vectorize.
        for i in 0..<head { destination[i] = start &+ Int64(i) }
        if head < count {
            let next = start + Int64(head)
            for i in 0..<(count - head) { base[i] = next &+ Int64(i) }
        }
    }

    /// Separate routing: reference audio never enters the broadcast system bus.
    func appendReference(_ sample: CMSampleBuffer) throws {
        lock.lock()
        let enabled = configuration.microphoneEnabled && configuration.microphoneEchoCancellationEnabled
        let revision = self.revision
        lock.unlock()
        guard enabled else { return }
        try referenceConverter.convert(sample) { pointer, frames in
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            lock.lock(); defer { lock.unlock() }
            guard revision == self.revision else { return }
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            guard timestamp.isFinite, abs(timestamp - hostNow) < 10 else {
                throw OutputError.message("Reference timestamps are outside the host clock")
            }
            var first = Int64(((timestamp - epoch) * 48_000).rounded())
            // Adjacent buffers from independent capture clocks can round one or
            // two frames apart. Larger discontinuities remain actual gaps.
            if let nextReferencePosition, abs(first - nextReferencePosition) <= 2 { first = nextReferencePosition }
            nextReferencePosition = first + Int64(frames)
            let boundary = max(0, cursor - AudioSync.frames(configuration.microphoneSyncOffsetMs))
            referencePositions.withUnsafeMutableBufferPointer { positions in
                Self.writeStereo(pointer, frames: frames, first: first, boundary: boundary,
                                 into: &reference, positions: positions)
            }
        }
    }

    /// Copy at most two spans, silencing slots left over from another turn of the ring.
    static func readEchoBlock(at start: Int64, samples: [Float], positions: [Int64],
                              into block: inout [Float]) -> Bool {
        let capacity = positions.count
        precondition(start >= 0 && start <= Int64.max - 479)
        precondition(capacity >= 480 && samples.count == capacity * 2 && block.count == 960)
        let slot = Int(start % Int64(capacity))
        let head = min(480, capacity - slot)
        return samples.withUnsafeBufferPointer { source in
            positions.withUnsafeBufferPointer { tags in
                block.withUnsafeMutableBufferPointer { output in
                    var complete = true
                    func copySpan(from index: Int, to offset: Int, count: Int) {
                        // One Int64 lane holds the bits of one stereo Float frame. Odd spans
                        // can start 8 bytes off SIMD alignment. Raw unaligned loads and
                        // storeBytes copy trivial bits without rebinding the arrays. Mutable
                        // Array access ensures unique output storage even for a shared input.
                        typealias Pair = SIMD2<Int64>
                        let data = UnsafeRawPointer(source.baseAddress! + 2 * index)
                        let tag = UnsafeRawPointer(tags.baseAddress! + index)
                        let destination = UnsafeMutableRawPointer(output.baseAddress! + 2 * offset)
                        let first = start + Int64(offset)
                        var differences = Pair.zero
                        var i = 0
                        while i + 2 <= count {
                            let byteOffset = i * 8
                            // Both absolute positions are within start...start+479, even after wrap.
                            let position = first &+ Int64(i)
                            let actual = tag.loadUnaligned(fromByteOffset: byteOffset, as: Pair.self)
                            let diff = actual ^ Pair(position, position &+ 1)
                            differences |= diff
                            let pcm = data.loadUnaligned(fromByteOffset: byteOffset, as: Pair.self)
                            let clean = pcm.replacing(with: Pair.zero, where: diff .!= .zero)
                            destination.storeBytes(of: clean, toByteOffset: byteOffset, as: Pair.self)
                            i += 2
                        }
                        if differences != .zero { complete = false }
                        if i < count {
                            let valid = tags[index + i] == first + Int64(i)
                            let bits = data.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
                            destination.storeBytes(of: valid ? bits : 0, toByteOffset: i * 8, as: UInt64.self)
                            if !valid { complete = false }
                        }
                    }
                    copySpan(from: slot, to: 0, count: head)
                    if head < 480 { copySpan(from: 0, to: head, count: 480 - head) }
                    return complete
                }
            }
        }
    }

    /// Cache one complete DSP block, independent of the caller's pull size.
    /// Incomplete blocks bypass in place; no samples are delayed or replayed.
    private func prepareEchoBlock(at start: Int64) {
        cleanedStart = -1; nextBlock = start + 480
        guard let canceller else { return }
        let echo = configuration.microphoneEchoCancellationEnabled
        let hasMicrophone = Self.readEchoBlock(at: start, samples: microphone, positions: microphonePositions,
                                               into: &microphoneBlock)
        let hasReference = !echo || Self.readEchoBlock(at: start, samples: reference, positions: referencePositions,
                                                       into: &referenceBlock)
        // Advance DSP time through gaps; AEC still requires complete reference
        // coverage to publish. NS alone never consumes playback reference.
        let result = referenceBlock.withUnsafeBufferPointer { reference in
            microphoneBlock.withUnsafeBufferPointer { microphone in
                cleanedBlock.withUnsafeMutableBufferPointer { output in
                    sa_aec_process(canceller, echo ? reference.baseAddress! : nil, microphone.baseAddress!, output.baseAddress!)
                }
            }
        }
        guard result == 0 else {
            echoStatus = echo ? "Bypassed: echo processor failed" : nil; return
        }
        guard hasMicrophone else { echoStatus = echo ? "Bypassed: waiting for microphone audio" : nil; return }
        guard hasReference else { echoStatus = "Bypassed: playback reference missing or stale"; return }
        cleanedStart = start; echoStatus = echo ? "Active" : nil
    }

    func reset(configuration: StudioConfiguration, synthetic: Bool, epoch: Double = CMClockGetTime(CMClockGetHostTimeClock()).seconds) {
        lock.lock(); defer { lock.unlock() }
        self.configuration = configuration; self.synthetic = synthetic; requested = nil
        cursor = 0; self.epoch = epoch
        microphone.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        system.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        microphoneCompressor.reset(); ducker.reset()
        outputProtectionGain = 1
        meters = (0, 0, 0, 0, 0); pendingMeters = (0, 0, 0, 0, 0)
        microphoneLoudness.reset(); systemLoudness.reset(); outputLoudness.reset()
        resetEcho()
    }
    /// Silences the microphone now when `newer` does, ahead of the queued update that commits it, and
    /// keeps it silent through older updates committing first (see `StudioConfiguration.hiding(as:)`).
    /// If that update fails, the mask stays until the next request: failing safe, like the video mask.
    func hide(as newer: StudioConfiguration) {
        lock.lock(); requested = newer; let current = configuration; lock.unlock()
        configure(current)
    }
    func configure(_ next: StudioConfiguration) {
        lock.lock(); defer { lock.unlock() }
        let configuration = requested.map { next.hiding(as: $0) } ?? next
        if self.configuration.microphoneEnabled != configuration.microphoneEnabled || self.configuration.microphoneID != configuration.microphoneID ||
            self.configuration.microphoneChannels != configuration.microphoneChannels ||
            self.configuration.microphoneSyncOffsetMs != configuration.microphoneSyncOffsetMs {
            microphone.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        }
        if self.configuration.systemAudioEnabled != configuration.systemAudioEnabled ||
            self.configuration.systemAudioSyncOffsetMs != configuration.systemAudioSyncOffsetMs {
            system.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
        }
        if self.configuration.microphoneCompressionEnabled && !configuration.microphoneCompressionEnabled {
            microphoneCompressor.reset()
            meters.gainReduction = 0; pendingMeters.gainReduction = 0
        }
        if configuration.systemAudioDucking == .off { ducker.reset() }
        if (!self.configuration.microphoneSilenced && configuration.microphoneSilenced) ||
            self.configuration.microphoneEnabled != configuration.microphoneEnabled {
            microphoneCompressor.reset()
            meters.microphone = 0; meters.gainReduction = 0
            pendingMeters.microphone = 0; pendingMeters.gainReduction = 0
            microphoneLoudness.reset()
        }
        if (!self.configuration.systemAudioMuted && configuration.systemAudioMuted) || self.configuration.systemAudioEnabled != configuration.systemAudioEnabled {
            meters.system = 0; pendingMeters.system = 0
            systemLoudness.reset()
        }
        let resetEchoState = self.configuration.microphoneEchoCancellationEnabled != configuration.microphoneEchoCancellationEnabled ||
            self.configuration.microphoneEnabled != configuration.microphoneEnabled ||
            self.configuration.microphoneID != configuration.microphoneID ||
            self.configuration.microphoneChannels != configuration.microphoneChannels ||
            self.configuration.microphoneSyncOffsetMs != configuration.microphoneSyncOffsetMs
        let noiseChanged = self.configuration.microphoneNoiseReductionEnabled != configuration.microphoneNoiseReductionEnabled
        self.configuration = configuration
        if resetEchoState {
            resetEcho()
        } else if noiseChanged {
            if configuration.microphoneEnabled && configuration.microphoneEchoCancellationEnabled, let canceller {
                // Keep the learned echo filter, queued reference and current cached
                // block. NS takes effect on the next complete processing block.
                if sa_aec_set_noise_reduction(canceller, configuration.microphoneNoiseReductionEnabled ? 1 : 0) != 0 {
                    sa_aec_destroy(canceller); self.canceller = nil
                    cleanedStart = -1
                    echoStatus = "Bypassed: echo processor failed"
                }
            } else {
                resetEcho()
            }
        }
    }
    func append(_ sample: CMSampleBuffer, microphone isMicrophone: Bool, hostTimestamp: Double? = nil) throws {
        lock.lock()
        let enabled = isMicrophone ? configuration.microphoneEnabled : configuration.systemAudioEnabled
        let selection = isMicrophone ? configuration.microphoneChannels : .deviceDefault
        let revision = self.revision
        lock.unlock()
        guard enabled else { return }
        let converter = isMicrophone ? microphoneConverter : systemConverter
        try converter.convert(sample, selection: selection) { pointer, frames in
            let timestamp = hostTimestamp ?? CMSampleBufferGetPresentationTimeStamp(sample).seconds
            lock.lock(); defer { lock.unlock() }
            guard isMicrophone ? configuration.microphoneEnabled : configuration.systemAudioEnabled else { return }
            guard revision == self.revision else { return }
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            guard timestamp.isFinite, abs(timestamp - hostNow) < 10 else {
                throw OutputError.message("Audio device returned timestamps outside the host clock")
            }
            var first = Int64(((timestamp - epoch) * 48_000).rounded())
            if isMicrophone && (configuration.microphoneEchoCancellationEnabled || configuration.microphoneNoiseReductionEnabled) {
                if let nextMicrophonePosition, abs(first - nextMicrophonePosition) <= 2 { first = nextMicrophonePosition }
                nextMicrophonePosition = first + Int64(frames)
            }
            let boundary = max(0, cursor - AudioSync.frames(isMicrophone ? configuration.microphoneSyncOffsetMs : configuration.systemAudioSyncOffsetMs))
            if isMicrophone {
                microphonePositions.withUnsafeMutableBufferPointer { positions in
                    Self.writeStereo(pointer, frames: frames, first: first, boundary: boundary,
                                     into: &microphone, positions: positions)
                }
            } else {
                Self.writeStereo(pointer, frames: frames, first: first, boundary: boundary, into: &system)
            }
        }
    }

    /// Writer owns the reusable output buffer and advances one media clock.
    func pull(into destination: UnsafeMutableBufferPointer<Float>) {
        lock.lock(); defer { lock.unlock() }
        let c = configuration
        let frames = destination.count / 2
        let micGain = c.microphoneEnabled && !c.microphoneSilenced ? Float(c.microphoneGain) : 0
        let sysGain = c.systemAudioEnabled && !c.systemAudioMuted ? Float(c.systemAudioGain) : 0
        let ducking = c.systemAudioDucking != .off
        let duckedGain = Float(pow(10, -c.systemAudioDucking.depth / 20))
        var micPeak: Float = 0
        var sysPeak: Float = 0
        var outputPeak: Float = 0
        var minimumGain: Float = 1
        var minimumLimiterGain: Float = 1
        let micOffset = AudioSync.frames(c.microphoneSyncOffsetMs)
        let sysOffset = AudioSync.frames(c.systemAudioSyncOffsetMs)
        let processingEnabled = c.microphoneEnabled && (c.microphoneEchoCancellationEnabled || c.microphoneNoiseReductionEnabled) && !synthetic
        // Keep the biquad delays and partial sums local while the mixer lock is held.
        // Each bus can be reset independently, so their block boundaries may differ.
        var micState = microphoneLoudness.state
        var sysState = systemLoudness.state
        var outputState = outputLoudness.state
        var offset = 0
        while offset < frames {
            // AEC's microphone and private reference always use the same raw time.
            // Presentation offsets move the processed bus, never the echo path.
            let start = cursor + Int64(offset) - micOffset
            if processingEnabled && start >= 0 && start >= nextBlock { prepareEchoBlock(at: start) }
            let end = processingEnabled && start >= 0 ? min(frames, offset + Int(nextBlock - start)) :
                (processingEnabled && start < 0 ? min(frames, offset + Int(-start)) : frames)
            // Borrow only after prepareEchoBlock has read the raw microphone ring.
            // End both exclusive accesses before preparing the next block.
            microphone.withUnsafeMutableBufferPointer { microphone in
                system.withUnsafeMutableBufferPointer { system in
                    for frame in offset..<end {
                        let position = cursor + Int64(frame)
                        let micPosition = position - micOffset
                        let sysPosition = position - sysOffset
                        let micIndex = Int(max(0, micPosition) % Int64(Self.capacity)) * 2
                        let sysIndex = Int(max(0, sysPosition) % Int64(Self.capacity)) * 2
                        let micSignal = synthetic ? Float(sin(Double(micPosition) * 2 * .pi * 440 / 48_000) * 0.12) : 0
                        let sysSignal = synthetic ? Float(sin(Double(sysPosition) * 2 * .pi * 880 / 48_000) * 0.08) : 0
                        let cleanedOffset = Int(micPosition - cleanedStart) * 2
                        let useCleaned = processingEnabled && cleanedStart >= 0 && cleanedOffset >= 0 && cleanedOffset < 960
                        var micLeft = micPosition < 0 ? 0 : (synthetic ? micSignal : (useCleaned ? cleanedBlock[cleanedOffset] : microphone[micIndex])) * micGain
                        var micRight = micPosition < 0 ? 0 : (synthetic ? micSignal : (useCleaned ? cleanedBlock[cleanedOffset + 1] : microphone[micIndex + 1])) * micGain
                        if c.microphoneCompressionEnabled && micGain > 0 {
                            let compressed = microphoneCompressor.process(left: micLeft, right: micRight)
                            micLeft = compressed.left; micRight = compressed.right
                            minimumGain = min(minimumGain, compressed.gain)
                        }
                        var sysLeft = sysPosition < 0 ? 0 : (synthetic ? sysSignal : system[sysIndex]) * sysGain
                        var sysRight = sysPosition < 0 ? 0 : (synthetic ? sysSignal : system[sysIndex + 1]) * sysGain
                        if ducking {
                            let duck = ducker.process(trigger: max(abs(micLeft), abs(micRight)), duckedGain: duckedGain)
                            sysLeft *= duck; sysRight *= duck
                        }
                        micPeak = max(micPeak, abs(micLeft), abs(micRight))
                        sysPeak = max(sysPeak, abs(sysLeft), abs(sysRight))
                        micState.process(left: micLeft, right: micRight, into: microphoneLoudness)
                        sysState.process(left: sysLeft, right: sysRight, into: systemLoudness)
                        let sumLeft = micLeft + sysLeft
                        let sumRight = micRight + sysRight
                        let linkedPeak = max(abs(sumLeft), abs(sumRight))
                        let desiredGain = linkedPeak > 0.89125 ? 0.89125 / linkedPeak : 1
                        if desiredGain < outputProtectionGain {
                            outputProtectionGain = desiredGain
                        } else {
                            outputProtectionGain += (1 - outputProtectionGain) * outputProtectionRelease
                            outputProtectionGain = min(outputProtectionGain, desiredGain)
                        }
                        minimumLimiterGain = min(minimumLimiterGain, outputProtectionGain)
                        let outLeft = sumLeft * outputProtectionGain
                        let outRight = sumRight * outputProtectionGain
                        destination[frame * 2] = outLeft
                        destination[frame * 2 + 1] = outRight
                        outputState.process(left: outLeft, right: outRight, into: outputLoudness)
                        outputPeak = max(outputPeak, abs(outLeft), abs(outRight))
                        if micPosition >= 0 { microphone[micIndex] = 0; microphone[micIndex + 1] = 0 }
                        if sysPosition >= 0 { system[sysIndex] = 0; system[sysIndex + 1] = 0 }
                    }
                }
            }
            offset = end
        }
        microphoneLoudness.state = micState
        systemLoudness.state = sysState
        outputLoudness.state = outputState
        cursor += Int64(frames)
        let reductionPeak = minimumGain < 1 ? -20 * log10(minimumGain) : 0
        let limiterPeak = minimumLimiterGain < 1 ? -20 * log10(minimumLimiterGain) : 0
        let release = Float(pow(meterReleasePerSample, Double(frames)))
        meters.microphone = max(micPeak, meters.microphone * release)
        meters.system = max(sysPeak, meters.system * release)
        meters.output = max(outputPeak, meters.output * release)
        meters.gainReduction = max(reductionPeak, meters.gainReduction * release)
        pendingMeters.microphone = max(pendingMeters.microphone, micPeak)
        pendingMeters.system = max(pendingMeters.system, sysPeak)
        pendingMeters.output = max(pendingMeters.output, outputPeak)
        pendingMeters.gainReduction = max(pendingMeters.gainReduction, reductionPeak)
        meters.limiterReduction = max(limiterPeak, meters.limiterReduction * release)
        pendingMeters.limiterReduction = max(pendingMeters.limiterReduction, limiterPeak)
    }
    var levels: Levels {
        lock.lock(); defer { lock.unlock() }
        func level(_ peak: Float, _ loudness: LoudnessMeter) -> AudioLevel {
            AudioLevel(peak: peak, momentary: loudness.momentary, shortTerm: loudness.shortTerm)
        }
        let result = (microphone: level(max(meters.microphone, pendingMeters.microphone), microphoneLoudness),
                      system: level(max(meters.system, pendingMeters.system), systemLoudness),
                      output: level(max(meters.output, pendingMeters.output), outputLoudness),
                      gainReduction: max(meters.gainReduction, pendingMeters.gainReduction),
                      limiterReduction: max(meters.limiterReduction, pendingMeters.limiterReduction))
        pendingMeters = (0, 0, 0, 0, 0)
        return result
    }
}

/// ITU-R BS.1770 loudness for 48 kHz stereo, metered per EBU Tech 3341 (ungated): K-weighted
/// mean square in 100 ms blocks, averaged over the last 400 ms (momentary) or 3 s (short-term).
/// Two biquads per channel per sample; readers only sum 30 block values.
final class LoudnessMeter {
    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        // Each lane carries one channel through both delays in sample order.
        var z1 = SIMD2<Double>.zero, z2 = SIMD2<Double>.zero
        mutating func process(_ x: SIMD2<Double>) -> SIMD2<Double> {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }
    // BS.1770 K-weighting at 48 kHz: head-effect shelf, then RLB high-pass.
    private static let shelf = Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
                                      a1: -1.69065929318241, a2: 0.73248077421585)
    private static let highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621)
    private static let blockFrames = 4_800
    fileprivate struct State {
        private var stereoShelf = shelf, stereoHighPass = highPass
        private var sum = 0.0
        private var count = 0

        @inline(__always)
        mutating func process(left: Float, right: Float, into meter: LoudnessMeter) {
            let input = SIMD2(Double(left), Double(right))
            let y = stereoHighPass.process(stereoShelf.process(input))
            sum += y.x * y.x + y.y * y.y
            count += 1
            guard count == blockFrames else { return }
            meter.record(sum)
            sum = 0; count = 0
        }
    }

    fileprivate var state = State()
    private var blocks = [Double](repeating: 0, count: 30)
    private var next = 0
    private var filled = 0

    func process(left: Float, right: Float) {
        state.process(left: left, right: right, into: self)
    }

    private func record(_ sum: Double) {
        blocks[next] = sum / Double(Self.blockFrames)
        next = (next + 1) % blocks.count
        filled = min(filled + 1, blocks.count)
    }

    var momentary: Double { loudness(blocks: 4) }
    var shortTerm: Double { loudness(blocks: 30) }

    private func loudness(blocks wanted: Int) -> Double {
        let n = min(wanted, filled)
        guard n > 0 else { return -.infinity }
        var total = 0.0
        for age in 1...n { total += blocks[(next - age + blocks.count) % blocks.count] }
        return total > 0 ? -0.691 + 10 * log10(total / Double(n)) : -.infinity
    }

    func reset() {
        state = State()
        next = 0; filled = 0
    }
}

/// Stereo-linked soft-knee dynamics with no makeup gain.
private final class StereoCompressor {
    private var envelope: Float = 0
    private var gain: Float = 1
    private var targetGain: Float = 1
    private var controlCounter = 0
    private let attack: Float = Float(1 - exp(-1 / (0.010 * 48_000)))
    private let release: Float = Float(1 - exp(-1 / (0.150 * 48_000)))

    func reset() { envelope = 0; gain = 1; targetGain = 1; controlCounter = 0 }

    func process(left: Float, right: Float) -> (left: Float, right: Float, gain: Float) {
        let linked = max(abs(left), abs(right))
        envelope += (linked - envelope) * (linked > envelope ? attack : release)
        if controlCounter == 0 {
            let levelDB = envelope > 0.000001 ? 20 * log10(envelope) : -120
            let over = levelDB + 18
            let reduction: Float
            if over <= -3 { reduction = 0 }
            else if over >= 3 { reduction = over * (1 - 1 / 3) }
            else { let x = over + 3; reduction = (1 - 1 / 3) * x * x / 12 }
            targetGain = reduction > 0 ? pow(10, -reduction / 20) : 1
        }
        controlCounter = (controlCounter + 1) % 48
        gain += (targetGain - gain) * 0.15
        return (left * gain, right * gain, gain)
    }
}

/// Voice-keyed ducker for the app-audio bus. A sample peak above −36 dBFS on the mixed microphone
/// (OBS's documented sidechain threshold) marks speech and holds it for 200 ms so gaps between words
/// do not pump. Gain moves toward the ducked level with a 50 ms time constant and recovers with
/// 600 ms (OBS's documented release), within published 20–100 ms attack / 250–800 ms release ranges.
private struct Ducker {
    private var gain: Float = 1
    private var holdRemaining = 0
    private let threshold: Float = 0.015_849 // −36 dBFS
    private let holdSamples = 9_600
    private let attack: Float = Float(1 - exp(-1 / (0.050 * 48_000)))
    private let release: Float = Float(1 - exp(-1 / (0.600 * 48_000)))

    mutating func reset() { gain = 1; holdRemaining = 0 }

    mutating func process(trigger: Float, duckedGain: Float) -> Float {
        if trigger > threshold { holdRemaining = holdSamples } else if holdRemaining > 0 { holdRemaining -= 1 }
        let target: Float = holdRemaining > 0 ? duckedGain : 1
        gain += (target - gain) * (target < gain ? attack : release)
        return gain
    }
}

/// Each source owns a converter; AVAudioConverter preserves resampling phase.
final class PCMConverter: @unchecked Sendable {
    private let lock = NSLock()
    private var directStereo = false
    private var inputFormat: AVAudioFormat?
    private var layoutConverter: AVAudioConverter?
    private var planarInput: AVAudioPCMBuffer?
    private var inputDescription: CMAudioFormatDescription?
    private var selection: AudioChannelSelection = .deviceDefault
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var output: AVAudioPCMBuffer?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!

    func reset() {
        lock.lock(); defer { lock.unlock() }
        converter?.reset()
        layoutConverter?.reset()
    }

    static func supportsDirectStereo(_ format: AVAudioFormat, selection: AudioChannelSelection) -> Bool {
        // An omitted two-channel layout implies L/R. Leave explicit alternatives
        // (including channel descriptions and bitmaps) to Core Audio.
        let stream = format.streamDescription.pointee
        let flags = kAudioFormatFlagsNativeFloatPacked | (format.isInterleaved ? 0 : kAudioFormatFlagIsNonInterleaved)
        let stride: UInt32 = format.isInterleaved ? 8 : 4
        return selection == .deviceDefault && format.sampleRate == 48_000 && format.channelCount == 2 &&
            (format.channelLayout?.layoutTag ?? kAudioChannelLayoutTag_Stereo) == kAudioChannelLayoutTag_Stereo &&
            format.commonFormat == .pcmFormatFloat32 && stream.mFormatFlags == flags &&
            stream.mBytesPerFrame == stride && stream.mFramesPerPacket == 1 && stream.mBytesPerPacket == stride
    }

    /// The pointer borrows reusable storage only for the duration of consume.
    func convert(_ sample: CMSampleBuffer, selection: AudioChannelSelection = .deviceDefault,
                 consume: (UnsafePointer<Float>, Int) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        guard let description = CMSampleBufferGetFormatDescription(sample) else { throw OutputError.message("Missing audio format") }
        if inputDescription == nil || !CMFormatDescriptionEqual(inputDescription!, otherFormatDescription: description) || self.selection != selection {
            let format = AVAudioFormat(cmAudioFormatDescription: description)
            inputDescription = nil // Retry setup if layout conversion fails.
            let map = selection.channelMap(channelCount: Int(format.channelCount))
            // Core Audio can mis-stride packed input when reducing channels
            // or duplicating one stereo channel. Normalize layout first so
            // the mapping converter still selects native channels before downmix/SRC.
            var mappedFormat = format
            layoutConverter = nil; planarInput = nil
            if map != nil && format.isInterleaved && format.channelCount >= 2 {
                let layout = format.channelLayout ?? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | format.channelCount)!
                mappedFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, interleaved: false, channelLayout: layout)
                layoutConverter = AVAudioConverter(from: format, to: mappedFormat)
                guard layoutConverter != nil else { throw OutputError.message("Unsupported interleaved device layout") }
            }
            converter = AVAudioConverter(from: mappedFormat, to: target); input = nil; output = nil
            inputDescription = description; inputFormat = format
            directStereo = Self.supportsDirectStereo(format, selection: selection)
            self.selection = selection
            if let map { converter?.channelMap = map }
        }
        guard let format = inputFormat else { throw OutputError.message("Missing audio format") }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, frames <= 192_000, format.sampleRate > 0 else { throw OutputError.message("Invalid audio buffer size") }
        guard let converter else { throw OutputError.message("Unsupported audio device format") }
        if input == nil || input!.frameCapacity < frames {
            input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        }
        guard let input else { throw OutputError.message("Cannot allocate audio conversion buffers") }
        input.frameLength = AVAudioFrameCount(frames)
        let copied = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList)
        guard copied == noErr else { throw OutputError.message("Cannot read audio samples (\(copied))") }
        let channels = directStereo ? input.floatChannelData : nil
        if let channels, format.isInterleaved {
            try consume(channels[0], frames)
            return
        }
        let needed = AVAudioFrameCount(ceil(Double(frames) * 48_000 / format.sampleRate) + 64)
        if output == nil || output!.frameCapacity < needed { output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: needed) }
        guard let output else { throw OutputError.message("Cannot allocate audio conversion buffers") }
        if let channels, let destination = output.floatChannelData?[0] {
            let left = channels[0], right = channels[1]
            for i in 0..<frames {
                destination[2 * i] = left[i]
                destination[2 * i + 1] = right[i]
            }
            try consume(destination, frames)
            return
        }
        var conversionInput = input
        if let layoutConverter {
            if planarInput == nil || planarInput!.frameCapacity < frames {
                planarInput = AVAudioPCMBuffer(pcmFormat: layoutConverter.outputFormat, frameCapacity: AVAudioFrameCount(frames))
            }
            guard let planarInput else { throw OutputError.message("Cannot allocate device layout buffer") }
            try layoutConverter.convert(to: planarInput, from: input)
            conversionInput = planarInput
        }
        var provided = false; var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if provided { state.pointee = .noDataNow; return nil }
            provided = true; state.pointee = .haveData; return conversionInput
        }
        guard result != .error else { throw error ?? OutputError.message("Audio conversion failed") as NSError }
        let buffer = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)[0]
        if output.frameLength > 0, let data = buffer.mData {
            try consume(data.assumingMemoryBound(to: Float.self), Int(output.frameLength))
        }
    }
}
