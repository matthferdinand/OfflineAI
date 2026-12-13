import SwiftUI

struct CharacterListView: View {
    @Environment(AppStore.self) private var store
    @Environment(ChatController.self) private var chat

    @State private var editing: CharacterCard?
    @State private var deleting: CharacterCard?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.characters) { card in
                    NavigationLink(value: card.id) {
                        row(card)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = card }
                        Button("Edit") { editing = card }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = card }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = card }
                    }
                }
            }
            .overlay {
                if store.characters.isEmpty {
                    ContentUnavailableView {
                        Label("No characters", systemImage: "person.crop.circle.badge.plus")
                    } actions: {
                        Button("Restore starter characters") { store.restoreStarterCharacters() }
                    }
                }
            }
            .navigationTitle("Characters")
            .navigationDestination(for: UUID.self) { ChatView(characterID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New character", systemImage: "plus") { editing = CharacterCard() }
                }
            }
            .sheet(item: $editing) { CharacterEditorView(card: $0) }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .confirmationDialog(
                "Delete \(deleting?.name ?? "character") and the chat?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { card in
                Button("Delete", role: .destructive) {
                    if chat.activeChat == card.id { chat.stop() }
                    store.deleteCharacter(card.id)
                }
            }
        }
    }

    private func row(_ card: CharacterCard) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: card.name, data: card.avatar)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name).font(.headline)
                Text(card.personality)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Text(card.language.rawValue.uppercased())
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
        }
    }
}
