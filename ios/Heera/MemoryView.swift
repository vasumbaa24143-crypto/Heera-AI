import SwiftUI

/// What Heera remembers: the rolling summary, profile facts and topics.
struct MemoryView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink { CommandTextView(title: "Summary", command: "summary") } label: {
                    Label("What Heera remembers from older chats", systemImage: "text.alignleft")
                }
                NavigationLink { FactsView() } label: {
                    Label("Facts about you", systemImage: "person.text.rectangle")
                }
                NavigationLink { TopicsView() } label: {
                    Label("Topics", systemImage: "folder")
                }
            }
            .navigationTitle("Memory")
        }
    }
}

/// Shows one command's answer (e.g. /summary), with its buttons.
struct CommandTextView: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let command: String
    var arg: String? = nil
    @State private var reply: ReplyDTO?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let reply {
                    Text(reply.text).textSelection(.enabled)
                    ForEach(Array(reply.buttons.enumerated()), id: \.offset) { _, row in
                        HStack {
                            ForEach(row, id: \.data) { b in
                                Button(b.label) {
                                    Task {
                                        if let r = try? await model.client?.press(b.data).replies.first {
                                            self.reply = r
                                        }
                                        await model.reloadStatus()
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(title)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        reply = await model.command(command, arg) ?? ReplyDTO(text: model.errorText ?? "Couldn't load.", buttons: [])
    }
}

struct FactsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var text = ""
    @State private var number = ""
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Text(text.isEmpty ? "Loading…" : text).textSelection(.enabled)
            } footer: {
                Text("Updated once a day after 03:30 from your chats and notes. Corrections replace old facts.")
            }
            Section("Forget a fact") {
                TextField("Fact number", text: $number).keyboardType(.numberPad)
                Button("Delete fact") {
                    Task {
                        text = await model.command("facts", "delete \(number)")?.text ?? text
                        number = ""
                        await load()
                    }
                }
                .disabled(Int(number) == nil)
                Button("Clear all facts", role: .destructive) { confirmClear = true }
            }
        }
        .navigationTitle("Facts about you")
        .task { await load() }
        .confirmationDialog("Clear every profile fact?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear all", role: .destructive) {
                Task {
                    _ = await model.command("facts", "clear")
                    await load()
                }
            }
        }
    }

    private func load() async {
        text = await model.command("facts")?.text ?? (model.errorText ?? "")
    }
}

struct TopicsView: View {
    @EnvironmentObject private var model: AppModel

    private var topics: [(String, Int)] {
        var counts: [String: Int] = [:]
        for i in model.openItems + model.closedItems {
            counts[i.topic?.isEmpty == false ? i.topic! : "Not sorted yet", default: 0] += 1
        }
        return counts.sorted { $0.value > $1.value }
    }

    var body: some View {
        List {
            Section {
                ForEach(topics, id: \.0) { name, count in
                    NavigationLink {
                        CommandTextView(title: name, command: "topic", arg: name)
                    } label: {
                        LabeledContent(name, value: "\(count)")
                    }
                }
            } footer: {
                Text("Every item gets a short topic so things group together. Move an item from its page in Plate.")
            }
            NavigationLink { CommandTextView(title: "All topics", command: "topic") } label: {
                Text("All topics, as Heera lists them")
            }
        }
        .navigationTitle("Topics")
    }
}
