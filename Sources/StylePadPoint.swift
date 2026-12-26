import Foundation

/// Cuánto se toca lo que se ha dicho.
enum CleanupLevel: String, CaseIterable {
    /// Las mismas palabras que se han oído, en el mismo orden. Solo cambian mayúsculas y puntuación.
    case verbatim
    /// Fuera muletillas y tartamudeos. Lo demás se queda, también las rectificaciones.
    case noFillers
    /// La limpieza completa: rectificaciones, párrafos y, si está encendida, la IA.
    case clean
}

/// Un punto de la cuadrícula del panel de Estilo. Hacia abajo, más informal; hacia la derecha,
/// más limpio. La cuadrícula tiene nueve zonas y todos los puntos de una zona hacen lo mismo.
struct StylePadPoint: Equatable {
    static let columns = 13
    static let rows = 9

    let column: Int
    let row: Int

    init(column: Int, row: Int) {
        self.column = min(max(column, 0), Self.columns - 1)
        self.row = min(max(row, 0), Self.rows - 1)
    }

    init(style: WritingStyle, cleanup: CleanupLevel) {
        let row: Int
        switch style {
        case .formal, .excited: row = 0
        case .casual: row = Self.rows / 2
        case .veryCasual: row = Self.rows - 1
        }
        let column: Int
        switch cleanup {
        case .verbatim: column = 0
        case .noFillers: column = Self.columns / 2
        case .clean: column = Self.columns - 1
        }
        self.init(column: column, row: row)
    }

    var style: WritingStyle { WritingStyle.padStyles[row * 3 / Self.rows] }

    var cleanup: CleanupLevel {
        switch column {
        case ..<4: return .verbatim
        case ..<9: return .noFillers
        default: return .clean
        }
    }
}
