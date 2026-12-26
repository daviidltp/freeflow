import CoreGraphics

enum DropdownCoreTests {
    static func run() {
        testListStaysInsideTheWindow()
        testKeysSkipWhatCannotBeChosen()
        testTypingFindsAnOption()
    }

    private static func testListStaysInsideTheWindow() {
        let window = CGSize(width: 860, height: 560)
        func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            DropdownCore.frame(
                trigger: CGRect(x: x, y: y, width: 100, height: 20),
                ideal: CGSize(width: width, height: height), container: window
            )
        }
        TestSupport.expectEqual(frame(700, 100, 240, 200), CGRect(x: 560, y: 126, width: 240, height: 200))
        TestSupport.expectEqual(frame(20, 100, 240, 200), CGRect(x: 20, y: 126, width: 240, height: 200))
        TestSupport.expect(frame(700, 500, 240, 200).maxY == 494, "Sin sitio debajo se abre hacia arriba")
        TestSupport.expect(frame(700, 100, 60, 200).width == 100, "La lista no es más estrecha que el control")

        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: DropdownCore.margin, dy: DropdownCore.margin)
        for y in stride(from: CGFloat(10), to: 540, by: 53) {
            for x in [CGFloat(0), 300, 760] {
                for size in [CGSize(width: 90, height: 60), CGSize(width: 1_200, height: 900)] {
                    let list = frame(x, y, size.width, size.height)
                    TestSupport.expect(bounds.contains(list), "La lista se sale de la ventana: \(list)")
                    TestSupport.expect(list.height <= DropdownCore.maximumHeight, "Una lista larga se desplaza")
                }
            }
        }
    }

    private static func testKeysSkipWhatCannotBeChosen() {
        let enabled = [false, true, false, true]
        TestSupport.expectEqual(DropdownCore.move(from: nil, by: 1, enabled: enabled), 1)
        TestSupport.expectEqual(DropdownCore.move(from: nil, by: -1, enabled: enabled), 3)
        TestSupport.expectEqual(DropdownCore.move(from: 1, by: 1, enabled: enabled), 3)
        TestSupport.expectEqual(DropdownCore.move(from: 1, by: -1, enabled: enabled), 1)
        TestSupport.expectEqual(DropdownCore.move(from: 3, by: 1, enabled: enabled), 3)
        TestSupport.expectEqual(DropdownCore.move(from: nil, by: 1, enabled: []), nil)
    }

    private static func testTypingFindsAnOption() {
        let titles = ["Detectar", "Inglés", "Español", "Francés"]
        TestSupport.expectEqual(DropdownCore.match("esp", titles: titles, enabled: [true, true, true, true]), 2)
        TestSupport.expectEqual(DropdownCore.match("INGLE", titles: titles, enabled: [true, true, true, true]), 1)
        TestSupport.expectEqual(DropdownCore.match("esp", titles: titles, enabled: [true, true, false, true]), nil)
        TestSupport.expectEqual(DropdownCore.match("zulú", titles: titles, enabled: [true, true, true, true]), nil)
    }
}
