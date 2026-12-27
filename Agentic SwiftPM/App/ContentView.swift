import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @Environment(Library.self) var library
  @State private var window = UUID()
  @State private var space: Workspace?
  @State private var confirmURL: URL?
  // The missing project that confirmURL may be.
  @State private var lost: RecentProject?
  @State private var folder = false
  @State private var picking = false
  @State private var candidates = [URL]()
  @State private var access: Access?
  @State private var error: String?
  @State private var loading = false
  @State private var browser = ProjectBrowser()
  @State private var show = LaunchShow()
  @State private var settings = false
  @State private var creating = false
  @State private var addKey = false
  @AppStorage("welcomed") private var welcomed = false
  @State private var provider =
    Provider.savedOrDefault(UserDefaults.standard.data(forKey: "provider"))
  @Environment(\.scenePhase) var phase
  var projectRoot: some View {
    let browsing = space == nil && !loading && confirmURL == nil
    // Keep one Files session per window, including while a project is open.
    return ZStack {
      landing(playing: browsing && phase == .active)
        .opacity(browsing ? 1 : 0)
        .allowsHitTesting(browsing)
        .accessibilityHidden(!browsing)
      if let space {
        Studio(space: space, provider: provider, settings: $settings, project: $space) {
          useFolder in
          folder = useFolder
          picking = true
        }
      } else if !browsing {
        ProgressView("Opening…")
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
        browser.register(url)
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
          Self.packageType,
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
    .onOpenURL(perform: openDocument)
  }
  // A browser selection can also arrive as an open-URL event in this window.
  private func openDocument(_ url: URL) {
    let path = url.standardizedFileURL.path
    guard !loading, confirmURL?.standardizedFileURL.path != path,
      space?.disk.root.path != path else { return }
    folder = false
    do { try choose(url) } catch { self.error = error.localizedDescription }
  }
  var confirmation: Binding<Bool> {
    Binding(get: { self.confirmURL != nil }, set: { if !$0 { self.confirmURL = nil } })
  }
  var body: some View {
    projectRoot.confirmationDialog(
      "Is this the same project?", isPresented: confirmation, titleVisibility: .visible,
      presenting: confirmURL
    ) { url in
      Button("Yes, Keep My History") {
        if let access { connect(url, access, link: lost, migrate: lost == nil) }
      }
      Button("Start Fresh") { if let access { connect(url, access) } }
      Button("Cancel", role: .cancel) {
        access = nil
        lost = nil
      }
    } message: { url in
      let name = url.deletingPathExtension().lastPathComponent
      Text(
        lost.map {
          "The app can't find “\($0.name)”, and “\(name)” looks like it. Say yes to keep its chats and history. Start fresh if this is a different project."
        } ?? "There is older history for a project saved here. Only say yes if “\(name)” is the original project.")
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
    let known = library.match(url) != nil
    lost = known ? nil : library.lost(url)
    if lost != nil
      || (!known && FileManager.default.fileExists(atPath: library.legacy(url).path))
    {
      access = grant
      confirmURL = url
    } else {
      connect(url, grant)
    }
  }
  func connect(_ url: URL, _ grant: Access, link: RecentProject? = nil, migrate: Bool = false) {
    guard !loading else { return }
    loading = true
    Task {
      defer {
        loading = false
        access = nil
        lost = nil
      }
      do { space = try await library.open(url, grant: grant, link: link, migrate: migrate) } catch {
        self.error = error.localizedDescription
      }
    }
  }
  private static let packageType = UTType(importedAs: "com.apple.swiftpm", conformingTo: .package)

  func landing(playing: Bool) -> some View {
    // The system lays out its own title and buttons and ignores their styles, so leave those empty
    // and draw them in the overlay.
    DocumentLaunchView("", for: [Self.packageType]) {
      EmptyView()
    } onDocumentOpen: { url in
      BrowserSelection(url: url, open: openDocument)
    } background: {
      LaunchBackground()
        .background(ProjectBrowserConfiguration(browser: browser, open: openDocument))
    } backgroundAccessoryView: { proxy in
      LaunchBackdrop(show: show, active: playing, proxy: proxy)
    } overlayAccessoryView: { proxy in
      ZStack {
        LaunchForeground(show: show, active: playing, proxy: proxy)
        LaunchTitle(proxy: proxy) { creating = true } settings: { settings = true }
      }
    }
  }
}
