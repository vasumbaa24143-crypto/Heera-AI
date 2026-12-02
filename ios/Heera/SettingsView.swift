import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var digestOn = true
    @State private var digestTime = Date()
    @State private var notify = AppSettings.notifyNewMessages
    @State private var exportURL: URL?
    @State private var toast: String?
    @State private var confirmForget = false
    @State private var confirmDisconnect = false
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Heera") {
                    LabeledContent("AI", value: model.status?.ai ?? "…")
                    NavigationLink { CommandTextView(title: "Choose AI", command: "model") } label: {
                        Text("Which AI thinks first")
                    }
                    LabeledContent("Voice notes",
                                   value: (model.status?.voice.isEmpty ?? true) ? "Not set up" : model.status!.voice.joined(separator: " → "))
                    LabeledContent("Time zone", value: model.status?.timezone ?? "…")
                }

                Section {
                    Toggle("Morning digest", isOn: $digestOn)
                        .onChange(of: digestOn) { _, on in
                            guard loaded else { return }
                            Task { toast = await model.command("digest", on ? "on" : "off")?.text }
                        }
                    DatePicker("Time", selection: $digestTime, displayedComponents: .hourAndMinute)
                        .disabled(!digestOn)
                        .onChange(of: digestTime) { _, t in
                            guard loaded else { return }
                            let c = Calendar.current.dateComponents([.hour, .minute], from: t)
                            let hhmm = String(format: "%02d:%02d", c.hour ?? 8, c.minute ?? 30)
                            Task { toast = await model.command("digest", hhmm)?.text }
                        }
                    NavigationLink { CommandTextView(title: "Today's digest", command: "digest", arg: "now") } label: {
                        Text("Preview today's digest")
                    }
                } header: {
                    Text("Morning digest")
                } footer: {
                    Text("Overdue, due today and one old idea, skipped when there's nothing to say. Times are in Heera's time zone.")
                }

                Section {
                    Toggle("Tell me about Heera's messages", isOn: $notify)
                        .onChange(of: notify) { _, v in AppSettings.notifyNewMessages = v }
                    Button("Allow notifications") { Task { await Notifications.requestPermission() } }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Reminders always ring at their time from this phone. Follow-up nudges and the digest show when iOS lets the app check in the background, and right away when you open it.")
                }

                Section("Google Sheet") {
                    LabeledContent("Dashboard", value: model.status?.sheet ?? "…")
                    NavigationLink { CommandTextView(title: "Google Sheet", command: "sheet") } label: { Text("Status") }
                    Button("Update the sheet now") {
                        Task { toast = await model.command("sheet", "now")?.text }
                    }
                }

                Section("Your data") {
                    Button("Export everything (JSON)") {
                        Task { exportURL = await model.exportFile() }
                    }
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("Share the export", systemImage: "square.and.arrow.up") }
                    }
                    Button("Forget our chat history", role: .destructive) { confirmForget = true }
                }

                Section("Server") {
                    LabeledContent("Address", value: AppSettings.serverURL?.host ?? "–")
                    if let last = model.lastSync {
                        LabeledContent("Last synced", value: last.formatted(date: .omitted, time: .shortened))
                    }
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                }

                Section {
                    Text("Heera \(Bundle.main.appVersion)").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .overlay(alignment: .bottom) { ToastView(text: $toast) }
            .task { await loadDigest() }
            .confirmationDialog("Forget the chat history?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget chat", role: .destructive) {
                    Task { toast = await model.command("forget")?.text }
                }
            } message: {
                Text("Clears the conversation, its summary and the profile facts built from it. Saved items stay.")
            }
            .confirmationDialog("Disconnect from this server?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { model.disconnect() }
            } message: {
                Text("Your data stays on the server. You'll need the token to connect again.")
            }
        }
    }

    private func loadDigest() async {
        loaded = false
        await model.reloadStatus()
        if let d = model.status?.digest {
            digestOn = d.enabled
            let parts = d.time.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 {
                digestTime = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date()) ?? digestTime
            }
        }
        // Let the pickers settle before their changes count as the user's.
        try? await Task.sleep(nanoseconds: 300_000_000)
        loaded = true
    }
}

extension Bundle {
    var appVersion: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
