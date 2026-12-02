import Foundation
import SwiftUI

/// The app's state. The server is the source of truth: chat history and items are fetched,
/// never stored on the phone, so /delete and /forget stay "for good" here too.
@MainActor
final class AppModel: ObservableObject {
    @Published var isConfigured = AppSettings.client() != nil
    @Published var bubbles: [ChatBubble] = []
    @Published var openItems: [ItemDTO] = []
    @Published var closedItems: [ItemDTO] = []
    @Published var status: StatusDTO?
    @Published var isThinking = false
    @Published var errorText: String?
    @Published var replyingTo: ChatBubble?
    @Published var lastSync: Date?

    private var newestMessageId = 0

    var client: APIClient? { AppSettings.client() }

    // MARK: - Connecting

    func connect(urlText: String, token: String) async throws {
        guard let url = AppSettings.normalise(urlText) else { throw APIError.badURL }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = APIClient(baseURL: url, token: t)
        _ = try await candidate.health()
        _ = try await candidate.status()   // checks the token too
        AppSettings.serverURL = url
        AppSettings.token = t
        AppSettings.lastSeenMessageId = 0
        isConfigured = true
        await Notifications.requestPermission()
        await refreshAll()
    }

    func disconnect() {
        AppSettings.clear()
        bubbles = []
        openItems = []
        closedItems = []
        status = nil
        newestMessageId = 0
        isConfigured = false
    }

    // MARK: - Syncing

    func refreshAll() async {
        await reloadMessages()
        await reloadItems()
        await reloadStatus()
    }

    /// Full reload of the chat (after /delete or /forget, messages may have gone).
    func reloadMessages() async {
        guard let client else { return }
        do {
            let msgs = try await client.messages()
            let local = bubbles.filter { $0.messageId == nil }
            let kept = Dictionary(bubbles.compactMap { b in b.messageId.map { ($0, b.buttons) } },
                                  uniquingKeysWith: { first, _ in first })
            bubbles = msgs.map { m in
                ChatBubble(message: m, buttons: kept[m.id] ?? DerivedButtons.forMessage(m.text))
            } + local
            newestMessageId = msgs.last?.id ?? 0
            AppSettings.lastSeenMessageId = max(AppSettings.lastSeenMessageId, newestMessageId)
            lastSync = Date()
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// Only what's new (nudges and the digest arrive this way).
    func syncNewMessages() async {
        guard let client else { return }
        guard newestMessageId > 0 else { return await reloadMessages() }
        do {
            let msgs = try await client.messages(after: newestMessageId)
            append(msgs)
            lastSync = Date()
        } catch {
            errorText = error.localizedDescription
        }
    }

    func reloadItems() async {
        guard let client else { return }
        do {
            let r = try await client.items()
            openItems = r.open
            closedItems = r.closed
            await Notifications.scheduleReminders(for: r.open)
        } catch {
            errorText = error.localizedDescription
        }
    }

    func reloadStatus() async {
        guard let client else { return }
        status = try? await client.status()
    }

    private func append(_ msgs: [MessageDTO], buttons: [[ButtonSpec]] = []) {
        let known = Set(bubbles.compactMap(\.messageId))
        let fresh = msgs.filter { !known.contains($0.id) }
        let lastPluto = fresh.last(where: { !$0.isUser })?.id
        for m in fresh {
            let b = (m.id == lastPluto && !buttons.isEmpty) ? buttons : DerivedButtons.forMessage(m.text)
            bubbles.append(ChatBubble(message: m, buttons: b))
        }
        if let newest = msgs.last?.id {
            newestMessageId = max(newestMessageId, newest)
            AppSettings.lastSeenMessageId = max(AppSettings.lastSeenMessageId, newestMessageId)
        }
    }

    // MARK: - Talking

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let client else { return }
        let quoted = replyingTo?.text
        replyingTo = nil
        // Show it at once; the stored copy replaces it when the answer comes.
        let pending = ChatBubble(local: trimmed, fromUser: true)
        bubbles.append(pending)
        isThinking = true
        defer { isThinking = false }
        do {
            await syncNewMessages()
            let r = try await client.chat(trimmed, replyingTo: quoted)
            bubbles.removeAll { $0.id == pending.id }
            handle(r)
            await reloadItems()
        } catch {
            bubbles.removeAll { $0.id == pending.id }
            bubbles.append(ChatBubble(local: "⚠️ \(error.localizedDescription)\n\nYour message: \(trimmed)"))
        }
    }

    func sendVoice(_ audio: Data) async {
        guard let client else { return }
        let quoted = replyingTo?.text
        replyingTo = nil
        let pending = ChatBubble(local: "🎙 Voice note…", fromUser: true)
        bubbles.append(pending)
        isThinking = true
        defer { isThinking = false }
        do {
            await syncNewMessages()
            let r = try await client.voice(audio, replyingTo: quoted)
            bubbles.removeAll { $0.id == pending.id }
            if let heard = r.heard, !heard.isEmpty {
                bubbles.append(ChatBubble(local: "🎙 Heard: \(heard)"))
            }
            handle(r)
            await reloadItems()
        } catch {
            bubbles.removeAll { $0.id == pending.id }
            bubbles.append(ChatBubble(local: "⚠️ \(error.localizedDescription)"))
        }
    }

    private func handle(_ r: ChatResponse) {
        let buttons = r.replies.flatMap(\.buttons)
        if let msgs = r.messages, !msgs.isEmpty {
            append(msgs, buttons: buttons)
        } else {
            // e.g. silence, or a button answer: shown here only, like Telegram's.
            for reply in r.replies where !reply.text.isEmpty {
                bubbles.append(ChatBubble(local: reply.text, buttons: reply.buttons))
            }
        }
    }

    /// A button under a message. Like Telegram, the buttons go away once one is pressed.
    func press(_ button: ButtonSpec, in bubble: ChatBubble? = nil) async {
        guard let client else { return }
        if let bubble, let i = bubbles.firstIndex(where: { $0.id == bubble.id }) {
            bubbles[i].buttons = []
        }
        do {
            let r = try await client.press(button.data)
            for reply in r.replies {
                bubbles.append(ChatBubble(local: reply.text, buttons: reply.buttons))
            }
            if let msgs = r.messages { append(msgs) }
        } catch {
            bubbles.append(ChatBubble(local: "⚠️ \(error.localizedDescription)"))
        }
        await reloadItems()
        if button.data.hasPrefix("model:") { await reloadStatus() }
    }

    /// Item actions from the Items tab. Returns Heera's answer.
    @discardableResult
    func itemAction(_ data: String) async -> String? {
        guard let client else { return nil }
        do {
            let r = try await client.press(data)
            await reloadItems()
            return r.replies.first?.text
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    /// Run one of Heera's commands (list, summary, facts, topic, digest, model, sheet, delete,
    /// forget, help). Returns the reply, or nil and sets errorText.
    func command(_ name: String, _ arg: String? = nil) async -> ReplyDTO? {
        guard let client else { return nil }
        do {
            let r = try await client.command(name, arg)
            if ["delete", "forget"].contains(name) {
                await reloadMessages()
            }
            if ["delete", "done", "snooze", "topic"].contains(name) {
                await reloadItems()
            }
            if ["digest", "model"].contains(name) {
                await reloadStatus()
            }
            return r
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    /// A command typed or picked in the chat: its answer is shown as a bubble.
    func commandInChat(_ name: String, _ arg: String? = nil) async {
        let label = "/" + name + (arg.map { " " + $0 } ?? "")
        bubbles.append(ChatBubble(local: label, fromUser: true))
        if let r = await command(name, arg) {
            bubbles.append(ChatBubble(local: r.text, buttons: r.buttons))
        } else if let e = errorText {
            bubbles.append(ChatBubble(local: "⚠️ \(e)"))
        }
    }

    func exportFile() async -> URL? {
        guard let client else { return nil }
        do {
            let data = try await client.export()
            let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("heera-export-\(stamp).json")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }
}
