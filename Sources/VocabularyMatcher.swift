import Foundation

/// Aplica el vocabulario personalizado a las transcripciones locales de Cohere en 3 capas
/// con cero falsos positivos:
/// 1. Uniones y mayúsculas exactas ("super whisper" -> "Superwhisper", "t3 code" -> "T3 Code").
/// 2. Cruce fonético con la referencia en directo de Deepgram (si está disponible): corrige
///    nombres ambiguos o difíciles ("Claudio" -> "Claude", "noción" -> "Notion",
///    "Totelescode" / "Teters Code" -> "T3 Code").
/// 3. Coincidencia fonética estricta sobre nombres propios capitalizados en mitad de frase
///    ("Budgie" -> "Budky") incluso sin conexión.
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

    private enum AlignmentOp {
        case equal(Int, Int, Int, Int)
        case diff(Int, Int, Int, Int)
    }

    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"[\p{L}\p{N}][\p{L}\p{N}.\-]*[\p{L}\p{N}]|[\p{L}\p{N}]"#
    )

    private static let crossReferenceMinSimilarity = 0.50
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
        cloudReference: String? = nil,
        vocabulary: String
    ) -> String {
        let terms = parseTerms(from: vocabulary)
        guard !localText.isEmpty, !terms.isEmpty else { return localText }
        var result = mergeAndNormalizeCasing(localText, terms: terms)
        if let cloud = cloudReference?.trimmingCharacters(in: .whitespacesAndNewlines), !cloud.isEmpty {
            result = crossReference(local: result, cloudReference: cloud, terms: terms)
        }
        result = applyProperNounPhonetic(to: result, terms: terms)
        return result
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

    /// Capa 2: si Deepgram (con keyterms) acertó un término del vocabulario donde Cohere
    /// escribió otra cosa fonéticamente parecida, corrige ese tramo exacto.
    static func crossReference(
        local: String,
        cloudReference: String,
        terms: [String]
    ) -> String {
        let localTokens = tokenize(local)
        let cloudTokens = tokenize(cloudReference)
        guard !localTokens.isEmpty, !cloudTokens.isEmpty else { return local }

        let ops = alignmentOps(
            localKeys: localTokens.map(\.key),
            cloudKeys: cloudTokens.map(\.key)
        )
        let preparedTerms: [(term: String, keys: [String])] = terms.compactMap { term in
            let keys = term.split(whereSeparator: { $0.isWhitespace }).map { normalizedKey(String($0)) }.filter { !$0.isEmpty }
            return keys.isEmpty ? nil : (term, keys)
        }

        var edits: [Edit] = []
        for (term, termKeys) in preparedTerms {
            guard cloudTokens.count >= termKeys.count else { continue }
            for j in 0...(cloudTokens.count - termKeys.count) {
                var matchesCloud = true
                for offset in 0..<termKeys.count where cloudTokens[j + offset].key != termKeys[offset] {
                    matchesCloud = false
                    break
                }
                guard matchesCloud else { continue }

                let cloudEnd = j + termKeys.count
                let overlapping = ops.filter { op in
                    let (_, _, b1, b2) = bounds(of: op)
                    return b1 < cloudEnd && b2 > j
                }
                guard overlapping.contains(where: { if case .diff = $0 { return true }; return false }) else {
                    continue
                }
                let lo = overlapping.map { bounds(of: $0).0 }.min() ?? 0
                let hi = overlapping.map { bounds(of: $0).1 }.max() ?? 0
                guard hi > lo else { continue }

                var best: (score: Double, start: Int, end: Int, slice: String)?
                let searchStart = max(0, lo - 1)
                let searchEnd = min(localTokens.count, hi)
                if searchStart < searchEnd {
                    for a in searchStart..<searchEnd {
                        let maxB = min(localTokens.count, min(hi + 1, a + termKeys.count + 2))
                        guard a < maxB else { continue }
                        for b in (a + 1)...maxB {
                            let span = localTokens[a].range.lowerBound..<localTokens[b - 1].range.upperBound
                            let slice = String(local[span])
                            if b - a > 1 && containsBoundaryPunctuation(slice) && !containsBoundaryPunctuation(term) {
                                continue
                            }
                            let score = phoneticSimilarity(slice, term)
                            if let current = best {
                                if score > current.score + 1e-9 {
                                    best = (score, a, b, slice)
                                }
                            } else {
                                best = (score, a, b, slice)
                            }
                        }
                    }
                }

                if let best, best.score >= crossReferenceMinSimilarity, best.slice != term {
                    let span = localTokens[best.start].range.lowerBound..<localTokens[best.end - 1].range.upperBound
                    edits.append(Edit(range: span, replacement: term))
                }
            }
        }
        return applyNonOverlappingEdits(edits, to: local)
    }

    /// Capa 3: corrige nombres propios capitalizados en mitad de frase ("Budgie" -> "Budky")
    /// incluso si no hubo referencia en la nube, sin tocar palabras comunes ni partes de otros términos.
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

    static func phoneticSimilarity(_ a: String, _ b: String) -> Double {
        sequenceSimilarity(phoneticCode(a), phoneticCode(b))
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

    private static func alignmentOps(localKeys: [String], cloudKeys: [String]) -> [AlignmentOp] {
        // Construye bloques iguales y distintos mediante `CollectionDifference` de Swift (Myers).
        let diff = cloudKeys.difference(from: localKeys)
        var removedInLocal = Set<Int>()
        var insertedInCloud = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(offset, _, _):
                removedInLocal.insert(offset)
            case let .insert(offset, _, _):
                insertedInCloud.insert(offset)
            }
        }

        var ops: [AlignmentOp] = []
        var i = 0
        var j = 0
        while i < localKeys.count || j < cloudKeys.count {
            let startI = i
            let startJ = j
            while i < localKeys.count && removedInLocal.contains(i) { i += 1 }
            while j < cloudKeys.count && insertedInCloud.contains(j) { j += 1 }
            if i > startI || j > startJ {
                ops.append(.diff(startI, i, startJ, j))
            }
            let eqStartI = i
            let eqStartJ = j
            while i < localKeys.count, j < cloudKeys.count,
                  !removedInLocal.contains(i), !insertedInCloud.contains(j) {
                i += 1
                j += 1
            }
            if i > eqStartI {
                ops.append(.equal(eqStartI, i, eqStartJ, j))
            }
        }
        return ops
    }

    private static func bounds(of op: AlignmentOp) -> (Int, Int, Int, Int) {
        switch op {
        case let .equal(a1, a2, b1, b2), let .diff(a1, a2, b1, b2):
            return (a1, a2, b1, b2)
        }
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

    private static func applyNonOverlappingEdits(_ edits: [Edit], to text: String) -> String {
        guard !edits.isEmpty else { return text }
        let sorted = edits.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var accepted: [Edit] = []
        for edit in sorted {
            if let last = accepted.last, edit.range.lowerBound < last.range.upperBound {
                continue
            }
            accepted.append(edit)
        }
        return applyEdits(accepted, to: text)
    }
}
