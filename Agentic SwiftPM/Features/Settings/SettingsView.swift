import SwiftUI

struct SettingsView: View {
  @AppStorage(WebPermission.key) private var alwaysAllowWeb = false
  @State var provider: Provider
  var commit: (Provider) -> Void
  @State private var key = ""
  @State private var result = ""
  @State private var works = false
  @State private var testing = false
  @State private var signingIn = false
  @State private var scanning = false
  @State private var advanced: Bool
  private enum Service: Hashable { case go, chatgpt, apple, custom }
  private var service: Binding<Service> {
    Binding(
      get: {
        provider.apple != nil
          ? .apple : provider.chatgpt != nil ? .chatgpt : provider.custom ? .custom : .go
      },
      set: {
        provider.apple = $0 == .apple ? .device : nil
        provider.chatgpt = $0 == .chatgpt ? provider.chatgpt ?? "" : nil
        provider.custom = $0 == .custom
        result = ""
      })
  }
  @Environment(\.dismiss) var dismiss
  init(provider: Provider, commit: @escaping (Provider) -> Void) {
    _provider = State(initialValue: provider)
    _advanced = State(initialValue: provider.custom)
    self.commit = commit
  }
  var body: some View {
    NavigationStack {
      Form {
        Section {
          NavigationLink { SkillsView() } label: { Label("Skills", systemImage: "sparkles") }
        }
        Section {
          Picker("AI service", selection: service) {
            Text("Apple").tag(Service.apple)
            Text("OpenCode").tag(Service.go)
            if Provider.offersChatGPT { Text("ChatGPT").tag(Service.chatgpt) }
            Text("Custom").tag(Service.custom)
          }.pickerStyle(.segmented)
        } header: {
          Text("AI service")
        }
        Section {
          Toggle("Always allow web search", isOn: $alwaysAllowWeb)
        } header: {
          Text("Web search")
        } footer: {
          Text(WebPermission.explanation)
        }
        if let mode = provider.apple {
          Section {
            Picker(
              "Runs on",
              selection: Binding(get: { mode }, set: { provider.apple = $0 })
            ) {
              Text("On-device").tag(AppleMode.device)
              Text("Cloud").tag(AppleMode.cloud)
            }.pickerStyle(.segmented)
            if let problem = AppleAgent.problem(mode) {
              Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
              Label("Ready. No key needed.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            }
          } footer: {
            Text(
              mode == .device
                ? "The model works offline. Web search connects to websites with your permission. Best for short questions and small changes."
                : "Apple's larger model, run on Private Cloud Compute. Needs the internet and has a daily limit."
            )
          }
        } else if let model = provider.chatgpt {
          ChatGPTSection(
            model: Binding(get: { model }, set: { provider.chatgpt = $0 }), busy: $signingIn)
        } else {
          Section {
            HStack {
              SecureField("Paste your key here", text: $key)
              PasteButton(payloadType: String.self) { text in
                key = (text.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
              }.buttonBorderShape(.capsule)
            }
            Button("Scan QR Code", systemImage: "qrcode.viewfinder") { scanning = true }
          } header: {
            Text("AI key")
          } footer: {
            Text(
              provider.custom
                ? "Use the key for the service in Advanced. It is stored securely on this device."
                : "Use an OpenCode Go key from your teacher or your own account. It is stored securely on this device. Never share it or put it in your code."
            )
          }
        }
        Section {
          Button(testing ? "Checking…" : "Check Connection") { check() }
            .disabled(testing || (provider.needsKey && key.isEmpty) || !chosen)
          if !result.isEmpty {
            Label(result, systemImage: works ? "checkmark.circle.fill" : "exclamationmark.triangle")
              .foregroundStyle(works ? .green : .orange)
          }
        } footer: {
          Text(
            provider.chatgpt != nil
              ? "Sends two tiny test messages without your project. This uses a little of your plan's limit."
              : provider.apple == nil
              ? "Sends two tiny test messages without your project. This may use a little credit."
              : "Asks the model a tiny test question without your project.")
        }
        if provider.takesKey {
          Section {
            DisclosureGroup("Advanced", isExpanded: $advanced) {
              if provider.custom {
                TextField("Base URL including /v1", text: $provider.base).keyboardType(.URL)
                TextField("Model ID", text: $provider.model)
              } else {
                LabeledContent("Model", value: Provider.flash)
              }
            }
          }
        }
      }.textInputAutocapitalization(.never).autocorrectionDisabled().disabled(testing || signingIn)
        .onChange(of: provider.address, initial: true) { _, _ in
          key = provider.key()
          result = ""
        }
        .onChange(of: key) { _, _ in result = "" }
        .onChange(of: provider.custom) { _, custom in if custom { advanced = true } }
        .sheet(isPresented: $scanning) { KeyScanner { key = $0 } }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              do {
                if provider.takesKey {
                  _ = try provider.endpoint()
                  try provider.store(key)
                }
                commit(provider)
                dismiss()
              } catch {
                works = false
                result = error.localizedDescription
              }
            }.disabled(testing || signingIn || !chosen)
          }
        }
    }
  }
  /// ChatGPT needs an account and a model before it can be used.
  private var chosen: Bool {
    provider.chatgpt.map { ChatGPT.shared.signedIn && !$0.isEmpty } ?? true
  }
  func check() {
    testing = true
    Task {
      defer { testing = false }
      do {
        try await Client(provider: provider, key: key, sessionID: UUID().uuidString).test()
        works = true
        result = "It works! Tap Save to finish."
      } catch {
        works = false
        result = error.localizedDescription
      }
    }
  }
}
