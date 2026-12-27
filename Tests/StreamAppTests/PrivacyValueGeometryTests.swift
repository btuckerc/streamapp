import Foundation
import Testing
@testable import StreamApp

struct PrivacyValueGeometryTests {
    @Test func onlyLegibleOperatorsSeparateValues() {
        for (line, expected) in [
            ("CLIENT_SECRET=abc==", "abc=="),
            ("aws_secret_access_key = 4F26", " 4F26"),
            (#""api_key": "abc=def""#, #" "abc=def""#),
            ("AUTHORIZATION: Basic XYZ", " XYZ"),
            ("--password alpha", " alpha"),
            ("-_passwoId alpha", " alpha"),
            ("- passwo rd alpha", " alpha"),
            ("cloud API KEY.. alpha", " alpha"),
            ("token.' alpha", " alpha"),
            ("APP CLIENT SECRET'. alpha", " alpha"),
            ("Authorization.. Bea rer abc1234", " abc1234"),
            ("DB PASSWORD=sOmE ] 456", "sOmE ] 456")
        ] {
            let match = line[...]
            #expect(PrivacyScanner.valueRange(in: match).map { String(match[$0]) } == expected)
        }
        for line in ["redis://:synth@example.org", "ghp_AAAAAAAAAAAAAAAAAAAAAAA=",
                     "API_KEY-12345678==", "token= ", "password://user:test@host", "password-noisy12345"] {
            #expect(PrivacyScanner.valueRange(in: line[...]) == nil)
        }
        #expect(PrivacyScanner.isReadableLabel("DB PASSWORD"[...]))
        #expect(!PrivacyScanner.isReadableLabel("password-abcdef"[...]))
    }

    @Test func independentRowsAndColumnsAreNotWraps() {
        typealias Line = PrivacyScanner.OCRLine
        let label = CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.03)
        let below = label.offsetBy(dx: 0, dy: -0.04)
        let prompt = Line(box: label, labelBox: label, readableLabel: true, prompt: true)
        let token = Line(box: below, continuations: [below])
        #expect(PrivacyScanner.contextualRedactions([prompt, token], aspect: 1).isEmpty)
        let open = Line(box: label, secret: label, endsInCredential: true)
        let field = Line(box: below, continuations: [below], startsNewField: true)
        #expect(PrivacyScanner.contextualRedactions([open, field], aspect: 1).isEmpty)
        let other = Line(box: label.offsetBy(dx: 0.25, dy: 0), isProse: true)
        #expect(PrivacyScanner.contextualRedactions([open, other], aspect: 1).isEmpty)
        let close = Line(box: label.offsetBy(dx: 0.21, dy: 0), isProse: true)
        #expect(!PrivacyScanner.contextualRedactions([open, close], aspect: 1).isEmpty)
    }

    @Test func separateLabelStaysVisibleAndPointerGapIsCovered() {
        typealias Line = PrivacyScanner.OCRLine
        let label = CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.03)
        let name = Line(box: label, labelBox: label, readableLabel: true)
        let value = CGRect(x: 0.34, y: 0.5, width: 0.3, height: 0.03)
        let fragment = CGRect(x: 0.66, y: 0.5, width: 0.1, height: 0.03)
        let visible = CGRect(x: 0.77, y: 0.5, width: 0.1, height: 0.03)
        let lines = [name, Line(box: value), Line(box: fragment), Line(box: visible, startsNewField: true)]
        let boxes = PrivacyScanner.contextualRedactions(lines, aspect: 1)
        #expect(boxes.count == 2)
        #expect(boxes.first?.minX == label.maxX)
        #expect(boxes.last?.minX == value.maxX)
        #expect(boxes.last?.maxX == fragment.maxX)
        let wrap = CGRect(x: 0.1, y: 0.46, width: 0.12, height: 0.03)
        let tail = Line(box: wrap, continuations: [wrap])
        #expect(PrivacyScanner.contextualRedactions([name, tail], aspect: 1) == [wrap])
    }
}
