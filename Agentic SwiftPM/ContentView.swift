import SwiftUI
import UniformTypeIdentifiers

extension Color {
  static let ink = Color(red: 0.31, green: 0.32, blue: 0.92)
  static let surface = Color(uiColor: .secondarySystemBackground)
}

struct PackageMark: View {
  var body: some View {
    ZStack {
      ForEach(0..<3) { i in
        RoundedRectangle(cornerRadius: 24)
          .fill(
            i == 2
              ? AnyShapeStyle(
                LinearGradient(
                  colors: [
                    Color(red: 0.48, green: 0.52, blue: 1), .ink,
                    Color(red: 0.29, green: 0.15, blue: 0.76),
                  ], startPoint: .topLeading, endPoint: .bottomTrailing))
              : AnyShapeStyle(Color.ink.opacity(0.12))
          )
          .frame(width: 92, height: 92)
          .rotationEffect(.degrees(Double(i - 2) * 10))
          .offset(x: CGFloat(i - 2) * 6)
      }
      Image(systemName: "swift").font(.system(size: 49, weight: .medium)).foregroundStyle(.white)
    }.shadow(color: .ink.opacity(0.17), radius: 14, y: 10)
  }
}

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
  @State private var provider =
    (UserDefaults.standard.data(forKey: "provider").flatMap {
      try? JSONDecoder().decode(Provider.self, from: $0)
    }) ?? Provider()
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
    .tint(.ink)
    .sheet(isPresented: $settings) {
      SettingsView(provider: provider) { value in
        provider = value
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "provider")
      }.tint(.ink)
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
      "Choose one project",
      isPresented: Binding(get: { !candidates.isEmpty }, set: { if !$0 { candidates = [] } }),
      titleVisibility: .visible
    ) {
      ForEach(candidates, id: \.self) { url in
        Button(url.lastPathComponent) { if let access { open(url, access) } }
      }
      Button("Cancel", role: .cancel) { access = nil }
    }
    .alert(
      "Project unavailable", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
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
      "Locate " + (missing?.name ?? "project"),
      isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }),
      titleVisibility: .visible, presenting: missing
    ) { record in
      Button("Locate Project") {
        locating = record
        folder = false
        picking = true
      }
      Button("Locate Folder") {
        locating = record
        folder = true
        picking = true
      }
    } message: { _ in
      Text(
        "Access expired or identity could not be verified. Choose the original project to recover its chats and checkpoints."
      )
    }
  }
  var confirmation: Binding<Bool> {
    Binding(get: { self.confirmURL != nil }, set: { if !$0 { self.confirmURL = nil } })
  }
  var body: some View {
    locateDialog.confirmationDialog(
      "Confirm project identity", isPresented: confirmation, titleVisibility: .visible,
      presenting: confirmURL
    ) { url in
      Button(locating == nil ? "Import previous checkpoints" : "Reconnect history") {
        if let access { connect(url, access, link: locating, migrate: locating == nil) }
      }
      if locating == nil { Button("Start fresh") { if let access { connect(url, access) } } }
      Button("Cancel", role: .cancel) {
        access = nil
        locating = nil
      }
    } message: { url in
      Text(
        "Only reconnect if this is the original package.\n"
          + (locating?.path ?? "Previous checkpoints found at this path.") + "\n" + url.path)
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
  var landing: some View {
    ZStack {
      Color.surface.ignoresSafeArea()
      RadialGradient(
        colors: [Color.ink.opacity(0.09), .clear], center: .center, startRadius: 35, endRadius: 460
      ).ignoresSafeArea()
      ScrollView {
        VStack(spacing: 0) {
          PackageMark().padding(.bottom, 32)
          Text("Agentic SwiftPM").font(.system(size: 34, weight: .bold, design: .rounded)).tracking(
            -1)
          Text("Edit a Swift Playgrounds project with a coding agent.").foregroundStyle(.secondary)
            .multilineTextAlignment(.center).padding(.top, 9)
          VStack(spacing: 12) {
            Button {
              locating = nil
              folder = false
              picking = true
            } label: {
              Label("Open Project", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
            Button {
              locating = nil
              folder = true
              picking = true
            } label: {
              Label("Open Folder", systemImage: "folder").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered)
          }.font(.headline).controlSize(.large).padding(.vertical, 28).disabled(loading)
          if loading {
            ProgressView()
          } else {
            Text(
              "Choose a .swiftpm file or its containing folder.\nChanges save directly to your project."
            ).multilineTextAlignment(.center).font(.footnote).foregroundStyle(.secondary)
          }
          if !library.recent.isEmpty {
            Divider().padding(.vertical, 16)
            Text("Recent projects").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(library.recent) { record in
              Button {
                reopen(record)
              } label: {
                HStack {
                  Image(systemName: "shippingbox").foregroundStyle(Color.ink)
                  VStack(alignment: .leading) {
                    Text(record.name).fontWeight(.medium)
                    Text(record.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                      .truncationMode(.middle)
                  }
                  Spacer()
                  if library.opened.contains(where: { $0.id == record.id && $0.running }) {
                    ProgressView()
                  }
                  Image(systemName: "chevron.right").font(.caption)
                }.padding(.vertical, 10).contentShape(Rectangle())
              }.buttonStyle(.plain).disabled(loading)
            }
          }
          Divider().padding(.vertical, 23)
          Button {
            settings = true
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "cpu").font(.title2).foregroundStyle(Color.ink)
              VStack(alignment: .leading, spacing: 3) {
                Text(provider.custom ? "Custom endpoint" : "OpenCode Go").font(.subheadline.bold())
                Text(provider.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
          }.buttonStyle(.plain).accessibilityLabel("Provider settings")
        }.padding(36).padding(.top, 10).frame(maxWidth: 450)
          .background(.background, in: .rect(cornerRadius: 34))
          .shadow(color: .black.opacity(0.06), radius: 24, y: 14).padding(22)
          .frame(maxWidth: .infinity)
      }.defaultScrollAnchor(.center, for: .alignment)
    }
  }
}

struct SettingsView: View {
  @State var provider: Provider
  var commit: (Provider) -> Void
  @State private var key = ""
  @State private var result = ""
  @State private var testing = false
  @Environment(\.dismiss) var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Provider", selection: $provider.custom) {
            Text("OpenCode Go").tag(false)
            Text("Custom").tag(true)
          }.pickerStyle(.segmented)
          if provider.custom {
            TextField("Base URL including /v1", text: $provider.base).keyboardType(.URL)
            TextField("Model ID", text: $provider.model)
          } else {
            Text("opencode-go/" + Provider.flash).font(.callout.monospaced())
          }
          SecureField("API key", text: $key)
        } header: {
          Text("Provider")
        } footer: {
          Text(
            "Keys are stored in Keychain for each base URL. The agent sends prompts and relevant project files to this provider. Keep secrets out of source files."
          )
        }
        Section {
          Button(testing ? "Testing…" : "Test tool calling") {
            testing = true
            Task {
              defer { testing = false }
              do {
                try await Client(provider: provider, key: key, sessionID: UUID().uuidString).test()
                result = "Tool calling verified."
              } catch { result = error.localizedDescription }
            }
          }
          if !result.isEmpty { Text(result) }
        } footer: {
          Text("Runs two small requests without project files. Provider charges may apply.")
        }
      }.textInputAutocapitalization(.never).autocorrectionDisabled().disabled(testing)
        .onChange(of: provider.address, initial: true) { _, _ in
          key = provider.key()
          result = ""
        }
        .navigationTitle("Agent settings").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              do {
                _ = try provider.endpoint()
                try provider.store(key)
                commit(provider)
                dismiss()
              } catch { result = error.localizedDescription }
            }.disabled(testing)
          }
        }
    }
  }
}
