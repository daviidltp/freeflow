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
                // "Que sí, que sí" también es énfasis, no tartamudeo.
                let last = unit.lowercased().split(separator: " ").last.map(String.init) ?? ""
                if preservedSingleWordRepeats.contains(wordCount == 1 ? unit.lowercased() : last) {
                    return String(source[fullRange])
                }
                return unit
            }
        }

        text = SpokenCorrections.apply(text)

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

/// Aplica las correcciones dichas en voz alta cuando se ve qué sustituye a qué: lo nuevo
/// empieza con las mismas palabras que lo viejo. Si hay duda, el texto se queda como está.
enum SpokenCorrections {
    private static let word = #"[\p{L}\p{N}]+"#
    private static let marker = #"(?:no,? )?(?:perd[oó]n|mejor dicho|quiero decir|digo|rectifico|corrijo)"#
    /// Palabras seguidas, sin signos en medio ni repetir aquella por la que se empieza.
    private static func rest(_ most: Int) -> String { #"(?: (?!\1\b)[\p{L}\p{N}%€$-]+){1,\#(most)}"# }

    private static let rules: [(NSRegularExpression, String)] = [
        // "la práctica seis, perdón, la práctica siete".
        (#"\b(\#(word))\#(rest(6))(?:[,.]|\.{3}|…) \#(marker),? (?=\1 )"#, ""),
        // "el martes, no, el jueves". Sin la segunda coma es otra cosa: "la verde, no la azul".
        (#"\b(\#(word))\#(rest(2)), no, (?=\1 )"#, ""),
        // "a la que se corrige, a la que se escribe, perdón".
        (#"\b(\#(word) \#(word))\#(rest(6)), (?:o sea, )?(\1\#(rest(6))),? \#(marker)(?=[.,;:?!]|$)"#, "$2"),
        // "20000 tokens, o sea, 20000 dólares, perdón".
        (#"\b(\p{N}+)\#(rest(6)), o sea, (\1\#(rest(6))),? \#(marker)(?=[.,;:?!]|$)"#, "$2"),
        // "la velocidad de... Bueno, a la que": arranque en falso.
        (#"\b(?:de|a|en|con|por|para)(?:\.{3}|…) (?:bueno|o sea|eh),? (?=(?:de|a|en|con|por|para) )"#, ""),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }

    static func apply(_ input: String) -> String {
        rules.reduce(input) { text, rule in
            rule.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1)
        }
    }
}

/// El dictado local se termina siempre en el Mac. Solo pasa por el LLM lo que el usuario ha
/// pedido expresamente y no se puede hacer sin él: traducir, instrucciones propias o el estilo
/// «Excited!».
enum CohereCleanupRouter {
    static func canBypassLLM(
        outputLanguage: String,
        customSystemPrompt: String,
        style: WritingStyle,
        customStyleInstruction: String
    ) -> Bool {
        [outputLanguage, customSystemPrompt, customStyleInstruction]
            .allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && style != .excited
    }
}
