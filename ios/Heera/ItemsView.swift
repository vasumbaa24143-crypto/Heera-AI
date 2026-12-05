import SwiftUI

/// "What's on my plate": open items grouped like Heera's time buckets, and what's finished.
struct ItemsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showDone = false
    @State private var search = ""
    @State private var toast: String?
    @State private var deleting: ItemDTO?

    static let bucketOrder = ["overdue", "today", "tomorrow", "this week", "this month", "later", "no date"]
    static let bucketTitle = ["overdue": "⚠️ Overdue", "today": "📅 Today", "tomorrow": "Tomorrow",
                              "this week": "This week", "this month": "This month", "later": "Later",
                              "no date": "No date"]

    private func matches(_ i: ItemDTO) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return i.title.lowercased().contains(q) || i.originalText.lowercased().contains(q)
            || (i.topic ?? "").lowercased().contains(q) || "#\(i.id)" == q
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Show", selection: $showDone) {
                    Text("Open (\(model.openItems.count))").tag(false)
                    Text("Done").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if showDone {
                    let done = model.closedItems.filter(matches)
                    if done.isEmpty { Text("Nothing finished yet.").foregroundStyle(.secondary) }
                    ForEach(done) { item in
                        NavigationLink(value: item) { ItemRow(item: item) }
                    }
                } else {
                    let open = model.openItems.filter(matches)
                    if open.isEmpty {
                        Text("Nothing open. Say “remind me …” or “note: …” in Chat and I'll keep it.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Self.bucketOrder, id: \.self) { bucket in
                        let rows = open.filter { $0.bucket == bucket }
                        if !rows.isEmpty {
                            Section(Self.bucketTitle[bucket] ?? bucket) {
                                ForEach(rows) { item in
                                    NavigationLink(value: item) { ItemRow(item: item) }
                                        .swipeActions(edge: .leading) {
                                            Button { act("done:\(item.id)") } label: { Label("Done", systemImage: "checkmark") }
                                                .tint(.green)
                                        }
                                        .swipeActions(edge: .trailing) {
                                            Button { act("snz:\(item.id)") } label: { Label("+1 day", systemImage: "moon.zzz") }
                                                .tint(.indigo)
                                            Button { act("arc:\(item.id)") } label: { Label("Drop", systemImage: "archivebox") }
                                                .tint(.gray)
                                            Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
                                        }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search your items")
            .refreshable { await model.reloadItems() }
            .navigationTitle("On your plate")
            .navigationDestination(for: ItemDTO.self) { ItemDetailView(item: $0) }
            .overlay(alignment: .bottom) { ToastView(text: $toast) }
            .confirmationDialog("Delete #\(deleting?.id ?? 0) forever?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete forever", role: .destructive) {
                    if let item = deleting {
                        Task { toast = await model.command("delete", String(item.id))?.text }
                    }
                }
            } message: {
                Text("This removes the item, its reminders and the chat messages it came from.")
            }
        }
    }

    private func act(_ data: String) {
        Task { toast = await model.itemAction(data) }
    }
}

struct ItemRow: View {
    let item: ItemDTO

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(item.icon)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if item.isAction && item.priority == "high" { Text("🔴") }
                    if item.isAction && item.priority == "low" { Text("⚪") }
                    Text(item.title).strikethrough(item.status != "open")
                }
                HStack(spacing: 8) {
                    Text("#\(item.id)")
                    if let due = item.due {
                        Label(due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                              systemImage: "clock")
                            .foregroundStyle(item.bucket == "overdue" ? Color.red : Color.secondary)
                    }
                    if let topic = item.topic, !topic.isEmpty { Text(topic) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

struct ItemDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: ItemDTO
    @State private var topic = ""
    @State private var toast: String?

    var body: some View {
        Form {
            Section("Item") {
                LabeledContent("Number", value: "#\(item.id)")
                LabeledContent("Kind", value: "\(item.icon) \(item.kind.capitalized)")
                if item.isAction { LabeledContent("Priority", value: item.priority.capitalized) }
                if let due = item.due {
                    LabeledContent("Due", value: due.formatted(date: .abbreviated, time: .shortened))
                }
                if let created = item.created {
                    LabeledContent("Saved", value: created.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("Status", value: item.status.capitalized)
            }
            Section("Your words") {
                Text(item.originalText).textSelection(.enabled)
            }
            Section("Topic") {
                TextField(item.topic ?? "Not sorted yet", text: $topic)
                Button("Move to this topic") {
                    let name = topic.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    Task { toast = await model.command("topic", "\(item.id) \(name)")?.text }
                }
                .disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if item.status == "open" {
                Section {
                    Button("✅ Mark done") { run("done:\(item.id)") }
                    Button("😴 Snooze a day") { run("snz:\(item.id)") }
                    Button("🗄 Drop") { run("arc:\(item.id)") }
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { ToastView(text: $toast) }
    }

    private func run(_ data: String) {
        Task {
            toast = await model.itemAction(data)
            try? await Task.sleep(nanoseconds: 700_000_000)
            dismiss()
        }
    }
}

struct ToastView: View {
    @Binding var text: String?

    var body: some View {
        if let t = text, !t.isEmpty {
            Text(t)
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: t) {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    withAnimation { text = nil }
                }
        }
    }
}
