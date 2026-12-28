import SwiftUI

struct RecentProject: Identifiable, Codable {
  let id: UUID
  let path: String
  let fingerprint: String?
  let grant: Data?
  let child: String?
  var app: String? = nil
  var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
  nonisolated static func fingerprint(_ url: URL) -> String? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let volume = attrs[.systemNumber] as? NSNumber,
      let inode = attrs[.systemFileNumber] as? NSNumber,
      let created = attrs[.creationDate] as? Date
    else { return nil }
    return "\(volume)-\(inode)-\(created.timeIntervalSince1970)"
  }
  /// The app's own ID from Package.swift. It stays the same when the whole folder is saved again.
  nonisolated static func appID(_ package: URL) -> String? {
    guard
      let text = try? String(
        contentsOf: package.appendingPathComponent("Package.swift"), encoding: .utf8),
      let found = text.firstMatch(of: #/bundleIdentifier:\s*"([^"]+)"/#)
    else { return nil }
    return String(found.1)
  }
  /// Whether this is where the recorded project is. iPadOS gives the app's own folder a new path
  /// when the app is installed again, so a project in it is also known by its name.
  func isAt(_ package: URL, home: URL = .documentsDirectory) -> Bool {
    let here = package.standardizedFileURL.path
    let old = URL(fileURLWithPath: path)
    return here == path
      || path.contains("/Containers/Data/Application/")
        && old.deletingLastPathComponent().lastPathComponent == "Documents"
        && here == home.appendingPathComponent(old.lastPathComponent).standardizedFileURL.path
  }
  /// Swift Playground may replace the folder when it saves, which changes its fingerprint.
  func replaced(by package: URL) -> Bool {
    app != nil && isAt(package) && app == Self.appID(package)
  }
  func resolve(home: URL = .documentsDirectory) throws -> (URL, Access) {
    // A project in the app's own folder needs no saved permission. Records without an app ID
    // were saved by an earlier version.
    let own = home.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
    if isAt(own, home: home),
      FileManager.default.fileExists(atPath: own.appendingPathComponent("Package.swift").path),
      app == nil || app == Self.appID(own)
    {
      return (own, Access(own))
    }
    guard let grant else { throw Issue("Locate the project to renew access.") }
    var stale = false
    let url = try URL(
      resolvingBookmarkData: grant, options: [.withoutUI], relativeTo: nil,
      bookmarkDataIsStale: &stale)
    let access = Access(url)
    var package = child.map { url.appendingPathComponent($0) } ?? url
    if child != nil, let fingerprint, fingerprint != Self.fingerprint(package),
      let found = try Project.packages(in: url).first(where: { Self.fingerprint($0) == fingerprint }
      )
    {
      package = found
    }
    guard fingerprint != nil && fingerprint == Self.fingerprint(package) || replaced(by: package)
    else {
      throw Issue("Project identity changed. Locate it to confirm.")
    }
    return (package, access)
  }
}

@Observable final class Library {
  var opened: [Workspace] = []
  var recent: [RecentProject] = []
  private var opening = Set<String>()
  private var active = Set<UUID>()
  private var generation = 0
  let skills: SkillStore
  let storage: URL
  private var index: URL { storage.appendingPathComponent("Projects.json") }
  var issue: String?
  /// Connects each opened project to the system's background support.
  var prepare: (Workspace) -> Void = { _ in }
  init(storage: URL = .applicationSupportDirectory) {
    self.storage = storage
    skills = SkillStore(storage: storage)
    if FileManager.default.fileExists(atPath: index.path) {
      do {
        recent = try JSONDecoder().decode([RecentProject].self, from: Data(contentsOf: index))
      } catch { issue = "Unable to read project library. \(error.localizedDescription)" }
    }
  }
  // Only the last project sent in this session is a candidate for switching back.
  @ObservationIgnored private weak var lastPlayground: Workspace?

  func openPlayground(_ space: Workspace, reopen: Bool = false,
                      open: (URL) async -> Bool, showMenu: (URL) -> Bool,
                      documents: URL = .documentsDirectory) async throws -> Bool {
    func stillOpen() -> Bool { opened.contains { $0 === space } }
    guard stillOpen() else { return false }
    // Playground accepts a URL outside our folder but only shows its browser, so send a local copy.
    let url = space.disk.isLocal(to: documents) ? space.disk.root
      : try await space.disk.runCopy(in: documents, id: space.id)
    guard stillOpen() else { return false }
    if !reopen, lastPlayground === space, let app = URL(string: "x-com-apple-playgrounds://") {
      // Sending the document again can create another window on iPad.
      if await open(app) { return stillOpen() }
      guard stillOpen() else { return false }
    }
    lastPlayground = nil
    let sent = await open(url)
    guard stillOpen() else { return false }
    // Presenting Open In doesn't tell us which app was chosen or if it was cancelled.
    guard sent else { return showMenu(url) }
    lastPlayground = space
    return true
  }

  func legacy(_ url: URL) -> URL {
    storage.appendingPathComponent("Checkpoints/" + Project.legacyKey(url) + ".json")
  }
  func match(_ url: URL) -> RecentProject? {
    guard let fingerprint = RecentProject.fingerprint(url) else { return nil }
    return recent.first { $0.fingerprint == fingerprint }
      ?? recent.first { $0.replaced(by: url) }
  }
  /// A project we can no longer find that this unrecognized package may be. Copies share an app
  /// ID, so the student confirms before its chats and history are reconnected.
  func lost(_ url: URL, home: URL = .documentsDirectory) -> RecentProject? {
    let app = RecentProject.appID(url)
    let name = url.deletingPathExtension().lastPathComponent
    return recent.first { record in
      guard record.app.map({ $0 == app }) ?? (record.name == name),
        !opened.contains(where: { $0.id == record.id })
      else { return false }
      guard let found = try? record.resolve(home: home).0 else { return true }
      // Records from an early version have no app ID, so a package saved again in place isn't
      // recognized. Ask about those too.
      return found.pathComponents.contains(".Trash")
        || found.standardizedFileURL.path == url.standardizedFileURL.path
    }
  }
  func open(_ url: URL, grant: Access, link: RecentProject? = nil, migrate: Bool = false)
    async throws -> Workspace
  {
    if let issue { throw Issue(issue) }
    let url = url.standardizedFileURL
    let fingerprint = RecentProject.fingerprint(url)
    let existing = match(url)
    if let link, let existing, link.id != existing.id {
      throw Issue("This package already has a history.")
    }
    let id = link?.id ?? existing?.id ?? UUID()
    if let space = opened.first(where: { $0.id == id || $0.disk.root == url }) {
      guard space.id == id || (fingerprint == nil && link == nil) else {
        throw Issue("Close the previously opened project at this location first.")
      }
      return space
    }
    let keys: Set<String> = [url.path, fingerprint ?? url.path, id.uuidString]
    guard opening.isDisjoint(with: keys) else { throw Issue("This project is already opening.") }
    opening.formUnion(keys)
    defer { opening.subtract(keys) }
    let fm = FileManager.default
    let journal = storage.appendingPathComponent("Checkpoints/\(id.uuidString).json")
    if migrate && link == nil && existing == nil && fm.fileExists(atPath: legacy(url).path) {
      try fm.copyItem(at: legacy(url), to: journal)
    }
    let item = Workspace(url, access: grant, storage: storage, identity: id, skills: skills)
    try await item.load()
    let record = RecentProject(
      id: id, path: url.path, fingerprint: fingerprint,
      grant: try? grant.url.bookmarkData(
        options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
      child: grant.url.standardizedFileURL == url ? nil : url.lastPathComponent,
      app: RecentProject.appID(url))
    let next = [record] + recent.filter { $0.id != id }
    try fm.createDirectory(at: storage, withIntermediateDirectories: true)
    try JSONEncoder().encode(next).write(to: index, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    recent = next
    item.foreground = !active.isEmpty
    opened.append(item)
    prepare(item)
    return item
  }
  func close(_ space: Workspace) async throws {
    guard !space.running, space.waiting.isEmpty else {
      throw Issue("Finish or stop pending work first.")
    }
    for doc in space.tabs { try await space.save(doc) }
    guard !space.running, space.waiting.isEmpty, !space.tabs.contains(where: \.dirty),
      space.persist()
    else { throw Issue("Workspace still busy.") }
    for chat in space.chats { chat.clearRun() }
    opened.removeAll { $0 === space }
  }
  func update(_ window: UUID, active visible: Bool) {
    let wasEmpty = active.isEmpty
    if visible { active.insert(window) } else { active.remove(window) }
    guard wasEmpty != active.isEmpty else { return }
    generation += 1
    let epoch = generation
    for space in opened {
      space.foreground = false
      if active.isEmpty {
        space.departures += 1
        space.persist()
        Task {
          for doc in space.tabs where doc.dirty && !doc.conflict {
            do { try await space.save(doc) } catch { space.error = error.localizedDescription }
          }
        }
      } else {
        Task {
          await space.refresh()
          guard generation == epoch else { return }
          space.foreground = true
          space.advance()
        }
      }
    }
  }
}
