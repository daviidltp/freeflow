import UIKit

/// Las teclas del teclado, hechas con UIKit para que respondan como las de Apple:
/// una sola zona táctil sin huecos muertos, varios dedos a la vez, globo con la
/// letra al pulsar, tildes al mantener y borrado continuo.
final class KeyGridView: UIView, UIInputViewAudioFeedback {
    enum Action: Equatable {
        case character(String)
        case shift, delete, space, returnKey
        case toggleSymbols      // 123 / ABC
        case toggleSymbolPage   // #+= / 123
        case nextKeyboard       // emoji / globo
        case toggleSize         // completo / reducido
    }

    struct Key {
        let action: Action
        let label: String?
        let icon: String?
        let width: CGFloat      // en unidades de tecla
        let isSpecial: Bool
        var frame: CGRect = .zero
    }

    // Medidas del teclado de Apple en vertical.
    static let keyHeight: CGFloat = 42
    static let rowGap: CGFloat = 11
    static let keyGap: CGFloat = 6
    static let sideMargin: CGFloat = 3
    static let topPadding: CGFloat = 6

    static func height(rows: Int) -> CGFloat {
        topPadding + CGFloat(rows) * keyHeight + CGFloat(rows - 1) * rowGap + 4
    }

    var enableInputClicksWhenVisible: Bool { true }

    weak var model: KeyboardModel?

    private var rows: [[Key]] = []
    private var caps: [UIView] = []
    private var signature = ""

    private var activeTouch: UITouch?
    private var activeIndex: (row: Int, col: Int)?
    private var deleteTimer: Timer?
    private var longPressTimer: Timer?
    private var lastShiftTap = Date.distantPast

    private let popup = KeyPopup()
    private let accentPopup = AccentPopup()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        backgroundColor = .clear
        addSubview(popup)
        addSubview(accentPopup)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Configuración

    func configure(mode: KeyboardModel.Mode, symbolsPage: Int, expanded: Bool, shift: KeyboardModel.Shift, showsGlobe: Bool) {
        let newSignature = "\(mode)-\(symbolsPage)-\(expanded)-\(shift)-\(showsGlobe)"
        guard newSignature != signature else { return }
        signature = newSignature
        rows = Self.layout(mode: mode, symbolsPage: symbolsPage, expanded: expanded, shift: shift, showsGlobe: showsGlobe)
        setNeedsLayout()
    }

    private static func layout(mode: KeyboardModel.Mode, symbolsPage: Int, expanded: Bool,
                               shift: KeyboardModel.Shift, showsGlobe: Bool) -> [[Key]] {
        func char(_ text: String) -> Key {
            let shown = shift == .off ? text : text.uppercased()
            return Key(action: .character(shown), label: shown, icon: nil, width: 1, isSpecial: false)
        }
        func special(_ action: Action, label: String? = nil, icon: String? = nil, width: CGFloat) -> Key {
            Key(action: action, label: label, icon: icon, width: width, isSpecial: true)
        }
        let shiftIcon: String = switch shift {
        case .off: "shift"
        case .once: "shift.fill"
        case .locked: "capslock.fill"
        }
        let shiftKey = special(.shift, icon: shiftIcon, width: 1.35)
        let deleteKey = special(.delete, icon: "delete.left", width: 1.35)

        let bottom: [Key] = [
            special(.toggleSymbols, label: mode == .symbols ? "ABC" : "123", width: 1.3),
            special(.nextKeyboard, icon: showsGlobe ? "globe" : "face.smiling", width: 1.15),
            special(.toggleSize, icon: expanded ? "keyboard.chevron.compact.down" : "keyboard", width: 1.15),
            Key(action: .space, label: "espacio", icon: nil, width: 4.2, isSpecial: false),
            special(.returnKey, label: "intro", width: 2.2),
        ]

        if mode == .symbols {
            let pages: [[[String]]] = [
                [["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
                 ["-", "/", ":", ";", "(", ")", "€", "&", "@", "\""],
                 [".", ",", "¿", "?", "¡", "!", "'"]],
                [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
                 ["_", "\\", "|", "~", "<", ">", "$", "£", "¥", "•"],
                 [".", ",", "¿", "?", "¡", "!", "'"]],
            ]
            let page = pages[symbolsPage]
            let toggle = special(.toggleSymbolPage, label: symbolsPage == 0 ? "#+=" : "123", width: 1.35)
            return [
                page[0].map { Key(action: .character($0), label: $0, icon: nil, width: 1, isSpecial: false) },
                page[1].map { Key(action: .character($0), label: $0, icon: nil, width: 1, isSpecial: false) },
                [toggle] + page[2].map { Key(action: .character($0), label: $0, icon: nil, width: 1, isSpecial: false) } + [deleteKey],
                bottom,
            ]
        }
        if !expanded {
            let punctuation = ["@", ".", ",", "?", "!", "'"].map {
                Key(action: .character($0), label: $0, icon: nil, width: 1, isSpecial: false)
            }
            return [[shiftKey] + punctuation + [deleteKey], bottom]
        }
        return [
            "qwertyuiop".map { char(String($0)) },
            "asdfghjklñ".map { char(String($0)) },
            [shiftKey] + "zxcvbnm".map { char(String($0)) } + [deleteKey],
            bottom,
        ]
    }

    // MARK: - Dibujo

    override func layoutSubviews() {
        super.layoutSubviews()
        caps.forEach { $0.removeFromSuperview() }
        caps.removeAll()

        let width = bounds.width - 2 * Self.sideMargin
        let unit = (width - 9 * Self.keyGap) / 10
        for rowIndex in rows.indices {
            let y = Self.topPadding + CGFloat(rowIndex) * (Self.keyHeight + Self.rowGap)
            var row = rows[rowIndex]
            let isEdgeRow = row.first?.action == .shift || row.first?.action == .toggleSymbolPage
            if isEdgeRow {
                // Mayúsculas y borrar pegados a los bordes; el resto centrado y del mismo ancho.
                let first = row.first!, last = row.last!
                let middle = Array(row.dropFirst().dropLast())
                let edgeWidth = first.width * unit
                row[0].frame = CGRect(x: Self.sideMargin, y: y, width: edgeWidth, height: Self.keyHeight)
                row[row.count - 1].frame = CGRect(x: bounds.width - Self.sideMargin - last.width * unit, y: y,
                                                  width: last.width * unit, height: Self.keyHeight)
                let available = width - 2 * edgeWidth - 2 * Self.keyGap * 1.5
                let keyWidth = min(unit * 1.45, (available - CGFloat(middle.count - 1) * Self.keyGap) / CGFloat(middle.count))
                let total = CGFloat(middle.count) * keyWidth + CGFloat(middle.count - 1) * Self.keyGap
                var x = (bounds.width - total) / 2
                for index in middle.indices {
                    row[index + 1].frame = CGRect(x: x, y: y, width: keyWidth, height: Self.keyHeight)
                    x += keyWidth + Self.keyGap
                }
            } else {
                let units = row.reduce(0) { $0 + $1.width }
                let scale = (width - CGFloat(row.count - 1) * Self.keyGap) / units
                var x = Self.sideMargin
                for index in row.indices {
                    let keyWidth = row[index].width * scale
                    row[index].frame = CGRect(x: x, y: y, width: keyWidth, height: Self.keyHeight)
                    x += keyWidth + Self.keyGap
                }
            }
            rows[rowIndex] = row
            for key in row {
                let cap = KeyCap(key: key)
                cap.frame = key.frame
                insertSubview(cap, belowSubview: popup)
                caps.append(cap)
            }
        }
    }

    private func cap(at index: (row: Int, col: Int)) -> KeyCap? {
        var flat = 0
        for row in 0..<index.row { flat += rows[row].count }
        flat += index.col
        return flat < caps.count ? caps[flat] as? KeyCap : nil
    }

    // MARK: - Toques

    /// La tecla más cercana al dedo: sin huecos muertos entre teclas ni filas.
    private func keyIndex(at point: CGPoint) -> (row: Int, col: Int)? {
        guard !rows.isEmpty else { return nil }
        var bestRow = 0
        var bestRowDistance = CGFloat.greatestFiniteMagnitude
        for (index, row) in rows.enumerated() {
            guard let frame = row.first?.frame else { continue }
            let distance = abs(point.y - frame.midY)
            if distance < bestRowDistance { bestRowDistance = distance; bestRow = index }
        }
        var bestCol = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, key) in rows[bestRow].enumerated() {
            let distance = point.x < key.frame.minX ? key.frame.minX - point.x
                : point.x > key.frame.maxX ? point.x - key.frame.maxX : 0
            if distance < bestDistance { bestDistance = distance; bestCol = index }
        }
        return (bestRow, bestCol)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // Un dedo nuevo confirma la tecla del anterior, como al teclear rápido.
            if activeTouch != nil { commitActive() }
            guard let index = keyIndex(at: touch.location(in: self)) else { continue }
            activeTouch = touch
            activeIndex = index
            press(index)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let point = touch.location(in: self)
        if !accentPopup.isHidden {
            accentPopup.select(at: convert(point, to: accentPopup))
            return
        }
        guard let current = activeIndex, rows[current.row][current.col].action != .delete,
              let index = keyIndex(at: point), index != current else { return }
        cap(at: current)?.setHighlighted(false)
        activeIndex = index
        cancelLongPress()
        highlight(index)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        commitActive()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        resetActive()
    }

    private func press(_ index: (row: Int, col: Int)) {
        let key = rows[index.row][index.col]
        UIDevice.current.playInputClick()
        model?.tick()
        highlight(index)
        switch key.action {
        case .delete:
            model?.deleteBackward()
            deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { _ in
                    UIDevice.current.playInputClick()
                    self?.model?.deleteBackward()
                }
            }
        case .shift:
            let now = Date()
            if now.timeIntervalSince(lastShiftTap) < 0.3 {
                model?.shift = .locked
            } else {
                model?.toggleShift()
            }
            lastShiftTap = now
        case .character(let text):
            let base = text.lowercased()
            if let variants = KeyboardModel.accents[base] {
                longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
                    guard let self else { return }
                    let shown = text == base ? variants : variants.map { $0.uppercased() }
                    self.popup.isHidden = true
                    self.accentPopup.show(variants: [text] + shown, above: key.frame, in: self.bounds)
                }
            }
        default:
            break
        }
    }

    private func highlight(_ index: (row: Int, col: Int)) {
        let key = rows[index.row][index.col]
        cap(at: index)?.setHighlighted(true)
        if case .character(let text) = key.action {
            popup.show(text: text, over: key.frame)
        } else {
            popup.isHidden = true
        }
    }

    private func commitActive() {
        defer { resetActive() }
        guard let index = activeIndex else { return }
        let key = rows[index.row][index.col]
        if !accentPopup.isHidden {
            if let choice = accentPopup.selected { model?.typeLetter(choice) }
            return
        }
        switch key.action {
        case .character(let text): model?.typeLetter(text)
        case .space: model?.space()
        case .returnKey: model?.returnKey()
        case .toggleSymbols:
            model?.mode = model?.mode == .symbols ? .letters : .symbols
            model?.symbolsPage = 0
        case .toggleSymbolPage: model?.symbolsPage = 1 - (model?.symbolsPage ?? 0)
        case .nextKeyboard: model?.nextKeyboard()
        case .toggleSize: model?.toggleExpanded()
        case .shift, .delete: break
        }
    }

    private func resetActive() {
        if let index = activeIndex { cap(at: index)?.setHighlighted(false) }
        activeTouch = nil
        activeIndex = nil
        deleteTimer?.invalidate()
        deleteTimer = nil
        cancelLongPress()
        popup.isHidden = true
        accentPopup.hide()
    }

    private func cancelLongPress() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }
}

// MARK: - Piezas

enum KeyPalette {
    static let key = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white }
    static let special = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.26, alpha: 1) : UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1) }
    static let pressed = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 1) : UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1) }
    static let specialPressed = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white }
    static let text = UIColor.label
    static let shadow = UIColor { $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.35) : UIColor(white: 0.53, alpha: 0.5) }
}

final class KeyCap: UIView {
    private let key: KeyGridView.Key
    private let label = UILabel()

    init(key: KeyGridView.Key) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 8.5
        layer.cornerCurve = .continuous
        layer.shadowColor = KeyPalette.shadow.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowOpacity = 1
        layer.shadowRadius = 0
        backgroundColor = key.isSpecial ? KeyPalette.special : KeyPalette.key

        if let icon = key.icon {
            let image = UIImageView(image: UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)))
            image.tintColor = KeyPalette.text
            image.contentMode = .center
            image.frame = bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(image)
        } else {
            let isLetter: Bool = { if case .character = key.action { return true }; return false }()
            label.text = key.label
            label.textAlignment = .center
            label.textColor = KeyPalette.text
            label.font = isLetter ? .systemFont(ofSize: 25, weight: .regular) : .systemFont(ofSize: 16, weight: .regular)
            label.frame = bounds.offsetBy(dx: 0, dy: isLetter ? -1 : 0)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        layer.shadowColor = KeyPalette.shadow.cgColor
    }

    func setHighlighted(_ on: Bool) {
        if key.isSpecial {
            backgroundColor = on ? KeyPalette.specialPressed : KeyPalette.special
        } else if case .character = key.action {
            // Las letras se iluminan con el globo, no cambiando de color.
        } else {
            backgroundColor = on ? KeyPalette.pressed : KeyPalette.key
        }
    }
}

/// El globo con la letra que sale encima de la tecla pulsada.
final class KeyPopup: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = KeyPalette.key
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.font = .systemFont(ofSize: 34, weight: .regular)
        label.textAlignment = .center
        label.textColor = KeyPalette.text
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(text: String, over frame: CGRect) {
        label.text = text
        let width = max(frame.width + 14, 44)
        let height: CGFloat = 54
        self.frame = CGRect(x: frame.midX - width / 2, y: frame.minY - height - 4, width: width, height: height)
        if self.frame.minX < 2 { self.frame.origin.x = 2 }
        if let container = superview, self.frame.maxX > container.bounds.width - 2 { self.frame.origin.x = container.bounds.width - 2 - width }
        label.frame = bounds
        isHidden = false
        superview?.bringSubviewToFront(self)
    }
}

/// Las variantes con tilde al mantener una letra; se elige deslizando.
final class AccentPopup: UIView {
    private var labels: [UILabel] = []
    private(set) var selected: String?
    private let cell: CGFloat = 38

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        backgroundColor = KeyPalette.key
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 6
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(variants: [String], above keyFrame: CGRect, in container: CGRect) {
        labels.forEach { $0.removeFromSuperview() }
        labels = variants.map { text in
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 26)
            label.textAlignment = .center
            label.textColor = KeyPalette.text
            label.layer.cornerRadius = 7
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            addSubview(label)
            return label
        }
        let width = CGFloat(variants.count) * cell + 8
        var x = keyFrame.midX - cell / 2 - 4
        x = min(max(2, x), container.width - width - 2)
        frame = CGRect(x: x, y: keyFrame.minY - 54, width: width, height: 50)
        for (index, label) in labels.enumerated() {
            label.frame = CGRect(x: 4 + CGFloat(index) * cell, y: 6, width: cell, height: 38)
        }
        isHidden = false
        superview?.bringSubviewToFront(self)
        selectIndex(min(1, variants.count - 1))
    }

    func select(at point: CGPoint) {
        let index = Int((point.x - 4) / cell)
        selectIndex(max(0, min(labels.count - 1, index)))
    }

    private func selectIndex(_ index: Int) {
        for (i, label) in labels.enumerated() {
            label.backgroundColor = i == index ? .systemBlue : .clear
            label.textColor = i == index ? .white : KeyPalette.text
        }
        selected = labels.indices.contains(index) ? labels[index].text : nil
    }

    func hide() {
        isHidden = true
        selected = nil
    }
}
