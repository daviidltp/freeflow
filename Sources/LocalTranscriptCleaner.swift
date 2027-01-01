import Foundation

/// Limpieza instantánea en local (<1 ms, 0 cuota) para Cohere Transcribe 2:
/// quita muletillas puras, repeticiones por tartamudeo, cortes falsos entre pausas
/// y extensiones de archivo dictadas ("punto md" -> ".md").
enum LocalTranscriptCleaner {
    /// Lo que sí se repite a propósito para dar énfasis en español o inglés.
    private static let preservedRepeats: Set<String> = [
        "que sí", "que no", "que ya",
        "no", "muy", "sí", "si", "ya", "bueno", "venga", "ja",
        "vale", "super", "súper", "mucho", "muchísimo", "nada", "poco",
        "very", "really", "yes", "ha",
    ]

    private static let fillerRegex = try! NSRegularExpression(
        pattern: #"(?i)(^|[\s,.;¿¡])(?:e+h+m*|e+m+|(?<![0-9] )m{2,}|u+h+m*)\b[,.…]*(?=\s|$)"#,
        options: []
    )

    /// Solo con coma o puntos suspensivos detrás: sin ellos puede ser una palabra («das ist eh egal»).
    private static let punctuatedFillerRegex = try! NSRegularExpression(
        pattern: #"(?i)(^|[.?!]\s+|[\s,;¿¡])(?:e+h+m*|(?<![0-9] )m{2,}|u+h+m*)(?:,|…|\.{3})[ \t]*((?-i:[¿¡]?[a-záéíóúüñ](?!\p{Lu})))?"#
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

    private static let repeatRegexes: [NSRegularExpression] = (1...4).reversed().map { n in
        let prefix = String(repeating: #"[\p{L}\p{N}]+\s+"#, count: n - 1)
        let pattern = #"(?i)(?<![\p{L}\p{N}])("# + prefix + #"[\p{L}\p{N}]+)(?:,?\s+\1(?![\p{L}\p{N}]))+"#
        return try! NSRegularExpression(pattern: pattern)
    }

    private static let spaceBeforePunctuationRegex = try! NSRegularExpression(
        pattern: #"\s+([,.;:?!])|(?<=[¿¡])\s+"#
    )

    private static let emailRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}._%+-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+"#)

    private static let multiSpaceRegex = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#
    )

    private static let sentenceStartRegex = try! NSRegularExpression(
        pattern: #"((?:^|[.?!]\s+)[¿¡]?)([a-záéíóúüñ])"#
    )

    /// Con `applyingCorrections: false` solo quita ruido: «el martes, no, el jueves» se queda entero.
    static func clean(_ input: String, applyingCorrections: Bool = true) -> String {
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
        for regex in repeatRegexes {
            text = replaceMatches(in: text, regex: regex) { match, source in
                guard let groupRange = Range(match.range(at: 1), in: source),
                      let fullRange = Range(match.range, in: source) else {
                    return ""
                }
                let unit = String(source[groupRange])
                if preservedRepeats.contains(unit.lowercased()) {
                    return String(source[fullRange])
                }
                return unit
            }
        }

        if applyingCorrections { text = SpokenCorrections.apply(text) }

        // 3. Extensiones dictadas ("agents punto md" -> "agents.md").
        for (regex, template) in spokenExtensionRegexes {
            text = regex.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: template
            )
        }

        // Los correos nunca llevan tildes ("david.lópez@..." -> "david.lopez@...").
        text = replaceMatches(in: text, regex: emailRegex) { match, source in
            Range(match.range, in: source).map { source[$0].folding(options: .diacriticInsensitive, locale: nil) } ?? ""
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

    /// Las muletillas que se le escapan al LLM. No toca nada más de lo que ha escrito.
    static func removePunctuatedFillers(_ input: String) -> String {
        replaceMatches(in: input, regex: punctuatedFillerRegex) { match, source in
            let before = Range(match.range(at: 1), in: source).map { String(source[$0]) } ?? ""
            let next = Range(match.range(at: 2), in: source).map { String(source[$0]) } ?? ""
            let startsSentence = before.isEmpty || before.contains { ".?!\n".contains($0) }
            return before + (startsSentence ? next.uppercased() : next)
        }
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

/// Aplica las correcciones dichas en voz alta solo cuando se ve qué sustituye a qué: lo nuevo
/// empieza igual que lo viejo. Si hay duda, el texto se queda como está.
enum SpokenCorrections {
    private static let word = #"[\p{L}\p{N}]+"#
    private static let marker = #"(?:no,? )?(?:perd[oó]n|mejor dicho|rectifico)"#
    private static let article = "(?:el|la|los|las|un|una)"
    private static let opener = "(?:(?:a|de|en|con|por|para) )?\(article)|al|del|a|de|en|con|por|para"
    /// Hasta 6 palabras seguidas, sin signos en medio ni repetir aquellas por las que se empieza.
    private static let rest = #"(?: (?!\1\b)[\p{L}\p{N}%€$-]+){1,6}"#

    private static let rules: [(NSRegularExpression, String)] = [
        // "la práctica seis, perdón, la práctica siete": se repite también el nombre.
        (#"\b((?:\#(opener)) (?!\#(article)\b)\#(word))\#(rest)(?:,|\.{3}|…) \#(marker),? (?=\1 )"#, ""),
        // Lo mismo en dos frases, si la segunda no dice nada más: "...la práctica seis. Perdón, la práctica siete."
        (#"\b((?:\#(opener)) (?!\#(article)\b)\#(word))\#(rest)\. \#(marker),? (?=\1 \#(word)(?:[.,;:?!]|$))"#, ""),
        // "el martes, no, el jueves": una palabra por otra, y ahí acaba la frase.
        (#"(?<=[\p{L}\p{N}] )(\#(opener)) (?!\#(article)\b)\#(word), (?:no|perd[oó]n|no,? perd[oó]n), (?=\1 \#(word)(?:[.,;:?!]|$))"#, ""),
        // "a la que se corrige, a la que se escribe, perdón"; no "no te he visto, no te he escrito, perdón".
        (#"\b(?=(?:\#(opener)) )(\#(word) \#(word) \#(word))\#(rest), (?:o sea, )?(\1\#(rest)), \#(marker)(?=[.,;:?!]|$)"#, "$2"),
        // "la velocidad de... Bueno, a la que": arranque en falso.
        (#"\b(?:de|a|en|con|por|para)(?:\.{3}|…) (?:bueno|o sea),? (?=(?:al|del|(?:a|de|en|con|por|para) \#(article)) que )"#, ""),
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
