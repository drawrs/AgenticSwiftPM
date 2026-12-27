import CryptoKit
import Foundation

nonisolated struct Issue: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

// A mistake the model can correct. It goes back as the tool result instead of stopping the task.
nonisolated struct ToolError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

nonisolated struct Change: Codable, Identifiable {
  let id: UUID
  let run: UUID
  let path: String
  let before: String?
  let after: String
  var pending: Bool
}

nonisolated struct Hit: Identifiable {
  let path: String
  let line: Int
  let text: String
  var id: String { "\(path):\(line)" }
}

nonisolated struct UnsupportedSource: LocalizedError {
  var errorDescription: String? { "Only UTF-8 text up to 1 MB is supported." }
}

actor Project {
  nonisolated let root: URL
  let versions: VersionStore
  private let journal: URL
  private var folderID: String?
  private var appID: String?
  private let fm = FileManager.default
  private var history = [Change]()
  private let limit = 1_000_000

  nonisolated static func legacyKey(_ url: URL) -> String {
    SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }
      .joined()
  }
  init(_ url: URL, storage: URL = .applicationSupportDirectory, identity: UUID? = nil) {
    root = url.standardizedFileURL
    folderID = RecentProject.fingerprint(url)
    appID = RecentProject.appID(url)
    let key = identity?.uuidString ?? Self.legacyKey(url)
    versions = VersionStore(root: storage.appendingPathComponent("Versions/\(key).git"))
    journal = storage.appendingPathComponent("Checkpoints/\(key).json")
  }

  static func packages(in folder: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles
    )
    .filter {
      $0.pathExtension.lowercased() == "swiftpm"
        && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private func allowed(_ name: String) -> Bool {
    let n = name.lowercased()
    return !n.isEmpty && !n.hasPrefix(".") && !n.contains("\\") && !n.contains(":")
      && !n.contains("/") && !n.contains("\0")
      && !["build", "deriveddata", "node_modules", "pods", "vendor", "xcuserdata", "__macosx"]
        .contains(n)
      && ![
        ".env", "secret", "credential", "authkey", "keychain", "private-key", "api-key",
        "service-account", "id_dsa", "id_ecdsa", "kubeconfig", "keystore", "entitlements",
        "provisionprofile", "password", "privatekey", "private_key", "apikey", "api_key", "token",
        "googleservice-info", "auth.json", "id_rsa", "id_ed25519", "serviceaccount",
      ].contains(where: n.contains)
      && ![
        "swiftpm", "p8", "p7b", "p7c", "pfx", "pem", "key", "p12", "cer", "der", "crt",
        "mobileprovision", "keystore", "env", "jks", "gpg", "xcconfig", "app", "framework",
        "xcframework", "xcodeproj",
      ].contains((n as NSString).pathExtension)
  }

  // The folder must still be this app. Swift Playground may replace it when saving, so a new
  // folder at the same path is accepted only if it has the same app ID.
  private func confirmLocation() throws {
    let now = RecentProject.fingerprint(root)
    guard now != folderID else { return }
    guard now != nil, let appID, appID == RecentProject.appID(root) else {
      throw Issue("Project location changed. Reopen the original package.")
    }
    folderID = now
  }

  // Validate every component again for each operation, including undo.
  private func checked(_ path: String, folder: Bool = false) throws -> URL {
    try confirmLocation()
    guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
    else {
      throw Issue("Project location changed.")
    }
    let parts = path.components(separatedBy: "/")
    guard parts.allSatisfy(allowed), parts.count <= 64 else {
      throw Issue("Excluded or invalid path.")
    }
    var url = root
    for (index, part) in parts.enumerated() {
      url.appendPathComponent(part)
      let last = index == parts.count - 1
      if let attrs = try? fm.attributesOfItem(atPath: url.path) {
        let type = attrs[.type] as? FileAttributeType
        guard type == (last && !folder ? .typeRegular : .typeDirectory),
          type != .typeRegular || (attrs[.referenceCount] as? NSNumber)?.intValue == 1
        else { throw Issue("Links and special files are excluded.") }
      } else if !last || folder {
        throw Issue("Folder unavailable.")
      }
    }
    guard url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
    else { throw Issue("Outside the project.") }
    return url
  }

  func load() throws -> [Change] {
    guard root.pathExtension.lowercased() == "swiftpm",
      try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
      try read("Package.swift") != nil
    else { throw Issue("Choose a .swiftpm project containing Package.swift.") }
    if fm.fileExists(atPath: journal.path) {
      history = try JSONDecoder().decode([Change].self, from: Data(contentsOf: journal))
    }
    // A crash before the coordinated write leaves the original content intact.
    // A crash after it leaves the new content on disk. Never guess for a third version.
    var reconciled = history
    for item in history where item.pending {
      let actual = try read(item.path)
      if actual == item.before {
        reconciled.removeAll { $0.id == item.id }
      } else if actual == item.after, let i = reconciled.firstIndex(where: { $0.id == item.id }) {
        reconciled[i].pending = false
      }
    }
    if history.contains(where: \.pending) { try persist(reconciled) }
    return history
  }

  nonisolated func isLocal(to documents: URL = .documentsDirectory) -> Bool {
    root.standardizedFileURL.path.hasPrefix(documents.standardizedFileURL.path + "/")
  }

  // A workspace owns one preview. Publish a complete package only after copying
  // succeeds, and never replace a preview someone has edited in Playground.
  func runCopy(in documents: URL, id: UUID) throws -> URL {
    try confirmLocation()
    let previews = documents.appendingPathComponent("Run Previews", isDirectory: true)
    let folder = previews.appendingPathComponent(id.uuidString, isDirectory: true)
    for directory in [previews, folder] {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true)
      guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
      else { throw Issue("The Run Previews folder must not be a link.") }
    }
    let name = root.deletingPathExtension().lastPathComponent + " - Run.swiftpm"
    let destination = folder.appendingPathComponent(name, isDirectory: true)
    let baseline = folder.appendingPathComponent(".baseline")
    let draft = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: draft) }
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(
      readingItemAt: root, options: [], writingItemAt: destination, options: .forReplacing,
      error: &error
    ) { source, target in
      do {
        guard source.standardizedFileURL.path == root.path,
          target.standardizedFileURL.path == destination.path else {
          throw Issue("Project moved. Reopen it and try Run again.")
        }
        try confirmLocation()
        let revision = try previewRevision(source, copyingTo: draft)
        guard fm.fileExists(atPath: draft.appendingPathComponent("Package.swift").path) else {
          throw Issue("Missing Package.swift. Reopen the project and try Run again.")
        }
        if fm.fileExists(atPath: target.path) {
          let current = try previewRevision(target)
          if current != revision {
            guard current == (try? Data(contentsOf: baseline)) else {
              throw Issue("The Run copy has changed. Rename it in Files to keep your edits, then try Run again.")
            }
            _ = try fm.replaceItemAt(target, withItemAt: draft)
          }
        } else {
          try fm.moveItem(at: draft, to: target)
        }
        try revision.write(to: baseline, options: .atomic)
      } catch { failure = error }
    }
    if let error { throw error }
    if let failure { throw failure }
    return destination
  }

  private func previewRevision(_ package: URL, copyingTo copy: URL? = nil) throws -> Data {
    var hash = SHA256()
    func visit(_ url: URL, _ destination: URL?) throws {
      try Task.checkCancellation()
      let attributes = try fm.attributesOfItem(atPath: url.path)
      switch attributes[.type] as? FileAttributeType {
      case .typeDirectory:
        if let destination { try fm.createDirectory(at: destination, withIntermediateDirectories: false) }
        hash.update(data: Data("directory\0".utf8))
        for name in try fm.contentsOfDirectory(atPath: url.path).sorted()
          where ![".git", ".build", ".swiftpm", ".DS_Store"].contains(name)
        {
          hash.update(data: Data((name + "\0").utf8))
          try visit(url.appendingPathComponent(name), destination?.appendingPathComponent(name))
        }
        hash.update(data: Data([0]))
      case .typeRegular where (attributes[.referenceCount] as? NSNumber)?.intValue == 1:
        if let destination { try fm.copyItem(at: url, to: destination) }
        let file = try FileHandle(forReadingFrom: destination ?? url)
        defer { try? file.close() }
        var content = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
          try Task.checkCancellation()
          content.update(data: data)
        }
        hash.update(data: Data("file\0".utf8))
        hash.update(data: Data(content.finalize()))
      default:
        throw Issue("Run can't copy links or special files. Check \(url.lastPathComponent).")
      }
    }
    try visit(package, copy)
    return Data(hash.finalize())
  }

  func paths() throws -> [String] {
    try confirmLocation()
    appID = RecentProject.appID(root)
    var found = [String]()
    func walk(_ prefix: String, _ dir: URL) throws {
      for name in try fm.contentsOfDirectory(atPath: dir.path) where allowed(name) {
        try Task.checkCancellation()
        let path = prefix + name
        if let child = try? checked(path, folder: true) {
          try walk(path + "/", child)
        } else if (try? checked(path)) != nil {
          found.append(path)
        }
      }
    }
    try walk("", root)
    return found.sorted()
  }

  func search(_ query: String) throws -> [Hit] {
    var hits = [Hit]()
    for path in try paths() {
      try Task.checkCancellation()
      guard let body = try? read(path) else { continue }
      for (i, line) in body.components(separatedBy: "\n").enumerated()
      where line.localizedCaseInsensitiveContains(query) {
        hits.append(Hit(path: path, line: i + 1, text: String(line.prefix(180))))
        if hits.count == 100 { return hits }
      }
    }
    return hits
  }

  private func contents(_ url: URL) throws -> String? {
    guard fm.fileExists(atPath: url.path) else { return nil }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit, !data.contains(0), let body = String(data: data, encoding: .utf8)
    else { throw UnsupportedSource() }
    return body
  }

  func read(_ path: String) throws -> String? {
    let target = try checked(path)
    var error: NSError?
    var result: Result<String?, Error>?
    NSFileCoordinator().coordinate(readingItemAt: target, options: [], error: &error) { url in
      result = Result {
        guard url.standardizedFileURL.path == target.path else {
          throw Issue("File moved. Reopen the project.")
        }
        _ = try self.checked(path)
        return try self.contents(url)
      }
    }
    if let error { throw error }
    guard let result else { throw Issue("Could not access the file.") }
    return try result.get()
  }

  private func persist(_ next: [Change]) throws {
    try fm.createDirectory(
      at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(next).write(to: journal, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    history = next
  }
  func changes() -> [Change] { history }

  // Journal the intent before modifying a coordinated file. A pending entry
  // can be reconciled against both versions after an interrupted save.
  func save(
    _ path: String, from old: String?, to new: String?, run: UUID? = nil, undo: UUID? = nil,
    force: Bool = false
  ) throws {
    let target = try checked(path)
    guard (new?.utf8.count ?? 0) <= limit, new?.contains("\0") != true else {
      throw Issue("Invalid or oversized text.")
    }
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(
      writingItemAt: target, options: new == nil ? .forDeleting : [], error: &error
    ) { url in
      do {
        try Task.checkCancellation()
        guard url.standardizedFileURL.path == target.path else {
          throw Issue("Project moved. Reopen it.")
        }
        _ = try self.checked(path)
        let actual = try self.contents(url)
        if undo != nil && actual == new {
          try self.persist(self.history.filter { $0.id != undo })
          return
        }
        guard force || actual.map({ Data($0.utf8) }) == old.map({ Data($0.utf8) }) else {
          throw Issue("\(path) changed elsewhere. Kept the current version.")
        }
        if let run, let new {
          guard !self.history.contains(where: \.pending) else {
            throw Issue("An earlier write was interrupted. Undo or reopen this project first.")
          }
          try self.persist(
            self.history + [
              Change(id: UUID(), run: run, path: path, before: actual, after: new, pending: true)
            ])
        }
        if let new {
          try Data(new.utf8).write(to: url, options: .atomic)
        } else if actual != nil {
          try self.fm.removeItem(at: url)
        }
        if run != nil {
          var next = self.history
          next[next.count - 1].pending = false
          try self.persist(next)
        }
        if let undo { try self.persist(self.history.filter { $0.id != undo }) }
      } catch { failure = error }
    }
    if let error { throw error }
    if let failure { throw failure }
  }

  func keep(_ path: String, run: UUID) throws {
    try persist(history.filter { $0.run != run || $0.path != path })
  }
}

extension Project {
  // Unlike the editor's best-effort file list, an incomplete scan must never
  // turn a read error into a deletion in a commit.
  func scanSources() throws -> SourceScan {
    try confirmLocation()
    _ = try checked("Package.swift")
    var scan = SourceScan()
    func walk(_ dir: URL, _ prefix: String) throws {
      for name in try fm.contentsOfDirectory(atPath: dir.path) {
        try Task.checkCancellation()
        let path = prefix + name
        guard allowed(name) else { scan.excluded.insert(path); continue }
        let attrs = try fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
        switch attrs[.type] as? FileAttributeType {
        case .typeDirectory:
          try walk(checked(path, folder: true), path + "/")
        case .typeRegular where (attrs[.referenceCount] as? NSNumber)?.intValue == 1:
          do {
            guard let body = try read(path) else { throw Issue("Files changed. Refresh Versions.") }
            scan.files[path] = body
          } catch is UnsupportedSource { scan.excluded.insert(path) }
        default: scan.excluded.insert(path)
        }
      }
    }
    try walk(root, "")
    guard scan.files["Package.swift"] != nil else { throw Issue("Cannot read Package.swift.") }
    return scan
  }
}
