import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @Environment(Library.self) var library
  @State private var window = UUID()
  @State private var space: Workspace?
  @State private var locating: RecentProject?
  @State private var confirmURL: URL?
  @State private var missing: RecentProject?
  @State private var folder = false
  @State private var picking = false
  @State private var candidates = [URL]()
  @State private var access: Access?
  @State private var error: String?
  @State private var loading = false
  @State private var settings = false
  @State private var creating = false
  @State private var addKey = false
  @AppStorage("welcomed") private var welcomed = false
  @State private var provider =
    Provider.savedOrDefault(UserDefaults.standard.data(forKey: "provider"))
  @Environment(\.scenePhase) var phase
  var projectRoot: some View {
    Group {
      if let space {
        Studio(space: space, provider: provider, settings: $settings, project: $space) {
          useFolder in
          locating = nil
          folder = useFolder
          picking = true
        }
      } else {
        landing
      }
    }
    .sheet(isPresented: Binding(get: { !welcomed }, set: { if !$0 { welcomed = true } })) {
      // Present Settings only after this sheet has gone.
      if addKey { settings = true }
    } content: {
      WelcomeView { wantsKey in
        addKey = wantsKey
        welcomed = true
      }
    }
    .sheet(isPresented: $creating) {
      NewProjectView { url in
        locating = nil
        open(url, Access(url))
      }
    }
    .sheet(isPresented: $settings) {
      SettingsView(provider: provider) { value in
        provider = value
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "provider")
      }
    }
    .fileImporter(
      isPresented: $picking,
      allowedContentTypes: folder
        ? [.folder]
        : [
          UTType("com.apple.swiftpm")
            ?? UTType(importedAs: "com.apple.swiftpm", conformingTo: .package),
          UTType(filenameExtension: "swiftpm") ?? .package, .package,
        ]
    ) { result in
      do { try choose(result.get()) } catch { self.error = error.localizedDescription }
    }
    .confirmationDialog(
      "Which project?",
      isPresented: Binding(get: { !candidates.isEmpty }, set: { if !$0 { candidates = [] } }),
      titleVisibility: .visible
    ) {
      ForEach(candidates, id: \.self) { url in
        Button(url.lastPathComponent) { if let access { open(url, access) } }
      }
      Button("Cancel", role: .cancel) { access = nil }
    }
    .alert(
      "Couldn't open the project", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(error ?? "")
    }
    .onChange(of: phase, initial: true) { _, new in library.update(window, active: new == .active) }
    .onDisappear { library.update(window, active: false) }
    .onChange(of: library.opened.map(\.id)) { _, ids in
      if let space, !ids.contains(space.id) { self.space = nil }
    }
    .onOpenURL { url in
      locating = nil
      do { try choose(url) } catch { self.error = error.localizedDescription }
    }
  }
  var locateDialog: some View {
    projectRoot.confirmationDialog(
      "Can't find " + (missing?.name ?? "project"),
      isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }),
      titleVisibility: .visible, presenting: missing
    ) { record in
      Button("Find Project") {
        locating = record
        folder = false
        picking = true
      }
      Button("Find Its Folder") {
        locating = record
        folder = true
        picking = true
      }
    } message: { _ in
      Text(
        "It may have been moved or renamed. Choose the original project to get its chats and history back."
      )
    }
  }
  var confirmation: Binding<Bool> {
    Binding(get: { self.confirmURL != nil }, set: { if !$0 { self.confirmURL = nil } })
  }
  var body: some View {
    locateDialog.confirmationDialog(
      "Is this the same project?", isPresented: confirmation, titleVisibility: .visible,
      presenting: confirmURL
    ) { url in
      Button(locating == nil ? "Yes, Keep My History" : "Yes, Reconnect It") {
        if let access { connect(url, access, link: locating, migrate: locating == nil) }
      }
      if locating == nil { Button("Start Fresh") { if let access { connect(url, access) } } }
      Button("Cancel", role: .cancel) {
        access = nil
        locating = nil
      }
    } message: { url in
      Text(
        "Only say yes if this is the original project.\n"
          + (locating?.path ?? "There is older history for a project saved here.") + "\n" + url.path)
    }
  }
  func choose(_ url: URL) throws {
    let grant = Access(url)
    if url.pathExtension.lowercased() == "swiftpm" {
      open(url, grant)
      return
    }
    guard folder else { throw Issue("Select a .swiftpm project or use Open Folder.") }
    let packages = try Project.packages(in: url)
    guard let first = packages.first else {
      throw Issue("No .swiftpm projects found. Choose the folder directly containing your project.")
    }
    if packages.count == 1 {
      open(first, grant)
    } else {
      access = grant
      candidates = packages
    }
  }
  func open(_ url: URL, _ grant: Access) {
    if locating != nil
      || (library.match(url) == nil
        && FileManager.default.fileExists(atPath: library.legacy(url).path))
    {
      access = grant
      confirmURL = url
    } else {
      connect(url, grant)
    }
  }
  func connect(_ url: URL, _ grant: Access, link: RecentProject? = nil, migrate: Bool = false) {
    loading = true
    Task {
      defer {
        loading = false
        access = nil
        locating = nil
      }
      do { space = try await library.open(url, grant: grant, link: link, migrate: migrate) } catch {
        self.error = error.localizedDescription
      }
    }
  }
  func reopen(_ record: RecentProject) {
    if let existing = library.opened.first(where: { $0.id == record.id }) {
      space = existing
      return
    }
    do {
      let (url, grant) = try record.resolve()
      connect(url, grant, link: record)
    } catch { missing = record }
  }
  func browse(_ useFolder: Bool) {
    locating = nil
    folder = useFolder
    picking = true
  }
  var landing: some View {
    NavigationStack {
      List {
        if !library.recent.isEmpty {
          Section {
            Button("New Project", systemImage: "plus.circle.fill") { creating = true }
              .font(.headline).frame(minHeight: 44)
          }
          Section("Your projects") {
            ForEach(library.recent) { record in
              Button {
                reopen(record)
              } label: {
                HStack {
                  Label {
                    Text(record.name).foregroundStyle(Color.primary)
                    Text(place(record)).font(.subheadline).foregroundStyle(Color.secondary).lineLimit(1)
                  } icon: {
                    Image(systemName: "swift")
                  }
                  Spacer()
                  if library.opened.contains(where: { $0.id == record.id && $0.running }) {
                    ProgressView().accessibilityLabel("Working")
                  }
                }.frame(minHeight: 44).contentShape(Rectangle())
              }
            }
          }
        }
      }
      .disabled(loading)
      .overlay {
        if loading {
          ProgressView("Opening…")
        } else if library.recent.isEmpty {
          ContentUnavailableView {
            Label("Make your first app", systemImage: "swift")
          } description: {
            Text("Start with a small app that already works, then change it with help from AI.")
          } actions: {
            Button("New Project") { creating = true }.buttonStyle(.glassProminent)
              .controlSize(.large)
            Button("Open a Project I Have") { browse(false) }.buttonStyle(.glass)
              .controlSize(.large)
          }
        }
      }
      .navigationTitle("Projects")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Menu("Open", systemImage: "folder") {
            Button("Open Project…", systemImage: "folder") { browse(false) }
            Button("Open Folder…", systemImage: "folder.badge.plus") { browse(true) }
          }.disabled(loading)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
          Button("Settings", systemImage: "gear") { settings = true }.keyboardShortcut(",")
        }
      }
    }
  }
  func place(_ record: RecentProject) -> String {
    let folder = URL(fileURLWithPath: record.path).deletingLastPathComponent().lastPathComponent
    return folder == "Documents" ? "On this device" : "In " + folder
  }
}

struct WelcomeView: View {
  let done: (Bool) -> Void
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        Text("Make apps with AI").font(.largeTitle.bold()).frame(maxWidth: .infinity)
          .multilineTextAlignment(.center).padding(.top, 48)
        point(
          "hammer", "Say what you want",
          "The AI changes your project, then explains how the code works. You can undo any change.")
        point(
          "paperplane", "Know what you share",
          "Apple On-Device keeps your work here. Online services can receive messages and code. Leave out your full name, address, school and passwords. AI can be wrong, so check what it says."
        )
        point(
          "apple.intelligence", "Start with Apple On-Device",
          "On supported devices, Apple Intelligence works offline without a key. Choose another service in Settings or keep editing without AI."
        )
      }.padding(.horizontal, 24).padding(.bottom).frame(maxWidth: 520).frame(maxWidth: .infinity)
    }
    .safeAreaBar(edge: .bottom) {
      VStack(spacing: 12) {
        Button { done(false) } label: { Text("Get Started").frame(maxWidth: .infinity) }
          .buttonStyle(.glassProminent)
        Button { done(true) } label: { Text("Choose an AI Service").frame(maxWidth: .infinity) }
          .buttonStyle(.glass)
      }.controlSize(.large).padding(.horizontal, 24).padding(.vertical).frame(maxWidth: 520)
    }
    .interactiveDismissDisabled()
  }
  func point(_ symbol: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 16) {
      Image(systemName: symbol).font(.title).foregroundStyle(.tint).frame(width: 40)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        Text(text).foregroundStyle(.secondary)
      }
    }.accessibilityElement(children: .combine)
  }
}

struct NewProjectView: View {
  let created: (URL) -> Void
  @State private var name = ""
  @State private var kind = Starter.counter
  @State private var problem: String?
  @FocusState private var naming: Bool
  @Environment(\.dismiss) var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Project name", text: $name).focused($naming).submitLabel(.done)
        } footer: {
          if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          }
        }
        Section("Start with") {
          Picker("Start with", selection: $kind) {
            ForEach(Starter.allCases) { item in
              Label {
                Text(item.rawValue)
                Text(item.summary).font(.subheadline).foregroundStyle(.secondary)
              } icon: {
                Image(systemName: item.symbol)
              }.tag(item)
            }
          }.pickerStyle(.inline).labelsHidden()
        }
      }
      .onChange(of: name) { _, _ in problem = nil }
      .navigationTitle("New Project").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Create") {
            do {
              let url = try kind.create(name: name)
              dismiss()
              created(url)
            } catch { problem = error.localizedDescription }
          }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      .onAppear { naming = true }
    }
  }
}

struct SettingsView: View {
  @State var provider: Provider
  var commit: (Provider) -> Void
  @State private var key = ""
  @State private var result = ""
  @State private var works = false
  @State private var testing = false
  @State private var signingIn = false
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
          Picker("AI service", selection: service) {
            Text("Apple").tag(Service.apple)
            Text("OpenCode").tag(Service.go)
            Text("ChatGPT").tag(Service.chatgpt)
            Text("Custom").tag(Service.custom)
          }.pickerStyle(.segmented)
        } header: {
          Text("AI service")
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
                ? "Private and works offline. Nothing leaves this device. Best for short questions and small changes."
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
