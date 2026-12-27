import Foundation

struct FileReview: Identifiable {
  let id: String
  let before: String?
  let after: String
  let current: String?
  let draft: String?
  let revision: Int?
  let conflict: Bool
  var restore: Bool?
}

struct Recovery: Identifiable {
  let id: UUID
  let changes: [UUID]
  var files: [FileReview]
}

extension Workspace {
  var runs: [UUID] {
    var seen = Set<UUID>()
    return history.reversed().compactMap { seen.insert($0.run).inserted ? $0.run : nil }
  }

  func preview(_ run: UUID) async throws -> Recovery {
    let edits = history.filter { $0.run == run }
    guard !edits.isEmpty else { throw Issue("Checkpoint no longer available.") }
    var files: [FileReview] = []
    for (path, group) in Dictionary(grouping: edits, by: \.path).sorted(by: { $0.key < $1.key }) {
      guard let first = group.first, let last = group.last else { continue }
      let actual = try await disk.read(path)
      let doc = tabs.first { $0.path == path }
      let draft = doc?.dirty == true ? doc?.text : nil
      let interleaved = zip(group, group.dropFirst()).contains { $0.after != $1.before }
      let conflict =
        interleaved || draft != nil || doc?.conflict == true || actual != last.after
        || group.contains(where: \.pending)
      files.append(
        FileReview(
          id: path, before: first.before, after: last.after, current: actual, draft: draft,
          revision: doc?.revision, conflict: conflict, restore: conflict ? nil : true))
    }
    return Recovery(id: run, changes: edits.map(\.id), files: files)
  }

  private func check(_ file: FileReview) async throws {
    try await idle(file.id)
    let actual = try await disk.read(file.id)
    let doc = tabs.first { $0.path == file.id }
    guard actual == file.current, doc?.revision == file.revision, !busy.contains(file.id) else {
      throw Issue("\(file.id) changed during review. Review again.")
    }
  }

  func apply(_ recovery: Recovery) async throws {
    guard !running, recovery.files.allSatisfy({ $0.restore != nil }),
      history.filter({ $0.run == recovery.id }).map(\.id) == recovery.changes
    else { throw Issue("Finish running tasks and review the latest checkpoint.") }
    undoing = true
    defer { undoing = false }
    var restored = [String]()
    do {
      for file in recovery.files { try await check(file) }
      for file in recovery.files {
        try await check(file)
        let path = file.id
        busy.insert(path)
        defer { busy.remove(path) }
        if file.restore == true {
          if file.current != file.before {
            try await disk.save(path, from: file.current, to: file.before)
          }
          if let doc = tabs.first(where: { $0.path == path }) {
            doc.timer?.cancel()
            doc.timer = nil
            if let body = file.before { update(doc, body) } else { closeRemoved(doc) }
          }
          restored.append(path)
        }
        try await disk.keep(path, run: recovery.id)
      }
    } catch {
      await reconcileUndo(recovery.id, restored)
      throw Issue(
        error.localizedDescription
          + (restored.isEmpty ? "" : " Already restored: " + restored.joined(separator: ", ")))
    }
    await reconcileUndo(recovery.id, restored)
  }

  private func reconcileUndo(_ run: UUID, _ restored: [String]) async {
    // Copied chats share the project, so every chat that mentions this task needs to know.
    for chat in chats where !restored.isEmpty {
      for i in chat.data.entries.indices where chat.data.entries[i].run == run {
        let earlier = chat.data.entries[i].undone ?? []
        chat.data.entries[i].undone = Set(earlier + restored).sorted()
      }
    }
    history = await disk.changes()
    conflicts = Set(history.filter(\.pending).map(\.path))
    await refresh()
    if current != nil {
      current?.turn = nil
      current?.failure = "Project changed during recovery. Review before resuming."
    }
    persist()
  }
}

extension Change {
  nonisolated static func diff(_ before: String?, _ after: String?) -> [String] {
    let a = before?.components(separatedBy: "\n") ?? []
    let b = after?.components(separatedBy: "\n") ?? []
    if a == b { return ["  No text changes"] }
    let common = zip(a, b).prefix { $0 == $1 }.count
    let suffix = zip(a.dropFirst(common).reversed(), b.dropFirst(common).reversed()).prefix {
      $0 == $1
    }.count
    let old = Array(a.dropFirst(common).dropLast(suffix))
    let new = Array(b.dropFirst(common).dropLast(suffix))
    if old.count + new.count > 1800 {
      return ["  Replaced block at line \(common+1)"] + old.map { "- " + $0 }
        + new.map { "+ " + $0 }
    }
    let delta = new.difference(from: old)
    var removals = Set<Int>()
    var additions = Set<Int>()
    for change in delta {
      switch change {
      case .remove(let i, _, _): removals.insert(i)
      case .insert(let j, _, _): additions.insert(j)
      }
    }
    var result = ["  Line \(common+1)"]
    var i = 0
    var j = 0
    while i < old.count || j < new.count {
      if removals.contains(i) {
        result.append("- " + old[i])
        i += 1
      } else if additions.contains(j) {
        result.append("+ " + new[j])
        j += 1
      } else if i < old.count && j < new.count {
        result.append("  " + old[i])
        i += 1
        j += 1
      } else {
        break
      }
    }
    return result
  }
}
