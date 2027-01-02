#if !TRAINING
import Foundation
#endif

public enum SearchIntent {
    // FNV-1a over lowercase token bytes.
    private static let seed: UInt64 = 14695981039346656037
    private static let prime: UInt64 = 1099511628211

    static func wordID(_ word: Substring) -> UInt64 {
        word.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* prime }
    }

    static func pairID(_ previous: UInt64, _ word: UInt64) -> UInt64 {
        (previous &* 0x9e3779b97f4a7c15) ^ word
    }

    static func initialID(_ word: UInt64) -> UInt64 { word ^ 1 }

    // The trainer chooses a multiplier per bucket that gives every known
    // feature a unique slot. Unknown features still need a fingerprint check.
    static func address(_ key: UInt64) -> UInt64 {
        key &* 0x9e3779b97f4a7c15
    }

    static func bucket(_ hash: UInt64, count: Int) -> Int {
        Int(hash >> 32) & (count - 1)
    }

    static func slot(_ hash: UInt64, multiplier: UInt16, count: Int) -> Int {
        // Map the high half into a dense, non-power-of-two table.
        let upper = (hash &* UInt64(multiplier)) >> 32
        return Int((upper &* UInt64(count)) >> 32)
    }

    static func numericID(_ word: UInt64) -> UInt64 { word ^ 8 }

    // Keep the raw token and a parallel fingerprint with ASCII digits masked.
    // This shares evidence across identifiers such as S01E07 and S03E12.
    private struct Token {
        var hash = seed
        var shape = seed
        var tail: UInt32 = 0
        var digits = 0
        var letters = false
        var additionalUppercase = false
        var initialUppercase = false

        mutating func append(_ byte: UInt8, digit: Bool) {
            hash = (hash ^ UInt64(byte)) &* prime
            shape = (shape ^ UInt64(digit ? 48 : byte)) &* prime
            tail = tail << 8 | UInt32(byte)
        }

        var value: UInt64 {
            guard digits > 0 && !letters else { return hash }
            // Separate likely years from quantities such as 1500 or 4200.
            let year = digits == 4 && (tail >> 16 == 0x3139 || tail >> 16 == 0x3230)
            return year ? 0x400 : 0x300
        }
    }

    // Open addressing avoids building a dictionary at startup. The low
    // seven bits store the capped corpus frequency.
    static func spellingTag(_ id: UInt64) -> UInt32 {
        UInt32(truncatingIfNeeded: id >> 32) & ~127
    }

    #if !TRAINING
    private static func frequency(_ id: UInt64) -> Int {
        let mask = spellings.count - 1
        var i = Int(truncatingIfNeeded: id) & mask
        let tag = spellingTag(id)
        while spellings[i] != 0 {
            if spellings[i] & ~127 == tag { return Int(spellings[i] & 127) }
            i = (i + 1) & mask
        }
        return 0
    }

    // Try one edit only on an unknown ASCII word. Require stronger support
    // for short words, where unrelated neighbors are especially common.
    private static func corrected(_ original: Token, bytes: UnsafeBufferPointer<UInt8>, budget: inout Int) -> Token {
        let n = bytes.count
        guard budget > 0, original.digits == 0, (3...19).contains(n), frequency(original.hash) == 0 else {
            return original
        }
        budget -= 1
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: n + 1) { word in
            for i in 0..<n { word[i] = bytes[i] | 32 }
            var winner = original
            var best = 0, second = 0

            func consider(_ count: Int, _ priority: Int) {
                var hash = seed
                for j in 0..<count { hash = (hash ^ UInt64(word[j])) &* prime }
                let hits = frequency(hash)
                guard hits >= (count <= 4 ? 12 : 2) else { return }
                let score = hits * priority
                if score > best {
                    if winner.hash != hash { second = best }
                    best = score
                    winner.hash = hash
                    winner.tail = 0
                    for j in max(0, count - 4)..<count { winner.tail = winner.tail << 8 | UInt32(word[j]) }
                } else if winner.hash != hash {
                    second = max(second, score)
                }
            }

            for i in 0..<(n - 1) where word[i] != word[i + 1] {
                word.swapAt(i, i + 1)
                consider(n, 4)
                word.swapAt(i, i + 1)
            }
            if n >= 4 {
                // Left and right QWERTY neighbors, indexed by lowercase letter.
                let neighbors: StaticString = "s vnxvsfwrdgfhgjuohkjlk n bmipo w etadryyicbqezctux "
                for i in 0..<n {
                    let old = word[i]
                    let offset = 2 * Int(old - 97)
                    if n >= 6 || i > 0 {
                        for j in offset...offset + 1 {
                            let c = neighbors.utf8Start[j]
                            if c == 32 { continue }
                            word[i] = c
                            consider(n, 1)
                        }
                        word[i] = old
                    }
                    let doubled = i > 0 && old == word[i - 1]
                    if doubled || (n >= 7 && i > 0 && i < n - 1) {
                        for j in i..<(n - 1) { word[j] = word[j + 1] }
                        consider(n - 1, doubled ? 4 : 2)
                        for j in stride(from: n - 1, to: i, by: -1) { word[j] = word[j - 1] }
                        word[i] = old
                    }
                }

                // Slide the insertion point left, restoring the word behind it.
                for i in stride(from: n, through: n >= 5 ? 0 : 1, by: -1) {
                    for c in UInt8(97)...122 {
                        word[i] = c
                        consider(n + 1, i == 0 ? 1 : 2)
                    }
                    if i > 0 { word[i] = word[i - 1] }
                }
            }
            // Require a clear winner over any other spelling.
            return best >= 2 * second ? winner : original
        }
    }
    #endif

    // Long requests often mention tools, products and documents as context.
    // Learn an adjustment to each general feature for these searches.
    static let intercept: UInt64 = 4
    // The two highest bits are reserved for the trainer's feature namespaces.
    static let featureMask: UInt64 = (1 << 62) - 1
    static let fingerprintMask: UInt64 = (1 << 40) - 1
    static func longID(_ key: UInt64) -> UInt64 { key | (1 << 62) }

    // Punctuation and symbols are word boundaries. All their UTF-8 bytes
    // are separators in the byte tokenizer. Keep Unicode letters, numbers,
    // whitespace and combining marks on the character-aware path.
    private static func hasOnlyASCIITokens(_ query: String) -> Bool {
        query.unicodeScalars.allSatisfy { scalar in
            if scalar.isASCII { return true }
            switch scalar.properties.generalCategory {
            case .dashPunctuation, .initialPunctuation, .finalPunctuation,
                 .openPunctuation, .closePunctuation, .otherPunctuation,
                 .otherSymbol, .mathSymbol, .currencySymbol:
                return true
            default:
                return false
            }
        }
    }

    // Determine whether to emit numeric context before visiting the first
    // word. Tokenize just once, with no intermediate strings on ASCII input.
    private static func visitFeatures(_ query: String, context: Bool, visitWeight: (UInt64, Bool, Bool) -> Void) {
        var input = query
        input.withUTF8 { bytes in
            var ascii = true, hasNumber = false
            var words = 0, inWord = false
            for byte in bytes {
                if byte >= 128 { ascii = false }
                if (48...57).contains(byte) { hasNumber = true }
                let space = byte == 32 || (9...13).contains(byte)
                if !space && !inWord { words += 1 }
                inWord = !space
            }
            let byteTokens = ascii || hasOnlyASCIITokens(query)
            if !byteTokens {
                hasNumber = query.contains(where: { $0.isNumber })
                words = query.split(whereSeparator: \.isWhitespace).count
            }

            let long = words >= 10
            func general(_ key: UInt64, opening: Bool = false) {
                visitWeight(key & featureMask, long, opening)
            }
            func fixed(_ key: UInt64) {
                visitWeight(key & featureMask, false, false)
            }

            // Bound worst-case spelling work even on a full input of unknown words.
            #if !TRAINING
            var spellingBudget = 12
            #endif
            var capitals = 0, acronym = false
            var count = 0, numbers = 0, mixed = 0
            var previous: UInt64 = 0
            var previousNumeric: UInt64 = 0, previousWasNumber = false

            func visit(_ token: Token) {
                let word = token.value
                if token.digits > 0 {
                    numbers += 1
                    if token.letters {
                        mixed += 1
                        general(token.shape ^ 55)
                    }
                } else if token.tail > 0xffffff {
                    if token.tail & 0xffffff == 0x696e67 { general(40) } // ing
                    if token.tail & 0xffff == 0x6c79 { general(41) } // ly
                }

                if long && context {
                    if count < 5 { fixed(word ^ 56) }
                    if count > 0 && token.initialUppercase && token.tail > 255 {
                        capitals += 1
                        acronym = acronym || token.additionalUppercase
                    }
                }
                if count == 0 { general(initialID(word)) }
                else {
                    let pair = pairID(previous, word)
                    general(pair)
                    if count == 1 { general(pair ^ 2) }
                }
                // The first word often names the task. Give it a second
                // vote in the context model, including during training.
                general(word, opening: long && context && count == 0)
                previous = word

                if hasNumber {
                    let standalone = token.digits > 0 && !token.letters
                    // Use a separate key space for number-specific context.
                    let numeric = standalone ? (token.digits == 4 ? 0x200 : 0x100) : token.hash
                    if count == 0 { fixed(numeric ^ 4) }
                    if standalone {
                        fixed(numeric)
                        if count > 0 { fixed(previousNumeric ^ 16) }
                    } else if previousWasNumber {
                        fixed(numeric ^ 32)
                    }
                    fixed(numericID(numeric))
                    previousNumeric = numeric
                    previousWasNumber = standalone
                }
                count += 1
            }

            if byteTokens {
                var token = Token()
                var start = 0
                func finish(_ end: Int) {
                    #if TRAINING
                    visit(token)
                    #else
                    let word = UnsafeBufferPointer(rebasing: bytes[start..<end])
                    visit(corrected(token, bytes: word, budget: &spellingBudget))
                    #endif
                    token = Token()
                }
                for (index, byte) in bytes.enumerated() {
                    let lower = byte | 32
                    if (97...122).contains(lower) {
                        if byte < 97 {
                            if !token.letters { token.initialUppercase = true }
                            else { token.additionalUppercase = true }
                        }
                        token.letters = true
                        token.append(lower, digit: false)
                    } else if (48...57).contains(byte) {
                        token.digits += 1
                        token.append(byte, digit: true)
                    } else {
                        if token.letters || token.digits > 0 { finish(index) }
                        start = index + 1
                    }
                }
                if token.letters || token.digits > 0 { finish(bytes.count) }
            } else {
                for word in query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                    var token = Token()
                    for ch in word {
                        if ch.isNumber {
                            token.digits += 1
                        } else {
                            if ch.isUppercase {
                                if token.letters { token.additionalUppercase = true }
                                else { token.initialUppercase = true }
                            }
                            token.letters = true
                        }
                    }
                    var lower = word.lowercased()
                    lower.withUTF8 { bytes in
                        for byte in bytes { token.append(byte, digit: (48...57).contains(byte)) }
                        #if !TRAINING
                        if bytes.allSatisfy({ (97...122).contains($0) }) {
                            token = corrected(token, bytes: bytes, budget: &spellingBudget)
                        }
                        #endif
                    }
                    visit(token)
                }
            }
            guard count > 0 else { return }
            if long && context {
                if acronym { fixed(75) }
                if capitals > 0 { fixed(76) }
                if capitals >= 2 { fixed(77) }
                if capitals >= 3 { fixed(78) }
                if capitals >= 5 { fixed(79) }
            }
            general(previous ^ 3)
            general(intercept)
            if hasNumber { general(5) }
            if bytes.last == UInt8(ascii: "?") { general(count == 1 ? 6 : 7) }
            if count >= 8 { general(8) }
            if count >= 12 { general(9) }
            general(UInt64(10 + min(count, 9)))

            guard hasNumber else { return }
            if numbers > 1 && bytes.contains(where: {
                $0 == UInt8(ascii: "%") || $0 == UInt8(ascii: "*") ||
                $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "=")
            }) { fixed(26) }
            fixed(30) // numeric intercept
            if mixed > 0 { fixed(20) }
            if mixed > 1 { fixed(21) }
            if numbers > 1 { fixed(22) }
            if numbers > 1 && count >= 8 { fixed(23) }
            if count >= 8 { fixed(24) }
            if count <= 4 { fixed(25) }
        }
    }

    // Require a positive margin before sending a search to AI.
    static let minimumScore = 10

    // During fitting, learn a shared coefficient and a long-query adjustment.
    static func features(_ query: String, context: Bool = false, emit: (UInt64) -> Void) {
        visitFeatures(query, context: context) { key, long, opening in
            emit(key)
            if long { emit(longID(key)) }
            if opening {
                emit(key)
                emit(longID(key))
            }
        }
    }

    // The trainer precomputes both scores so even long queries use one lookup.
    static func unpack(_ entry: UInt64, long: Bool) -> Int {
        let bits = entry >> (long ? 12 : 0)
        return Int(Int16(truncatingIfNeeded: bits << 4) >> 4)
    }

    // Use the context model only on longer searches where it has a
    // clear preference. Both scores are in hundredths of a logit.
    static func classify(base: Int, context: Int, long: Bool) -> Bool {
        let useContext = long && abs(context - minimumScore) >= 30
        return (useContext ? context : base) >= minimumScore
    }

    #if !TRAINING
    private static func lookup(_ key: UInt64) -> Int? {
        let hash = address(key)
        let multiplier = multipliers[bucket(hash, count: multipliers.count)]
        let index = slot(hash, multiplier: multiplier, count: weights.count)
        return weights[index] >> 24 == (key & fingerprintMask) ? index : nil
    }

    // Keep bare conversions and job-listing lookups in the search engine.
    // Only check short queries that the statistical model would send to AI.
    private static let conversion: NSRegularExpression = {
        let unit = #"(?:kg|lbs?|oz|g|mg|km|mi|ft|cm|m|mm|[kmgt]i?b|utc|gmt|[pecm][sd]t|(?:sq|square)\s+(?:ft|feet|meters?|metres?|m|yards?)|mpg|l/100km)"#
        return try! NSRegularExpression(
            pattern: #"^(?:\d+(?:[.,:]\d+)?\s*(?:[ap]m\s+)?)?"# + unit + #"\s+(?:to|in)\s+"# + unit + #"$"#,
            options: .caseInsensitive)
    }()

    static func prefersWeb(_ input: String) -> Bool {
        guard input.utf8.count <= 100 else { return false }
        // Most inputs contain neither a conversion separator nor "jobs".
        // Skip tokenization and the regular expression for those searches.
        var pair: UInt16 = 0
        var hasSeparator = false, hasJobPrefix = false
        for byte in input.utf8 {
            pair = (pair << 8) | UInt16(byte | 32)
            switch pair {
            case 0x746f, 0x696e: hasSeparator = true // to, in
            case 0x6a6f: hasJobPrefix = true // jo
            default: break
            }
        }
        guard hasSeparator || hasJobPrefix else { return false }
        let words = input.lowercased().split(whereSeparator: \.isWhitespace)
        if hasSeparator && (words.contains("to") || words.contains("in")) {
            let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if conversion.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)) != nil { return true }
        }
        guard hasJobPrefix, words.count <= 7, words.contains("jobs"), !input.contains("?"),
              let first = words.first,
              !["what", "why", "how", "can", "are", "do", "which", "explain", "compare", "list"].contains(first)
        else { return false }
        return words.contains("saved") || words.contains("remote") || words.contains("hybrid")
    }

    /// Returns true for a likely AI request. Pass only searches already cleared for routing.
    public static func predict(_ query: String) -> Bool {
        guard query.utf8.count <= 2048 else { return false }
        var base = 0, context = 0, isLong = false
        visitFeatures(query, context: true) { key, long, opening in
            isLong = isLong || long
            guard let index = lookup(key) else { return }
            base += unpack(weights[index], long: long)
            context += Int(contextWeights[index]) * (opening ? 2 : 1)
        }
        return classify(base: base, context: context, long: isLong) && !prefersWeb(query)
    }
    #endif
}
