import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelLibrary.self) private var library
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss

    private let voice: VoiceEngine = DisabledVoiceEngine()
    private let images: ImageEngine = DisabledImageEngine()

    var body: some View {
        NavigationStack {
            Form {
                Section("Chat") {
                    NavigationLink {
                        ModelListView()
                    } label: {
                        LabeledContent("Model", value: library.model(named: store.settings.modelFile)?.id ?? "None")
                    }
                    NavigationLink {
                        PersonaListView()
                    } label: {
                        LabeledContent("Persona", value: store.activePersona.name)
                    }
                    NavigationLink("Chat Settings") {
                        SamplingSettingsView()
                    }
                }

                Section {
                    Toggle("Face ID / Passcode lock", isOn: Binding(
                        get: { store.settings.lockEnabled },
                        set: { enabled in
                            store.settings.lockEnabled = enabled
                            store.saveSettings()
                            lock.setEnabled(enabled)
                        }
                    ))
                    .disabled(!AppLock.isAvailable && !store.settings.lockEnabled)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("This app makes no network connections. Chats and characters stay on this iPhone.")
                }

                Section("Coming later") {
                    Toggle("Voice", isOn: .constant(voice.isAvailable)).disabled(true)
                    Toggle("Image generation", isOn: .constant(images.isAvailable)).disabled(true)
                }

                Section {
                    Button("Restore starter characters") { store.restoreStarterCharacters() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct SamplingSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelLibrary.self) private var library

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                slider("Temperature", value: $store.settings.temperature, range: 0...2, step: 0.05, decimals: 2)
                slider("Top-P", value: $store.settings.topP, range: 0.05...1, step: 0.05, decimals: 2)
                slider("Repetition penalty", value: $store.settings.repeatPenalty, range: 1...1.5, step: 0.01, decimals: 2)
            }
            Section {
                slider("Max context tokens", value: contextBinding,
                       range: 1024...Double(AppSettings.maxContextTokens), step: 512, decimals: 0)
                slider("Max reply tokens", value: intBinding($store.settings.maxReply),
                       range: 64...1024, step: 32, decimals: 0)
            } footer: {
                Text("The oldest messages are left out of the prompt automatically when a chat no longer fits. They stay visible in the chat. A larger context uses more memory. Until you move the slider, it is 6144 for models under 3.5 GB and 4096 for larger ones.")
            }
            Section {
                Toggle("Auto-Summarize Older Messages", isOn: $store.settings.autoSummarize)
            } footer: {
                Text("Before old messages are left out, the model writes them into a short story summary that stays in the prompt. That reply takes noticeably longer.")
            }
            Button("Reset to defaults") {
                let defaults = AppSettings()
                store.settings.temperature = defaults.temperature
                store.settings.topP = defaults.topP
                store.settings.repeatPenalty = defaults.repeatPenalty
                store.settings.contextTokens = nil
                store.settings.autoSummarize = defaults.autoSummarize
                store.settings.maxReply = defaults.maxReply
            }
        }
        .navigationTitle("Chat Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { store.saveSettings() }
    }

    private var contextBinding: Binding<Double> {
        Binding(
            get: {
                let size = library.model(named: store.settings.modelFile)?.size
                return Double(store.settings.contextSize(modelBytes: size))
            },
            set: { store.settings.contextTokens = Int($0) }
        )
    }

    private func intBinding(_ source: Binding<Int>) -> Binding<Double> {
        Binding(
            get: { Double(source.wrappedValue) },
            set: { source.wrappedValue = Int($0) }
        )
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double, decimals: Int) -> some View {
        // `formatted` follows the iPhone's region, e.g. "0,80" on a German one.
        let shown = value.wrappedValue.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
        return VStack(alignment: .leading) {
            LabeledContent(title, value: shown)
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
        }
    }
}

struct ModelListView: View {
    @Environment(AppStore.self) private var store
    @Environment(ModelLibrary.self) private var library
    @Environment(ChatController.self) private var chat

    @State private var showImporter = false
    @State private var deleting: ModelFile?

    var body: some View {
        List {
            Section {
                ForEach(library.models) { model in
                    Button {
                        select(model.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(model.id).foregroundStyle(Color.primary)
                                Text(model.sizeText).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.settings.modelFile == model.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = model }
                    }
                }
                if library.isImporting {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Copying model…")
                    }
                }
                Button("Import .gguf file", systemImage: "square.and.arrow.down") { showImporter = true }
                    .disabled(library.isImporting)
            } footer: {
                Text("Download a quantized GGUF chat model (for example a 1–3B model in Q4_K_M) with your browser or computer, then import it here. You can also copy it into this app's folder in the Files app.")
            }
        }
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { library.refresh() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url):
                Task {
                    if let name = await library.importModel(from: url) { select(name) }
                }
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog(
            "Delete \(deleting?.id ?? "model")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { model in
            Button("Delete", role: .destructive) {
                if store.settings.modelFile == model.id {
                    chat.unloadModel()
                    store.settings.modelFile = nil
                    store.saveSettings()
                }
                library.delete(model)
            }
        }
        .alert(
            "Import failed",
            isPresented: Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private func select(_ name: String) {
        if store.settings.modelFile != name { chat.unloadModel() }
        store.settings.modelFile = name
        store.saveSettings()
    }
}
