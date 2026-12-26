enum ShortcutNames {
    /// Los nombres de tecla se guardan en inglés; solo se traducen para verlos.
    static func spanish(_ name: String) -> String {
        [
            ("Disabled", "Desactivado"),
            ("Right Cmd", "Cmd derecha"),
            ("Right Ctrl", "Ctrl derecha"),
            ("Right Option", "Opción derecha"),
            ("Right Shift", "Mayús derecha"),
            ("Option", "Opción"),
            ("Shift", "Mayús"),
            ("Space", "Espacio"),
        ].reduce(name) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
