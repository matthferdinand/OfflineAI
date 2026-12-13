import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(ChatController.self) private var chat

    let characterID: UUID

    @State private var draft = ""
    @State private var editing: ChatMessage?
    @State private var pinning: ChatMessage?
    @State private var confirmReset = false
    @State private var showPersonas = false
    @State private var showSampling = false

    private var messages: [ChatMessage] { store.messages(for: characterID) }
    private var generatingHere: Bool { chat.activeChat == characterID }

    init(characterID: UUID) {
        self.characterID = characterID
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(messages) { message in
                        bubble(message)
                    }
                    if chat.errorChat == characterID, let error = chat.errorMessage {
                        errorBanner(error)
                    }
                    if messages.last?.role == .user && !chat.isGenerating {
                        Button("Get reply", systemImage: "arrow.clockwise") {
                            chat.reply(in: characterID)
                        }
                        .buttonStyle(.bordered)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: messages.last?.text) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: chat.errorMessage) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom) { inputBar }
        .navigationTitle(store.character(characterID)?.name ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Persona: \(store.activePersona.name)", systemImage: "person.circle") {
                        showPersonas = true
                    }
                    Button("Sampling", systemImage: "slider.horizontal.3") { showSampling = true }
                    Button("Restart chat", systemImage: "trash", role: .destructive) { confirmReset = true }
                }
            }
        }
        .onAppear { store.openChat(characterID) }
        .sheet(item: $editing) { message in
            MessageEditorView(text: message.text) { newText in
                store.update(message.id, in: characterID) { $0.text = newText }
                store.saveChat(characterID)
            }
        }
        .sheet(isPresented: $showPersonas) {
            NavigationStack { PersonaListView() }
        }
        .sheet(isPresented: $showSampling) {
            NavigationStack { SamplingSettingsView() }
        }
        .confirmationDialog("Delete this whole chat?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restart chat", role: .destructive) {
                if generatingHere { chat.stop() }
                store.resetChat(characterID)
            }
        }
        .sheet(item: $pinning) { message in
            MessageEditorView(title: "Pin to Memory", text: summary(of: message)) { memory in
                store.addMemory(memory, to: characterID)
            }
        }
    }

    private func summary(of message: ChatMessage) -> String {
        let speaker = message.role == .user
            ? store.activePersona.name
            : store.character(characterID)?.name ?? "Character"
        return MemorySummary.make(from: message.text, speaker: speaker)
    }

    private func errorBanner(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Reply problem", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text(text)
                .font(.footnote)
                .textSelection(.enabled)
            HStack {
                Button("Copy") { UIPasteboard.general.string = text }
                Button("Dismiss") { chat.dismissError() }
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private func bubble(_ message: ChatMessage) -> some View {
        let isLatestReply = message.role == .assistant && message.id == messages.last?.id
        let isStreaming = chat.activeMessage == message.id
        return MessageBubble(
            message: message,
            isStreaming: isStreaming,
            showsSwipes: isLatestReply && !isStreaming,
            canRegenerate: !chat.isGenerating,
            previous: { select(message, message.selected - 1) },
            next: {
                if message.selected + 1 < message.variants.count {
                    select(message, message.selected + 1)
                } else {
                    chat.regenerate(message.id, in: characterID)
                }
            },
            edit: { editing = message },
            pin: { pinning = message },
            delete: {
                if isStreaming { chat.stop() }
                store.deleteMessage(message.id, in: characterID)
            }
        )
    }

    private func select(_ message: ChatMessage, _ index: Int) {
        store.update(message.id, in: characterID) { item in
            if item.variants.indices.contains(index) { item.selected = index }
        }
        store.saveChat(characterID)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))

            if generatingHere {
                Button {
                    chat.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 32))
                }
                .tint(.red)
                .accessibilityLabel("Stop generating")
            } else {
                Button {
                    if chat.send(draft, to: characterID) { draft = "" }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(draft.trimmed.isEmpty || chat.isGenerating)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
