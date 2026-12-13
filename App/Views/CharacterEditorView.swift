import PhotosUI
import SwiftUI

struct CharacterEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var card: CharacterCard
    @State private var photo: PhotosPickerItem?

    init(card: CharacterCard) {
        _card = State(initialValue: card)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        AvatarView(name: card.name, data: card.avatar, size: 72)
                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker("Choose photo", selection: $photo, matching: .images)
                            if card.avatar != nil {
                                Button("Remove photo", role: .destructive) {
                                    card.avatar = nil
                                    photo = nil
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    TextField("Name", text: $card.name)
                    Picker("Language", selection: $card.language) {
                        ForEach(ChatLanguage.allCases) { Text($0.label).tag($0) }
                    }
                }
                field("Personality", text: $card.personality)
                field("Scenario", text: $card.scenario)
                field("Greeting", text: $card.greeting)
                field("Example dialogue", text: $card.exampleDialogue)
                field("Custom system prompt", text: $card.systemPrompt,
                      footer: "Optional. You can use {{char}} and {{user}} in every field.")
            }
            .navigationTitle(store.character(card.id) == nil ? "New Character" : "Edit Character")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.upsert(card)
                        dismiss()
                    }
                    .disabled(card.name.trimmed.isEmpty)
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        card.avatar = AvatarCache.thumbnail(from: data)
                    }
                }
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, footer: String = "") -> some View {
        Section {
            TextField(title, text: text, axis: .vertical)
                .lineLimit(2...10)
        } header: {
            Text(title)
        } footer: {
            if !footer.isEmpty { Text(footer) }
        }
    }
}
