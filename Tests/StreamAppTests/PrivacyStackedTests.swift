import Foundation
import Testing
@testable import StreamApp

struct PrivacyStackedTests {
    typealias Line = PrivacyScanner.OCRLine

    private let name = CGRect(x: 0.08, y: 0.75, width: 0.13, height: 0.025)
    private var field: CGRect { name.offsetBy(dx: 0.01, dy: -0.07) }

    @Test func alignedFieldsAcrossColumnsLeaveUnrelatedColumnVisible() {
        let other = name.offsetBy(dx: 0.32, dy: 0)
        let code = field.offsetBy(dx: 0.32, dy: -0.004)
        let lines = [
            Line(box: name, labelBox: name, readableLabel: true),
            Line(box: other, codeLabel: true),
            Line(box: name.offsetBy(dx: 0.64, dy: 0)),
            Line(box: field, plausibleValue: true),
            Line(box: code, codeValue: true),
            Line(box: field.offsetBy(dx: 0.64, dy: 0), codeValue: true)
        ]
        let hidden = PrivacyScanner.contextualRedactions(lines, aspect: 1)
        #expect(hidden.count == 2)
        #expect(hidden.contains(field))
        #expect(hidden.contains(code))
    }

    @Test func stackedFieldsNeedAnAlignedPeerAndAnUnobstructedValue() {
        let other = name.offsetBy(dx: 0.32, dy: 0)
        let code = field.offsetBy(dx: 0.32, dy: 0)
        let lines = [
            Line(box: name, codeLabel: true), Line(box: other, codeLabel: true),
            Line(box: field, codeValue: true), Line(box: code, codeValue: true)
        ]
        let caption = Line(box: name.offsetBy(dx: 0, dy: -0.035), isProse: true)
        #expect(!PrivacyScanner.contextualRedactions(lines + [caption], aspect: 1).contains(field))
        var displaced = lines
        displaced[3].box = code.offsetBy(dx: 0, dy: -0.03)
        #expect(!PrivacyScanner.contextualRedactions(displaced, aspect: 1).contains(field))
        var split = lines
        split[0].pane = CGRect(x: 0, y: 0.73, width: 1, height: 0.27)
        split[2].pane = CGRect(x: 0, y: 0, width: 1, height: 0.72)
        #expect(!PrivacyScanner.contextualRedactions(split, aspect: 1).contains(field))
    }
}
