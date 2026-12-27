import Foundation

struct SensitiveTextDetector {
    // Token counters and tokenizer settings often sit next to actual credentials.
    // Only rule out exact metadata suffixes. A following "_KEY", for instance,
    // still needs the normal checks, and a token-shaped value matches on its own.
    private static let credentialName = #"(?:api[_-]?key|secret|token(?!s["']?\s*[:=]\s*[0-9]+(?:\s|[,;}]|$))(?!(?:izer|ization|s?[_-]?(?:count|limit|budget|usage|length|type))(?=["']?\s*[:=]|$))|password(?![_-]?(?:strength|policy|length)(?=["']?\s*[:=]|$))|passwd|pwd|passphrase|(?<=[_-])pass\b|(?:access|private|stream|signing)[_-]?key)"#
    private static let privateKeyHeader = "BEGIN ?(?:RSA|EC|OPENSSH|DSA|PGP)? ?PRIVATE ?KEY"
    private static let credentials: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"-----BEGIN (?:RSA |EC |OPENSSH |DSA |PGP )?PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END [A-Z ]+PRIVATE KEY(?: BLOCK)?-----)?"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bgh[pousr][_\s-][A-Za-z0-9_]{20,}\b|\bgithub[_\s-]pat[_\s-][A-Za-z0-9_]{20,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bsk-(?:proj-)?[A-Za-z0-9_-]{16,}\b|\bsk-ant-[A-Za-z0-9_-]{12,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:sk|rk)[_\s-]?(?:live|test)[_\s-]?[A-Za-z0-9]{12,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bxox[abprs]-[A-Za-z0-9-]{12,}\b|https://hooks\.slack\.com/services/[A-Za-z0-9/_-]+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bAIza[A-Za-z0-9_-]{28,}"#),
        try! NSRegularExpression(pattern: #"\beyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#),
        try! NSRegularExpression(pattern: #"\b(?:Proxy-)?Authorization\s*:\s*(?:Bearer|Basic|Token)\s+\S+|\bBearer\s+[A-Za-z0-9._~+/-]{12,}=*"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b[a-z][a-z0-9+.-]*://[^\s/@:]*:[^\s/@]+@[^\s]+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"(?<!\S)-[-_]?\s*(?:api[-_]key|pass\s*wo\s*[ritl]\s*d|passwd|client[-_]secret|(?:access[-_]|auth[-_])?token)\s+(?!--)\S+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:glpat-[A-Za-z0-9_-]{16,}|npm_[A-Za-z0-9]{24,}|hf_[A-Za-z0-9]{24,})\b"#),
        try! NSRegularExpression(pattern: #"\blive[_ -]\d{4,}[_ -][a-z0-9_-]{12,}"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bSG\.[a-z0-9_-]{16,}\.[a-z0-9_-]{24,}"#, options: [.caseInsensitive]),
        // Fast OCR reads the `_` of a prefix as a space, drops letters, and drops dashes from a header. A bare
        // `npm ` or `hf ` also starts ordinary commands, so its value needs capitals and digits.
        try! NSRegularExpression(pattern: privateKeyHeader),
        try! NSRegularExpression(pattern: #"\b(?:npm|hf) ?(?=(?:[A-Za-z]*\d){2})(?=[a-z0-9]*[A-Z])[A-Za-z0-9]{28,}"#),
        try! NSRegularExpression(pattern: #"\blive ?\d{6,} ?[a-z0-9]{20,}"#, options: [.caseInsensitive]),
        // `://` read as quotes and letters (`postgres'.Ilapp'.pass@host`).
        try! NSRegularExpression(pattern: #"\b(?:postgres(?:ql)?|mysql|mariadb|mongodb|redis|amqps?)(?:\+[a-z]+)?[^\w\s]{1,3}[/Il1|]{2}[^\s@]+@[^\s]+"#, options: [.caseInsensitive]),
        // Vision sometimes drops underscores entirely, or sees a colon as two dots.
        try! NSRegularExpression(pattern: #"\bgh[pousr][A-Za-z0-9_]{20,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bauthoriz[a3]tion[.:'\x{2019} ]+(?:be[a3]\s*r\s*e\s*r|basic|token)\s*\S+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:be[a3]\s*r\s*e\s*r)\s+[A-Za-z0-9._~+/-]{8,}"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"(?<![a-z0-9])[a-z0-9_.-]*(?:\#(credentialName)|(?:api|access|stream|private|signing)[_ -]?k(?:ey|w))(?:[.]['.\x{2019}]|['\x{2019}][.])\s+\S+"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b\#(credentialName)\s+(?=[a-z0-9_/+.-]*\d)[a-z0-9_/+.-]{8,}"#, options: [.caseInsensitive]),
        // Adjacent glyphs can fuse in a small UI font. Require a long
        // payload and a structural separator when the key name is uncertain.
        try! NSRegularExpression(pattern: #"\b(?:api|access|stream|private|signing)[_ -]?kw\s*[:=]\s*[a-z0-9_/-]{12,}"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bx[()a-z0-9]{1,2}x[abprs]-[a-z0-9]{8,}-[a-z0-9-]{10,}"#, options: [.caseInsensitive]),
        // `NAME = value`, or `NAME-value` with a digit in a value of 8+ characters: fast OCR misreads `=` as `-`.
        try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])[A-Za-z0-9_.-]*\#(credentialName)[A-Za-z0-9_.-]*(?:["']?\s*[:=]\s*["']?[^\s,;"']+|\s*-\s*(?=[A-Za-z0-9_+/]*\d)[A-Za-z0-9_+/]{8,})"#, options: [.caseInsensitive]),
    ]
    private static let tokenBudget = try! NSRegularExpression(pattern:
        #"\b(?:min|max|input|output|total|used|remaining|prompt|completion)[_ -]?tokens["']?\s*[:=]\s*[0-9]+(?=\s|[,;}]|$)"#, options: [.caseInsensitive])
    private static let digestLabel = try! NSRegularExpression(pattern: #"\b(?:sh[a3](?:1|224|256|384|512)|md5)[:= ]+$"#, options: [.caseInsensitive])
    private static let logTimestamp = try! NSRegularExpression(pattern:
        #"^(?:19|20)\d{2}-(?:0[1-9]|1[012])-(?:[012]\d|3[01]) [012]\d(?=:[0-5]\d:[0-5]\d)"#)
    private static let personal: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"(?<![\w-])(?:\+?\d[\d ().-]{8,}\d)(?![\w-])"#),
        try! NSRegularExpression(pattern: #"\b\d{3}-\d{2}-\d{4}\b"#),
        try! NSRegularExpression(pattern: #"(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)"#)
    ]
    private static let entropyPattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])[A-Za-z0-9_+/=-]{32,}(?![A-Za-z0-9])"#)
    /// A label such as `aws_secret_access_key =` or `"client_secret":` with no value. Fast OCR
    /// returns the value beside it as a separate observation.
    private static let labelPattern = try! NSRegularExpression(pattern: #"\#(credentialName)[A-Za-z0-9_.-]*["']?(?:[:=]|'\.|\.')?["']?$"#, options: [.caseInsensitive])

    /// How a key begins, when OCR broke up what follows it.
    private static let keyStart = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])(?:sk-|gh[pousr]_|glpat-|xox[abprs]-|AIza|eyJ)[A-Za-z0-9]"#)

    /// A private key's header line: the key is on the rows below.
    func opensPrivateKey(_ line: String) -> Bool { line.range(of: Self.privateKeyHeader, options: .regularExpression) != nil }

    func ranges(in line: String, hidesPersonalInfo: Bool = true, includesEntropy: Bool = true) -> [Range<String.Index>] {
        var output = credentialRanges(in: line, includesEntropy: includesEntropy)
        if hidesPersonalInfo { output += personalRanges(in: line) }
        output.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in output {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else { merged.append(range) }
        }
        return merged
    }

    private func matches(of patterns: [NSRegularExpression], in line: String) -> [(pattern: Int, range: Range<String.Index>)] {
        guard !line.isEmpty else { return [] }
        let full = NSRange(location: 0, length: (line as NSString).length)
        return patterns.indices.flatMap { index in
            patterns[index].matches(in: line, range: full).compactMap { match in
                guard match.range.location != NSNotFound, let range = Range(match.range, in: line) else { return nil }
                return (index, range)
            }
        }
    }
    private func credentialRanges(in line: String, includesEntropy: Bool) -> [Range<String.Index>] {
        matches(of: Self.credentials, in: line).map(\.range) + (includesEntropy ? Self.entropyRanges(in: line) : [])
    }
    private func personalRanges(in line: String) -> [Range<String.Index>] {
        matches(of: Self.personal, in: line).compactMap { match in
            let text = String(line[match.range])
            if match.pattern == 1 {
                guard (10...12).contains(Self.digitCount(text)) else { return nil }
                // The phone regex can end at the hour in a timestamped log.
                let tail = String(line[match.range.lowerBound...].prefix(19))
                if Self.logTimestamp.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) != nil { return nil }
            }
            if match.pattern == 3, !Self.luhn(text) { return nil }
            return match.range
        }
    }

    /// Fast-OCR glyph confusions, one character for one: a symbol misread inside a token reads as a
    /// token character (`ghp_DxOWq&OXEM`, `PPYth)ig8`), and look-alike digits and symbols read as the
    /// letters of a credential name (`8pi k&y` for `api key`).
    private static let inToken: [Character: Character] = ["&": "x", "@": "x", "$": "x", "|": "x", "!": "x", "(": "x", ")": "x", "[": "x", "]": "x", "{": "x", "}": "x", "<": "x", "'": "x", "%": "x"]
    private static let asLetter: [Character: Character] = ["8": "a", "&": "e", "@": "a", "$": "s", "0": "o", "1": "l", "5": "s", "|": "l", "!": "l"]

    /// What to hide in one fast-OCR line, and whether the line ends in a credential. Credential
    /// patterns also run on the line with misread symbols read as token characters, and — because fast
    /// OCR inserts spaces inside machine-generated text — without whitespace, both as read and with
    /// look-alikes read as letters; matches map back to original characters. A credential is hidden
    /// from its start (taking in one identifier-like word before it, a name OCR split, and back to the
    /// value of an assignment it ends, which OCR split into more words) through the end of the line:
    /// misreads (`_` read as a space, `=` as `-`, a stray `]`) end a match inside its value, and what
    /// follows a credential on its line is more of it.
    func ocrRanges(in line: String, hidesPersonalInfo: Bool) -> (ranges: [Range<String.Index>], endsInCredential: Bool) {
        let personal = hidesPersonalInfo ? personalRanges(in: line) : []
        let all = Array(line.indices), characters = Array(line)
        let kept = characters.indices.filter { !characters[$0].isWhitespace }
        var starts = credentialRanges(in: line, includesEntropy: true).map(\.lowerBound)
        let literal = starts.min()
        /// Credential starts in `variant` (one character per original character at `positions`).
        func add(_ variant: [Character], at positions: [Int], entropy: Bool) {
            let text = String(variant)
            for range in credentialRanges(in: text, includesEntropy: entropy) where !range.isEmpty {
                // Joining characters can merge clusters (a lone combining mark): skip what no longer maps.
                let offset = text.distance(from: text.startIndex, to: range.lowerBound)
                if offset < positions.count { starts.append(all[positions[offset]]) }
            }
        }
        /// A confusable reads as its replacement only beside a letter, digit or `_`: a lone `$` prompt stays.
        func read(_ map: [Character: Character]) -> (Int) -> Character {
            let beside = { (j: Int) in characters.indices.contains(j) && (characters[j].isLetter || characters[j].isNumber || characters[j] == "_") }
            return { i in map[characters[i]].flatMap { beside(i - 1) || beside(i + 1) ? $0 : nil } ?? characters[i] }
        }
        let token = characters.indices.map(read(Self.inToken))
        if token != characters { add(token, at: Array(characters.indices), entropy: true) }
        let compact = kept.map { token[$0] }
        var letters = kept.map(read(Self.asLetter))
        // Do not turn numeric usage counters into plausible mixed-case credentials.
        if line.localizedCaseInsensitiveContains("tokens") {
            let budgets = Self.tokenBudget.matches(in: line, range: NSRange(line.startIndex..., in: line))
            for budget in budgets {
                guard let range = Range(budget.range, in: line) else { continue }
                for i in kept.indices where range.contains(all[kept[i]]) { letters[i] = characters[kept[i]] }
            }
        }
        if kept.count != characters.count { add(compact, at: kept, entropy: false) }
        if letters != kept.map({ characters[$0] }) { add(letters, at: kept, entropy: false) }
        guard var start = starts.min() else { return (personal, false) }
        let head = line[..<start]
        if head.last?.isWhitespace == true, let end = head.lastIndex(where: { !$0.isWhitespace }) {
            let wordEnd = line.index(after: end)
            let wordStart = head[..<wordEnd].lastIndex { !($0.isLetter || $0.isNumber || "_.-".contains($0)) }.map { line.index(after: $0) } ?? line.startIndex
            if wordStart < wordEnd { start = wordStart }
        }
        // A misread character inside a key (`sk-FAKESip,.OlIUc3 jACU…`) leaves the match starting after it.
        let before = NSRange(line.startIndex..<start, in: line)
        if let key = Self.keyStart.firstMatch(in: line, range: before).flatMap({ Range($0.range, in: line) }) { start = key.lowerBound }
        // A pointer over the name cuts the line before it (`pi key=tsk ofX3Mj 6jCiv…`), leaving no name
        // match: the value's split-off head (`tsk`) is hidden from the assignment.
        if let op = line[..<start].lastIndex(where: { $0 == "=" || $0 == ":" }),
           line[line.index(after: op)..<start].allSatisfy({ $0.isWhitespace || $0.isLetter || $0.isNumber || "_.+/-".contains($0) }),
           let value = line[line.index(after: op)..<start].firstIndex(where: { !$0.isWhitespace }) {
            start = value
        }
        // Compaction can fuse an entire command or prose prefix onto a real label.
        // Keep ambiguous split names (upper case, digits or punctuation) and split
        // values after an operator. Only trim before a clear assignment or
        // option. An all-lowercase word can be a provider prefix which OCR
        // separated from the rest of its key by reading '_' as a space.
        if let literal, literal > start, line[..<literal].last?.isWhitespace == true,
           startsNewField(String(line[literal...])),
           !line[..<start].contains(where: { ":=".contains($0) }),
           line[start..<literal].allSatisfy({ $0.isLowercase || $0.isWhitespace }) {
            start = literal
        }
        return (personal + [start..<line.endIndex], true)
    }

    // A bare space or punctuation inside a token is weak evidence in OCR. Split at a
    // *closed* quoted value, a comment, a new field, or a command option. Quoted values
    // consume embedded separators and backslash escapes before any other rule can see them.
    private static let boundary = try! NSRegularExpression(pattern: #"""
        (?:(?:[:=]\s*|--[\w-]+\s+)
            ("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*') (?=$|\s|[,;}\]])
          | (?:[:=]\s*|--[\w-]+\s+) (["'] .*$)
          | [,;]\s+
          | \s+ (?=["']?[A-Za-z_][\w.-]*["']?\s*[:=]\s*[^\s=])
          | \s+ (?=\x23\s|//\s|-[-_][A-Za-z]|-\s*[A-Za-z]{3,}\b)
          | \s+ (?=[A-Za-z_][A-Za-z_.-]{2,}(?:[.]['.]|['][.])\s+\S)
        )
        """#, options: [.allowCommentsAndWhitespace])

    /// Preserve the noisy-line fallback unless the observation has independent fields.
    /// Map each match back by UTF-16 offset for Vision and never store OCR strings in history.
    func localizedOCRRanges(in line: String, hidesPersonalInfo: Bool) -> (ranges: [Range<String.Index>], endsInCredential: Bool) {
        let whole = ocrRanges(in: line, hidesPersonalInfo: hidesPersonalInfo)
        guard whole.endsInCredential, let initial = whole.ranges.last else { return whole }
        let separators = Self.boundary.matches(in: line, range: NSRange(initial, in: line))
        guard !separators.isEmpty else { return whole }
        var ranges = Array(whole.ranges.dropLast()) // Personal information is already localized.
        var cursor = initial.lowerBound
        var open = false
        func appendField(to end: String.Index) -> Bool {
            guard cursor < end else { return true }
            let field = String(line[cursor..<end])
            let result = ocrRanges(in: field, hidesPersonalInfo: false)
            guard let match = result.ranges.last else { return cursor != initial.lowerBound }
            var ns = NSRange(match, in: field)
            ns.location += cursor.utf16Offset(in: line)
            guard let mapped = Range(ns, in: line) else { return false }
            ranges.append(mapped)
            open = end == line.endIndex
            return true
        }
        for separator in separators {
            guard let range = Range(separator.range, in: line) else { return whole }
            // Unclosed quotes can contain apparent field separators. Keep the
            // remainder and permit a continuation on the next observation.
            if separator.range(at: 2).location != NSNotFound { break }
            let quoted = separator.range(at: 1).location != NSNotFound
            // A split name can look like a new assignment ("CLIENT SECRET=...").
            // Don't cut through it until a complete field is detected.
            if !quoted, line[range.lowerBound].isWhitespace,
               !line[range.upperBound...].hasPrefix("-"),
               !line[cursor..<range.lowerBound].contains(where: { ":=-.".contains($0) }) { continue }
            guard appendField(to: quoted ? range.upperBound : range.lowerBound) else { return whole }
            if quoted { open = false }
            cursor = range.upperBound
        }
        guard appendField(to: line.endIndex) else { return whole }
        return (ranges, open)
    }

    // A short numeric code is sensitive only with a credential label.
    // The shape check also applies to values in separate table cells.
    private static let codeName = #"(?:pin|otp|passcode|(?:2fa|mfa|verification|authentication|login|security|backup|recovery|one[- ]?time)[ _-]?code)"#
    private static let codeShape = #"(?:[a-z0-9]{3,6}(?:-[a-z0-9]{3,6}){2,5}|[0-9]{3,4}[ -][0-9]{3,4}|[0-9]{4,8})"#
    private static let codeLabel = try! NSRegularExpression(pattern: #"\b\#(codeName)\s*[:=.'’]*$"#, options: [.caseInsensitive])
    private static let codeCell = try! NSRegularExpression(pattern: #"^\#(codeShape)$"#, options: [.caseInsensitive])
    private static let explicit = [
        try! NSRegularExpression(pattern: #"\b\#(codeName)[\s:=.'’]+(\#(codeShape))(?![a-z0-9-])"#, options: [.caseInsensitive]),
        // --user takes user:password. Short -p is only meaningful in known tool contexts.
        try! NSRegularExpression(pattern: #"(?<!\S)(?:--user|-u)[ =]+["']?[^\s:]+:([^\s]+)"#),
        try! NSRegularExpression(pattern: #"\b(?:sqlcmd|mysql|mariadb|sshpass|az\s+login|docker\s+login)\b.{0,180}?\s-[pP]\s+((?!--)\S+)"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\bnet\s+use\s+(?:[a-z]:\s+)?\\\\\S+\s+([^/\s]\S*)"#, options: [.caseInsensitive])
    ]

    func codeContext(_ line: String) -> (label: Bool, value: Bool) {
        let full = NSRange(line.startIndex..., in: line)
        let label = Self.codeLabel.firstMatch(in: line, range: full) != nil
        let value = line.utf8.count <= 41 && Self.codeCell.firstMatch(in: line, range: full) != nil
        return (label, value)
    }

    func explicitValues(in line: String) -> [Range<String.Index>] {
        let full = NSRange(line.startIndex..., in: line)
        return Self.explicit.flatMap { rule in
            rule.matches(in: line, range: full).compactMap { Range($0.range(at: 1), in: line) }
        }
    }

    private static let fieldStart = try! NSRegularExpression(pattern:
        #"^\s*(?:#\s|//\s|--[A-Za-z]|-\s*[a-z]{3,}\b|["']?[A-Za-z_][\w.-]*["']?\s*[:=]\s*[^\s=])"#)

    func startsNewField(_ line: String) -> Bool {
        Self.fieldStart.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    /// The credential label ending a recognized line (`aws_secret_access_key =`, `"client_secret":`)
    /// with no value, or nil. The label is matched on the last two words joined, because fast OCR
    /// splits words (`sec ret`) but prose must not merge; the returned range also takes in one more
    /// identifier-like word to the left so a split name (`OPENROUTER API KEY`) is hidden whole.
    func secretLabelRange(in line: String) -> Range<String.Index>? {
        var words: [Range<String.Index>] = []
        var start: String.Index?
        for index in line.indices {
            if line[index].isWhitespace {
                if let s = start { words.append(s..<index); start = nil }
            } else if start == nil { start = index }
        }
        if let start { words.append(start..<line.endIndex) }
        guard !words.isEmpty else { return nil }
        // A closing bracket or vertical rule may be a separate OCR word.
        // Accept it only following a complete label and before a separate value.
        if words.count > 1, let last = words.last, ["]", "|", "I", "l"].contains(line[last]) {
            words.removeLast()
        }
        let tail = words.suffix(2).map { line[$0] }.joined()
        guard Self.labelPattern.firstMatch(in: tail, range: NSRange(location: 0, length: (tail as NSString).length)) != nil else { return nil }
        var first = words.count - min(2, words.count)
        if first > 0, line[words[first - 1]].allSatisfy({ $0.isLetter || $0.isNumber || "_.-".contains($0) }) { first -= 1 }
        return words[first].lowerBound..<words[words.count - 1].upperBound
    }

    /// True for a line that could be the wrapped remainder of a secret: one token once the spaces fast
    /// OCR inserts are removed, not itself an assignment (`NAME=value`; trailing base64 `=` padding is
    /// allowed) nor holding a label or line number (`13:`, `Error: …`), and either holding a digit or, when
    /// OCR saw a single word, at least 12 characters of mixed case or at most 8 letters and digits (a
    /// wrap's last few characters, often all letters), so a prose line stops the chain.
    func couldContinueSecret(_ line: String) -> Bool {
        let words = line.split(whereSeparator: \.isWhitespace)
        let token = words.joined()
        guard !token.isEmpty, !words.contains(where: { $0.last == ":" }),
              !token.trimmingCharacters(in: CharacterSet(charactersIn: "=")).contains("=") else { return false }
        if token.contains(where: \.isNumber) { return true }
        guard words.count == 1 else { return false }
        if token.count <= 8 { return token.allSatisfy { $0.isLetter || $0.isNumber } }
        return token.count >= 12 && token.contains(where: \.isLowercase) && token.dropFirst().contains(where: \.isUppercase)
    }

    private static func digitCount(_ value: String) -> Int { value.reduce(0) { $0 + ($1.isNumber ? 1 : 0) } }
    private static func luhn(_ value: String) -> Bool {
        let digits = value.filter(\.isNumber).compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            let doubled = offset % 2 == 1 ? digit * 2 : digit
            sum += doubled > 9 ? doubled - 9 : doubled
        }
        return sum % 10 == 0
    }
    /// Random-looking tokens: 32+ token characters of three character classes with at least two digits
    /// (a path of CamelCase names has none), high entropy, and not a hex digest or UUID.
    private static func entropyRanges(in line: String) -> [Range<String.Index>] {
        let ns = line as NSString
        return Self.entropyPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let text = String(line[range])
            if text.allSatisfy({ $0.isHexDigit || "oOlI".contains($0) }) {
                let before = String(line[..<range.lowerBound].suffix(20))
                if digestLabel.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) != nil { return nil }
            }
            let classes = [text.contains(where: \.isLowercase), text.contains(where: \.isUppercase), text.contains(where: \.isNumber), text.contains(where: { !($0.isLetter || $0.isNumber) })].filter { $0 }.count
            guard classes >= 3, Self.digitCount(text) >= 2, !Self.isHexDigest(text), !Self.isUUID(text), Self.entropy(text) >= 3.6 else { return nil }
            return range
        }
    }
    private static func entropy(_ value: String) -> Double {
        let counts = value.reduce(into: [Character: Int]()) { $0[$1, default: 0] += 1 }
        return counts.values.reduce(0.0) { total, count in
            let p = Double(count) / Double(value.count)
            return total - p * log2(p)
        }
    }
    private static func isHexDigest(_ value: String) -> Bool { value.count == 40 && value.allSatisfy(\.isHexDigit) }
    private static func isUUID(_ value: String) -> Bool { value.count == 36 && value.filter { $0 == "-" }.count == 4 }
}
