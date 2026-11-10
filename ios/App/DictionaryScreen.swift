import SwiftUI

struct DictionaryScreen: View {
    @EnvironmentObject private var store: DictionaryStore
    @State private var adding = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            List {
                Section {
                    ForEach(store.items) { item in
                        HStack(spacing: 6) {
                            Text(item.word)
                            if let replacement = item.replacement {
                                Text("→").foregroundStyle(Palette.muted)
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
                    Text("Your words (\(store.items.count))")
                        .font(Fonts.sans(14, weight: .medium))
                        .textCase(nil)
                } footer: {
                    Label(store.syncStatus, systemImage: "icloud")
                        .font(Fonts.sans(12))
                        .padding(.bottom, 100)
                }
            }
            .scrollContentBackground(.hidden)
            .refreshable { store.sync() }

            Button { adding = true } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Palette.inkText)
                    .frame(width: 56, height: 56)
                    .background(Palette.ink, in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            }
            .padding(.trailing, 20)
            .padding(.bottom, 86)
        }
        .sheet(isPresented: $adding) {
            AddWordSheet { word, replacement in store.add(word: word, replacement: replacement) }
                .presentationDetents([.medium])
        }
        .onAppear { store.sync() }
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
                    TextField(replaces ? "What you say (e.g. btw)" : "Word or name (e.g. Cutmax)", text: $word)
                        .autocorrectionDisabled()
                    Toggle("Replace with something else", isOn: $replaces)
                    if replaces {
                        TextField("Write instead (e.g. by the way)", text: $replacement)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    Text("Words are spelled exactly like this. Replacements always swap one text for another. Both sync with FreeFlow on your Mac.")
                }
            }
            .font(Fonts.sans(16))
            .navigationTitle("Add to dictionary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(word, replaces ? replacement : nil)
                        dismiss()
                    }
                    .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty || (replaces && replacement.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }
}
