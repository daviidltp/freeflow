import Foundation

/// Limpieza instantánea en local (<1 ms, 0 cuota) para Cohere Transcribe 2:
/// quita muletillas puras, repeticiones por tartamudeo, cortes falsos entre pausas
/// y extensiones de archivo dictadas ("punto md" -> ".md").
enum LocalTranscriptCleaner {
    /// Palabras que sí se repiten a propósito para dar énfasis en español o inglés.
    private static let preservedSingleWordRepeats: Set<String> = [
        "no", "muy", "sí", "si", "ya", "bueno", "venga", "ja",
        "vale", "super", "súper", "mucho", "muchísimo", "nada", "poco",
        "very", "really", "yes", "ha",
    ]

    private static let fillerRegex = try! NSRegularExpression(
        pattern: #"(?i)(^|[\s,.;¿¡])(?:e+h+m*|e+m+|m{2,}|u+h+m*)\b[,.…]*(?=\s|$)"#,
        options: []
    )

    private static let boundarySplitRegex = try! NSRegularExpression(
        pattern: #"\b(o sea|o|y|que|de|a|en|con|pero|porque|si)\.\s+([A-ZÁÉÍÓÚÑ])"#,
        options: [.caseInsensitive]
    )

    private static let spokenExtensionRegexes: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"(?i)\s*\bpunto\s+m\s*d\b"#), ".md"),
        (try! NSRegularExpression(pattern: #"(?i)\s*\bdot\s+m\s*d\b"#), ".md"),
        (try! NSRegularExpression(pattern: #"(?i)\s*\bpunto\s+(swift|json|yaml|yml|toml|ts|tsx|js|jsx|py|sh|csv|pdf|png|jpg|html|css|sql|txt|env|log)\b"#), ".$1"),
    ]

    private static let repeatRegexes: [(Int, NSRegularExpression)] = (1...4).reversed().map { n in
        let prefix = String(repeating: #"[\p{L}\p{N}]+\s+"#, count: n - 1)
        let pattern = #"(?i)(?<![\p{L}\p{N}])("# + prefix + #"[\p{L}\p{N}]+)(?:,?\s+\1(?![\p{L}\p{N}]))+"#
        return (n, try! NSRegularExpression(pattern: pattern))
    }

    private static let spaceBeforePunctuationRegex = try! NSRegularExpression(
        pattern: #"\s+([,.;:?!])"#
    )

    private static let multiSpaceRegex = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#
    )

    private static let sentenceStartRegex = try! NSRegularExpression(
        pattern: #"(^|[.?!]\s+)([a-záéíóúüñ])"#
    )

    static func clean(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = healBoundarySplits(text)

        // 1. Quita muletillas puras ("eh", "em", "mmm", "uh").
        text = fillerRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "$1"
        )
        text = collapseSpaces(text)

        // 2. Quita tartamudeos de 1 a 4 palabras ("que me que me", "de de").
        for (wordCount, regex) in repeatRegexes {
            text = replaceMatches(in: text, regex: regex) { match, source in
                guard let groupRange = Range(match.range(at: 1), in: source),
                      let fullRange = Range(match.range, in: source) else {
                    return ""
                }
                let unit = String(source[groupRange])
                if wordCount == 1 && preservedSingleWordRepeats.contains(unit.lowercased()) {
                    return String(source[fullRange])
                }
                return unit
            }
        }

        // 3. Extensiones dictadas ("agents punto md" -> "agents.md").
        for (regex, template) in spokenExtensionRegexes {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: template
            )
        }

        text = collapseSpaces(text)
        text = spaceBeforePunctuationRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "$1"
        )
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 4. Restaura mayúscula al inicio de frase si se quitó una muletilla delante.
        text = replaceMatches(in: text, regex: sentenceStartRegex) { match, source in
            guard let prefixRange = Range(match.range(at: 1), in: source),
                  let letterRange = Range(match.range(at: 2), in: source) else {
                return ""
            }
            return String(source[prefixRange]) + String(source[letterRange]).uppercased()
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Une cortes falsos que aparecen en pausas entre trozos ("O sea. Noto" -> "O sea, noto",
    /// "Y. Entonces" -> "Y entonces").
    static func healBoundarySplits(_ input: String) -> String {
        replaceMatches(in: input, regex: boundarySplitRegex) { match, source in
            guard let wordRange = Range(match.range(at: 1), in: source),
                  let nextRange = Range(match.range(at: 2), in: source) else {
                return ""
            }
            let connector = String(source[wordRange])
            let nextLetter = String(source[nextRange]).lowercased()
            if connector.lowercased() == "o sea" {
                return "\(connector), \(nextLetter)"
            }
            return "\(connector) \(nextLetter)"
        }
    }

    private static func collapseSpaces(_ input: String) -> String {
        multiSpaceRegex.stringByReplacingMatches(
            in: input,
            range: NSRange(input.startIndex..., in: input),
            withTemplate: " "
        )
    }

    private static func replaceMatches(
        in input: String,
        regex: NSRegularExpression,
        transform: (NSTextCheckingResult, String) -> String
    ) -> String {
        let matches = regex.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard !matches.isEmpty else { return input }
        var result = input
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let replacement = transform(match, result)
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }
}

/// Decide cuándo el texto ya limpio de Cohere se puede pegar al instante (0 ms, 0 cuota)
/// y cuándo compensa pasarlo por el LLM (párrafos en dictados largos, autocorrecciones,
/// correos, estilos personalizados o traducción).
enum CohereCleanupRouter {
    static let maxLocalOnlySeconds = 25.0
    static let maxLocalOnlyWords = 70

    static func canBypassLLM(
        cleanedTranscript: String,
        recordedSeconds: Double,
        outputLanguage: String,
        styleInstruction: String?,
        customSystemPrompt: String,
        appName: String?,
        bundleIdentifier: String?,
        windowTitle: String?
    ) -> Bool {
        guard outputLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard (styleInstruction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty else { return false }
        guard customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !AdaptiveCleanupRouter.isEmailApp(
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            windowTitle: windowTitle
        ) else { return false }

        let trimmed = cleanedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard recordedSeconds < maxLocalOnlySeconds, words.count <= maxLocalOnlyWords else { return false }

        // Autocorrecciones o comandos de formato explícito ("lista", "nueva línea", etc.) pasan por el LLM.
        if AdaptiveCleanupRouter.containsSelfCorrectionCue(trimmed) { return false }
        if AdaptiveCleanupRouter.containsFillerOrFormattingCue(trimmed) { return false }
        return true
    }
}
