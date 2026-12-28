import SwiftUI
import CryptoKit

@Observable final class Document: Identifiable {
  let path: String
  var text: String
  var saved: String
  var conflict = false
  var revision = 0
  var selection = NSRange(location: 0, length: 0)
  var jump: Int?
  var finding = false
  var timer: Task<Void, Never>?
  var dirty: Bool { text != saved }
  init(_ path: String, _ body: String) {
    self.path = path
    text = body
    saved = body
  }
}

final class Access {
  let url: URL
  let scoped: Bool
  init(_ url: URL) {
    self.url = url
    scoped = url.startAccessingSecurityScopedResource()
  }
  deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

@Observable final class Workspace {
  let access: Access
  let disk: Project
  let id: UUID
  let archive: URL
  let skills: SkillStore
  var chats = [Conversation()]
  var waiting = [Request]()
  var current: Request?
  var webPrompt: WebPermission?
  var webDefaults = UserDefaults.standard
  var crawler = WebCrawler()
  var webCoordinator = WebSearchCoordinator()
  @ObservationIgnored var searchingRun: UUID?
  let webIndex: WebIndex
  var needsRecovery = false
  var foreground = true
  /// The system is letting tasks continue while the app is not in front.
  var background = false
  /// Counts the times the app left the front, to tell a lost connection from a real failure.
  var departures = 0
  var mayRun: Bool { foreground || background }
  /// Called when a task starts, and when the queue stops because it finished or needs attention.
  var onStart: () -> Void = {}
  var onStop: () -> Void = {}
  var partial = ""
  var activity = ""
  var paused: String? {
    if let failure = current?.failure { return failure }
    if needsRecovery { return "Resume previous work?" }
    if !conflicts.isEmpty { return "Review interrupted edits" }
    return nil
  }
  var owner: Conversation { chats.first { $0.id == current?.chat } ?? chats[0] }
  var log: [Entry] {
    get { owner.data.entries }
    set { owner.data.entries = newValue }
  }
  var files = [String]()
  var tabs = [Document]()
  var selected: Document?
  var openingProject = false
  var history = [Change]() {
    didSet {
      for chat in chats {
        if let entry = chat.pendingRun ?? chat.acknowledgedRun, latestChange(in: chat) != entry {
          chat.clearRun()
        }
      }
    }
  }
  var conflicts = Set<String>()
  var job: Task<Void, Never>?
  var busy = Set<String>()
  var committing = Set<String>()
  var undoing = false
  var error: String?
  var title: String { disk.root.deletingPathExtension().lastPathComponent }
  var running: Bool { job != nil || undoing }
  var seen = [String: String]()
  var blocked = Set<String>()
  init(
    _ url: URL, access: Access, storage: URL = .applicationSupportDirectory, identity: UUID? = nil,
    skills: SkillStore? = nil
  ) {
    self.skills = skills ?? SkillStore(storage: storage)
    webIndex = WebIndex(storage: storage == .applicationSupportDirectory ? .cachesDirectory : storage)
    id = identity ?? UUID()
    archive = storage.appendingPathComponent(
      "Chats/\(identity?.uuidString ?? Project.legacyKey(url)).json")
    self.access = access
    disk = Project(url, storage: storage, identity: identity)
  }

  func load() async throws {
    history = try await disk.load()
    try loadArchive()
    if await disk.hasInterruptedRestore {
      error = "A restore was interrupted. Open Versions to review completed and remaining files."
    }
    files = try await disk.paths()
    if history.contains(where: \.pending) {
      conflicts = Set(history.filter(\.pending).map(\.path))
      note("An interrupted edit conflicts with the current file. Review it before continuing.")
    }
    await open(files.first(where: { $0.hasSuffix("ContentView.swift") }) ?? "Package.swift")
  }
  func note(_ text: String) { log.append(Entry(role: "event", text: text, run: current?.id)) }
  func open(_ path: String, line: Int? = nil) async {
    do {
      if let doc = tabs.first(where: { $0.path == path }) {
        selected = doc
      } else if let text = try await disk.read(path) {
        if let existing = tabs.first(where: { $0.path == path }) {
          selected = existing
        } else {
          let doc = Document(path, text)
          tabs.append(doc)
          selected = doc
        }
      } else {
        throw Issue("File missing. Refresh the project.")
      }
      selected?.jump = line
    } catch { self.error = error.localizedDescription }
  }
  func refresh() async {
    do {
      files = try await disk.paths()
      for doc in tabs where !busy.contains(doc.path) {
        let rev = doc.revision
        let body = try await disk.read(doc.path)
        guard rev == doc.revision, !busy.contains(doc.path), body != doc.saved else { continue }
        if !doc.dirty, let body { update(doc, body) } else { doc.conflict = true }
      }
    } catch { self.error = error.localizedDescription }
  }
  func update(_ doc: Document, _ text: String) {
    doc.text = text
    doc.saved = text
    doc.revision += 1
    doc.conflict = false
  }
  func edit(_ doc: Document, _ text: String) {
    doc.text = text
    doc.revision += 1
    doc.timer?.cancel()
    doc.timer = Task {
      do {
        try await Task.sleep(for: .milliseconds(650))
        try Task.checkCancellation()
        doc.timer = nil
        if !doc.conflict { try await save(doc) }
      } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
  }
  func idle(_ path: String) async throws {
    while busy.contains(path) { try await Task.sleep(for: .milliseconds(40)) }
    try Task.checkCancellation()
  }
  func save(_ doc: Document, force: Bool = false) async throws {
    try await idle(doc.path)
    guard doc.dirty || force else { return }
    guard !doc.conflict || force else { throw Issue("Resolve the file conflict before saving.") }
    busy.insert(doc.path)
    defer { busy.remove(doc.path) }
    let text = doc.text
    do {
      try await disk.save(doc.path, from: doc.saved, to: text, force: force)
      doc.saved = text
      doc.conflict = false
    } catch {
      doc.conflict = true
      throw error
    }
  }
  func close(_ doc: Document) async throws {
    try await save(doc)
    guard !doc.dirty else { throw Issue("Still saving your draft.") }
    doc.timer?.cancel()
    doc.timer = nil
    tabs.removeAll { $0 === doc }
    if doc === selected { selected = tabs.last }
  }
  func closeRemoved(_ doc: Document) {
    doc.timer?.cancel()
    tabs.removeAll { $0 === doc }
    if selected === doc { selected = tabs.last }
  }
  func tool(_ name: String, _ args: [String: String], _ run: UUID, skillReads: ToolRun? = nil) async throws -> String {
    func skillResult(_ value: String) throws -> String {
      if let path = args["path"], skillReads?.repeatedSkillRead(args) == true {
        throw RepeatedSkillRead(path: path, excerpt: String(value.prefix(3000)))
      }
      return value
    }
    if name == "read_skill" {
      guard current?.id == run, var selection = current?.skills else { throw ToolError("No available skills.") }
      let result = try selection.read(args, store: skills)
      current?.skills = selection
      return try skillResult(result)
    }
    // Skill reads must never authorize edits or enter project diagnosis history.
    if name == "read_file", current?.id == run, let selection = current?.skills,
      let path = args["path"], !files.contains(path), !tabs.contains(where: { $0.path == path }),
      let skill = try selection.activeResource(path, store: skills) {
      let value = try SkillSelection.readResource(path, in: skill, store: skills, offset: 0)
      note("Read \(path) from \(skill.name)")
      return try skillResult(value)
    }
    if name == "web_search" {
      return try await searchWeb(args["query"] ?? "", run: run)
    }
    if ["create_file", "replace_text"].contains(name), let task = current,
      task.webBlocked == true || (task.requestsWeb && task.webContext == nil) {
      throw ToolError(Self.missingSource)
    }
    // Pick up edits made in another app, such as Swift Playgrounds, while this one was away.
    if !foreground { await refresh() }
    if let mode = current?.mode, mode != .agent {
      if mode == .review, name == "review_changes" {
        guard let id = runs.first else { return "No agent checkpoints." }
        let changes = history.filter { $0.run == id && files.contains($0.path) }
        note("Inspected changes from the latest task")
        return await Task.detached {
          var report = ""
          for (path, group) in Dictionary(grouping: changes, by: \.path).sorted(by: {
            $0.key < $1.key
          }) {
            report +=
              "\n" + path + "\n"
              + Change.diff(group.first?.before, group.last?.after).joined(separator: "\n")
            if report.utf8.count > 60000 { break }
          }
          return report
        }.value
      }
      guard ["list_files", "search", "read_file"].contains(name) else {
        throw Issue("Read-only task rejected a write.")
      }
      if name == "read_file", let path = args["path"] {
        guard let value = try await disk.read(path) else { throw ToolError("File not found: \(path)") }
        if mode == .fix {
          var versions = current?.diagnosis ?? [:]
          versions[path] = Data(SHA256.hash(data: Data(value.utf8)))
          current?.diagnosis = versions
        }
        note("Read " + path)
        return value
      }
    }
    if name == "list_files" {
      note("Listed project files")
      return try await disk.paths().joined(separator: "\n")
    }
    if name == "search", let q = args["query"], !q.isEmpty {
      note("Searched project")
      return try await disk.search(q).map { "\($0.path):\($0.line) \($0.text)" }.joined(
        separator: "\n")
    }
    guard let path = args["path"] else { throw ToolError("Missing path.") }
    if let task = current, task.appliesTo != nil, name != "read_file" {
      guard task.diagnosis?[path] != nil else {
        throw ToolError("Only edit files inspected for this fix.")
      }
      try await verifyDiagnosis(task)
    }
    guard !blocked.contains(path) else { throw Issue("Conflict. Leave this file for the user.") }
    try await idle(path)
    if let doc = tabs.first(where: { $0.path == path }) {
      while doc.timer != nil && doc.dirty { try await Task.sleep(for: .milliseconds(100)) }
      try await save(doc)
      guard !doc.conflict else { throw Issue("File conflict.") }
    }
    try await idle(path)
    busy.insert(path)
    defer { busy.remove(path) }
    let current: String?
    do { current = try await disk.read(path) } catch let issue as UnsupportedSource {
      throw ToolError("\(path): \(issue.localizedDescription)")
    } catch let issue as Issue {
      throw ToolError("\(path): \(issue.localizedDescription)")
    }
    if let doc = tabs.first(where: { $0.path == path }), doc.dirty || doc.saved != current {
      throw Issue("File changed. Refresh before continuing.")
    }
    if let task = self.current, task.appliesTo != nil, name != "read_file" {
      guard let current, let expected = expectedVersion(task, path: path),
        Data(SHA256.hash(data: Data(current.utf8))) == expected
      else { throw Issue("File changed. Skip this fix and request a fresh explanation.") }
    }
    let text: String
    switch name {
    case "read_file":
      guard let current else { throw ToolError("File not found: \(path)") }
      seen[path] = current
      note("Read \(path)")
      return current
    case "create_file":
      guard current == nil else {
        throw ToolError("\(path) already exists. Use read_file, then replace_text to change it.")
      }
      guard let value = args["text"] else { throw ToolError("Missing text.") }
      text = value
    case "replace_text":
      guard let current, let original = seen[path], let old = args["old"], !old.isEmpty,
        let new = args["new"],
        original.components(separatedBy: old).count == 2
      else { throw ToolError("Read \(path) first, then supply text that appears exactly once.") }
      guard current.components(separatedBy: old).count == 2 else {
        blocked.insert(path)
        throw Issue("Conflict in \(path). Kept your text.")
      }
      if original != current { note("Retried \(path) with latest text") }
      text = current.replacingOccurrences(of: old, with: new)
    default: throw Issue("Unsupported tool.")
    }
    guard text != current else { return "No change" }
    committing.insert(path)
    defer { committing.remove(path) }
    try await disk.save(path, from: current, to: text, run: run)
    if let doc = tabs.first(where: { $0.path == path }) {
      if doc.dirty {
        doc.conflict = true
        note("Kept newer draft of " + path)
      } else {
        update(doc, text)
      }
    }
    seen[path] = text
    if current == nil {
      files.append(path)
      files.sort()
    }
    history = await disk.changes()
    if self.current?.id == run { owner.clearRun() }
    note("Saved \(path)")
    return "Saved \(path)"
  }
}
