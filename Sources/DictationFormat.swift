import Foundation

/// Formato en texto plano para Limpio. Si faltan señales de enumeración, conservar la frase.
enum DictationFormat {
    private static let numbers = ["uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez"]
    private static let marker = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[,;:.]\h+)(?:y\h+)?("# + numbers.joined(separator: "|") + #"|[1-9]\d?)([,.:)])\h+"#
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
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "es_ES")
            formatter.numberStyle = .spellOut
            guard let value = formatter.number(from: spoken == "un" ? "uno" : spoken),
                  formatter.string(from: value) == (spoken == "un" ? "uno" : spoken) else { return nil }
            return "\(value) \(symbol)"
        }
        return nil
    }

    static func numberedList(_ input: String) -> String {
        guard !input.contains("\n") else { return input }
        let matches = marker.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard matches.count >= 2, let first = matches.first else { return input }
        let source = input as NSString
        let title = source.substring(to: first.range.location).trimmingCharacters(in: .whitespaces)
        let announced = heading.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        guard title.isEmpty || announced || source.substring(with: first.range).hasPrefix(":") else { return input }
        var lines = title.isEmpty ? [] : [title + ":"]
        for (index, match) in matches.enumerated() {
            let token = source.substring(with: match.range(at: 1)).lowercased()
            let number = Int(token) ?? numbers.firstIndex(of: token).map { $0 + 1 }
            // «Dos plátanos» puede ser una cantidad. Exigir pausa tras cada número hablado.
            guard number == index + 1 else { return input }
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : source.length
            let item = source.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespaces)
            guard let initial = item.first, !initial.isNumber else { return input }
            lines.append("\(index + 1). " + initial.uppercased() + item.dropFirst())
        }
        return lines.joined(separator: "\n")
    }
}
