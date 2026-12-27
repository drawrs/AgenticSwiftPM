import Foundation

extension Checks {
  static func libraryAndRecovery(
    root: URL, other: URL, tmp: URL, path: String, provider: Provider
  ) async throws {
    let fm = FileManager.default
    var provider = provider
    let library = Library(storage: tmp.appendingPathComponent("library"))
    let first = try await library.open(root, grant: Access(root))
    let same = try await library.open(root, grant: Access(tmp))
    let second = try await library.open(other, grant: Access(other))
    try require(first === same && first !== second, "one workspace per package")
    // Swift Playground saving: a new folder takes the place of the old one.
    let saved = try Starter.counter.create(name: "Saved", in: tmp)
    let before = try await library.open(saved, grant: Access(saved))
    let copy = tmp.appendingPathComponent("Copy.swiftpm")
    let print1 = RecentProject.fingerprint(saved)
    try fm.copyItem(at: saved, to: copy)
    _ = try fm.replaceItemAt(saved, withItemAt: copy, options: .usingNewMetadataOnly)
    try require(RecentProject.fingerprint(saved) != print1, "save changes the folder identity")
    try require(try await before.disk.paths().count == 3, "open project survives a save")
    try require(library.match(saved)?.id == before.id, "history survives a save")
    try await library.close(before)
    let record = library.recent.first { $0.id == before.id }!
    let found = try record.resolve().0.standardizedFileURL.path
    try require(found == saved.standardizedFileURL.path, "recent project reopens after a save: " + found)
    // Installing the app again moves its Documents folder, so the saved path and grant are stale.
    let elsewhere = "/var/mobile/Containers/Data/Application/OLD/Documents/Saved.swiftpm"
    for app in [record.app, nil] {
      let stale = RecentProject(
        id: record.id, path: elsewhere, fingerprint: "old", grant: nil, child: nil, app: app)
      try require(
        try stale.resolve(home: tmp).0.lastPathComponent == "Saved.swiftpm",
        "own project reopens after reinstall")
    }
    let other2 = RecentProject(
      id: record.id, path: elsewhere, fingerprint: "old", grant: nil, child: nil,
      app: "student.other")
    try require((try? other2.resolve(home: tmp)) == nil, "another app with the same name is refused")
    // Opening a package whose original can't be found offers to reconnect its history.
    let restored = tmp.appendingPathComponent("Restored.swiftpm")
    try fm.copyItem(at: saved, to: restored)
    try require(library.match(restored) == nil && library.lost(restored, home: tmp) == nil,
      "a copy starts fresh while the original exists")
    let trash = tmp.appendingPathComponent(".Trash")
    try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    try fm.moveItem(at: saved, to: trash.appendingPathComponent("Saved.swiftpm"))
    try require(library.lost(restored, home: tmp)?.id == before.id, "a deleted original counts as missing")
    try fm.removeItem(at: trash)
    try require(library.lost(restored, home: tmp)?.id == before.id, "a missing project is offered")
    let stranger = try Starter.counter.create(name: "Stranger", in: tmp)
    try require(library.lost(stranger, home: tmp) == nil, "another app isn't offered that history")
    let early = Library(storage: tmp.appendingPathComponent("early"))
    early.recent = [RecentProject(
      id: UUID(), path: stranger.path, fingerprint: "old", grant: nil, child: nil)]
    try require(early.match(stranger) == nil && early.lost(stranger, home: tmp) != nil,
      "early records ask before reconnecting")
    let linked = try await library.open(
      restored, grant: Access(restored), link: library.lost(restored, home: tmp))
    try require(linked.id == before.id && library.match(restored)?.id == before.id
      && library.recent.filter { $0.id == before.id }.count == 1, "reconnecting keeps one history")
    try await library.close(linked)
    let moved = tmp.appendingPathComponent("Renamed.swiftpm")
    try await library.close(second)
    try fm.moveItem(at: other, to: moved)
    try require(library.match(moved)?.id == second.id, "moved project identified")
    try fm.createDirectory(at: other, withIntermediateDirectories: true)
    try "replacement".write(
      to: other.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
    try require(library.match(other) == nil, "same path does not inherit history")
    do {
      try await second.disk.save("Package.swift", from: "replacement", to: "wrong project")
      fatalError("write into unrelated project")
    } catch { print("PASS old handle refuses replacement package") }
    let window = UUID()
    library.update(window, active: true)
    while !first.foreground { await Task.yield() }
    let localChat = first.chats[0]
    provider.model = "unavailable"
    localChat.data.draft = "Network test"
    _ = first.enqueue(localChat, provider: provider)
    provider.model = "echo"
    localChat.data.draft = "After retry"
    _ = first.enqueue(localChat, provider: provider)
    let concurrent = try await library.open(moved, grant: Access(moved))
    concurrent.chats[0].data.draft = "Independent"
    _ = concurrent.enqueue(concurrent.chats[0], provider: provider)
    await concurrent.job?.value
    try require(
      concurrent.log.last?.text == "Independent" && first.current != nil,
      "independent project runs")
    await first.job?.value
    try require(
      first.paused != nil && first.waiting.count == 1
        && first.log.filter { $0.text.hasPrefix("Retry ") }.count == 2, "two retries then pause")
    first.skip()
    await first.job?.value
    try require(first.log.last?.text == "After retry", "skip advances queue")
    localChat.data.draft = "Stop me"
    _ = first.enqueue(localChat, provider: provider)
    first.job?.cancel()
    await first.job?.value
    try require(first.paused != nil, "manual stop pauses queue")
    first.skip()
    library.update(window, active: false)
    localChat.data.draft = "Background"
    _ = first.enqueue(localChat, provider: provider)
    try require(
      first.job == nil && first.waiting.count == 1, "inactive app suspends queue advancement")
    library.update(window, active: true)
    while !first.foreground { await Task.yield() }
    await first.job?.value
    try require(first.log.last?.text == "Background", "foreground continues uninterrupted queue")
    var stops = 0
    first.onStop = { stops += 1 }
    library.update(window, active: false)
    first.background = true
    localChat.data.draft = "Allowed away"
    _ = first.enqueue(localChat, provider: provider)
    await first.job?.value
    try require(
      first.log.last?.text == "Allowed away" && stops == 1, "background grant keeps queue running")
    first.background = false
    library.update(window, active: true)
    while !first.foreground { await Task.yield() }
    let notes = first.log.count
    provider.model = "drop-once"
    localChat.data.draft = "Survive leaving"
    _ = first.enqueue(localChat, provider: provider)
    try await Task.sleep(for: .milliseconds(100))
    library.update(window, active: false)
    try await Task.sleep(for: .seconds(1))
    try require(first.job != nil && first.paused == nil, "lost connection waits while away")
    library.update(window, active: true)
    await first.job?.value
    try require(
      first.paused == nil && first.log.last?.text == "Survive leaving"
        && !first.log.dropFirst(notes).contains { $0.text.hasPrefix("Retry ") },
      "request repeats on return without using a retry")
    provider.model = "pause-before-write"
    localChat.data.draft = "Resume read"
    _ = first.enqueue(localChat, provider: provider)
    await first.job?.value
    try require(
      first.paused != nil && first.current?.readVersions?[path] != nil,
      "interrupted read versions persisted")
    try await library.close(first)
    let recoveredWorkspace = try await library.open(root, grant: Access(root))
    try require(recoveredWorkspace.needsRecovery, "interrupted task waits on reopen")
    recoveredWorkspace.resumeQueue()
    await recoveredWorkspace.job?.value
    try require(
      recoveredWorkspace.log.last?.text == "Done" && recoveredWorkspace.history.count == 1,
      "reopen resumes after read without duplicate edits")
  }
}
