import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isConfigured {
            TabView {
                ChatView()
                    .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                ItemsView()
                    .tabItem { Label("Plate", systemImage: "checklist") }
                    .badge(model.openItems.filter { $0.bucket == "overdue" }.count)
                MemoryView()
                    .tabItem { Label("Memory", systemImage: "brain") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
        } else {
            ConnectView()
        }
    }
}

struct ConnectView: View {
    @EnvironmentObject private var model: AppModel
    @State private var url = ""
    @State private var token = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("💎 Heera").font(.largeTitle.bold())
                        Text("Your assistant that remembers. Connect to the Heera server running on your Mac or host.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
                Section {
                    TextField("https://your-mac.tailnet.ts.net", text: $url)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("PLUTO_API_TOKEN", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Server")
                } footer: {
                    Text("The address and token come from your server's pluto.env (README › iOS app). The token is kept in this phone's Keychain.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task {
                            busy = true
                            defer { busy = false }
                            do {
                                try await model.connect(urlText: url, token: token)
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            Text("Connect")
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy || url.isEmpty || token.isEmpty)
                }
            }
            .navigationTitle("Welcome")
        }
    }
}
