import Foundation

// Shapes returned by pluto/api.py. Keys arrive in snake_case and are decoded with
// .convertFromSnakeCase, so `due_at` becomes `dueAt`.

struct ButtonSpec: Codable, Hashable {
    let label: String
    let data: String
}

struct ReplyDTO: Codable, Hashable {
    let text: String
    let buttons: [[ButtonSpec]]
}

struct MessageDTO: Codable, Identifiable, Hashable {
    let id: Int
    let role: String          // "user" | "pluto"
    let text: String
    let at: String

    var isUser: Bool { role == "user" }
    var date: Date? { ISODate.parse(at) }
}

struct ItemDTO: Codable, Identifiable, Hashable {
    let id: Int
    let kind: String          // task | promise | idea | note
    let priority: String      // high | normal | low
    let status: String        // open | done | archived
    let title: String
    let topic: String?
    let originalText: String
    let createdAt: String
    let dueAt: String?
    let closedAt: String?
    let bucket: String
    let line: String

    var due: Date? { ISODate.parse(dueAt) }
    var created: Date? { ISODate.parse(createdAt) }
    var closed: Date? { ISODate.parse(closedAt) }
    var isAction: Bool { kind == "task" || kind == "promise" }

    var icon: String {
        switch kind {
        case "idea": return "💡"
        case "promise": return "🤝"
        case "task": return "✅"
        case "note": return "📝"
        default: return "•"
        }
    }
}

struct ItemsResponse: Codable {
    let open: [ItemDTO]
    let closed: [ItemDTO]
    let now: String
}

struct MessagesResponse: Codable {
    let messages: [MessageDTO]
}

struct ChatResponse: Codable {
    let replies: [ReplyDTO]
    let messages: [MessageDTO]?
    let heard: String?
}

struct DigestDTO: Codable, Hashable {
    let enabled: Bool
    let time: String
}

struct StatusDTO: Codable, Hashable {
    let apiVersion: Int
    let name: String
    let timezone: String
    let ai: String
    let voice: [String]
    let digest: DigestDTO
    let sheet: String
    let quietHours: [Int]
    let commands: [String]
}

struct HealthDTO: Codable {
    let ok: Bool
    let apiVersion: Int
}

struct ErrorDTO: Codable {
    let error: String
}

/// A bubble in the chat: a stored message, or a command answer shown only on this phone
/// (like a Telegram command reply, it isn't part of the saved conversation).
struct ChatBubble: Identifiable, Hashable {
    let id: String
    let fromUser: Bool
    let text: String
    let date: Date?
    var buttons: [[ButtonSpec]]
    let messageId: Int?

    init(message m: MessageDTO, buttons: [[ButtonSpec]] = []) {
        id = "m\(m.id)"
        fromUser = m.isUser
        text = m.text
        date = m.date
        self.buttons = buttons
        messageId = m.id
    }

    init(local text: String, fromUser: Bool = false, buttons: [[ButtonSpec]] = []) {
        id = "l\(UUID().uuidString)"
        self.fromUser = fromUser
        self.text = text
        date = Date()
        self.buttons = buttons
        messageId = nil
    }
}

enum ISODate {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return formatter.date(from: s)
    }
}

/// Buttons for a message from history, which the server stores as text only: a reminder or
/// nudge that names one item, "(#12)", gets the same Done / +1 day (/ Drop) as on Telegram.
enum DerivedButtons {
    static func forMessage(_ text: String) -> [[ButtonSpec]] {
        guard text.hasPrefix("⏰") || text.hasPrefix("💡") else { return [] }
        guard let id = firstItemId(in: text) else { return [] }
        var row = [ButtonSpec(label: "✅ Done", data: "done:\(id)"),
                   ButtonSpec(label: "😴 +1 day", data: "snz:\(id)")]
        if text.hasPrefix("💡") {
            row.append(ButtonSpec(label: "🗄 Drop", data: "arc:\(id)"))
        }
        return [row]
    }

    static func firstItemId(in text: String) -> Int? {
        guard let range = text.range(of: #"\(#(\d+)\)"#, options: .regularExpression) else { return nil }
        let digits = text[range].filter(\.isNumber)
        return Int(digits)
    }
}
