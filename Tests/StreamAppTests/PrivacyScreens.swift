import CoreImage
import CoreText
import Foundation
import ImageIO
import Testing
import Vision
@testable import StreamApp

/// Scores the shield on fake screens drawn elsewhere: a folder per case with its pictures and `truth.json`, which says
/// where every secret letter is in every frame. Scanning, timing, planning and scoring are `PrivacyEvaluation`'s.
/// `python3 bench/screens/screens.py` draws the screens, runs this and writes the report.
@Suite(.serialized)
struct PrivacyScreens {
    private static let env = ProcessInfo.processInfo.environment

    /// What the film `secrets_screen` writes.
    struct Truth: Decodable {
        /// A letter the shield must hide: which secret it belongs to and its place there.
        struct Letter: Decodable {
            let text: String, secret: Int, index: Int
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                text = try c.decode(String.self); secret = try c.decode(Int.self); index = try c.decode(Int.self)
            }
        }
        struct Run: Decodable { let same: Int; let shot: Shot }
        struct Shot: Decodable {
            /// Front to back: id, x, y, w, h, layer.
            let windows: [[Double]]
            /// Letter, x, y, w, h, opacity, share of it not cut off.
            let letters: [[Double]]
            /// x, y, w, h of each harmless letter.
            let plain: [[Double]], lookalike: [[Double]]
        }
        let width: Int, height: Int, fps: Int, scored: Int
        let secrets: [String], letters: [Letter], frames: [Run], pictures: [String]
    }
    struct Seen { let serial: Int; let rect: CGRect; let readable: Bool }
    struct Case { let truth: Truth; let shots: [Truth.Shot]; let scene: [PrivacyEvaluation.SceneFrame] }

    /// Why a letter was in the clear. `reading`: no scan of a frame showing it found text there. `pattern`: a scan read
    /// text there and did not call it secret. `tracking`: a scan did find it, and the cover was not over it in this
    /// frame. `timing`: no scan finished in time looked at a frame showing it.
    enum Cause: String, Codable, CaseIterable { case reading, pattern, tracking, timing }

    struct SecretResult: Codable {
        let secret: Int; let starts: String; let length: Int
        /// Frames in which a readable letter of it was in the clear, and the longest run of them.
        let leakFrames: Int, longest: Int
        /// Frames from its first readable letter to the first frame with all of its letters covered; nil if never.
        let toCover: Int?
        let causes: [String: Int]
        /// What was read where it leaked, when text was read there.
        let read: String?
    }
    struct Result: Codable {
        let name: String; let frames: Int
        /// Every letter on screen however faint or cut off, as `PrivacyEvaluation` counts; `readable` ones are at
        /// least 30% opaque and half in view.
        let leakFrames: Int, leakLetters: Int, readableFrames: Int, readableLetters: Int, letters: Int
        let firstLeak: Int?, firstReadable: Int?
        let offFrames: Int
        /// Readable leaked letters by cause.
        let causes: [String: Int]
        /// Shares of harmless letters covered, of the screen covered, and of the screen covered away from any secret.
        let harmless: Double, lookalike: Double?, area: Double, excess: Double
        let scans: Int, visionMSPerSecond: Double, trackingMSPerFrame: Double, trackingP95MS: Double, waiting: Int
        let secrets: [SecretResult]
        /// The frame with the most readable letters in the clear, and where they are.
        let worst: Int?, clear: [[Int]]
    }

    static func load(_ folder: URL, using evaluation: PrivacyEvaluation) throws -> Case {
        let truth = try JSONDecoder().decode(Truth.self, from: Data(contentsOf: folder.appendingPathComponent("truth.json")))
        let shots = truth.frames.flatMap { Array(repeating: $0.shot, count: $0.same) }
        guard shots.count == truth.pictures.count, shots.count == truth.scored + PrivacyEvaluation.tail, truth.fps == PrivacyEvaluation.fps else {
            throw Failure("\(folder.lastPathComponent): \(shots.count) frames of truth, \(truth.pictures.count) pictures, \(truth.scored) scored at \(truth.fps) fps")
        }
        let size = CGSize(width: truth.width, height: truth.height)
        let geometry = CaptureGeometry(size: size, globalRect: CGRect(origin: .zero, size: size), tracksWindows: true)
        let scene = try shots.indices.map { i in
            let shot = shots[i]
            // A buffer of its own for every frame, as live capture delivers.
            let buffer = try evaluation.convert(picture(folder.appendingPathComponent(truth.pictures[i]), width: truth.width, height: truth.height))
            let windows = shot.windows.map { WindowSnapshot.Window(id: CGWindowID($0[0]), frame: rect($0, 1), layer: Int($0[5])) }
            let cells = shot.letters.map { PrivacyEvaluation.Cell(rect: rect($0, 1), secret: true) }
                + (shot.plain + shot.lookalike).map { PrivacyEvaluation.Cell(rect: rect($0, 0), secret: false) }
            return PrivacyEvaluation.SceneFrame(
                frame: ScreenFrame(sequence: UInt64(i + 1), captured: Double(i) / Double(truth.fps), buffer: buffer,
                    windows: WindowSnapshot(windows: windows), geometry: geometry, epoch: 0),
                cells: cells)
        }
        return Case(truth: truth, shots: shots, scene: scene)
    }
    private static func rect(_ v: [Double], _ at: Int) -> CGRect { CGRect(x: v[at], y: v[at + 1], width: v[at + 2], height: v[at + 3]) }
    struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

    private static func picture(_ url: URL, width: Int, height: Int) throws -> CVPixelBuffer {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height else { throw Failure("cannot read \(url.path) as \(width)x\(height)") }
        let space = CGColorSpaceCreateDeviceRGB()
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw Failure("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, []); defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { throw Failure("no context") }
        // The numbers in the file as they are: no colour matching.
        context.draw(image.copy(colorSpace: space) ?? image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    /// Runs the shield over one case. `drawn` gets each scored frame's covers; `completion` is a fixed time for a scan
    /// in place of the time it takes.
    static func score(_ name: String, _ item: Case, using evaluation: PrivacyEvaluation, completion: Double? = nil,
                      drawn: (Int, PrivacyTimeline.Plan) throws -> Void = { _, _ in }) throws -> Result {
        let truth = item.truth, scene = item.scene
        let seen = item.shots.map { $0.letters.map { Seen(serial: Int($0[0]), rect: rect($0, 1), readable: $0[5] >= 0.3 && $0[6] >= 0.5) } }
        let scans = evaluation.recognize(scene, scenario: .init(name: name, duration: truth.scored, completion: completion) { _ in .init(lines: []) })
        let off = evaluation.metrics(scene, scans: [], policy: "none", delay: PrivacyTimeline.delay, name: name)

        /// Letters whose text a scan read, and those it called secret, by scanned frame.
        var known: [Int: (shown: Set<Int>, read: Set<Int>, found: Set<Int>)] = [:]
        func knowledge(_ scan: ScanResult) -> (shown: Set<Int>, read: Set<Int>, found: Set<Int>) {
            let i = Int(scan.sequence) - 1
            if let k = known[i] { return k }
            let size = scan.frame.geometry.size, shown = seen[i].filter(\.readable)
            let boxes = (evaluation.readStats.records[scan.sequence] ?? []).map { pixels($0.line.box, size) }
            let found = scan.detections.map(\.absolute)
            let k = (shown: Set(shown.map(\.serial)),
                     read: Set(shown.filter { s in boxes.contains { $0.contains(CGPoint(x: s.rect.midX, y: s.rect.midY)) } }.map(\.serial)),
                     found: Set(shown.filter { evaluation.coverage($0.rect, by: found) >= 0.9 }.map(\.serial)))
            known[i] = k
            return k
        }
        /// What the scans on either side of `frame` knew of one letter.
        func cause(_ serial: Int, _ near: [ScanResult]) -> Cause {
            let k = near.map(knowledge).filter { $0.shown.contains(serial) }
            if k.contains(where: { $0.found.contains(serial) }) { return .tracking }
            if k.contains(where: { $0.read.contains(serial) }) { return .pattern }
            return k.isEmpty ? .timing : .reading
        }

        struct Tally { var frames: [Int] = [], first: Int?, covered: Int?, causes: [Cause: Int] = [:], read: (frame: Int, rect: CGRect)? }
        var tallies = [Tally](repeating: Tally(), count: truth.secrets.count)
        var causes: [Cause: Int] = [:], readableFrames = 0, readable = 0, firstReadable: Int?
        var worst: (frame: Int, rects: [CGRect])?, alike = (covered: 0, all: 0), letters = 0
        var failure: Error?
        let row = evaluation.metrics(scene, scans: scans, policy: "replacement", delay: PrivacyTimeline.delay, name: name) { i, covers in
            do { try drawn(i, evaluation.readStats.plan) } catch { failure = failure ?? error }
            let shown = seen[i].filter(\.readable)
            letters += seen[i].count
            let leaked = shown.filter { evaluation.coverage($0.rect, by: covers) < 0.9 }
            let ready = evaluation.available(scans, for: scene[i].frame, delay: PrivacyTimeline.delay)
            let near = [ready.last { $0.captured <= scene[i].frame.captured }, ready.first { $0.captured > scene[i].frame.captured }].compactMap { $0 }
            var bySecret: [Int: Int] = [:]
            for letter in leaked {
                let secret = truth.letters[letter.serial].secret, why = cause(letter.serial, near)
                causes[why, default: 0] += 1; tallies[secret].causes[why, default: 0] += 1; bySecret[secret, default: 0] += 1
                if why == .pattern, tallies[secret].read == nil, let scan = near.first(where: { knowledge($0).read.contains(letter.serial) }) {
                    let at = Int(scan.sequence) - 1
                    if let there = seen[at].first(where: { $0.serial == letter.serial }) { tallies[secret].read = (at, there.rect) }
                }
            }
            for secret in Set(shown.map { truth.letters[$0.serial].secret }) {
                tallies[secret].first = tallies[secret].first ?? i
                if bySecret[secret] != nil { tallies[secret].frames.append(i) }
                else { tallies[secret].covered = tallies[secret].covered ?? i }
            }
            if !leaked.isEmpty {
                readableFrames += 1; readable += leaked.count; firstReadable = firstReadable ?? i
                if leaked.count > worst?.rects.count ?? 0 { worst = (i, leaked.map(\.rect)) }
            }
            for box in item.shots[i].lookalike {
                alike.all += 1
                if evaluation.coverage(rect(box, 0), by: covers) >= 0.5 { alike.covered += 1 }
            }
        }
        if let failure { throw failure }
        let secrets = tallies.enumerated().map { index, t in
            var longest = 0, run = 0, last = -2
            for f in t.frames { run = f == last + 1 ? run + 1 : 1; last = f; longest = max(longest, run) }
            return SecretResult(secret: index, starts: String(truth.secrets[index].prefix(6)), length: truth.secrets[index].count,
                leakFrames: t.frames.count, longest: longest,
                toCover: t.first.flatMap { first in t.covered.map { $0 - first } },
                causes: named(t.causes), read: t.read.flatMap { text(at: $0.rect, in: scene[$0.frame].frame) })
        }
        return Result(name: name, frames: truth.scored, leakFrames: row.leakFrames, leakLetters: row.leakCharFrames,
            readableFrames: readableFrames, readableLetters: readable, letters: letters, firstLeak: row.firstLeak, firstReadable: firstReadable,
            offFrames: off.leakFrames, causes: named(causes), harmless: row.benignCovered,
            lookalike: alike.all > 0 ? Double(alike.covered) / Double(alike.all) : nil, area: row.meanArea, excess: row.meanExcess,
            scans: row.scans, visionMSPerSecond: row.visionMSPerSecond, trackingMSPerFrame: row.trackingCPUAvgMS, trackingP95MS: row.trackingWallP95MS,
            waiting: row.waitingFrames, secrets: secrets, worst: worst?.frame,
            clear: (worst?.rects ?? []).map { let r = $0.integral; return [r.minX, r.minY, r.width, r.height].map { Int($0) } })
    }
    private static func named(_ causes: [Cause: Int]) -> [String: Int] { Dictionary(uniqueKeysWithValues: causes.map { ($0.key.rawValue, $0.value) }) }
    private static func pixels(_ r: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: r.minX * size.width, y: (1 - r.maxY) * size.height, width: r.width * size.width, height: r.height * size.height)
    }
    /// The line fast recognition reads at `rect`, from a whole-screen read (the scan itself may have read a part).
    private static func text(at rect: CGRect, in frame: ScreenFrame) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast; request.usesLanguageCorrection = false; request.minimumTextHeight = 0.008
        try? VNImageRequestHandler(cvPixelBuffer: frame.buffer).perform([request])
        return request.results?.first { pixels($0.boundingBox, frame.geometry.size).contains(CGPoint(x: rect.midX, y: rect.midY)) }?.topCandidates(1).first?.string
    }

    /// The frame as the stream shows it, covered by the renderer's own code in the default style.
    static func covered(_ frame: ScreenFrame, plan: PrivacyTimeline.Plan) -> CIImage {
        let image = CIImage(cvPixelBuffer: frame.buffer), size = frame.geometry.size
        let style = StudioConfiguration()
        var output = FrameRenderer.redact(image, rects: (plan.boxes + plan.uncertainRows).map { PrivacyScanner.normalized($0, size) }, configuration: style)
        if !plan.guards.isEmpty { output = FrameRenderer.guarded(output, mask: FrameRenderer.guardMask(plan.guards, extent: image.extent), configuration: style) }
        return output
    }

    /// STREAMAPP_SCREENS: the folder of cases. STREAMAPP_SCREENS_OUT: where results go. STREAMAPP_SCREENS_ONLY=name,name
    /// runs some of them; STREAMAPP_SCREENS_FILM=name,name also writes every covered frame of those.
    @Test(.enabled(if: PrivacyScreens.env["STREAMAPP_SCREENS"] != nil))
    func evaluate() throws {
        func list(_ key: String) -> [String]? { Self.env[key].map { $0.split(separator: ",").map(String.init) } }
        let set = URL(fileURLWithPath: Self.env["STREAMAPP_SCREENS"]!), out = URL(fileURLWithPath: Self.env["STREAMAPP_SCREENS_OUT"] ?? set.path + "-results")
        let names = try list("STREAMAPP_SCREENS_ONLY") ?? FileManager.default.contentsOfDirectory(atPath: set.path).filter { !$0.hasPrefix(".") }.sorted()
        let film = Set(list("STREAMAPP_SCREENS_FILM") ?? [])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let evaluation = PrivacyEvaluation(), context = CIContext(options: [.cacheIntermediates: false])
        func write(_ image: CIImage, _ url: URL) throws {
            try context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        var results: [Result] = []
        for name in names {
            try autoreleasepool {
                let item = try Self.load(set.appendingPathComponent(name), using: evaluation)
                let folder = out.appendingPathComponent(name)
                if film.contains(name) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                var plans: [Int: PrivacyTimeline.Plan] = [:]
                let result = try Self.score(name, item, using: evaluation) { i, plan in
                    plans[i] = plan
                    if film.contains(name) { try write(Self.covered(item.scene[i].frame, plan: plan), folder.appendingPathComponent(String(format: "%03d.png", i))) }
                }
                #expect(result.offFrames > 0, "\(name): nothing leaks with the shield off")
                results.append(result)
                // The frame with the most in the clear, else the middle one.
                let shown = result.worst ?? item.truth.scored / 2
                if let plan = plans[shown] {
                    try write(Self.covered(item.scene[shown].frame, plan: plan), out.appendingPathComponent("\(name).png"))
                    try write(CIImage(cvPixelBuffer: item.scene[shown].frame.buffer), out.appendingPathComponent("\(name)-off.png"))
                }
                // Keep finished cases if a long run is interrupted.
                try encoder.encode(results).write(to: out.appendingPathComponent("results.json"), options: .atomic)
                print("\(name): \(result.readableFrames) frames, \(result.readableLetters) letters readable \(result.causes), harmless \(String(format: "%.1f%%", result.harmless * 100))")
            }
        }
        print("\(results.count) screens, \(results.filter { $0.readableFrames > 0 }.count) leak")
    }
}

/// The same loader and scorer on four small screens drawn here, in the normal test run.
struct PrivacyScreensCheck {
    private static let size = CGSize(width: 900, height: 420)

    /// One still screen: ordinary lines around one with `secret` after `label`.
    private func write(_ folder: URL, label: String, secret: String, points: CGFloat, shift: CGFloat = 0) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: Int(Self.size.width), height: Int(Self.size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.1, alpha: 1)); context.fill(CGRect(origin: .zero, size: Self.size))
        let font = CTFontCreateWithName("Menlo" as CFString, points, nil)
        var letters: [[Any]] = [], boxes: [[Double]] = [], plain: [[Double]] = []
        for (row, text) in ["$ cat settings", label + secret, "server listening on port 8080"].enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.85, alpha: 1)]))
            let baseline = 100 + CGFloat(row) * 60
            context.textPosition = CGPoint(x: 30, y: Self.size.height - baseline); CTLineDraw(line, context)
            for (i, character) in text.enumerated() where character != " " {
                let x0 = CTLineGetOffsetForStringIndex(line, i, nil), x1 = CTLineGetOffsetForStringIndex(line, i + 1, nil)
                let box = [Double(30 + x0), Double(baseline - 0.75 * points + shift), Double(x1 - x0), Double(points)]
                if row == 1, i >= label.count {
                    boxes.append([Double(letters.count)] + box + [1, 1]); letters.append([String(character), 0, i - label.count, 0, 0])
                } else if row != 1 { plain.append(box) }
            }
        }
        let image = CGImageDestinationCreateWithURL(folder.appendingPathComponent("000.png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(image, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(image))
        let scored = 12, all = scored + PrivacyEvaluation.tail
        let truth: [String: Any] = ["width": Int(Self.size.width), "height": Int(Self.size.height), "fps": PrivacyEvaluation.fps, "scored": scored,
            "secrets": [secret], "letters": letters, "pictures": [String](repeating: "000.png", count: all),
            "frames": [["same": all, "shot": ["windows": [[1, 0, 0, 900, 420, 0]], "letters": boxes, "plain": plain, "lookalike": [[Double]]()] as [String: Any]] as [String: Any]]]
        try JSONSerialization.data(withJSONObject: truth).write(to: folder.appendingPathComponent("truth.json"))
    }
    private func made(_ count: Int, from set: String) -> String {
        var state: UInt64 = 41
        return String((0..<count).map { _ in state = state &* 6364136223846793005 &+ 1442695040888963407; return Array(set)[Int((state >> 33) % UInt64(set.count))] })
    }

    @Test func scoresSmallScreensAndNamesTheCause() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-screens-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let mixed = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
        let key = "sk-proj-" + made(32, from: mixed)
        try write(folder.appendingPathComponent("key"), label: "OPENAI_API_KEY=", secret: key, points: 18)
        // Covers in the right place, truth in the wrong one: the score must notice.
        try write(folder.appendingPathComponent("shifted"), label: "OPENAI_API_KEY=", secret: key, points: 18, shift: 40)
        // Read, but no rule could tell it from a word.
        try write(folder.appendingPathComponent("word"), label: "the word is ", secret: made(9, from: "abdeghnoprstu"), points: 18)
        // Smaller than recognition looks for.
        try write(folder.appendingPathComponent("tiny"), label: "OPENAI_API_KEY=", secret: key, points: 3)
        let evaluation = PrivacyEvaluation()
        func score(_ name: String) throws -> PrivacyScreens.Result {
            let item = try PrivacyScreens.load(folder.appendingPathComponent(name), using: evaluation)
            let result = try PrivacyScreens.score(name, item, using: evaluation, completion: 0.1)
            #expect(result.offFrames == 12, "with the shield off every frame of \(name) leaks")
            return result
        }
        let covered = try score("key")
        #expect(covered.leakFrames == 0 && covered.harmless == 0 && covered.secrets[0].toCover == 0)
        let shifted = try score("shifted")
        #expect(shifted.leakFrames == 12 && shifted.secrets[0].toCover == nil)
        let word = try score("word")
        #expect(word.causes == ["pattern": 9 * 12] && word.secrets[0].read != nil && word.secrets[0].longest == 12)
        let tiny = try score("tiny")
        #expect(tiny.causes == ["reading": key.count * 12])

        try FileManager.default.removeItem(at: folder.appendingPathComponent("key/000.png"))
        #expect(throws: PrivacyScreens.Failure.self) { _ = try PrivacyScreens.load(folder.appendingPathComponent("key"), using: evaluation) }
    }
}
