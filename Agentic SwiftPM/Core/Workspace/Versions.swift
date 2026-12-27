import Foundation

nonisolated struct SourceScan: Sendable {
  var files = Sources()
  var excluded = Set<String>()

  func checkCoverage(_ paths: some Sequence<String>) throws {
    for path in paths {
      var prefix = ""
      for part in path.split(separator: "/") {
        prefix += String(part)
        if excluded.contains(prefix) {
          throw Issue("Previously saved file is now unsupported: \(path). Check the file before continuing.")
        }
        prefix += "/"
      }
    }
  }
}

extension Dictionary where Key == String, Value == String {
  nonisolated func differences(from other: Sources) -> [String] {
    Set(keys).union(other.keys).filter {
      self[$0].map { Data($0.utf8) } != other[$0].map { Data($0.utf8) }
    }.sorted()
  }
}

nonisolated struct RestoreRecord: Codable, Sendable {
  let target: String
  let safety: String
  let paths: [String]
}

nonisolated struct VersionReview: Sendable {
  let scan: SourceScan
  let history: [Version]
  let interruption: String?
}

extension Project {
  var hasInterruptedRestore: Bool { FileManager.default.fileExists(atPath: progressFile.path) }
  private var progressFile: URL { versions.root.appendingPathComponent("restore.json") }

  func reviewVersions() throws -> VersionReview {
    let scan = try scanSources()
    let history = try versions.history()
    if let head = history.first { try scan.checkCoverage(versions.sources(head).keys) }
    var interruption: String?
    if hasInterruptedRestore {
      let record = try JSONDecoder().decode(RestoreRecord.self, from: Data(contentsOf: progressFile))
      guard let target = history.first(where: { $0.id == record.target }) else {
        throw Issue("The interrupted restore's version is missing.")
      }
      let remaining = Set(try versions.sources(target).differences(from: scan.files))
      let done = record.paths.filter { !remaining.contains($0) }
      let pending = record.paths.filter { remaining.contains($0) }
      interruption = """
        Interrupted restore of “\(target.message)”. Safety version \(record.safety.prefix(7)).
        Matches target: \(done.joined(separator: ", ").ifEmpty)
        Still different: \(pending.joined(separator: ", ").ifEmpty)
        Review again to restore remaining files, or save the current state.
        """
    }
    return VersionReview(scan: scan, history: history, interruption: interruption)
  }

  private func validate(_ review: VersionReview) throws -> Sources {
    let current = try scanSources()
    guard current.files.differences(from: review.scan.files).isEmpty,
      current.excluded == review.scan.excluded,
      try versions.head() == review.history.first?.id
    else { throw Issue("Files or history changed. Refresh Versions and review again.") }
    return current.files
  }

  func saveVersion(_ review: VersionReview, message: String) throws {
    let title = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, !title.contains("\0"), title.utf8.count <= 512 else {
      throw Issue("Give your version a short name.")
    }
    let files = try validate(review)
    try versions.commit(files, title)
    if review.interruption != nil { try FileManager.default.removeItem(at: progressFile) }
  }

  func restoreVersion(_ review: VersionReview, target: Version, selected: Set<String>) throws {
    let before = try validate(review)
    guard review.history.contains(where: { $0.id == target.id }), !selected.isEmpty else {
      throw Issue("Select files from a saved version.")
    }
    let desired = try versions.sources(target)
    try review.scan.checkCoverage(selected)
    guard selected.isSubset(of: desired.differences(from: before)) else {
      throw Issue("Selection changed. Review again.")
    }
    let paths = selected.sorted()
    var after = before
    for path in paths {
      // A case-only rename can alias another path on the device.
      guard try read(path) == before[path] else {
        throw Issue("Check the spelling and location of \(path) before restoring.")
      }
      after[path] = desired[path]
    }
    let safety = try versions.commit(before, "Before restoring \(target.message)")
    let record = RestoreRecord(target: target.id, safety: safety.id, paths: paths)
    try JSONEncoder().encode(record).write(to: progressFile, options: .atomic)
    for path in paths {
      try save(path, from: before[path], to: desired[path])
    }
    guard try scanSources().files.differences(from: after).isEmpty else {
      throw Issue("Project changed during restore. Review Versions again.")
    }
    try versions.commit(after, "Restored \(target.message)")
    try FileManager.default.removeItem(at: progressFile)
  }
}

private extension String {
  nonisolated var ifEmpty: String { isEmpty ? "none" : self }
}

extension Workspace {
  private func prepareVersions() async throws {
    for doc in tabs {
      try await save(doc)
    }
    guard busy.isEmpty, !tabs.contains(where: { $0.dirty }), conflicts.isEmpty else {
      throw Issue("Finish saving or resolve interrupted edits first.")
    }
  }

  func versionReview() async throws -> VersionReview {
    guard !running else { throw Issue("Wait for the current task to finish, then refresh.") }
    undoing = true
    defer { undoing = false; advance() }
    try await prepareVersions()
    return try await disk.reviewVersions()
  }

  func commitVersion(_ review: VersionReview, message: String) async throws {
    guard !running else { throw Issue("Finish the running task first.") }
    undoing = true
    defer { undoing = false; advance() }
    try await prepareVersions()
    try await disk.saveVersion(review, message: message)
  }

  func restore(_ review: VersionReview, target: Version, selected: Set<String>) async throws {
    guard !running, !tabs.contains(where: { $0.dirty }), busy.isEmpty, conflicts.isEmpty else {
      throw Issue("Finish running tasks and save drafts before restoring.")
    }
    undoing = true
    defer { undoing = false; advance() }
    var failure: Error?
    do { try await disk.restoreVersion(review, target: target, selected: selected) }
    catch { failure = error }
    for doc in tabs where selected.contains(doc.path) && !doc.dirty {
      do {
        let body = try await disk.read(doc.path)
        guard !doc.dirty else { continue }
        if let body { update(doc, body) } else { closeRemoved(doc) }
      } catch { doc.conflict = true }
    }
    await refresh()
    if current != nil {
      current?.turn = nil
      current?.failure = "Review restored files before resuming."
      persist()
    }
    if let failure { throw failure }
  }
}
