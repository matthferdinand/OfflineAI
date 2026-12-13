import SwiftUI

/// Pick who you are in the chat; add, edit or delete personas.
struct PersonaListView: View {
    @Environment(AppStore.self) private var store
    @State private var editing: Persona?

    var body: some View {
        List {
            ForEach(store.personas) { persona in
                HStack {
                    Button {
                        store.settings.personaID = persona.id
                        store.saveSettings()
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(persona.name).foregroundStyle(Color.primary)
                                if !persona.pronouns.isEmpty {
                                    Text(persona.pronouns).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if persona.id == store.activePersona.id {
                                Image(systemName: "checkmark")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    Button("Edit", systemImage: "pencil") { editing = persona }
                        .labelStyle(.iconOnly)
                        .padding(.leading, 12)
                }
                .buttonStyle(.borderless)
                .swipeActions {
                    if store.personas.count > 1 {
                        Button("Delete", role: .destructive) { store.deletePersona(persona.id) }
                    }
                }
            }
        }
        .navigationTitle("Personas")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New persona", systemImage: "plus") { editing = Persona() }
            }
        }
        .sheet(item: $editing) { PersonaEditorView(persona: $0) }
    }
}

struct PersonaEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var persona: Persona

    init(persona: Persona) {
        _persona = State(initialValue: persona)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("My name", text: $persona.name)
                TextField("Pronouns", text: $persona.pronouns)
                Section("Short bio") {
                    TextField("About me", text: $persona.bio, axis: .vertical)
                        .lineLimit(3...8)
                }
            }
            .navigationTitle("Persona")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.upsert(persona)
                        dismiss()
                    }
                    .disabled(persona.name.trimmed.isEmpty)
                }
            }
        }
    }
}
