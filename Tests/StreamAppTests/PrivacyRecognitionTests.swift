import Foundation
import Testing
@testable import StreamApp

struct PrivacyRecognitionTests {
    private let detector = SensitiveTextDetector()

    @Test func structuredFieldsStayIndependent() {
        for (line, expected) in [
            ("TOKEN=ab+c/d== # shown", ["TOKEN=ab+c/d=="]),
            ("🔧 password=ab;c,#d --verbose", ["password=ab;c,#d"]),
            ("export API_KEY=alpha MODE=debug CLIENT_SECRET=beta; retry", ["API_KEY=alpha", "CLIENT_SECRET=beta"]),
            ("$ OPENROUTER API_KEY=sk-or-v1-9fQ29fQ2 # local", ["OPENROUTER API_KEY=sk-or-v1-9fQ29fQ2"]),
            (#"{"password":"a, b \" c; # d","mode":"fast","token":"abc"}"#, [#"password":"a, b \" c; # d""#, #"token":"abc""#]),
            ("tool --password 'one; # two' --port 1234", ["--password 'one; # two'"]),
            ("TOKEN=abc; API KEY=xyz # local", ["TOKEN=abc", "API KEY=xyz"]),
            ("tool --password test123 --port 1234", ["--password test123"]),
            ("DB_PASSWORD='alpha beta' status: shown", ["DB_PASSWORD='alpha beta'"]),
            ("password=abc; email=ada@example.org", ["password=abc"]),
        ] {
            let found = detector.localizedOCRRanges(in: line, hidesPersonalInfo: false)
            #expect(found.ranges.map { String(line[$0]) } == expected, "\(line)")
            #expect(!found.endsInCredential, "\(line)")
        }
    }

    @Test func noisyOperatorsAndFragmentedProviderPrefixes() {
        for line in ["curl -_password randomWord -_timeout 2", "APP_API_KEY.. aBcd90123x", "ACCESS KEY'. xHwI2nQ8e",
                     "sk live aBC34de 77898iRE", "- passwo rd myValue", "xoxp-aa0000000-aaaa000000000", "x0xb-abc000000-abc0000000"] {
            #expect(!detector.localizedOCRRanges(in: line, hidesPersonalInfo: false).ranges.isEmpty, "\(line)")
            #expect(PrivacyPrefilter.shared.needsCheck(line))
        }
        let mixed = "max_tokens: 4096 token=abC123"
        #expect(!detector.localizedOCRRanges(in: mixed, hidesPersonalInfo: false).ranges.isEmpty)
    }

    @Test func noisyAndSplitValuesRemainCovered() {
        for line in ["ghp " + String(repeating: "xyZ", count: 8), "Authorization: Basic dGVzdDox",
                     "redis://:synth@localhost", "DB_PASSphrase=abc", "sk test " + String(repeating: "s7", count: 8),
                     "glpat-" + String(repeating: "ab", count: 10), "api_key=abc ] xyZ123 89",
                     "password=hi # comment token=abc", "password='one; # two"] {
            let found = detector.localizedOCRRanges(in: line, hidesPersonalInfo: false)
            #expect(found.endsInCredential, "\(line)")
            #expect(found.ranges.last?.upperBound == line.endIndex, "\(line)")
        }
    }

    @Test func metadataAndIndependentFieldsDoNotExtendACredential() {
        for text in ["max_tokens: 4096", "[2026-12-27 10:22:33] started", "TRACE_TOKEN_COUNT=123", "tokenizer: active", "TOKEN LIMIT=14000", "password_policy=enabled"] {
            #expect(detector.localizedOCRRanges(in: text, hidesPersonalInfo: true).ranges.isEmpty)
        }
        let secret = CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.03)
        let next = CGRect(x: 0.31, y: 0.3, width: 0.2, height: 0.03)
        for field in ["--verbose", "# local", "MODE=test"] {
            let lines = [
                PrivacyScanner.OCRLine(box: secret, secret: secret, endsInCredential: true),
                PrivacyScanner.OCRLine(box: next, startsNewField: detector.startsNewField(field)),
            ]
            #expect(PrivacyScanner.contextualRedactions(lines, aspect: 1).isEmpty)
        }
        #expect(!detector.startsNewField("bW9yZQ=="))
    }

    @Test func lowercasePrefixSurvivesAnOCRSpace() {
        let line = "whsec " + "Nj2i6tCU7JkjgyUCL74R7nRnPOfVVxMB"
        let found = detector.localizedOCRRanges(in: line, hidesPersonalInfo: false)
        #expect(found.ranges.map { String(line[$0]) } == [line])
    }

    @Test func keepsEmbeddedAssignmentsAndSignedQueryParameters() {
        for line in ["SAS_TOKEN=sv=2023-11-03&sr=b&sig=Abcdefghi%2BJKLMNopqrtuv%2Fghijklmn%2BAbcdEfghi%3D",
                     "DB_PASSWORD=duck&river=LongBlueTree", "TOKEN=a,b=c;d=e", "MAIL_PASS=x9a1"] {
            let result = detector.localizedOCRRanges(in: line, hidesPersonalInfo: false)
            #expect(result.ranges.map { String(line[$0]) } == [line])
        }
    }

    @Test func codesRequireCredentialContextAndHideOnlyTheValue() {
        for (text, value) in [("Verification code: 445 832 expires soon", "445 832"), ("PIN 0451", "0451"),
                              ("Recovery code: A2BD-4567-CD12", "A2BD-4567-CD12"),
                              ("curl --user alice:words! url", "words!"), ("sqlcmd -U dev -P ax!3 -d db", "ax!3")] {
            #expect(detector.explicitValues(in: text).map { String(text[$0]) } == [value])
        }
        for text in ["status code: 200", "port: 9090", "ssh -p 2222 host", "123456", "pin this"] {
            #expect(detector.explicitValues(in: text).isEmpty)
        }
        typealias Line = PrivacyScanner.OCRLine
        let name = CGRect(x: 0.1, y: 0.3, width: 0.12, height: 0.04)
        let digits = name.offsetBy(dx: 0.3, dy: 0)
        let lines = [Line(box: name, codeLabel: detector.codeContext("Backup code").label),
                     Line(box: digits, codeValue: detector.codeContext("101090").value)]
        #expect(PrivacyScanner.contextualRedactions(lines, aspect: 1) == [digits])
    }

    @Test func wideGuttersNeedCorroboratingRows() {
        typealias Line = PrivacyScanner.OCRLine
        var lines: [Line] = [], values: [CGRect] = []
        for i in 0..<3 {
            let label = CGRect(x: 0.05, y: 0.8 - Double(i) * 0.15, width: 0.15, height: 0.04)
            let value = label.offsetBy(dx: 0.4, dy: 0).insetBy(dx: -0.03, dy: 0)
            lines += [Line(box: label, labelBox: label, readableLabel: true),
                      Line(box: value, rawStartCouldContinue: true)]
            values.append(value)
        }
        #expect(PrivacyScanner.contextualRedactions(Array(lines.prefix(4)), aspect: 1).isEmpty)
        #expect(PrivacyScanner.contextualRedactions(lines, aspect: 1) == values)
        lines[5].startsNewField = true
        #expect(PrivacyScanner.contextualRedactions(lines, aspect: 1).isEmpty)
        #expect(detector.secretLabelRange(in: "settings[ API KEY ]") != nil)
    }

    @Test func disjointWindowsDoNotShareAValueOrWrap() {
        typealias Line = PrivacyScanner.OCRLine
        let left = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let right = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        let label = CGRect(x: 0.2, y: 0.4, width: 0.29, height: 0.04)
        let value = CGRect(x: 0.51, y: 0.4, width: 0.3, height: 0.04)
        let name = Line(box: label, labelBox: label, pane: left)
        let other = Line(box: value, pane: right)
        #expect(PrivacyScanner.contextualRedactions([name, other], aspect: 1).isEmpty)
        let open = Line(box: label, secret: label, endsInCredential: true, pane: left)
        #expect(PrivacyScanner.contextualRedactions([open, other], aspect: 1).isEmpty)
        let below = label.offsetBy(dx: 0, dy: -0.05)
        let bottom = CGRect(x: 0, y: 0, width: 0.5, height: 0.4)
        let top = CGRect(x: 0, y: 0.4, width: 0.5, height: 0.6)
        let seed = Line(box: label, secret: label, endsInCredential: true, pane: top)
        let wrapped = Line(box: below, continuations: [below], pane: bottom)
        #expect(PrivacyScanner.contextualRedactions([seed, wrapped], aspect: 1).isEmpty)
    }
}

extension PrivacyRecognitionTests {
    @Test func fastPathPreservesCredentialAndLabelMatches() {
        let filter = PrivacyPrefilter.shared
        #expect(!filter.needsCheck("Build finished in 12 ms"))
        let roots = ["API_KEY", "8pi k&y", "PASSWORD", "passphrase", "pwd", "private-key",
                     "account_token", "secret", "auth_token", "stream-key", "signingKey", "access-key"]
        let seeds = ["SG." + String(repeating: "t", count: 22) + "." + String(repeating: "4Z", count: 20),
                     "github pat " + String(repeating: "a", count: 24), "ghp_" + String(repeating: "v", count: 35), "live_123456_abcdefghijklmn",
                     "Authorization: Basic dGVzdDox", "Bearer longMixedHeader",
                     "a@b.example", "718 555 0100", "4111-1111-1111-1111",
                     "sk-live-noisytokenwith42", "-----BEGIN PRIVATE KEY-----",
                     "https://demo:hunter@localhost", "AI" + "za" + String(repeating: "K", count: 35),
                     "eyJhi.eyJthere.signature", "xoxb-" + String(repeating: "a", count: 24),
                     "glpat-AbcDEF1234567890", String(repeating: "3eC45xRA", count: 6)]
        for sample in roots + roots.map({ $0 + "=p9a" }) + seeds {
            for index in sample.indices {
                var line = sample
                line.insert(" ", at: index)
                for variant in [line, line.lowercased(), line.uppercased()] where !filter.needsCheck(variant) {
                    #expect(detector.secretLabelRange(in: variant) == nil)
                    #expect(detector.localizedOCRRanges(in: variant, hidesPersonalInfo: true).ranges.isEmpty)
                }
            }
            #expect(filter.needsCheck(sample))
        }
    }
}
