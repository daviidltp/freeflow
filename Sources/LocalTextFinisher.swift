import Foundation

/// Último repaso del dictado local, sin red ni cuota: saltos de línea dictados, párrafos en
/// textos largos y el estilo de escritura de la app (mayúsculas, punto final y ¿ ¡).
enum LocalTextFinisher {
    static let paragraphMinWords = 40
    static let splitFromWords = 70

    private static let spokenBreakRegex = try! NSRegularExpression(
        // Entre comillas o con un artículo o preposición delante se está hablando de ello:
        // "en el salto de línea", "sin salto de línea".
        pattern: #"(?i)[\s,.;:]*(?<![«"“'])(?<!\b(?:el|un|al|del|la|una|de|en|con|sin|ni|por|para|como|lo|ese|este|esa|esta|otro|otra|cada|mi|tu|su|es|son|hay|ning[uú]n|alg[uú]n|the|a) )\b(?:punto y aparte|nueva l[ií]nea|nuevo p[aá]rrafo|salto de l[ií]nea|new line|new paragraph)\b[\s,.;:]*"#
    )

    /// Arranques con los que se cambia de tema al hablar.
    private static let topicOpeners = [
        "luego", "además", "también", "por otro lado", "por otra parte", "otra cosa", "y otra cosa",
        "y luego", "y también", "y además", "aparte", "después", "por último", "por cierto", "en cuanto a",
        "ahora", "y ahora", "entonces", "bueno", "vale", "also", "then", "another thing", "finally", "by the way",
    ]

    static func finish(_ input: String, style: WritingStyle, vocabulary: [String] = []) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = DictationFormat.standaloneAmount(text) ?? DictationFormat.numberedList(applySpokenBreaks(text))
        text = text.components(separatedBy: "\n").map(splitParagraphs).joined(separator: "\n")
        return apply(style, to: text, vocabulary: vocabulary)
    }

    /// Texto sin IA para un punto del panel de Estilo, para sus ejemplos. Los dictados siguen los
    /// mismos pasos en `AppState.finishHeard`, con el diccionario en medio.
    static func finish(
        heard: String,
        style: WritingStyle,
        cleanup: CleanupLevel,
        vocabulary: [String] = []
    ) -> String {
        switch cleanup {
        case .verbatim:
            return apply(style, to: heard.trimmingCharacters(in: .whitespacesAndNewlines), vocabulary: vocabulary)
        case .noFillers:
            return apply(
                style, to: LocalTranscriptCleaner.clean(heard, applyingCorrections: false), vocabulary: vocabulary
            )
        case .clean:
            return finish(LocalTranscriptCleaner.clean(heard), style: style, vocabulary: vocabulary)
        }
    }

    static func applySpokenBreaks(_ input: String) -> String {
        let range = NSRange(input.startIndex..., in: input)
        guard spokenBreakRegex.firstMatch(in: input, range: range) != nil else { return input }
        let pieces = spokenBreakRegex
            .stringByReplacingMatches(in: input, range: range, withTemplate: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return pieces.enumerated().map { index, piece in
            let sentence = uppercasingFirstLetter(piece)
            let closed = sentence.last.map { ".?!…:".contains($0) } ?? true
            return index < pieces.count - 1 && !closed ? sentence + "." : sentence
        }.joined(separator: "\n")
    }

    /// Parte los dictados largos por frases completas: al cambiar de tema o cuando el párrafo
    /// ya es largo. Nunca cambia una palabra.
    static func splitParagraphs(_ input: String) -> String {
        guard wordCount(input) >= splitFromWords else { return input }
        var paragraphs: [String] = []
        var current = ""
        var remaining = wordCount(input)
        for sentence in sentences(input) {
            let words = wordCount(current)
            let changesTopic = startsNewTopic(sentence)
            if words >= (changesTopic ? paragraphMinWords : paragraphMinWords * 2), remaining >= paragraphMinWords / 2 {
                paragraphs.append(current)
                current = ""
            }
            current += current.isEmpty ? sentence : " " + sentence
            remaining -= wordCount(sentence)
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs.joined(separator: "\n\n")
    }

    static func apply(_ style: WritingStyle, to input: String, vocabulary: [String]) -> String {
        guard style == .casual || style == .veryCasual else { return input }
        let keepCapitals = Set(vocabulary.flatMap { $0.split(separator: " ").map(String.init) })
        return input.components(separatedBy: "\n").map { line in
            var text = line.replacingOccurrences(of: "¿", with: "").replacingOccurrences(of: "¡", with: "")
            if text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
            return style == .veryCasual ? lowercasingWords(text, except: keepCapitals) : text
        }.joined(separator: "\n")
    }

    /// Deja las siglas y los nombres del diccionario; el resto pasa a minúsculas.
    private static func lowercasingWords(_ text: String, except keep: Set<String>) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { chunk -> String in
            let word = chunk.trimmingCharacters(in: .punctuationCharacters)
            let capitals = word.filter(\.isUppercase).count
            if keep.contains(word) || capitals > 1 || (capitals == 1 && word.contains(where: \.isNumber)) {
                return String(chunk)
            }
            return chunk.lowercased()
        }.joined(separator: " ")
    }

    private static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            current += current.isEmpty ? String(word) : " " + word
            if let last = word.last, ".?!…".contains(last) {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func startsNewTopic(_ sentence: String) -> Bool {
        let start = sentence.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "¿¡ "))
        return topicOpeners.contains { opener in
            guard start.hasPrefix(opener) else { return false }
            return start.dropFirst(opener.count).first.map { !$0.isLetter } ?? true
        }
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private static func uppercasingFirstLetter(_ text: String) -> String {
        guard let index = text.firstIndex(where: \.isLetter),
              text[..<index].allSatisfy({ !$0.isNumber }) else { return text }
        return text.replacingCharacters(in: index...index, with: text[index].uppercased())
    }
}
