import CoreGraphics
import Foundation

/// Lo que un desplegable decide sin dibujar nada: dónde se abre y adónde lleva cada tecla.
enum DropdownCore {
    static let margin: CGFloat = 8
    static let gap: CGFloat = 6
    static let maximumHeight: CGFloat = 340

    /// Debajo del control; encima si debajo no cabe, y con lo que haya si no cabe en ninguno. Se
    /// alinea con el borde del control que tenga más cerca el de la ventana.
    static func frame(trigger: CGRect, ideal: CGSize, container: CGSize) -> CGRect {
        let below = container.height - trigger.maxY - gap - margin
        let above = trigger.minY - gap - margin
        let wanted = min(ideal.height, maximumHeight)
        let opensDown = wanted <= below || below >= above
        let height = max(0, min(wanted, opensDown ? below : above))
        let width = min(max(ideal.width, trigger.width), container.width - margin * 2)
        let x = trigger.midX > container.width / 2 ? trigger.maxX - width : trigger.minX
        return CGRect(
            x: min(max(x, margin), container.width - margin - width),
            y: opensDown ? trigger.maxY + gap : trigger.minY - gap - height,
            width: width,
            height: height
        )
    }

    /// La siguiente opción que se pueda elegir en ese sentido, o la misma si no hay más.
    static func move(from index: Int?, by step: Int, enabled: [Bool]) -> Int? {
        var next = index.map { $0 + step } ?? (step > 0 ? 0 : enabled.count - 1)
        while enabled.indices.contains(next) {
            if enabled[next] { return next }
            next += step
        }
        return index
    }

    /// La primera opción que empieza por lo que se teclea, sin mirar tildes ni mayúsculas.
    static func match(_ typed: String, titles: [String], enabled: [Bool]) -> Int? {
        titles.indices.first { index in
            enabled[index] && titles[index].range(
                of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]
            ) != nil
        }
    }
}
