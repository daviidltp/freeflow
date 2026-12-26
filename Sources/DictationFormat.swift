import Foundation

/// Formato en texto plano para Limpio. Si faltan señales de enumeración, conservar la frase.
enum DictationFormat {
    private static let numbers: [String] = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.numberStyle = .spellOut
        return (1...100).map { formatter.string(from: NSNumber(value: $0)) ?? String($0) }
    }()
    private static let marker = try! NSRegularExpression(
        pattern: #"(?i)(?:^|(?:[,;:]|(?<=[.!?]))\s+(?:y\h+)?|\n\s*|\h+y\h+)("# + numbers.joined(separator: "|") + #"|[1-9]\d*)([,.:)])\h+"#
    )
    private static let heading = try! NSRegularExpression(
        pattern: #"(?i)^(?:lista\b|pasos\b|tareas\b|pendientes\b|puntos\b|.{1,60}\b(?:cosas|motivos|pasos|tareas|puntos)$)"#
    )

    /// Solo cantidades completas y sin contexto ambiguo. El lector de números admite prefijos,
    /// así que se exige que al volver a escribir el número coincida la frase entera.
    static func standaloneAmount(_ input: String) -> String? {
        let phrase = input.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        for (suffix, symbol) in [(" euros", "€"), (" euro", "€"), (" por ciento", "%")] where phrase.hasSuffix(suffix) {
            let spoken = String(phrase.dropLast(suffix.count))
                .replacingOccurrences(of: "veintiún", with: "veintiuno")
                .replacingOccurrences(of: #"\bun$"#, with: "uno", options: .regularExpression)
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "es_ES")
            formatter.numberStyle = .spellOut
            guard let value = formatter.number(from: spoken),
                  formatter.string(from: value) == spoken else { return nil }
            return "\(value) \(symbol)"
        }
        return nil
    }

    static func listMarkers(_ text: String) -> [Int] {
        text.split(separator: "\n").compactMap { line in
            let trimmed = line.drop(while: { $0.isWhitespace })
            guard let dot = trimmed.firstIndex(of: "."), trimmed[dot...].hasPrefix(". ") else { return nil }
            return Int(trimmed[..<dot])
        }
    }

    /// Solo para comparar con la respuesta, nunca para cambiar el texto que se pega.
    /// Una cifra cuenta como conocida si se puede leer con las palabras del dictado.
    static func comparisonText(_ text: String, answer: String) -> String {
        guard answer.contains(where: \.isNumber) else { return text }
        var result = text.lowercased()
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "es_ES")
        formatter.numberStyle = .spellOut
        let ordinals = ["primero", "segundo", "tercero", "cuarto", "quinto", "sexto", "séptimo", "octavo", "noveno", "décimo"]
        let markers = Set(listMarkers(answer))
        let tokens = answer.split { !$0.isNumber && $0 != ":" }
        // Comparar primero las horas y después las cantidades de mayor a menor
        // para no sustituir «cuatro» dentro de «treinta y cuatro» antes de tiempo.
        let ordered = Set(tokens).sorted { lhs, rhs in
            if lhs.contains(":") != rhs.contains(":") { return lhs.contains(":") }
            return (Int(lhs) ?? 0) > (Int(rhs) ?? 0)
        }
        for token in ordered {
            let parts = token.split(separator: ":")
            guard let first = parts.first, let n = Int(first), (0...999_999).contains(n) else { continue }
            if parts.count == 2, n < 24, let minute = Int(parts[1]), (0..<60).contains(minute) {
                let hour = (n + 11) % 12 + 1
                guard let name = hour == 1 ? "una" : formatter.string(from: NSNumber(value: hour)) else { continue }
                let minutes: String
                switch minute {
                case 0: minutes = "(?: en punto)?"
                case 15: minutes = " y (?:cuarto|quince)"
                case 30: minutes = " y (?:media|treinta)"
                default: minutes = " y " + numbers[minute - 1]
                }
                let period = n == 12 ? "del mediodía|de la tarde" :
                    (n >= 12 ? "de la (?:tarde|noche)" : "de la (?:mañana|madrugada)")
                let suffix = n > 12 ? "(?: (?:\(period))|(?= a ))" : "(?: (?:\(period)))?"
                result = result.replacingOccurrences(
                    of: "\\b" + name + minutes + suffix + "\\b",
                    with: String(token), options: .regularExpression
                )
            } else if parts.count == 1, let spoken = formatter.string(from: NSNumber(value: n)) {
                var names = [spoken]
                if spoken.hasSuffix("uno") {
                    names.append(spoken.replacingOccurrences(of: "veintiuno", with: "veintiún")
                        .replacingOccurrences(of: #"\buno$"#, with: "un", options: .regularExpression))
                }
                if markers.contains(n), (1...ordinals.count).contains(n) { names.append(ordinals[n - 1]) }
                result = result.replacingOccurrences(
                    of: "\\b(?:" + names.joined(separator: "|") + ")\\b", with: String(n), options: .regularExpression
                )
            }
        }
        return result
    }

    static func numberedList(_ input: String) -> String {
        let matches = marker.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard matches.count >= 2, let first = matches.first else { return input }
        let source = input as NSString
        let title = source.substring(to: first.range.location).trimmingCharacters(in: .whitespaces)
        let headingText = title.trimmingCharacters(in: .punctuationCharacters)
        let announced = heading.firstMatch(in: headingText, range: NSRange(headingText.startIndex..., in: headingText)) != nil
        let separator = source.substring(with: first.range)
        let sentence = title.last.map { ".?!".contains($0) } ?? false
        let separateIntro = sentence || separator.hasPrefix("\n")
        // Una introducción libre exige una secuencia inequívoca o una señal de enumeración.
        let explicit = title.range(of: #"(?i)\b(?:enumero|enumerando|enumerar|siguientes)\b"#,
                                   options: .regularExpression) != nil
        guard title.isEmpty || announced || separator.hasPrefix(":") ||
              (separateIntro && (explicit || matches.count >= 3)) else { return input }
        if listMarkers(input).count == matches.count { return input }
        var lines = title.isEmpty ? [] : [title + (separateIntro ? "\n" : ":")]
        for (index, match) in matches.enumerated() {
            let token = source.substring(with: match.range(at: 1)).lowercased()
            let number = Int(token) ?? numbers.firstIndex(of: token).map { $0 + 1 }
            // «Dos plátanos» puede ser una cantidad. Exigir pausa tras cada número hablado.
            guard number == index + 1 else { return input }
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : source.length
            var item = source.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespaces)
            if index == matches.count - 1,
               let transition = item.range(of: #"(?<=[.!?])\h+(?=(?:Por otra parte|Por otro lado|Cambiando de tema)\b)"#,
                                           options: .regularExpression) {
                item.replaceSubrange(transition, with: "\n\n")
            }
            guard let initial = item.first, !initial.isNumber else { return input }
            lines.append("\(index + 1). " + initial.uppercased() + item.dropFirst())
        }
        return lines.joined(separator: "\n")
    }
}
