import Foundation
import Testing
@testable import StreamApp

struct PrivacyNeighborTests {
    typealias Line = PrivacyScanner.OCRLine

    @Test func neighboringInkLimitsPaddingWithoutCuttingIntoTheValue() throws {
        let value = CGRect(x: 0.3, y: 0.5, width: 0.3, height: 0.05)
        let edges = PrivacyScanner.Neighbors(value: value, left: 0.295, right: 0.608)
        let box = try #require(PrivacyScanner.mergeRows([value], aspect: 1, neighbors: [edges]).first)
        #expect(box.contains(value))
        #expect(abs(box.minX - 0.295) < 1e-6)
        #expect(abs(box.maxX - 0.608) < 1e-6)
        let overlapping = PrivacyScanner.Neighbors(value: value, left: 0.31, right: 0.59)
        let protected = try #require(PrivacyScanner.mergeRows([value], aspect: 1, neighbors: [overlapping]).first)
        #expect(protected.contains(value))
    }

    @Test func valueBelowAFormLabelNeedsAnUnobstructedSamePane() {
        let name = CGRect(x: 0.2, y: 0.6, width: 0.12, height: 0.03)
        let field = name.offsetBy(dx: 0.02, dy: -0.08)
        var label = Line(box: name, labelBox: name, readableLabel: true)
        var value = Line(box: field, plausibleValue: true)
        #expect(PrivacyScanner.contextualRedactions([label, value], aspect: 1) == [field])
        let caption = Line(box: name.offsetBy(dx: 0, dy: -0.04))
        #expect(PrivacyScanner.contextualRedactions([label, caption, value], aspect: 1).isEmpty)
        label.pane = CGRect(x: 0, y: 0.58, width: 1, height: 0.4)
        value.pane = CGRect(x: 0, y: 0, width: 1, height: 0.57)
        #expect(PrivacyScanner.contextualRedactions([label, value], aspect: 1).isEmpty)
    }

    @Test func separateCodeDoesNotIncludeTimer() {
        let name = CGRect(x: 0.2, y: 0.6, width: 0.12, height: 0.03)
        let full = CGRect(x: 0.4, y: 0.6, width: 0.3, height: 0.03)
        let digits = CGRect(x: 0.4, y: 0.6, width: 0.14, height: 0.03)
        let code = Line(box: full, leadingCode: digits)
        #expect(PrivacyScanner.contextualRedactions([code], aspect: 1).isEmpty)
        #expect(PrivacyScanner.contextualRedactions([Line(box: name, codeLabel: true), code], aspect: 1) == [digits])
    }

    @Test func wideGuttersWithTwoRowsNeedIndependentTokenEvidence() {
        let name = CGRect(x: 0.1, y: 0.7, width: 0.12, height: 0.03)
        let field = CGRect(x: 0.6, y: 0.7, width: 0.22, height: 0.03)
        let other = name.offsetBy(dx: 0, dy: -0.12)
        let second = field.offsetBy(dx: 0, dy: -0.12)
        var rows = [Line(box: name, labelBox: name, readableLabel: true),
                    Line(box: field, plausibleValue: true),
                    Line(box: other, labelBox: other, readableLabel: true),
                    Line(box: second, rawStartCouldContinue: true)]
        #expect(PrivacyScanner.contextualRedactions(rows, aspect: 1).isEmpty)
        rows[3].plausibleValue = true
        #expect(PrivacyScanner.contextualRedactions(rows, aspect: 1) == [field, second])
    }

    @Test func independentFieldRowsAreNotContinuations() {
        let name = CGRect(x: 0.1, y: 0.7, width: 0.12, height: 0.03)
        let value = CGRect(x: 0.4, y: 0.7, width: 0.22, height: 0.03)
        let date = value.offsetBy(dx: 0, dy: -0.045)
        let title = name.offsetBy(dx: 0, dy: -0.045)
        let rows = [Line(box: name), Line(box: value, secret: value, endsInCredential: true),
                    Line(box: title), Line(box: date, continuations: [date])]
        #expect(PrivacyScanner.contextualRedactions(rows, aspect: 1).isEmpty)
    }
}
