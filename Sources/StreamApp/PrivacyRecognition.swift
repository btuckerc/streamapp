import Foundation
import Vision
import CoreVideo

/// OCR and box geometry. Output: padded detection boxes in Vision's normalized, bottom-left-origin
/// coordinates for the scanned buffer. Fragments on one text row are merged; rows never merge.
extension PrivacyScanner {
    /// One recognized observation before context, in full-image normalized coordinates: kept so a
    /// rescan of changed regions can rebuild context over the whole image.
    struct OCRRecord {
        var line: OCRLine
        /// Matched sensitive ranges in this observation alone.
        var matches: [CGRect]
        var replaceableHeading = false
        var neighbors: [Neighbors] = []
        /// Everything this record places.
        var extent: CGRect {
            ([line.labelBox, line.secret].compactMap { $0 } + line.continuations + matches).reduce(line.box) { $0.union($1) }
        }
    }
    /// Visible text bordering a localized value. Clamp only padding, never
    /// the value itself. Keep no recognized text in the incremental cache.
    struct Neighbors {
        var value: CGRect
        var left: CGFloat?
        var right: CGFloat?
    }

    // Only leave a name visible when its ending is legible. The detector is
    // intentionally looser: a suffix may be a value with a missing operator.
    static func isReadableLabel(_ name: Substring) -> Bool {
        let trimmed = name.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'=:.")))
        guard !trimmed.contains(where: { "=:/@".contains($0) }) else { return false }
        if SensitiveTextDetector().hasOwnerLabel(trimmed) { return true }
        let compact = trimmed.lowercased().filter { !$0.isWhitespace && !"_-".contains($0) }
        guard ["key", "keyid", "secret", "token", "password", "passwd", "pwd", "passphrase", "authorization"]
            .contains(where: { compact.hasSuffix($0) }) else { return false }
        if compact == "authorization" || compact == "proxyauthorization" { return true }
        let detector = SensitiveTextDetector()
        return detector.secretLabelRange(in: compact) != nil || detector.secretLabelRange(in: trimmed) != nil
    }

    /// Locate a value within a positive match. A colon in a scheme and an
    /// equals sign in base64 padding must never remove the start of the secret.
    private static let clearPrefix = try! NSRegularExpression(pattern:
        #"^(?:(?:[a-z][a-z.-]*\s+)?-[-_]?\s*(?:api[-_]key|pass\s*wo\s*[ritl]\s*d|passwd|client[-_]secret|(?:access[-_]|auth[-_])?token)|(?:(?:proxy-)?authoriz[a3]tion[.:'\x{2019} ]+)?(?:be[a3]\s*r\s*e\s*r|basic))(?=\s+\S)"#,
        options: [.caseInsensitive])

    // Vision's fast recognizer often splits a colon into two dots or a
    // dot and an apostrophe. Require both marks and a recognized name.
    private static let brokenColon = try! NSRegularExpression(pattern:
        #"^([A-Za-z_][\w-]*(?:\s+[A-Za-z_][\w-]*){0,3})\s*(?:\.[.'’]|['’]\.)(?=\s+\S)"#)

    static func valueRange(in match: Substring) -> Range<String.Index>? {
        let text = String(match)
        if let prefix = clearPrefix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(prefix.range, in: text) {
            let end = match.index(match.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.upperBound))
            return end..<match.endIndex
        }
        if let prefix = brokenColon.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let name = Range(prefix.range(at: 1), in: text), isReadableLabel(text[name]),
           let range = Range(prefix.range, in: text) {
            let end = match.index(match.startIndex, offsetBy: text.distance(from: text.startIndex, to: range.upperBound))
            return end..<match.endIndex
        }
        guard let op = match.firstIndex(where: { $0 == ":" || $0 == "=" }),
              isReadableLabel(match[..<op]) else { return nil }
        let value = match[match.index(after: op)...]
        guard !value.hasPrefix("//"), value.contains(where: { !$0.isWhitespace && $0 != "=" }) else { return nil }
        return value.startIndex..<value.endIndex
    }

    /// OCR sometimes returns a token and a permissions or status column in
    /// one observation. Require both a long, mixed token and an independently
    /// localized gap wider than a glyph. Ignore ordinary spaces inside values.
    private static let columnSuffix = try! NSRegularExpression(pattern:
        #"[A-Za-z0-9_+/-]{18,}(\s+)[A-Za-z]{3,}(?:\s+[A-Za-z]{2,}){0,2}$"#)
    private static func columnEnd(_ candidate: VNRecognizedText, full: (CGRect) -> CGRect,
                                  aspect: CGFloat) -> CGFloat? {
        let text = candidate.string
        guard text.utf8.count >= 22, text.contains(" "),
              !text.contains(where: { ":=\"'".contains($0) }),
              let match = columnSuffix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let space = Range(match.range(at: 1), in: text),
              let token = Range(match.range, in: text),
              text[token.lowerBound..<space.lowerBound].contains(where: \.isUppercase),
              text[token.lowerBound..<space.lowerBound].contains(where: \.isLowercase),
              let left = try? candidate.boundingBox(for: text.startIndex..<space.lowerBound),
              let right = try? candidate.boundingBox(for: space.upperBound..<text.endIndex) else { return nil }
        let a = full(left.boundingBox), b = full(right.boundingBox)
        guard !a.isEmpty, !b.isEmpty, b.minX - a.maxX >= 1.1 * max(a.height, b.height) * aspect else { return nil }
        return a.maxX
    }

    /// Recognizes the whole image (`regions` nil) or only `regions` (normalized, bottom-left), copied
    /// into one atlas so a single request reads them all: Vision's cost per request dwarfs a small
    /// region's. `windows`: visible window rects front to back, in the same normalized coordinates;
    /// empty for a single-window source or a failed window query. Throws when an observation spans
    /// two atlas slots or reaches an edge of its slot inside the image (its text may continue beyond
    /// what was read), so the caller reads the whole image instead.
    static func observe(_ pixelBuffer: CVPixelBuffer, hidesPersonalInfo: Bool, windows: [CGRect] = [],
                        regions: [CGRect]? = nil) throws -> [OCRRecord] {
        let atlas = try regions.map { try Atlas($0, of: pixelBuffer) }
        let image = atlas?.buffer ?? pixelBuffer
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        // The same absolute minimum as a whole-image scan, relative to the atlas.
        request.minimumTextHeight = Float(min(1, 0.008 * CGFloat(CVPixelBufferGetHeight(pixelBuffer)) / CGFloat(CVPixelBufferGetHeight(image))))
        try VNImageRequestHandler(cvPixelBuffer: image).perform([request])
        let detector = SensitiveTextDetector()
        var records: [OCRRecord] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            // Maps the request's normalized boxes to the whole image.
            let full = try atlas.map { try $0.mapping(for: observation.boundingBox) } ?? { $0 }
            let text = candidate.string, box = full(observation.boundingBox)
            var record = OCRRecord(line: OCRLine(box: box), matches: [])
            record.line.pane = windows.first { $0.contains(CGPoint(x: box.midX, y: box.midY)) } ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let couldContinue = detector.couldContinueSecret(text)
            let aspect = CGFloat(CVPixelBufferGetHeight(pixelBuffer)) / CGFloat(CVPixelBufferGetWidth(pixelBuffer))
            record.line.columnEnd = columnEnd(candidate, full: full, aspect: aspect)
            record.line.rawStartCouldContinue = couldContinue
            record.line.startsNewField = detector.startsNewField(text)
            if !record.line.startsNewField, text.contains(".") {
                record.line.startsNewField = brokenColon.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
            // Short lowercase phrases often belong to a separate neighboring
            // column. Keep close fragments and anything token-like eligible.
            record.line.isProse = (text.contains(where: \.isWhitespace) || text.count >= 4 && text.first?.isUppercase == true)
                && text.dropFirst().allSatisfy { $0.isLowercase || $0.isWhitespace }
            // A detached field value can contain OCR spaces and punctuation.
            // Require evidence beyond just its length or a capitalized name.
            record.line.plausibleValue = text.utf8.count >= 8 && !record.line.startsNewField
                && (text.contains(where: \.isNumber) || text.dropFirst().contains(where: \.isUppercase))
                && (text.contains(where: \.isLetter) || text.allSatisfy { $0.isNumber || $0.isWhitespace })
            // A grouped app password can be entirely lowercase. It still
            // needs a credential label and an aligned field in this pane.
            if text.utf8.count == 19 && text.utf8.allSatisfy({ $0 == 32 || (97...122).contains($0) }) {
                let groups = text.split(separator: " ")
                if groups.count == 4, groups.allSatisfy({ $0.utf8.count == 4 }) {
                    record.line.plausibleValue = true
                    record.line.isProse = false
                }
            }
            // The line's mean glyph advance: long lines of one pane agreeing on it establish a monospace grid.
            if text.count >= 16 { record.line.advance = box.width / CGFloat(text.count) }
            let code = detector.codeContext(text)
            record.line.codeLabel = code.label
            record.line.codeValue = code.value
            let possible = PrivacyPrefilter.shared.needsCheck(text)
            let metadata = possible && detector.isMetadata(text)
            let needsCheck = possible && !metadata
            if metadata { record.line.startsNewField = true }
            func bounds(_ range: Range<String.Index>) -> CGRect? {
                guard !range.isEmpty, let part = try? candidate.boundingBox(for: range) else { return nil }
                let rect = full(part.boundingBox)
                return !rect.isEmpty && rect.intersects(box) ? rect : nil
            }
            if metadata && hidesPersonalInfo {
                record.matches = detector.personalRanges(in: text).map { bounds($0) ?? box }
            }
            if !code.value, let leading = detector.codeValueRange(in: text) {
                record.line.leadingCode = bounds(leading)
            }
            if needsCheck, detector.isAnnotatedField(text) {
                record.line.annotated = true
                // Only the field heuristic can be overridden. An account
                // address remains sensitive in personal-information mode.
                record.replaceableHeading = !hidesPersonalInfo && detector.hasBracketedAddress(text)
            }
            let exact = needsCheck ? detector.preciseValues(in: text) : []
            record.line.hasValue = exact.first.map { $0.lowerBound != text.startIndex } ?? false
            let fallback = needsCheck ? detector.localizedOCRRanges(in: text, hidesPersonalInfo: hidesPersonalInfo && exact.isEmpty)
                                      : (ranges: [], endsInCredential: false)
            // Keep independent matches. The broad OCR matcher also runs through
            // status columns, quoted arguments and comments after a credential.
            var found = fallback
            if !exact.isEmpty {
                found.ranges.removeAll { broad in exact.contains { $0.overlaps(broad) } }
                found.endsInCredential = fallback.endsInCredential && found.ranges.last?.upperBound == text.endIndex
                if hidesPersonalInfo {
                    record.matches += detector.personalRanges(in: text).map { bounds($0) ?? box }
                }
            }
            // A recognized value already extends across nearby fragments. Do not
            // also treat its label and value as an empty field with a wider reach.
            if needsCheck, !fallback.endsInCredential, exact.isEmpty, let label = detector.secretLabelRange(in: text) {
                let bounds = (try? candidate.boundingBox(for: label)).map { full($0.boundingBox) }
                record.line.labelBox = bounds?.isEmpty == false ? bounds : box
                let tail = text[label].split(separator: ":").last
                record.line.readableLabel = bounds?.isEmpty == false && (isReadableLabel(text[label])
                    || tail.map { isReadableLabel($0) || $0.hasSuffix(" PASS") } == true)
                // A bare field name ending a sentence may be a prompt. It can
                // still pair with a value beside it, but shouldn't seed a chain
                // of masks on unrelated rows below the sentence.
                let words = text[label].split(whereSeparator: \.isWhitespace)
                if words.count >= 3, let last = words.last, words.allSatisfy({ $0.allSatisfy(\.isLowercase) }) {
                    record.line.prompt = detector.secretLabelRange(in: String(last)) != nil
                }
            }
            record.line.endsInCredential = found.endsInCredential
            record.line.opensPrivateKey = fallback.endsInCredential && detector.opensPrivateKey(text)
            for value in exact {
                guard let ink = bounds(value) else { record.matches.append(box); continue }
                let before = text[..<value.lowerBound].lastIndex { !$0.isWhitespace }
                let after = text[value.upperBound...].firstIndex { !$0.isWhitespace }
                let left = before.flatMap { bounds($0..<text.index(after: $0))?.maxX }
                let right = after.flatMap { bounds($0..<text.index(after: $0))?.minX }
                // Keep the gap back to the operator. A cursor can suppress the
                // first character(s) without making the assignment disappear.
                var start = min(ink.minX, left ?? ink.minX)
                // A missing box at the end indicates that Vision's character
                // indices may be ahead of the ink (e.g. a ligature read as
                // several letters). Cover the uncertainty back to the nearest
                // physical word break, even when the flag appears legible.
                if let tail = text.lastIndex(where: { !$0.isWhitespace }),
                   bounds(tail..<text.index(after: tail)) == nil {
                    var lost = 0
                    for index in text.indices.reversed() where !text[index].isWhitespace {
                        if bounds(index..<text.index(after: index)) != nil || lost == 8 { break }
                        lost += 1
                    }
                    var edge = ink.minX
                    for i in text[..<value.lowerBound].indices.reversed() where !text[i].isWhitespace && lost > 0 {
                        guard let glyph = bounds(i..<text.index(after: i)) else { break }
                        if edge - glyph.maxX > 0.5 * box.height * aspect { break }
                        start = min(start, glyph.minX); edge = glyph.minX
                        lost -= 1
                    }
                }
                let rect = CGRect(x: start, y: min(ink.minY, box.minY), width: ink.maxX - start,
                                  height: max(ink.maxY, box.maxY) - min(ink.minY, box.minY))
                    .insetBy(dx: 0, dy: -1 / CGFloat(CVPixelBufferGetHeight(pixelBuffer)))
                record.matches.append(rect)
                record.neighbors.append(Neighbors(value: rect, left: left, right: right))
                if value.upperBound == text.endIndex && fallback.endsInCredential {
                    record.line.endsInCredential = true
                    record.line.secret = fallback.ranges.last.flatMap(bounds) ?? box
                }
            }
            for range in found.ranges {
                // A detected secret must never pass unredacted: if Vision cannot localize the
                // matched range, hide the whole recognized line instead.
                let broad = (try? candidate.boundingBox(for: range)).map { full($0.boundingBox) }
                let b = broad.flatMap { $0.isEmpty ? nil : $0 } ?? box
                // Preserve the original height and right edge, and the original
                // wrap anchor even when masking only the value. Never estimate
                // a position from the length of a possibly proportional string.
                if let broad, let value = valueRange(in: text[range]),
                   let bounds = (try? candidate.boundingBox(for: value)).map({ full($0.boundingBox) }),
                   !bounds.isEmpty, bounds.intersects(broad), bounds.minX > broad.minX {
                    // A pointer can erase the first few letters for OCR. Cover
                    // the resulting gap back to the assignment operator as well.
                    let op = text.index(before: value.lowerBound)..<value.lowerBound
                    let edge = (try? candidate.boundingBox(for: op)).map { full($0.boundingBox).maxX }
                    let start = max(broad.minX, min(bounds.minX, edge ?? broad.minX))
                    record.matches.append(CGRect(x: start, y: broad.minY,
                                                 width: max(bounds.maxX, broad.maxX) - start, height: broad.height))
                } else {
                    record.matches.append(b)
                }
                // Only an open credential can seed a wrap. Neither a completed inline
                // field nor a personal-info match owns the token on the next row.
                if found.endsInCredential && range == found.ranges.last { record.line.secret = b }
            }
            if let edge = record.line.columnEnd, record.line.endsInCredential, let last = record.matches.last,
               edge > last.minX, edge < last.maxX {
                record.matches[record.matches.count - 1].size.width = edge - last.minX
                record.line.endsInCredential = false
                record.line.secret = nil
            }
            record.line.continuations = segments(of: candidate, box: box, windows: windows, full: full)
                .filter { part in
                    part.range == text.startIndex..<text.endIndex
                        ? couldContinue : detector.couldContinueSecret(String(text[part.range]))
                }.map(\.box)
            records.append(record)
        }
        return records
    }
    /// Regions of a 420f image copied into one 420f buffer: shelves of slots separated by blank gaps
    /// wider than text joins across, at even pixels so chroma copies whole.
    struct Atlas {
        struct Spill: Error {}
        let buffer: CVPixelBuffer
        /// Each slot's source (whole-image normalized) and place (atlas normalized), bottom-left.
        private(set) var slots: [(source: CGRect, place: CGRect)] = []
        static let gap = 64

        init(_ regions: [CGRect], of image: CVPixelBuffer) throws {
            let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
            guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { throw Spill() }
            // Pixel rects (top-left), grown to even bounds.
            let rects = regions.map { r -> (x: Int, y: Int, w: Int, h: Int) in
                let x0 = max(0, Int((r.minX * CGFloat(width)).rounded(.down)) & ~1)
                let y0 = max(0, Int(((1 - r.maxY) * CGFloat(height)).rounded(.down)) & ~1)
                let x1 = min(width & ~1, (Int((r.maxX * CGFloat(width)).rounded(.up)) + 1) & ~1)
                let y1 = min(height & ~1, (Int(((1 - r.minY) * CGFloat(height)).rounded(.up)) + 1) & ~1)
                return (x0, y0, max(0, x1 - x0), max(0, y1 - y0))
            }.filter { $0.w > 0 && $0.h > 0 }
            // Shelf packing, tallest first, no wider than the image.
            var places: [(index: Int, x: Int, y: Int)] = []
            var x = Self.gap / 2, y = Self.gap / 2, shelf = 0, used = 0
            for i in rects.indices.sorted(by: { rects[$0].h > rects[$1].h }) {
                if x > Self.gap / 2, x + rects[i].w + Self.gap / 2 > max(width, rects[i].w + Self.gap) {
                    x = Self.gap / 2; y += shelf + Self.gap; shelf = 0
                }
                places.append((i, x, y))
                x += rects[i].w + Self.gap; shelf = max(shelf, rects[i].h); used = max(used, x - Self.gap / 2)
            }
            let atlasWidth = (used + 1) & ~1, atlasHeight = (y + shelf + Self.gap / 2 + 1) & ~1
            var created: CVPixelBuffer?
            guard !places.isEmpty, atlasHeight <= 2 * height,
                  CVPixelBufferCreate(nil, atlasWidth, atlasHeight, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &created) == kCVReturnSuccess,
                  let atlas = created else { throw Spill() }
            guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Spill() }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard CVPixelBufferLockBaseAddress(atlas, []) == kCVReturnSuccess else { throw Spill() }
            defer { CVPixelBufferUnlockBaseAddress(atlas, []) }
            for plane in 0..<2 {
                guard let source = CVPixelBufferGetBaseAddressOfPlane(image, plane),
                      let target = CVPixelBufferGetBaseAddressOfPlane(atlas, plane) else { throw Spill() }
                let sourceRow = CVPixelBufferGetBytesPerRowOfPlane(image, plane), targetRow = CVPixelBufferGetBytesPerRowOfPlane(atlas, plane)
                // Blank: black luma, neutral chroma. Chroma rows are half as many, bytes per row the same.
                memset(target, plane == 0 ? 0 : 128, targetRow * CVPixelBufferGetHeightOfPlane(atlas, plane))
                let scale = plane == 0 ? 1 : 2
                for p in places {
                    let r = rects[p.index]
                    for row in 0..<(r.h / scale) {
                        memcpy(target + (p.y / scale + row) * targetRow + p.x, source + (r.y / scale + row) * sourceRow + r.x, r.w)
                    }
                }
            }
            buffer = atlas
            slots = places.map { p in
                let r = rects[p.index]
                return (CGRect(x: CGFloat(r.x) / CGFloat(width), y: 1 - CGFloat(r.y + r.h) / CGFloat(height),
                               width: CGFloat(r.w) / CGFloat(width), height: CGFloat(r.h) / CGFloat(height)),
                        CGRect(x: CGFloat(p.x) / CGFloat(atlasWidth), y: 1 - CGFloat(p.y + r.h) / CGFloat(atlasHeight),
                               width: CGFloat(r.w) / CGFloat(atlasWidth), height: CGFloat(r.h) / CGFloat(atlasHeight)))
            }
        }
        /// The map from atlas-normalized boxes to whole-image ones for an observation at `box`, which
        /// must lie in one slot (a blank margin of a pixel or two aside) and stay 2 px clear of each
        /// slot edge inside the image: its own slot, since slots of overlapping regions read the same
        /// pixels with different edges.
        func mapping(for box: CGRect) throws -> (CGRect) -> CGRect {
            let center = CGPoint(x: box.midX, y: box.midY)
            let tx = 2 / CGFloat(CVPixelBufferGetWidth(buffer)), ty = 2 / CGFloat(CVPixelBufferGetHeight(buffer))
            guard let slot = slots.first(where: { $0.place.contains(center) }) else { throw Spill() }
            let s = slot.source, p = slot.place, border: CGFloat = 1e-6
            guard p.insetBy(dx: -tx, dy: -ty).contains(box),
                  s.minX <= border || box.minX > p.minX + tx, s.maxX >= 1 - border || box.maxX < p.maxX - tx,
                  s.minY <= border || box.minY > p.minY + ty, s.maxY >= 1 - border || box.maxY < p.maxY - ty
            else { throw Spill() }
            let sx = s.width / p.width, sy = s.height / p.height
            return { r in
                CGRect(x: s.minX + (r.minX - p.minX) * sx, y: s.minY + (r.minY - p.minY) * sy,
                       width: r.width * sx, height: r.height * sy)
            }
        }
    }
    /// Context over the whole image's records, then row merging. `aspect` is buffer height / width.
    static func redactions(_ records: [OCRRecord], aspect: CGFloat) -> [CGRect] {
        let lines = records.map(\.line)
        var annotations = Set<Int>()
        let context = contextualRedactions(lines, aspect: aspect, annotations: &annotations)
        let tails = wrapTails(lines, context: context).map(\.rect)
        var neighbors = records.flatMap(\.neighbors)
        for line in lines where line.readableLabel {
            if let l = line.labelBox {
                neighbors.append(Neighbors(value: CGRect(x: l.maxX, y: l.minY, width: 0, height: l.height), left: l.maxX))
            }
        }
        let matches = records.indices.flatMap { i -> [CGRect] in
            annotations.contains(i) && records[i].replaceableHeading ? [] : records[i].matches
        }
        return mergeRows(matches + context + tails, aspect: aspect, neighbors: neighbors)
    }

    /// Fast OCR joins text from adjacent windows into one observation. An observation crossing a
    /// window edge splits into runs of words whose centers share the frontmost window (or the
    /// desktop); any other observation stays whole. `full` maps the request's region-relative boxes
    /// to whole-image coordinates.
    static func segments(of candidate: VNRecognizedText, box: CGRect, windows: [CGRect],
                         full: (CGRect) -> CGRect) -> [(range: Range<String.Index>, box: CGRect)] {
        let text = candidate.string
        let whole = [(range: text.startIndex..<text.endIndex, box: box)]
        guard windows.contains(where: { w in
            w.minY < box.midY && box.midY < w.maxY &&
                ((box.minX < w.minX && w.minX < box.maxX) || (box.minX < w.maxX && w.maxX < box.maxX))
        }) else { return whole }
        var result: [(range: Range<String.Index>, box: CGRect)] = []
        var owner = -2
        for word in text.split(whereSeparator: \.isWhitespace) {
            let range = word.startIndex..<word.endIndex
            guard let b = (try? candidate.boundingBox(for: range)).map({ full($0.boundingBox) }) else { return whole }
            let center = CGPoint(x: b.midX, y: b.midY)
            let o = windows.firstIndex { $0.contains(center) } ?? -1
            if o == owner, let last = result.popLast() {
                result.append((last.range.lowerBound..<range.upperBound, last.box.union(b)))
            } else {
                result.append((range, b)); owner = o
            }
        }
        return result.isEmpty ? whole : result
    }

    struct OCRLine {
        var box: CGRect
        /// The credential label ending this line (`OPENROUTER_API_KEY=`), when the line ends in one.
        var labelBox: CGRect?
        /// Open credential, a label's own value, or a wrapped remainder.
        var secret: CGRect?
        /// The line's text ends in a credential (its secret runs to the line's end).
        var endsInCredential = false
        /// A private key's header: the key is on the rows below.
        var opensPrivateKey = false
        /// Parts of the line (split at window edges) that could be the wrapped remainder of a secret.
        var continuations: [CGRect] = []
        var rawStartCouldContinue: Bool?
        var advance: CGFloat?
        var pane: CGRect?
        var startsNewField = false
        /// Only set when the recognized name and its location are both known.
        var readableLabel = false
        var prompt = false
        var isProse = false
        var columnEnd: CGFloat?
        var codeLabel = false
        var codeValue = false
        var leadingCode: CGRect?
        var annotated = false
        var hasValue = false
        var plausibleValue = false
    }

    /// Lines hidden by their neighbours, in Vision's normalized, bottom-left-origin coordinates.
    /// `aspect` is buffer height / width, so a text height converts to x units.
    /// Fast OCR splits a row at wide gaps and misread characters: a credential label hides the nearest
    /// line starting to its right on the same row, within a few label heights, plus the label when ambiguous;
    /// a value or credential running to its line's end hides the next line to its right within two
    /// text heights, and so on along the row. A label with no
    /// value beside it ends its line, so its value wrapped below. A secret may wrap: the nearest
    /// token-like row directly below that starts at (or left of) the start of the secret's text — or
    /// of a label just left of it — is hidden too, and so on down. Fast OCR interpolates sub-range boxes
    /// across a whole observation, so a line joined with another window's text can place the secret's
    /// start too far left: a row starting left of the secret's middle also continues it. Geometry comes
    /// from the secret, label and continuation text itself, except that a private key's header, a line of
    /// capitals, reads as a low box and so reaches 1.3 text heights down instead of one, never from text of another window joined into the line.
    static func contextualRedactions(_ input: [OCRLine], aspect: CGFloat) -> [CGRect] {
        var annotations = Set<Int>()
        return contextualRedactions(input, aspect: aspect, annotations: &annotations)
    }

    private static func contextualRedactions(_ input: [OCRLine], aspect: CGFloat, annotations: inout Set<Int>) -> [CGRect] {
        guard input.contains(where: { $0.annotated || $0.labelBox != nil || $0.codeLabel || $0.secret != nil || $0.endsInCredential }) else { return [] }
        var lines = input
        var hidden: [CGRect] = []
        var labels: [CGRect] = []
        var wrappedLabels: [(line: Int, box: CGRect)] = []
        // Rescans can retain a slightly older window rectangle. Enforce a boundary
        // only for disjoint panes so small movements don't break a real continuation.
        func sharesPane(_ a: OCRLine, _ b: OCRLine) -> Bool {
            guard let left = a.pane, let right = b.pane else { return true }
            let overlap = left.intersection(right)
            return !overlap.isNull && !overlap.isEmpty
        }
        /// The nearest other line starting right of `anchor`'s middle on its row, within `reach`.
        func next(after anchor: CGRect, of index: Int, reach: CGFloat) -> Int? {
            lines.indices.filter { other in
                let b = lines[other].box
                return other != index && b.minX >= anchor.midX && b.minX - anchor.maxX <= reach
                    && b.midY > anchor.minY && b.midY < anchor.maxY && sharesPane(lines[index], lines[other])
            }.min { lines[$0].box.minX < lines[$1].box.minX }
        }
        /// Hides `line`, continuing the row from `anchor`, with the gap between them: text OCR dropped
        /// there (a pointer over the secret splits its row) belongs to the same run.
        func hide(_ line: Int, after anchor: CGRect) {
            var b = lines[line].box
            if let edge = lines[line].columnEnd, edge > b.minX, edge < b.maxX { b.size.width = edge - b.minX }
            let run = b.minX > anchor.maxX ? CGRect(x: anchor.maxX, y: b.minY, width: b.maxX - anchor.maxX, height: b.height) : b
            if !hidden.contains(run) { hidden.append(run) }
            lines[line].secret = lines[line].secret.map { $0.union(b) } ?? b
        }
        /// Hides the lines continuing `line`'s row to the right, each within two text heights of the last.
        func extendRow(_ line: Int) {
            var current = line, seen: Set<Int> = [line]
            while lines[current].columnEnd == nil, let right = next(after: lines[current].box, of: current, reach: 2 * lines[current].box.height * aspect),
                  !lines[right].startsNewField, seen.insert(right).inserted {
                if lines[right].isProse,
                   lines[right].box.minX - lines[current].box.maxX > lines[current].box.height * aspect { break }
                hide(right, after: lines[current].box); current = right
            }
        }
        // Consider only the nearest row below each field, including captions
        // that block a more distant token. Keep input order for row extensions.
        var fields: [(Int, Int)] = []
        for i in lines.indices where lines[i].codeLabel || lines[i].readableLabel {
            let name = lines[i].box
            guard !lines[i].prompt, !lines[i].hasValue else { continue }
            let unit = name.height * aspect
            let below = lines.indices.filter { j in
                let box = lines[j].box
                return box.maxY <= name.midY && name.minY - box.maxY <= 2.3 * name.height
                    && abs(box.minX - name.minX) <= 1.6 * unit && sharesPane(lines[i], lines[j])
            }.max { lines[$0].box.maxY < lines[$1].box.maxY }
            guard let j = below, !lines[j].hasValue, lines[j].labelBox == nil, !lines[j].startsNewField else { continue }
            if lines[j].plausibleValue || lines[j].codeValue || (lines[i].codeLabel && lines[j].leadingCode != nil) {
                fields.append((i, j))
            }
        }
        // Two separate columns with aligned names and values establish a
        // stacked form. Otherwise a distant caption can look like a value
        // beside the first name, or block the value underneath it.
        var stacked = Set<Int>()
        let candidates = fields.filter { i, j in
            guard !lines[j].codeLabel, !lines[j].isProse else { return false }
            let name = lines[i].box
            // Preserve a value already present beside the label.
            guard let right = next(after: name, of: i, reach: 28 * name.height * aspect),
                  !lines[right].codeLabel, lines[right].labelBox == nil else { return true }
            return !lines[right].codeValue && lines[right].leadingCode == nil &&
                lines[right].box.minX - name.maxX > 4 * name.height * aspect
        }
        for (i, j) in candidates {
            let name = lines[i].box, value = lines[j].box
            if candidates.contains(where: { other, below in
                let peer = lines[other].box, field = lines[below].box
                return abs(peer.midY - name.midY) < 0.5 * min(peer.height, name.height)
                    && abs(field.midY - value.midY) < 0.5 * min(field.height, value.height)
                    && (name.maxX < peer.minX && value.maxX < field.minX ||
                        peer.maxX < name.minX && field.maxX < value.minX)
                    && sharesPane(lines[i], lines[other]) && sharesPane(lines[j], lines[below])
            }) { stacked.insert(i) }
        }
        for i in lines.indices where lines[i].codeLabel && !stacked.contains(i) {
            let name = lines[i].box
            if let j = next(after: name, of: i, reach: 28 * name.height * aspect) {
                if lines[j].codeValue { hidden.append(lines[j].box) }
                else if let leading = lines[j].leadingCode { hidden.append(leading) }
            }
        }
        // Don't follow a wrapped value into the next pair of cells. Require
        // both cells to line up with a pair on a different row of this pane.
        var leftCells: [Int: Int] = [:]
        for i in lines.indices {
            let l = lines[i].box
            if let j = next(after: l, of: i, reach: 32 * l.height * aspect),
               lines[j].box.minX - l.maxX > l.height * aspect {
                leftCells[j] = i
            }
        }
        func paired(_ i: Int, _ j: Int) -> Bool {
            guard let a = leftCells[i], let b = leftCells[j] else { return false }
            let unit = max(lines[i].box.height, lines[j].box.height) * aspect
            return abs(lines[a].box.minX - lines[b].box.minX) < unit &&
                abs(lines[i].box.minX - lines[j].box.minX) < 1.5 * unit
        }
        // A decorated heading might itself look like an assigned
        // credential. Require a repeated two-column form and a separate
        // plausible value on each row before deciding what belongs to it.
        let annotated = leftCells.filter { j, i in
            lines[i].annotated && (lines[j].plausibleValue || lines[j].codeValue)
                && !lines[j].startsNewField && lines[j].labelBox == nil
                && lines[j].box.width >= 4 * lines[i].box.height * aspect
        }
        for (value, name) in annotated where annotated.keys.contains(where: {
            $0 != value && paired($0, value) && sharesPane(lines[$0], lines[value])
        }) {
            annotations.insert(name)
            hide(value, after: lines[value].box)
            extendRow(value)
        }
        // Across a wide gutter require three aligned pairs, or two
        // independently token-shaped values with both columns aligned.
        // A lone label must never reach across a wide gap.
        var pairs: [Int: Int] = [:]
        for i in lines.indices {
            guard let l = lines[i].labelBox, !stacked.contains(i), !lines[i].prompt || lines[i].readableLabel,
                  let j = next(after: l, of: i, reach: 32 * l.height * aspect),
                  lines[j].plausibleValue || lines[j].rawStartCouldContinue == true, !lines[j].startsNewField,
                  lines[j].labelBox == nil, lines[j].box.width >= 4 * l.height * aspect else { continue }
            pairs[i] = j
        }
        func corroborated(_ value: Int) -> Bool {
            let peers = Set(pairs.values.filter { other in
                value != other && sharesPane(lines[value], lines[other]) &&
                    abs(lines[value].box.minX - lines[other].box.minX) <= lines[value].box.height * aspect
            })
            if peers.count >= 2 { return true }
            guard lines[value].plausibleValue else { return false }
            if peers.contains(where: { lines[$0].plausibleValue && paired(value, $0) }) { return true }
            // A form can contain one password and many short numeric
            // codes. Both columns must agree on three other rows nearby.
            guard let name = leftCells[value], lines[name].readableLabel else { return false }
            return leftCells.keys.filter { j in
                j != value && paired(value, j) && sharesPane(lines[value], lines[j]) &&
                    abs(lines[j].box.midY - lines[value].box.midY) < 20 * lines[value].box.height
            }.count >= 3
        }
        for index in lines.indices {
            guard let l = lines[index].labelBox, !stacked.contains(index) else { continue }
            if let value = next(after: l, of: index, reach: 4 * l.height * aspect) {
                if lines[value].startsNewField && lines[index].prompt { continue }
                hide(value, after: l); extendRow(value)
                if !lines[index].readableLabel { labels.append(l) }
            } else if let value = pairs[index], corroborated(value) {
                hide(value, after: lines[value].box)
                extendRow(value)
            } else if !lines[index].prompt {
                lines[index].secret = lines[index].secret.map { $0.union(l) } ?? l
                if !lines[index].readableLabel { wrappedLabels.append((index, l)) }
            }
        }
        for (i, j) in fields {
            if stacked.contains(i) {
                // A neighboring column never belongs to this value.
                hidden.append(lines[i].codeLabel ? lines[j].leadingCode ?? lines[j].box : lines[j].box)
                continue
            }
            guard pairs[i] == nil,
                  next(after: lines[i].box, of: i, reach: 28 * lines[i].box.height * aspect) == nil else { continue }
            if lines[i].codeLabel, let code = lines[j].leadingCode { hidden.append(code) }
            else { hide(j, after: lines[j].box); extendRow(j) }
        }
        for index in lines.indices where lines[index].endsInCredential { extendRow(index) }
        var continued = Set<Int>()
        func top(_ line: OCRLine) -> CGFloat { (line.secret ?? line.continuations.first ?? line.box).maxY }
        for index in lines.indices.sorted(by: { top(lines[$0]) > top(lines[$1]) }) {
            guard let l = lines[index].secret else { continue }
            let unit = l.height * aspect
            let rowStart = lines.compactMap { other -> CGFloat? in
                guard let label = other.labelBox, sharesPane(lines[index], other), label.midY > l.minY, label.midY < l.maxY,
                      label.maxX <= l.minX + unit, l.minX - label.maxX <= 4 * unit else { return nil }
                return label.minX
            }.min().map { min($0, l.minX) } ?? l.minX
            let candidates = lines.indices.flatMap { below in
                lines[below].continuations.filter { b in
                    b.maxY <= l.midY && l.minY - b.maxY < (lines[index].opensPrivateKey ? 1.3 : 1) * l.height && b.minX <= max(rowStart + 1.5 * unit, l.midX)
                        && b.maxX > rowStart && !lines[below].startsNewField && sharesPane(lines[index], lines[below])
                        && !lines[below].hasValue && !lines[below].readableLabel && !paired(index, below)
                }.map { (line: below, box: $0) }
            }
            guard let nearest = candidates.max(by: { $0.box.maxY < $1.box.maxY }) else { continue }
            continued.insert(index)
            // Parts of the same line touching a fitting one: a window edge listed a little off (a
            // moving window) splits the remainder, and only its first part starts in the column.
            var chosen = candidates.filter { $0.box.midY > nearest.box.minY && $0.box.midY < nearest.box.maxY }
            var grew = true
            while grew {
                grew = false
                for c in chosen {
                    for part in lines[c.line].continuations where !chosen.contains(where: { $0.box == part }) &&
                        part.minX - c.box.maxX <= unit && c.box.minX - part.maxX <= unit {
                        chosen.append((c.line, part)); grew = true
                    }
                }
            }
            for c in chosen {
                var cover = c.box
                // Reflow can move another glyph or two to the end of a
                // continuation between scans. Stay inside the observed
                // parent row and stop at any independently read neighbor.
                if let pane = lines[index].pane, let advance = lines[c.line].advance,
                   advance > 0, c.box.width > 12 * advance, l.maxX > c.box.maxX,
                   c.box.maxX + 6 * advance >= l.maxX, pane.maxX - l.maxX < 6 * advance {
                    let edge = lines.lazy.map(\.box).filter {
                        $0.midY > c.box.minY && $0.midY < c.box.maxY && $0.minX >= c.box.maxX
                    }.map(\.minX).min() ?? pane.maxX
                    cover.size.width += min(2 * advance, l.maxX - c.box.maxX, edge - c.box.maxX)
                }
                if !hidden.contains(cover) { hidden.append(cover) }
                // The next row continues from this column, not from another window's text joined left;
                // a secret the line itself holds keeps its own start.
                let own = lines[c.line].secret
                let union = own.map { $0.union(c.box) } ?? c.box
                let start = min(max(union.minX, rowStart), union.maxX, own?.minX ?? .infinity)
                lines[c.line].secret = CGRect(x: start, y: union.minY, width: union.maxX - start, height: union.height)
                extendRow(c.line)
            }
        }
        // A trailing label is hidden only when its wrapped value was found below it.
        return hidden + labels + wrappedLabels.filter { continued.contains($0.line) }.map(\.box)
    }

    /// Predict at most one unread row from an established grid. Raw non-continuation always wins.
    static func wrapTails(_ records: [OCRRecord], aspect: CGFloat) -> [(rect: CGRect, parent: CGRect)] {
        let lines = records.map(\.line)
        return wrapTails(lines, context: contextualRedactions(lines, aspect: aspect))
    }

    private static func wrapTails(_ lines: [OCRLine], context: [CGRect]) -> [(rect: CGRect, parent: CGRect)] {
        var result: [(rect: CGRect, parent: CGRect)] = []
        for line in lines {
            guard line.endsInCredential || context.contains(where: { $0.intersects(line.box) }),
                  let pane = line.pane else { continue }
            let same = lines.filter { $0.pane == pane }
            let advances = same.compactMap(\.advance).sorted()
            guard advances.count >= 2 else { continue }
            let c = advances[advances.count / 2]
            guard c > 0, advances.filter({ abs($0 - c) <= 0.15 * c }).count >= Int(ceil(0.85 * Double(advances.count))) else { continue }
            let left = same.map(\.box.minX).min() ?? line.box.minX
            let right = same.map(\.box.maxX).max() ?? line.box.maxX
            guard same.filter({ abs($0.box.minX - left) <= c }).count >= 2,
                  same.filter({ abs($0.box.maxX - right) <= 2 * c }).count >= 2,
                  right - line.box.maxX <= 2 * c else { continue }
            let baselines = same.map(\.box.midY).sorted()
            let spaces = zip(baselines, baselines.dropFirst()).map { $1 - $0 }.filter { $0 > line.box.height * 0.7 }
            // The closest row spacing: blank lines and headers only widen gaps.
            guard let pitch = spaces.min() else { continue }
            let nextY = line.box.midY - pitch
            guard nextY > pane.minY else { continue }
            let row = same.filter { abs($0.box.midY - nextY) <= line.box.height * 0.6 && $0.box.maxX >= left }
            let fresh = row.filter { $0.box.minX <= left + c }
            // A row read in full is not a tail: its own text decides it.
            if fresh.contains(where: { $0.readableLabel || $0.hasValue || $0.rawStartCouldContinue == false || $0.box.width > 8 * c }) { continue }
            // In a form, a standalone value aligned beside a repeated
            // label column does not imply an unread wrap in that column.
            // Keep actual continuations and inline credentials eligible.
            if fresh.isEmpty, !line.endsInCredential, line.box.minX > left + 8 * c {
                let labels = same.filter {
                    $0.readableLabel && abs($0.box.minX - left) <= c && $0.box.maxX + 2 * c < line.box.minX
                }
                if labels.contains(where: { abs($0.box.midY - line.box.midY) < line.box.height / 2 }),
                   labels.contains(where: { abs($0.box.midY - line.box.midY) > line.box.height }) { continue }
            }
            // The whole row pitch: OCR boxes sit a pixel or two off the glyph cells.
            var tail = CGRect(x: left, y: nextY - pitch / 2, width: 8 * c, height: pitch).intersection(pane)
            if let ink = fresh.first(where: { $0.rawStartCouldContinue == true && $0.box.width <= 8 * c }) {
                tail = tail.intersection(CGRect(x: ink.box.minX, y: tail.minY, width: ink.box.width, height: tail.height))
            }
            // Text read further along the row ends the unread start.
            if !tail.isNull, let next = row.filter({ $0.box.minX > left + c }).map(\.box.minX).min(), next < tail.maxX {
                tail.size.width = max(0, next - tail.minX)
            }
            guard !tail.isNull, !tail.isEmpty else { continue }
            result.append((tail, line.box))
        }
        return result
    }

    /// Merges fragments of one text row (vertical overlap at least half the shorter height, horizontal
    /// gap at most one text height), then pads each box by its text height: 0.4 h left and right,
    /// 0.25 h above and below. Boxes on different rows never merge, so coverage stays line-tight.
    static func mergeRows(_ boxes: [CGRect], aspect: CGFloat, neighbors: [Neighbors] = []) -> [CGRect] {
        var rows = boxes.filter { !$0.isNull && !$0.isEmpty }
        var merged = true
        while merged {
            merged = false
            outer: for i in rows.indices {
                for j in rows.indices where j > i {
                    let a = rows[i], b = rows[j]
                    let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                    let gap = max(a.minX, b.minX) - min(a.maxX, b.maxX)
                    guard overlap >= 0.5 * min(a.height, b.height), gap <= max(a.height, b.height) * aspect else { continue }
                    rows[i] = a.union(b)
                    rows.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        return rows.map { box in
            let padded = box.insetBy(dx: -0.4 * box.height * aspect, dy: -0.25 * box.height)
            var left = padded.minX, right = padded.maxX
            for n in neighbors where n.value.midY > box.minY && n.value.midY < box.maxY {
                if let edge = n.left, abs(n.value.minX - box.minX) < 1e-7 { left = max(left, min(edge, box.minX)) }
                if let edge = n.right, abs(n.value.maxX - box.maxX) < 1e-7 { right = min(right, max(edge, box.maxX)) }
            }
            return CGRect(x: left, y: padded.minY, width: right - left, height: padded.height).intersection(unit)
        }
    }
}
