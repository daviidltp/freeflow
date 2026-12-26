import SwiftUI

/// Pantalla Estilo: un estilo de escritura por tipo de app.
struct StyleView: View {
    @StateObject private var store = WritingStyleStore.shared
    @State private var group: StyleGroup = .personal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 28) {
                PageHeader("Estilo")
                PageTabBar(StyleGroup.allCases, selection: $group, title: \.title)
            }
            .padding(.horizontal, 40)
            .padding(.top, 36)

            ScrollView {
                StylePanel(group: group, store: store)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 40)
                    .padding(.top, 24)
                    .padding(.bottom, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Pestañas de una página: texto con subrayado y una línea que ocupa todo el ancho.
struct PageTabBar<Page: Hashable>: View {
    let pages: [Page]
    @Binding var selection: Page
    let title: (Page) -> String

    init(_ pages: [Page], selection: Binding<Page>, title: @escaping (Page) -> String) {
        self.pages = pages
        self._selection = selection
        self.title = title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 26) {
                ForEach(pages, id: \.self) { page in
                    Button {
                        selection = page
                    } label: {
                        VStack(spacing: 10) {
                            Text(title(page))
                                .font(WisprFonts.figtree(15, weight: page == selection ? .semibold : .medium))
                                .foregroundStyle(page == selection ? WisprPalette.foreground : WisprPalette.mutedForeground)
                            Rectangle()
                                .fill(page == selection ? WisprPalette.foreground : Color.clear)
                                .frame(height: 2)
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            Rectangle().fill(WisprPalette.border).frame(height: 1)
        }
    }
}
