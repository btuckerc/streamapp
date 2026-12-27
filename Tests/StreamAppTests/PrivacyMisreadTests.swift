import CoreGraphics
import Foundation
import Testing
@testable import StreamApp

/// What fast OCR read on rendered screens (`bench/screens`) of made-up keys that then stayed on stream.
struct PrivacyMisreadTests {
    private let detector = SensitiveTextDetector()

    @Test(arguments: [
        // `_` read as a space.
        ("npm FAKEHH5nztrlzLw31455X39y19uDWf NxdJJtrlYq", "npm"), ("npm FAKEF j 546FPN7SqCfZilcMlh4PnDF8qWTutH", "npm"),
        ("hf FAKElmiAIyvzAqzxHQwnLSf ikdtr18YQIXyE", "hf"), ("live 667972410 FAKEH83Mlu jF4QoG3Lpadf cgbWtvhI", "live"),
        // A letter dropped, symbols read inside the key, `://` misread, dashes dropped.
        ("AIzaFAKEv5xDkj4oGRFSV708zbg7 G4YhmP069", "AIza"),
        ("bk-iJrc j-F4KE<ciKVZE2ACiyQDIHYL6]YBOD4qVI'QYlihuGn8C3DlQQrziJclI=ki'JbLZQ3BGFTrISCRnvR105LiiriD", "bk"),
        ("CI sk-FAKESip,.OlIUc3 jACUI)bx jMb9t6aOlxvLOzJf4wl)J71ABx64wW8RI", "sk-"),
        ("postgres'.Ilapp'.FAKEw36h5iU46zNzBvAw@db.example.com.'5432lapp", "postgres"),
        ("-BEGIN OPENSSH PRIVATE KEY-", "BEGIN"),
    ]) func hidesAMisreadKeyFromItsStart(line: String, from: String) throws {
        #expect(PrivacyPrefilter.shared.needsCheck(line))
        let found = detector.localizedOCRRanges(in: line, hidesPersonalInfo: false)
        #expect(found.endsInCredential)
        let start = try #require(found.ranges.map(\.lowerBound).min())
        #expect(start <= line.range(of: from)!.lowerBound)
    }

    @Test func leavesOrdinaryLinesAlone() {
        for line in ["npm ERR! peerOptional typescript@5 from the project", "npm warn deprecated inflight@1.0.6 This module is not supported",
                     "live 1200 viewers and 34 new followers today", "hf download Qwen 7B Instruct to the models folder",
                     "postgres:16@sha256:9049cbbfe38830c3a8ef49321709529", "begin a private key rotation", "-END OPENSSH PRIVATE KEY-",
                     "const total = items.map<Item>(x => x.price * 1.2)", "it's 40% faster than last year's build"] {
            #expect(detector.localizedOCRRanges(in: line, hidesPersonalInfo: false).ranges.isEmpty, "\(line)")
        }
    }

    @Test func aLabelMayEndInAMisreadColon() {
        #expect(detector.secretLabelRange(in: "apiKey'.") != nil)
        #expect(PrivacyPrefilter.shared.needsCheck("apiKey'."))
        #expect(PrivacyScanner.isReadableLabel("New token'."))
    }

    /// Boxes read in an editor with rows 1.6 times the font size.
    @Test func aPrivateKeysHeaderReachesItsFirstRow() {
        typealias Line = PrivacyScanner.OCRLine
        func row(_ y: Double, _ width: Double) -> CGRect { CGRect(x: 0.02, y: y, width: width, height: 0.03) }
        var header = Line(box: row(0.60, 0.3), secret: row(0.60, 0.3), endsInCredential: true)
        let body = Line(box: row(0.532, 0.6), continuations: [row(0.532, 0.6)]), apart = Line(box: row(0.50, 0.6), continuations: [row(0.50, 0.6)])
        #expect(PrivacyScanner.contextualRedactions([header, body], aspect: 1).isEmpty)
        header.opensPrivateKey = true
        #expect(PrivacyScanner.contextualRedactions([header, body], aspect: 1) == [body.box])
        #expect(PrivacyScanner.contextualRedactions([header, apart], aspect: 1).isEmpty)
    }
}
