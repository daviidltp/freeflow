import Foundation

/// Aplica el vocabulario personalizado a las transcripciones locales de Cohere en 2 capas:
/// 1. Uniones y mayúsculas exactas ("super whisper" -> "Superwhisper", "t3 code" -> "T3 Code").
/// 2. Lo que suena como un término: nombres propios que el modelo escribe a su manera
///    ("Bootkey" -> "Budky", "Tetris Code" -> "T3 Code").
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

    private static let properNounMinSimilarity = 0.85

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

    /// Capa 2: corrige lo que suena como un término del diccionario ("Bootkey" -> "Budky",
    /// "Tetris Code" -> "T3 Code"). Solo mira nombres propios: palabras en mayúscula. Una sola
    /// palabra que abre frase no se toca, porque ahí la mayúscula no dice nada.
    static func applyProperNounPhonetic(to text: String, terms: [String]) -> String {
        let tokens = tokenize(text)
        let known = Set(terms.flatMap { [normalizedKey($0)] + $0.split(separator: " ").map { normalizedKey(String($0)) } })
        let sounds = terms.filter { normalizedKey($0).count >= 5 }.map { term in
            (term: term, codes: term.split(separator: " ").map { phoneticCode(String($0)) })
        }
        var edits: [Edit] = []
        var index = 0
        while index < tokens.count {
            var best: (score: Double, term: String, length: Int)?
            for (term, codes) in sounds where index + codes.count <= tokens.count {
                let window = tokens[index..<(index + codes.count)]
                let span = window.first!.range.lowerBound..<window.last!.range.upperBound
                guard window.allSatisfy({ $0.raw.first!.isUppercase || $0.raw.first!.isNumber }),
                      !window.allSatisfy({ known.contains($0.key) }),
                      !containsBoundaryPunctuation(String(text[span])),
                      codes.count > 1 || !isSentenceStart(span.lowerBound, in: text),
                      let score = soundSimilarity(window.map { phoneticCode($0.raw) }, codes) else { continue }
                if score > best?.score ?? 0 { best = (score, term, codes.count) }
            }
            if let best {
                let span = tokens[index].range.lowerBound..<tokens[index + best.length - 1].range.upperBound
                edits.append(Edit(range: span, replacement: best.term))
                index += best.length
            } else {
                index += 1
            }
        }
        return applyEdits(edits, to: text)
    }

    /// Parecido entre lo oído y un término, o `nil` si no llega. Cada palabra tiene que parecerse
    /// por sí sola: "T3 Core" no es "T3 Code" por mucho que la primera coincida.
    private static func soundSimilarity(_ heard: [String], _ term: [String]) -> Double? {
        guard heard.first?.first.map({ blurred(String($0)) }) == term.first?.first.map({ blurred(String($0)) }),
              zip(heard, term).allSatisfy({
                  sequenceSimilarity($0, $1) >= 0.78 && sequenceSimilarity(blurred($0), blurred($1)) >= 0.80
              }) else { return nil }
        let score = sequenceSimilarity(blurred(heard.joined()), blurred(term.joined()))
        return score >= properNounMinSimilarity ? score : nil
    }

    /// Si algo de lo dicho suena, aunque sea de lejos, como el término. Más laxo que la corrección
    /// automática: sirve para descartar un nombre que nadie ha pronunciado.
    static func isHeard(_ term: String, in text: String) -> Bool {
        let codes = tokenize(text).map { blurred(phoneticCode($0.raw)) }
        let sound = blurred(phoneticCode(term))
        let words = term.split(separator: " ")
        // El final también tiene que sonar: "Whisper lo" se parece a "Wispr Flow" solo por el principio.
        let ending = words.count > 1 ? blurred(phoneticCode(String(words[words.count - 1]))) : ""
        return (1...(words.count + 1)).contains { length in
            codes.indices.dropLast(length - 1).contains { start in
                let heard = collapsed(codes[start..<(start + length)].joined())
                return sequenceSimilarity(heard, sound) > 0.70
                    && (ending.isEmpty || sequenceSimilarity(String(heard.suffix(ending.count)), ending) >= 0.60)
            }
        }
    }

    /// El primer término que puede estar en el texto mal oído. Un nombre suele salir en mayúscula
    /// («Claudia»); en minúscula tiene que parecerse más («la noción» → «Notion»), o saltaría con «todo».
    static func firstMisheard(of terms: [String], in text: String) -> String? {
        let heard = tokenize(text).map { token in
            (code: blurred(phoneticCode(token.raw)),
             isName: token.raw.first!.isUppercase && !isSentenceStart(token.range.lowerBound, in: text))
        }
        return terms.first { term in
            let sound = blurred(phoneticCode(term))
            return (1...(term.split(separator: " ").count + 1)).contains { size in
                heard.indices.dropLast(size - 1).contains { start in
                    let window = heard[start..<(start + size)]
                    let code = collapsed(window.map(\.code).joined())
                    let minimum = window.contains(where: \.isName) ? 0.7 : 0.8
                    // Con longitudes tan distintas no puede llegar: se ahorra la comparación.
                    guard Double(2 * min(code.count, sound.count)) >= minimum * Double(code.count + sound.count) else { return false }
                    return sequenceSimilarity(code, sound) >= minimum
                }
            }
        }
    }

    private static func isSentenceStart(_ position: String.Index, in text: String) -> Bool {
        text[..<position].last { !$0.isWhitespace || $0.isNewline }.map { $0.isNewline || ".…?!¿¡:«“\"".contains($0) } ?? true
    }

    // MARK: - Fonética y alineamiento

    static func normalizedKey(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Cómo suena con oído español.
    static func phoneticCode(_ text: String) -> String {
        // Una letra suelta delante de una cifra se dice por su nombre: "T3" -> "te tres".
        var s = normalizedKey(text.replacingOccurrences(of: #"\b[Tt](?=\d)"#, with: "te", options: .regularExpression))
        let rules: [(String, String)] = [
            ("3", "tres"), ("ph", "f"), ("qu", "k"), ("dgie", "dki"), ("dg", "dk"),
            ("oo", "u"), ("ee", "i"), ("ey", "i"), ("w", "u"), ("y", "i"), ("z", "s"), ("v", "b"),
            ("ce", "se"), ("ci", "si"), ("ck", "k"), ("c", "k"), ("h", ""), ("x", "ks"),
        ]
        for (target, replacement) in rules {
            s = s.replacingOccurrences(of: target, with: replacement)
        }
        return collapsed(s)
    }

    /// Sin distinguir b/p, d/t ni g/k, que son las que el modelo confunde en los nombres ingleses.
    private static func blurred(_ code: String) -> String {
        collapsed(String(code.map { ["d": "t", "g": "k", "p": "b"][$0] ?? $0 }))
    }

    private static func collapsed(_ code: String) -> String {
        code.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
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
