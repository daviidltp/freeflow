import SwiftUI

struct DictionaryScreen: View {
    @EnvironmentObject private var store: DictionaryStore
    @State private var adding = false
    @AppStorage("dictionary_intro_dismissed") private var introDismissed = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            List {
                if store.items.isEmpty || !introDismissed {
                    Section {
                        intro
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if !store.items.isEmpty {
                    Section {
                        ForEach(store.items) { item in
                            HStack(spacing: 6) {
                                Text(item.word)
                                if let replacement = item.replacement {
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Palette.muted)
                                    Text(replacement)
                                }
                            }
                            .font(Fonts.sans(16))
                            .padding(.vertical, 6)
                            .listRowBackground(Palette.card)
                        }
                        .onDelete { offsets in
                            offsets.map { store.items[$0] }.forEach(store.remove)
                        }
                    } header: {
                        Text("Tus palabras (\(store.items.count))")
                            .font(Fonts.sans(14, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .textCase(nil)
                    }
                }
                Section {
                    EmptyView()
                } footer: {
                    Label(store.syncStatus, systemImage: "icloud")
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 80)
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .refreshable { store.sync() }

            if !store.items.isEmpty {
                Button { adding = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Palette.inkText)
                        .frame(width: 56, height: 56)
                        .background(Palette.ink, in: Circle())
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                }
                .accessibilityLabel("Añadir palabra")
                .padding(.trailing, 20)
                .padding(.bottom, 16)
            }
        }
        .sheet(isPresented: $adding) {
            AddWordSheet { word, replacement in store.add(word: word, replacement: replacement) }
                .presentationDetents([.medium])
        }
        .onAppear { store.sync() }
    }

    private var intro: some View {
        VStack(spacing: 10) {
            Text("Las palabras que FreeFlow debe escribir bien")
                .font(Fonts.serif(28))
                .multilineTextAlignment(.center)
            Text("Añade **nombres, marcas y términos** que usas a menudo, o sustituciones como **btw → by the way**. Se sincronizan con tu Mac.")
                .font(Fonts.sans(15))
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.muted)
            Button("Añadir palabra") { adding = true }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 8)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background(Palette.lumen, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if !store.items.isEmpty {
                Button { withAnimation { introDismissed = true } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cerrar")
                .padding(6)
            }
        }
    }
}

struct AddWordSheet: View {
    let onSave: (String, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var replaces = false
    @State private var replacement = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(replaces ? "Lo que dices (p. ej. btw)" : "Palabra o nombre (p. ej. Cutmax)", text: $word)
                        .autocorrectionDisabled()
                    Toggle("Sustituir por otro texto", isOn: $replaces.animation())
                    if replaces {
                        TextField("Escribir en su lugar (p. ej. by the way)", text: $replacement)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    Text("Las palabras se escriben siempre así. Las sustituciones cambian un texto por otro.")
                }
            }
            .font(Fonts.sans(16))
            .navigationTitle("Añadir al diccionario")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        onSave(word, replaces ? replacement : nil)
                        dismiss()
                    }
                    .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty || (replaces && replacement.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }
}
