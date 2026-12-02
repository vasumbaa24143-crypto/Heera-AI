import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var recorder = VoiceRecorder()
    @State private var draft = ""
    @State private var recordError: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                if let quoted = model.replyingTo {
                    replyBanner(quoted)
                }
                inputBar
            }
            .navigationTitle("Heera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { commandMenu }
            }
            .alert("Voice note", isPresented: Binding(get: { recordError != nil },
                                                      set: { if !$0 { recordError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(recordError ?? "")
            }
        }
    }

    // MARK: - Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if model.bubbles.isEmpty {
                        emptyState
                    }
                    ForEach(model.bubbles) { bubble in
                        BubbleView(bubble: bubble) { button in
                            Task { await model.press(button, in: bubble) }
                        }
                        .id(bubble.id)
                        .contextMenu {
                            Button {
                                model.replyingTo = bubble
                                focused = true
                            } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                            Button {
                                UIPasteboard.general.string = bubble.text
                            } label: { Label("Copy", systemImage: "doc.on.doc") }
                        }
                    }
                    if model.isThinking {
                        HStack {
                            ProgressView()
                            Text("Heera is thinking…").font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal)
                        .id("thinking")
                    }
                }
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.reloadMessages() }
            .onChange(of: model.bubbles.count) { _, _ in
                let target = model.isThinking ? "thinking" : (model.bubbles.last?.id ?? "thinking")
                withAnimation { proxy.scrollTo(target, anchor: .bottom) }
            }
            .onAppear {
                if let last = model.bubbles.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Talk to me like an assistant, in English, Hindi or Hinglish.").font(.headline)
            Text("• “Rahul ka birthday 5 March ko hai” → noted\n• “remind me kal 5 baje Rahul ko call karna”\n• “What's on my plate this week?”\n• “What did we discuss about the YouTube idea?”")
                .foregroundStyle(.secondary)
            Text("Hold a message to reply to it. Tap 🎙 for a voice note.").font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
    }

    private func replyBanner(_ quoted: ChatBubble) -> some View {
        HStack {
            Rectangle().fill(Color.accentColor).frame(width: 3)
            VStack(alignment: .leading) {
                Text("Replying to").font(.caption).foregroundStyle(.secondary)
                Text(quoted.text).font(.footnote).lineLimit(2)
            }
            Spacer()
            Button { model.replyingTo = nil } label: { Image(systemName: "xmark.circle.fill") }
                .foregroundStyle(.secondary)
        }
        .frame(height: 44)
        .padding(.horizontal)
        .background(.bar)
    }

    // MARK: - Input

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if recorder.isRecording {
                Button(role: .destructive) { recorder.cancel() } label: {
                    Image(systemName: "trash").font(.title3)
                }
                Text("🔴 Recording \(Self.clock(recorder.elapsed))")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                TextField("Message Heera", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button { toggleRecording() } label: {
                    Image(systemName: recorder.isRecording ? "arrow.up.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 32))
                }
                .disabled(model.isThinking)
                .accessibilityLabel(recorder.isRecording ? "Send voice note" : "Record a voice note")
            } else {
                Button { sendDraft() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(model.isThinking)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        if text.hasPrefix("/") {
            // Typed commands work as on Telegram: /list, /done 3, /digest 07:45 …
            let parts = text.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
            let name = parts.first?.lowercased() ?? ""
            let arg = parts.count > 1 ? parts[1] : nil
            if name == "export" {
                model.bubbles.append(ChatBubble(local: "Export is in Settings › Your data."))
                return
            }
            Task { await model.commandInChat(name, arg) }
            return
        }
        Task { await model.send(text) }
    }

    private func toggleRecording() {
        if recorder.isRecording {
            guard let audio = recorder.stop() else { return }
            Task { await model.sendVoice(audio) }
        } else {
            Task {
                do { try await recorder.start() } catch { recordError = error.localizedDescription }
            }
        }
    }

    private var commandMenu: some View {
        Menu {
            Button { Task { await model.commandInChat("list") } } label: { Label("Open items", systemImage: "list.bullet") }
            Button { Task { await model.commandInChat("digest", "now") } } label: { Label("Today's digest", systemImage: "sun.max") }
            Button { Task { await model.commandInChat("summary") } } label: { Label("What you remember", systemImage: "text.alignleft") }
            Button { Task { await model.commandInChat("facts") } } label: { Label("Facts about me", systemImage: "person.text.rectangle") }
            Button { Task { await model.commandInChat("topic") } } label: { Label("Topics", systemImage: "folder") }
            Button { Task { await model.commandInChat("model") } } label: { Label("Choose AI", systemImage: "cpu") }
            Button { Task { await model.commandInChat("sheet") } } label: { Label("Google Sheet", systemImage: "tablecells") }
            Button { Task { await model.commandInChat("help") } } label: { Label("Help", systemImage: "questionmark.circle") }
        } label: {
            Image(systemName: "slash.circle")
        }
        .accessibilityLabel("Commands")
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct BubbleView: View {
    let bubble: ChatBubble
    let onButton: (ButtonSpec) -> Void

    var body: some View {
        HStack {
            if bubble.fromUser { Spacer(minLength: 48) }
            VStack(alignment: bubble.fromUser ? .trailing : .leading, spacing: 6) {
                Text(bubble.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(bubble.fromUser ? Color.white : Color.primary)
                    .background(bubble.fromUser ? Color.accentColor : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16))
                ForEach(Array(bubble.buttons.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        ForEach(row, id: \.data) { b in
                            Button(b.label) { onButton(b) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                if let date = bubble.date {
                    Text(date, style: .time).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !bubble.fromUser { Spacer(minLength: 48) }
        }
        .padding(.horizontal)
    }
}
