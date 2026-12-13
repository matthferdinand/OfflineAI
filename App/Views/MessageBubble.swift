import SwiftUI
import UIKit

struct MessageBubble: View {
    let message: ChatMessage
    let isStreaming: Bool
    let showsSwipes: Bool
    let canRegenerate: Bool
    let previous: () -> Void
    let next: () -> Void
    let edit: () -> Void
    let pin: () -> Void
    let delete: () -> Void

    private var isUser: Bool { message.role == .user }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(isUser ? Color.accentColor : Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(isUser ? Color.white : Color.primary)
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                    if !isStreaming {
                        Button("Edit", systemImage: "pencil", action: edit)
                        Button("Pin to Memory", systemImage: "pin", action: pin)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive, action: delete)
                }
            if showsSwipes { swipeControls }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .padding(isUser ? .leading : .trailing, 40)
    }

    @ViewBuilder
    private var content: some View {
        if isStreaming && message.text.isEmpty {
            ProgressView()
        } else {
            Text(RoleplayText.styled(message.text))
        }
    }

    private var swipeControls: some View {
        HStack(spacing: 14) {
            Button(action: previous) {
                Image(systemName: "chevron.left")
            }
            .disabled(message.selected == 0)
            .accessibilityLabel("Previous reply")

            Text("\(message.selected + 1)/\(message.variants.count)")
                .monospacedDigit()

            Button(action: next) {
                Image(systemName: "chevron.right")
            }
            .disabled(message.selected == message.variants.count - 1 && !canRegenerate)
            .accessibilityLabel("Next or new reply")
        }
        .font(.footnote)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

/// Shows *actions* in italics. An unclosed asterisk (mid-stream) is italic already.
enum RoleplayText {
    static func styled(_ text: String) -> AttributedString {
        let parts = text.replacingOccurrences(of: "**", with: "*").components(separatedBy: "*")
        var result = AttributedString()
        for (index, part) in parts.enumerated() {
            var run = AttributedString(part)
            if index % 2 == 1 {
                run.inlinePresentationIntent = .emphasized
            }
            result.append(run)
        }
        return result
    }
}

struct MessageEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    let title: String
    let save: (String) -> Void

    init(title: String = "Edit Message", text: String, save: @escaping (String) -> Void) {
        self.title = title
        _draft = State(initialValue: text)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .padding()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            save(draft.trimmed)
                            dismiss()
                        }
                        .disabled(draft.trimmed.isEmpty)
                    }
                }
        }
    }
}
