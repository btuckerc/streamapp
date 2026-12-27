import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import StreamApp

struct PrivacyTransientTests {
    private func frame(_ sequence: UInt64, mark: CGRect? = nil, plane: Int = 0) throws -> ScreenFrame {
        var created: CVPixelBuffer?
        let size = CGSize(width: 192, height: 96)
        let status = CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &created)
        #expect(status == kCVReturnSuccess)
        let value = try #require(created)
        CVPixelBufferLockBaseAddress(value, [])
        defer { CVPixelBufferUnlockBaseAddress(value, []) }
        for i in 0..<2 {
            let p = CVPixelBufferGetBaseAddressOfPlane(value, i)!
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(value, i)
            memset(p, 128, pitch * CVPixelBufferGetHeightOfPlane(value, i))
            if i == plane, let mark {
                for y in Int(mark.minY)..<Int(mark.maxY) {
                    memset(p + pitch * (i == 0 ? y : y / 2) + Int(mark.minX), 240, Int(mark.width))
                }
            }
        }
        return ScreenFrame(sequence: sequence, captured: Double(sequence) / 30, buffer: value, windows: nil,
            geometry: CaptureGeometry(size: size, globalRect: .zero, tracksWindows: false), epoch: 0)
    }

    @Test func guardsOnlyRevertedChangesAndOnlyWhileVisible() throws {
        let line = CGRect(x: 40, y: 36, width: 110, height: 12)
        for plane in 0...1 {
            let before = try frame(1), flash = try frame(2, mark: line, plane: plane), after = try frame(3)
            let timeline = PrivacyTimeline()
            for f in [before, flash, after] { timeline.record(f) }
            for f in [before, after] { timeline.complete(ScanResult(frame: f, rects: [])) }
            #expect(timeline.select(at: before.captured).plan.guards.isEmpty)
            let plan = timeline.select(at: flash.captured).plan
            #expect(plan.degraded)
            #expect(plan.guards.contains { $0.contains(line) })
            #expect(!plan.guards.contains { $0.contains(CGPoint(x: 70, y: 65)) })
            #expect(timeline.select(at: after.captured).plan.guards.isEmpty)
            let stayed = try frame(3, mark: line, plane: plane)
            let scans = [before, stayed].map { ScanResult(frame: $0, rects: []) }
            #expect(PrivacyTimeline.plan(for: flash, scans: scans).guards.isEmpty)
        }
    }

    @Test func scrollingElsewhereDoesNotHideTheTransientOrBlockTheScroll() {
        func run(_ x: Int, _ y: Int, _ w: Int) -> CGRect { CGRect(x: x, y: y, width: w, height: 16) }
        let changes = [run(0, 0, 32), run(0, 16, 144), run(160, 16, 96), run(0, 32, 192)]
        let persistent = [run(0, 0, 240), run(48, 16, 32), run(128, 16, 80), run(0, 32, 256)]
        #expect(PrivacyTimeline.transientRuns(changes, excluding: persistent) ==
            [run(0, 16, 48), run(80, 16, 48), run(208, 16, 48)])
    }
}

extension PrivacyTransientTests {
    @Test func editingKeepsAdjacentUnchangedRowsVisible() throws {
        func typed(_ i: UInt64, width: Int, wrap: Bool = false) throws -> ScreenFrame {
            let f = try frame(i)
            CVPixelBufferLockBaseAddress(f.buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(f.buffer, []) }
            let p = CVPixelBufferGetBaseAddressOfPlane(f.buffer, 0)!.assumingMemoryBound(to: UInt8.self)
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(f.buffer, 0)
            for y in 36..<48 {
                for x in 20..<(20 + width) { p[y * pitch + x] = UInt8((x * 53 + y * 31) % 251) }
            }
            if wrap { p[62 * pitch + 30] = 240 }
            return f
        }
        func scan(_ i: UInt64, width: Int) throws -> ScanResult {
            let f = try typed(i, width: width)
            let r = CGRect(x: 18, y: 34, width: width + 4, height: 16)
            return ScanResult(frame: f, rects: [PrivacyScanner.normalized(r, f.geometry.size)])
        }
        let scans = [try scan(1, width: 84), try scan(7, width: 148)]
        let plan = PrivacyTimeline.plan(for: try typed(3, width: 120), scans: scans)
        let margin = CGPoint(x: 30, y: 62)
        #expect(plan.uncertainRows.contains { $0.contains(CGPoint(x: 138, y: 45)) })
        #expect(!plan.uncertainRows.contains { $0.contains(margin) })
        let wrapped = PrivacyTimeline.plan(for: try typed(3, width: 120, wrap: true), scans: scans)
        #expect(wrapped.uncertainRows.contains { $0.contains(margin) })
    }
}

extension PrivacyTransientTests {
    @Test func scrollingAReadRowDoesNotCoverItButNewInkIsGuarded() throws {
        let atTop = CGRect(x: 32, y: 16, width: 112, height: 16)
        let atBottom = atTop.offsetBy(dx: 0, dy: 32)
        let before = try frame(1, mark: atTop), shifted = try frame(2, mark: atBottom)
        let after = try frame(3, mark: atTop)
        let scans = [before, after].map { ScanResult(frame: $0, rects: []) }
        let plan = PrivacyTimeline.plan(for: shifted, scans: scans)
        #expect(!plan.guards.contains { $0.intersects(atBottom) })
        let novel = try frame(2, mark: atBottom, plane: 1)
        #expect(PrivacyTimeline.plan(for: novel, scans: scans).guards.contains { $0.contains(atBottom) })
    }
}

extension PrivacyTransientTests {
    @Test func textGuardTrimsUnchangedTileEdgesInBothPlanes() throws {
        let before = try frame(1), after = try frame(3)
        let line = CGRect(x: 44, y: 42, width: 88, height: 10)
        let guardRect = CGRect(x: 40, y: 36, width: 96, height: 20)
        for plane in 0...1 {
            let flash = try frame(2, mark: line, plane: plane)
            for evidence in [[before], [after], [before, after]] {
                let scans = evidence.map { ScanResult(frame: $0, rects: []) }
                let plan = PrivacyTimeline.plan(for: flash, scans: scans)
                #expect(plan.guards == [guardRect])
            }
        }
    }

    @Test func lateSuccessorExemptsOnlyRowsReadOutsidePositiveDetections() throws {
        let source = CGRect(x: 32, y: 16, width: 112, height: 16)
        let target = source.offsetBy(dx: 0, dy: 32)
        let before = try frame(1, mark: source)
        let moved = try frame(2, mark: target)
        let read = ScanResult(frame: before, rects: [])
        #expect(PrivacyTimeline.plan(for: moved, scans: [read]).guards.isEmpty)
        let found = ScanResult(frame: before, rects: [PrivacyScanner.normalized(source, before.geometry.size)])
        #expect(PrivacyTimeline.plan(for: moved, scans: [found]).guards.contains { $0.contains(target) })
        let edited = try frame(2, mark: target, plane: 1)
        #expect(PrivacyTimeline.plan(for: edited, scans: [read]).guards.contains { $0.contains(target) })
    }
}

extension PrivacyTransientTests {
    @Test func fractionalScrollNeedsExactEvidenceForBothHalves() throws {
        func rows(_ sequence: UInt64, shifted: Bool, edit: Bool = false) throws -> ScreenFrame {
            let f = try frame(sequence)
            CVPixelBufferLockBaseAddress(f.buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(f.buffer, []) }
            let p = CVPixelBufferGetBaseAddressOfPlane(f.buffer, 0)!
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(f.buffer, 0)
            for i in 0..<32 {
                let y = shifted ? 48 + i : 24 + i + (i >= 24 ? 1 : 0)
                memset(p + y * pitch + 32, Int32(i + 10), 112)
            }
            if edit { memset(p + 74 * pitch + 56, 240, 10) }
            return f
        }
        let scans = try [UInt64(1), 3].map { ScanResult(frame: try rows($0, shifted: false), rects: []) }
        let moved = try rows(2, shifted: true)
        let altered = try rows(2, shifted: true, edit: true)
        let point = CGPoint(x: 62, y: 74)
        #expect(!PrivacyTimeline.plan(for: moved, scans: scans).guards.contains { $0.contains(point) })
        #expect(PrivacyTimeline.plan(for: altered, scans: scans).guards.contains { $0.contains(point) })
    }
}
