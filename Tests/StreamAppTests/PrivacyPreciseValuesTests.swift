import Foundation
import Testing
@testable import StreamApp

struct PrivacyPreciseValuesTests {
    private let detector = SensitiveTextDetector()

    @Test func capturesValuesWithoutPromptOrStatus() {
        for (line, expected) in [
            ("Your verification code is 156370. Do not share it.", ["156370"]),
            ("944 283 is your login code.", ["944 283"]),
            ("Use 349721 as your sign-in code.", ["349721"]),
            ("To confirm your email, enter 941620.", ["941620"]),
            ("Meeting passcode: Dztv8Kue Join", ["Dztv8Kue"]),
            ("Keypad code: 7745 Press enter", ["7745"]),
            ("One-time password: 548872 Copy", ["548872"]),
            ("Access code: 481 258 502 Reset", ["481 258 502"]),
            ("Invitation code: ABCD-TEQP Share", ["ABCD-TEQP"]),
            ("Recoveiy code: G3WH - XD47- 93PG Copy", ["G3WH - XD47- 93PG"]),
            ("Recovery code: KXMF 39TU 76GZ Copy", ["KXMF 39TU 76GZ"]),
            ("export KEY_API_KEY=sk- pro j- XYTWXrFvR jL23TOiy", ["sk- pro j- XYTWXrFvR jL23TOiy"]),
            ("Client secret GOCSPX-5432ABCDEFGH9876 Active", ["GOCSPX-5432ABCDEFGH9876"]),
            ("App password F7jQ xfAa YH23 DQ3s Revoke", ["F7jQ xfAa YH23 DQ3s"]),
            ("WPA2 passphrase xr52h_kH4rT Show", ["xr52h_kH4rT"]),
            ("env SMTP PASS=quiet.Cloud!4", ["quiet.Cloud!4"]),
            ("🌐 export TOKEN=abc API_KEY=xyz MODE=debug", ["abc", "xyz"]),
            (#"{"password":"a, b \" c; # d","mode":"fast","token":"abc"}"#, [#"a, b \" c; # d"#, "abc"]),
            ("SAS_TOKEN=sv=2024&sr=b&sig=A9%2Babcd%3D", ["sv=2024&sr=b&sig=A9%2Babcd%3D"]),
            ("DB_PASSWORD=duck&river=LongBlueTree", ["duck&river=LongBlueTree"]),
            ("Password='keep spaces; # even here' --retry 1", ["keep spaces; # even here"]),
            ("token='unterminated argument # more", ["unterminated argument # more"]),
            ("URL=redis://agent:Candle@light@cache:6379/0", ["Candle@light"]),
            ("https://test.dev/invite?token=AZ6R8n&campaign=ref", ["AZ6R8n"]),
            ("Server=db;UID=alice;Password=Meadow93!;Database=app", ["Meadow93!"]),
            ("Cookie: sid=9c12007eaa; theme=dark", ["9c12007eaa"]),
            ("$ curl -u guest:test123! https://test.dev", ["test123!"]),
            ("curl -u 'dev:one two' --quiet", ["one two"]),
            (#"Password: 7"BlueTree945!z"#, [#"7"BlueTree945!z"#]),
            ("API_KEY=Rip'ple34 # sample", ["Rip'ple34"]),
            (#"Password: "alpha"bravo1""#, [#"alpha"bravo1""#]),
            ("Password: correct horse battery staple", ["correct horse battery staple"]),
            ("sshpass -p -Abc1234 ssh host", ["-Abc1234"]),
            ("Password: amber4 river stone # notes", ["amber4 river stone"]),
            ("https://test.dev/?token=uQ4e Jrpzk7&view=compact", ["uQ4e Jrpzk7"]),
            ("Passphrase=correct horse battery staple # word list", ["correct horse battery staple"]),
            ("mysql -u owner -pMyFancySecret production", ["MyFancySecret"]),
            ("https://test.dev/?token=violet&token=amber", ["violet", "amber"]),
            ("Server=db;Password=violet;User=dev;Password=amber", ["violet", "amber"]),
            ("curl -u demo@example.test:violet", ["violet"]),
            (#"curl -u domain\user:violet"#, ["violet"]),
            ("redis-cli -a Blue4KTeh6 ping", ["Blue4KTeh6"]),
            ("git -c 'Authorization: Bearer 0AbcDefgh456' fetch", ["0AbcDefgh456"]),
            ("Authorization.. Bea re r x67ghD1j j KyUXI3h0", ["x67ghD1j j KyUXI3h0"]),
            ("export ACCESS TOKExgho Ja54U8wMpGTUxfs Tx3Bv68P", ["gho Ja54U8wMpGTUxfs Tx3Bv68P"]),
            ("API key: q8JU3 r9Rr1PL8 # status", ["q8JU3 r9Rr1PL8"]),
        ] {
            #expect(PrivacyPrefilter.shared.needsCheck(line), "\(line)")
            #expect(detector.preciseValues(in: line).map { String(line[$0]) } == expected, "\(line)")
        }
    }

    @Test func splitSegmentsRetainTheirCredentialContext() {
        for (line, expected) in [
            ("mysql.. //read er .. PurpleFox0123@db. internal", "PurpleFox0123"),
            ("Yourverification code is 824317. OK", "824317"),
            ("Bearer eyJabcde9. eyJvwxyz1. C42u_X1 Keep", "eyJabcde9. eyJvwxyz1. C42u_X1"),
            ("Login password is River6 LDPqr7. Thanks", "River6 LDPqr7."),
            ("Backup code: qYdf4tPn03as6Dze8 Copy", "qYdf4tPn03as6Dze8")
        ] {
            #expect(detector.preciseValues(in: line).map { String(line[$0]) } == [expected], "\(line)")
        }
        let digest = String(repeating: "acbd1234", count: 5)
        #expect(detector.isMetadata("GIT_COMMIT=\(digest)"))
        #expect(detector.isMetadata(#""token_type":"#))
        #expect(!detector.isMetadata("token_type=privateValue"))
        #expect(!detector.isMetadata("PASSWORD_HASH=\(digest)"))
        #expect(!detector.isMetadata("GIT_COMMIT=\(digest) token=secret"))
        #expect(!detector.isMetadata("API_KEY=\(digest)"))
    }

    @Test func separatedColumnsRequireContext() {
        for (cell, code) in [("853 284 15s", "853 284"), ("ab34-de56-3bd1 Copy", "ab34-de56-3bd1")] {
            #expect(detector.preciseValues(in: cell).isEmpty)
            #expect(!detector.codeContext(cell).value)
            #expect(detector.codeValueRange(in: cell).map { String(cell[$0]) } == code)
        }
        for label in ["Your temporary PIN is", "Backup code #12", "Pairing code", "Recovery code 8", "Team invite code"] {
            #expect(detector.codeContext(label).label, "\(label)")
        }
        #expect(!detector.codeContext("Order code 11").label)
        #expect(!detector.codeContext("Recovery code 345678").label)
        #expect(detector.codeContext("39180-52849").value)
        #expect(PrivacyScanner.isReadableLabel("Storage encryption key"))
        #expect(PrivacyScanner.isReadableLabel("Coordinator admin key"))
        for field in ["Router pre-shared key'.", "Admin key", "DEPLOY_KEY="] {
            #expect(PrivacyPrefilter.shared.needsCheck(field))
            #expect(detector.secretLabelRange(in: field) != nil)
        }
        for label in ["env:SMTP PASS", "Access key ID", "settings[ DB PASSWORD' I", "settings[ API KEY ]"] {
            #expect(detector.secretLabelRange(in: label) != nil, "\(label)")
            #expect(detector.preciseValues(in: label).isEmpty, "\(label)")
        }
    }

    @Test func distinguishesTheOwnerFromTheCredential() {
        for label in ["Password for volunteer42", "Access token for worker-id", "Mail password for billing"] {
            #expect(detector.preciseValues(in: label).isEmpty)
            #expect(detector.secretLabelRange(in: label) != nil)
            #expect(PrivacyScanner.isReadableLabel(label[...]))
        }
        for (line, expected) in [("Password: for someone", "for someone"),
                                 ("Password for staff: Spring33", "Spring33"),
                                 ("password=for", "for")] {
            #expect(detector.preciseValues(in: line).map { String(line[$0]) } == [expected])
        }
    }

    @Test func separatesNamedCredentialsFromCompleteAssignments() {
        for (text, expected) in [
            ("Password for Robin Green: morning sun 58", "morning sun 58"),
            ("Recovery code for Sam Wood: 3951-7195", "3951-7195"),
            ("Backup code for Morgan Case 8921-9354", "8921-9354"),
            ("Password: for Robin Green", "for Robin Green"),
            ("PASSWoRD = (office3@example.net)", "(office3@example.net)")
        ] {
            #expect(detector.preciseValues(in: text).map { String(text[$0]) } == [expected])
        }
        #expect(detector.hasOwnerLabel("Recovery code for Alex Waters"))
        #expect(detector.isAnnotatedField("Client secret (tech37@example.net)"))
        #expect(detector.hasBracketedAddress("Client secret (tech37@example.net)"))
        #expect(!detector.hasBracketedAddress("Password - summer2026"))
        #expect(!detector.isAnnotatedField("Password: (tech37@example.net)"))
    }

    @Test func annotationNeedsIndependentValuesAndRespectsPersonalInformation() {
        func pair(_ y: CGFloat, canReplace: Bool) -> [PrivacyScanner.OCRRecord] {
            var name = PrivacyScanner.OCRLine(box: CGRect(x: 0.05, y: y, width: 0.36, height: 0.03))
            name.annotated = true
            var payload = PrivacyScanner.OCRLine(box: CGRect(x: 0.6, y: y, width: 0.18, height: 0.03))
            payload.plausibleValue = true
            return [.init(line: name, matches: [name.box], replaceableHeading: canReplace),
                    .init(line: payload, matches: [])]
        }
        let heading = CGPoint(x: 0.2, y: 0.41), value = CGPoint(x: 0.7, y: 0.41)
        let first = pair(0.4, canReplace: true)
        #expect(PrivacyScanner.redactions(first, aspect: 1).contains { $0.contains(heading) })
        let masks = PrivacyScanner.redactions(first + pair(0.5, canReplace: false), aspect: 1)
        #expect(masks.contains { $0.contains(value) })
        #expect(!masks.contains { $0.contains(heading) })
        #expect(masks.contains { $0.contains(CGPoint(x: 0.2, y: 0.51)) })
    }

    @Test func skipsNonCredentialCountersAndProse() {
        for line in ["Order number 345678", "status code: 401", "ssh -p 2200 server", "mysql -P 3306",
                     "token count: 430", "users: 12 | max_tokens: 8192 | set new password",
                     "TOKEN COUMT=125", "change password instructions", "Last password change October 15",
                     "password policy: 10 characters", "security code required", "PIN this message",
                     "npm install typescript", "hf download Qwen 7B", "session timeout: 240"] {
            #expect(detector.preciseValues(in: line).isEmpty, "\(line)")
            #expect(detector.localizedOCRRanges(in: line, hidesPersonalInfo: false).ranges.isEmpty, "\(line)")
        }
    }
}
