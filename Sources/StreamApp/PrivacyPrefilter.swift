import Foundation

/// Negative-only OCR fast path. Every labelled or provider rule must have a stem here.
/// The URL and mail rules require "@". Bare entropy and numeric patterns take their
/// own paths. Unknown encodings go directly through the full detector.
struct PrivacyPrefilter {
    static let shared = PrivacyPrefilter()
    private var letters = [UInt128](repeating: 0, count: 128)
    private var starts: UInt128 = 0, ends: UInt128 = 0

    private init() {
        // Shift-And over short prefixes, ignoring whitespace and label separators.
        // Include every symbol the OCR variants can turn into one of these letters.
        let substitutions: [Character: String] = ["a": "83@", "i": "1l", "e": "&", "s": "$5", "o": "0",
                                                 "l": "1|!", "x": "&@$|!()[]{}<'%"]
        var offset = 0
        for stem in ["ap", "sec", "tok", "pas", "pwd", "acc", "pr", "ad", "de", "str", "sig",
                     "ak", "asi", "gh", "gi", "sk", "rk", "xo", "ht", "ai", "sg", "ey", "aut",
                     "bea", "gl", "np", "hf", "liv", "pi", "pu", "cv", "otp", "wi", "rec", "enc", "res", "hos", "se",
                     "sid", "wh", "go", "red", "net", "sql", "mys", "mar", "doc", "az", "ve", "co", "al", "lo"] {
            starts |= 1 << offset
            for letter in stem {
                for c in (String(letter) + letter.uppercased() + (substitutions[letter] ?? "")).utf8 {
                    letters[Int(c)] |= 1 << offset
                }
                offset += 1
            }
            ends |= 1 << (offset - 1)
        }
        precondition(offset <= 128)
    }

    func needsCheck(_ text: String) -> Bool {
        var state: UInt128 = 0, digits = 0, run = 0, dashes = 0
        var followsDash = false
        for c in text.utf8 {
            if c >= 127 || c == 64 || (c < 32 && c != 9) { return true }
            if (48...57).contains(c) {
                digits += 1
                if digits >= 9 { return true }
            }
            if c == 32 || c == 9 { run = 0; continue }
            run += 1
            if run >= 32 { return true }
            // A damaged chat-token prefix is accepted only with two
            // dash-separated payloads, even after removing OCR whitespace.
            if c == 45 {
                dashes += 1
                followsDash = true
                if dashes >= 2 && text.utf8.count >= 24 { return true }
                continue
            }
            if c == 95 { continue }
            if followsDash && c == 117 { return true } // -u, --user
            followsDash = false
            state = ((state << 1) | starts) & letters[Int(c)]
            if state & ends != 0 { return true }
        }
        return false
    }
}
