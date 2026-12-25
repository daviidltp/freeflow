import Foundation

/// Aplica el vocabulario personalizado a las transcripciones locales de Cohere en 2 capas:
/// 1. Uniones y mayúsculas exactas ("super whisper" -> "Superwhisper", "t3 code" -> "T3 Code").
/// 2. Coincidencia fonética estricta sobre nombres propios capitalizados en mitad de frase
///    ("Budgie" -> "Budky").
enum VocabularyMatcher {
    private struct Token {
        let range: Range<String.Index>
        let raw: String
        let key: String
    }

    private struct Edit {
        let range: Range<String.Index>
        let replacement: String
    }

    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}][\p{L}\p{N}.\-]*[\p{L}\p{N}]|[\p{L}\p{N}]"#
    )

    private static let properNounMinSimilarity = 0.80

    static func parseTerms(from vocabulary: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for part in vocabulary.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == ";" }) {
            let term = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let normalized = normalizedKey(term)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(term)
        }
        return result
    }

    static func apply(
        to localText: String,
        vocabulary: String
    ) -> String {
        let terms = parseTerms(from: vocabulary)
        guard !localText.isEmpty, !terms.isEmpty else { return localText }
        return applyProperNounPhonetic(to: mergeAndNormalizeCasing(localText, terms: terms), terms: terms)
    }

    /// Capa 1: mismas letras con distinto espaciado o mayúsculas ("Super Whisper" -> "Superwhisper").
    static func mergeAndNormalizeCasing(_ text: String, terms: [String]) -> String {
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return text }
        var lookup: [String: String] = [:]
        for term in terms {
            let k = normalizedKey(term)
            if !k.isEmpty { lookup[k] = term }
        }

        var edits: [Edit] = []
        var index = 0
        while index < tokens.count {
            var matched = false
            for length in [3, 2, 1] where index + length <= tokens.count {
                let joinedKey = tokens[index..<(index + length)].map(\.key).joined()
                guard let canonical = lookup[joinedKey] else { continue }
                // Para una sola palabra corta (<=3 letras, p. ej. "bro"), solo se toca si ya
                // coincide en clave y no cambia palabras cortas ambiguas innecesariamente.
                if length == 1 && joinedKey.count <= 3 { continue }
                let span = tokens[index].range.lowerBound..<tokens[index + length - 1].range.upperBound
                let slice = String(text[span])
                if length > 1 && containsBoundaryPunctuation(slice) && !containsBoundaryPunctuation(canonical) {
                    continue
                }
                if slice != canonical {
                    edits.append(Edit(range: span, replacement: canonical))
                }
                index += length
                matched = true
                break
            }
            if !matched {
                index += 1
            }
        }
        return applyEdits(edits, to: text)
    }

    /// Capa 2: corrige nombres propios capitalizados en mitad de frase ("Budgie" -> "Budky")
    /// sin tocar palabras comunes ni partes de otros términos.
    static func applyProperNounPhonetic(to text: String, terms: [String]) -> String {
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return text }

        let vocabSubWords: Set<String> = Set(
            terms.flatMap { $0.split(whereSeparator: { $0.isWhitespace }).map { normalizedKey(String($0)) } }
        )
        let singleWordTerms: [(term: String, phonetic: String)] = terms.compactMap { term in
            guard !term.contains(" ") else { return nil }
            let k = normalizedKey(term)
            guard k.count >= 5 else { return nil }
            let phon = phoneticCode(term)
            return phon.isEmpty ? nil : (term, phon)
        }
        guard !singleWordTerms.isEmpty else { return text }

        var edits: [Edit] = []
        for token in tokens {
            guard token.key.count >= 4,
                  !vocabSubWords.contains(token.key),
                  let firstChar = token.raw.first,
                  firstChar.isUppercase else {
                continue
            }
            let prefix = text[..<token.range.lowerBound].trimmingCharacters(in: .whitespaces)
            let isSentenceStart = prefix.isEmpty || ".?!¿¡:\n".contains(prefix.last!)
            guard !isSentenceStart else { continue }

            let tokenPhonetic = phoneticCode(token.raw)
            guard let firstPhon = tokenPhonetic.first else { continue }

            var best: (score: Double, term: String)?
            for (term, termPhonetic) in singleWordTerms {
                guard termPhonetic.first == firstPhon else { continue }
                guard abs(tokenPhonetic.count - termPhonetic.count) <= 2 else { continue }
                let score = sequenceSimilarity(tokenPhonetic, termPhonetic)
                if score >= properNounMinSimilarity {
                    if let current = best {
                        if score > current.score { best = (score, term) }
                    } else {
                        best = (score, term)
                    }
                }
            }
            if let best, token.raw != best.term {
                edits.append(Edit(range: token.range, replacement: best.term))
            }
        }
        return applyEdits(edits, to: text)
    }

    // MARK: - Fonética y alineamiento

    static func normalizedKey(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func phoneticCode(_ text: String) -> String {
        var s = normalizedKey(text)
        let rules: [(String, String)] = [
            ("3", "tres"), ("ph", "f"), ("qu", "k"), ("w", "u"), ("y", "i"),
            ("z", "s"), ("v", "b"), ("gi", "i"), ("ge", "e"), ("dg", "i"),
            ("ck", "k"), ("c", "k"), ("h", ""), ("ll", "i"), ("x", "ks"),
        ]
        for (target, replacement) in rules {
            s = s.replacingOccurrences(of: target, with: replacement)
        }
        var collapsed = ""
        collapsed.reserveCapacity(s.count)
        var prev: Character?
        for ch in s {
            if ch != prev {
                collapsed.append(ch)
                prev = ch
            }
        }
        return collapsed
    }

    /// Similitud Gestalt (como `difflib.SequenceMatcher.ratio`): 2 * coincidencias / suma de longitudes.
    static func sequenceSimilarity(_ a: String, _ b: String) -> Double {
        let lhs = Array(a)
        let rhs = Array(b)
        let total = lhs.count + rhs.count
        guard total > 0 else { return 1.0 }
        let matched = gestaltMatches(lhs, 0, lhs.count, rhs, 0, rhs.count)
        return Double(2 * matched) / Double(total)
    }

    private static func gestaltMatches(
        _ a: [Character], _ aLo: Int, _ aHi: Int,
        _ b: [Character], _ bLo: Int, _ bHi: Int
    ) -> Int {
        guard aLo < aHi, bLo < bHi else { return 0 }
        var bestLen = 0
        var bestA = aLo
        var bestB = bLo
        var prev = [Int](repeating: 0, count: bHi - bLo + 1)
        for i in aLo..<aHi {
            var curr = [Int](repeating: 0, count: bHi - bLo + 1)
            for j in bLo..<bHi {
                if a[i] == b[j] {
                    let len = prev[j - bLo] + 1
                    curr[j - bLo + 1] = len
                    if len > bestLen {
                        bestLen = len
                        bestA = i - len + 1
                        bestB = j - len + 1
                    }
                }
            }
            prev = curr
        }
        guard bestLen > 0 else { return 0 }
        return bestLen
            + gestaltMatches(a, aLo, bestA, b, bLo, bestB)
            + gestaltMatches(a, bestA + bestLen, aHi, b, bestB + bestLen, bHi)
    }

    private static func tokenize(_ text: String) -> [Token] {
        let matches = tokenRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let raw = String(text[range])
            let key = normalizedKey(raw)
            guard !key.isEmpty else { return nil }
            return Token(range: range, raw: raw, key: key)
        }
    }

    private static func containsBoundaryPunctuation(_ text: String) -> Bool {
        text.contains { ",.;:?!¿¡\n".contains($0) }
    }

    private static func applyEdits(_ edits: [Edit], to text: String) -> String {
        guard !edits.isEmpty else { return text }
        var result = text
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            result.replaceSubrange(edit.range, with: edit.replacement)
        }
        return result
    }
}
