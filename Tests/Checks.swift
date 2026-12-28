import Foundation

@main struct Checks {
  static func require(_ condition: Bool, _ label: String) throws {
    if !condition { throw Issue(label) }
    print("PASS", label)
  }

  static func main() async throws {
    try require(Change.diff("a\nb\nc", "a\nd\nc") == ["  Line 2", "- b", "+ d"], "net line diff")
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("One.swiftpm")
    let other = tmp.appendingPathComponent("Two.swiftpm")
    for url in [root, other] {
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
      try "manifest".write(
        to: url.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
    }
    // run.sh runs this part at the same time as the rest.
    if CommandLine.arguments.dropFirst(2).first == "chatgpt" {
      try await signIn()
      return try await plan(root, storage: tmp.appendingPathComponent("Plan"))
    }
    func write(_ path: String, _ value: String) throws {
      try value.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    if let port = CommandLine.arguments.dropFirst().first {
      try await skillChecks(root, storage: tmp.appendingPathComponent("SkillChecks"), port: port)
      try await searchProviders(tmp.appendingPathComponent("Providers"))
      try await webSearch(tmp.appendingPathComponent("WebChecks"), port: port)
      try await invalidCalls(root, storage: tmp.appendingPathComponent("InvalidCalls"), port: port)
      try await selectedPlan(root, storage: tmp.appendingPathComponent("PlanSelection"), port: port)
      try await pairedBuild(tmp.appendingPathComponent("BatchChecks"), port: port)
    }
    try await toolOrder(tmp.appendingPathComponent("OrderChecks"))
    try messageHistory(tmp)
    try scannedKeys()
    try await versions(in: tmp.appendingPathComponent("VersionChecks"))
    try await runCopies(tmp.appendingPathComponent("Run Copies"))
    try await runFeedback(root, storage: tmp.appendingPathComponent("Feedback"))
    try planControls()
    try write("ContentView.swift", "hello")
    try write("Secrets.swift", "forbidden")
    try write("private.pem", "forbidden")
    try fm.createDirectory(
      at: root.appendingPathComponent(".build"), withIntermediateDirectories: true)
    try write(".build/cache", "forbidden")
    try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: other)
    try require(try Project.packages(in: tmp).count == 2, "folder selection")
    let space = Workspace(root, access: Access(root), storage: tmp)
    try await space.load()
    let disk = space.disk
    try require(space.files == ["ContentView.swift", "Package.swift"], "visible files")
    try require(try await disk.search("forbidden").isEmpty, "excluded search results")
    for path in [
      "../Two.swiftpm/Package.swift", "alias/Package.swift", "Secrets.swift", "private.pem",
      ".build/cache", "/etc/hosts",
    ] {
      do {
        _ = try await disk.read(path)
        fatalError("read \(path)")
      } catch {}
      do {
        try await disk.save(path, from: nil, to: "oops", force: true)
        fatalError("write \(path)")
      } catch {}
    }
    try require(
      try String(contentsOf: other.appendingPathComponent("Package.swift"), encoding: .utf8)
        == "manifest", "sibling unchanged")
    try await starters(in: tmp.appendingPathComponent("Starters"))
    if let port = CommandLine.arguments.dropFirst().first {
      try await limitRecovery(root, storage: tmp.appendingPathComponent("Limits"), port: port)
      try await pictures(root, storage: tmp.appendingPathComponent("Pictures"), port: port)
    }
    try wording()
    try await localBuild(root, storage: tmp.appendingPathComponent("LocalBuild"))
    try await apple(root, storage: tmp.appendingPathComponent("Apple"))
    let run = UUID()
    let path = "ContentView.swift"
    let doc = space.selected!
    _ = try await space.tool("read_file", ["path": path], run)
    space.edit(doc, "hello manual")
    _ = try await space.tool("replace_text", ["path": path, "old": "hello", "new": "world"], run)
    try require(doc.text == "world manual", "retry preserves typing")
    try await space.apply(space.preview(run))
    try require(doc.text == "hello manual", "undo preserves typing")
    _ = try await space.tool("read_file", ["path": path], run)
    _ = try await space.tool("replace_text", ["path": path, "old": "hello", "new": "world"], run)
    _ = try await space.tool("create_file", ["path": "Settings.swift", "text": "new"], run)
    try write(path, "edited externally")
    let reopened = Workspace(root, access: Access(root), storage: tmp)
    try await reopened.load()
    try require(reopened.history.count == 2, "relaunch restores checkpoint")
    var resolution = try await reopened.preview(run)
    try require(
      resolution.files.first(where: { $0.id == path })?.conflict == true, "conflict flagged")
    try require(try await disk.read("Settings.swift") == "new", "preview makes no writes")
    resolution.files[resolution.files.firstIndex(where: { $0.id == path })!].restore = false
    try await reopened.apply(resolution)
    try require(try await disk.read("Settings.swift") == nil, "unchanged creation undone")
    try require(try await disk.read(path) == "edited externally", "external edits intact")

    try require(reopened.history.isEmpty, "conflict resolved")
    try require(
      try Provider().endpoint().absoluteString
        == "https://opencode.ai/inference/go/openai/v1/chat/completions", "OpenCode endpoint")

    let journal = try fm.contentsOfDirectory(
      at: tmp.appendingPathComponent("Checkpoints"), includingPropertiesForKeys: nil
    ).first!
    let pending = Change(
      id: UUID(), run: UUID(), path: path, before: "edited externally", after: "pending result",
      pending: true)
    let encoded = try JSONEncoder().encode([pending])
    try encoded.write(to: journal)
    let recovered = Project(root, storage: tmp)
    try require(try await recovered.load().isEmpty, "interruption before write")
    try encoded.write(to: journal)
    try write(path, "pending result")
    try require(try await recovered.load().first?.pending == false, "interruption after write")
    try encoded.write(to: journal)
    try write(path, "later manual edit")
    let conflict = Workspace(root, access: Access(root), storage: tmp)
    try await conflict.load()
    try require(conflict.conflicts.contains(path), "interruption followed by external edit")
    var restore = try await conflict.preview(pending.run)
    restore.files[0].restore = true
    try await conflict.apply(restore)
    try require(
      try await recovered.read(path) == "edited externally", "explicit checkpoint restore")
    let cancellation = Task {
      try Task.checkCancellation()
      try await recovered.save(path, from: "edited externally", to: "bad", run: UUID())
    }
    cancellation.cancel()
    _ = await cancellation.result
    try require(try await disk.read(path) == "edited externally", "cancelled write")
    if let port = CommandLine.arguments.dropFirst().first {
      var provider = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "mock")
      try await questions(root, storage: tmp.appendingPathComponent("Questions"), provider: provider)
      let test = Client(provider: provider, key: "", sessionID: "test")
      try await test.test()
      print("PASS tool exchange")
      await reopened.refresh()
      let chat = reopened.chats[0]
      chat.data.draft = "Change the view"
      try require(reopened.enqueue(chat, provider: provider), "queue accepts draft")
      await reopened.job?.value
      try require(try await disk.read(path) == "mock edit", "agent edit via mock server")
      try require(reopened.log.last?.text == "Done", "tool result returned")
      try await reopened.apply(reopened.preview(reopened.runs[0]))
      try require(try await disk.read(path) == "edited externally", "agent edit undone")
      try await undoReachesAI(root, storage: tmp.appendingPathComponent("UndoNote"), provider: provider)
      provider.model = "overwrite"
      chat.data.draft = "Rewrite the view"
      _ = reopened.enqueue(chat, provider: provider)
      await reopened.job?.value
      try require(
        reopened.paused == nil && reopened.log.last?.text == "Done",
        "model recovers from creating an existing file")
      try require(try await disk.read(path) == "mock edit", "existing file edited after tool error")
      try await reopened.apply(reopened.preview(reopened.runs[0]))
      provider.model = "resume"
      chat.data.draft = "Edit once"
      _ = reopened.enqueue(chat, provider: provider)
      await reopened.job?.value
      try require(
        reopened.paused == nil && reopened.log.last?.text == "Done", "automatic retry after timeout"
      )
      try require(reopened.history.count == 1, "no duplicate writes")
      let previous = reopened.runs[0]
      let otherRun = UUID()
      _ = try await reopened.tool(
        "create_file", ["path": "Later.swift", "text": "later"], otherRun)
      try await reopened.apply(reopened.preview(previous))
      try require(
        try await disk.read("Later.swift") == "later", "selective undo preserves later task")
      let stale = try await reopened.preview(otherRun)
      try write("Later.swift", "manual")
      do {
        try await reopened.apply(stale)
        fatalError("stale preview")
      } catch {}
      try require(try await disk.read("Later.swift") == "manual", "stale undo rejected")
      let originalCount = chat.data.entries.count
      let fork = reopened.branch(chat, from: chat.data.entries.last!)
      try require(
        fork.data.draft == "Edit once" && chat.data.entries.count == originalCount,
        "branch preserves source")
      let count = reopened.history.count
      reopened.deleteChat(chat)
      try require(reopened.history.count == count, "deletion retains checkpoints")
      fork.data.draft = "New prompt"
      try require(
        !reopened.enqueue(fork, provider: Provider()) && fork.data.draft == "New prompt",
        "provider switch requires consent and retains draft")
      try write(path, "v2")
      let context = try await reopened.attachmentContext([
        Attachment(path: path), Attachment(path: path, excerpt: "v1", offset: 0, line: 1),
      ])
      try require(
        context.contains("v2") && context.contains("v1"), "live file and frozen selection")
      for mode in [Behavior.ask, .plan, .fix, .review] {
        provider.model = "readonly"
        fork.data.mode = mode
        fork.data.draft = mode.rawValue
        _ = reopened.enqueue(fork, provider: provider)
        await reopened.job?.value
        try require(
          reopened.paused?.contains("Read-only") == true, "write rejected for " + mode.rawValue)
        reopened.skip()
      }
      try require(try await disk.read(path) == "v2", "read-only leaves files intact")
      provider.model = "diagnose"
      fork.data.mode = .fix
      fork.data.draft = "Cannot find score"
      fork.data.attachments = [Attachment(path: "", image: "private.jpg")]
      try require(!reopened.enqueue(fork, provider: provider), "reject raw screenshots in Fix My Error")
      fork.data.attachments = []
      try require(reopened.enqueue(fork, provider: provider), "send reviewed error")
      await reopened.job?.value
      guard let proposal = fork.data.entries.last, reopened.canApply(proposal, in: fork) else {
        throw Issue("Expected a proposed fix")
      }
      try require(try await disk.read(path) == "v2", "diagnosis leaves code unchanged")
      try write(path, "changed outside")
      provider.model = "mock"
      try require(reopened.enqueue(fork, provider: provider, applying: proposal), "apply approved")
      await reopened.job?.value
      try require(reopened.paused?.contains("fresh explanation") == true, "stale proposal pauses")
      let attempt = fork.data.entries.last(where: { $0.role == "user" })!
      let recheck = reopened.branch(fork, from: attempt)
      try require(recheck.data.mode == .fix && recheck.data.draft == "Cannot find score",
        "recheck starts with the original error in read-only mode")
      reopened.deleteChat(recheck)
      reopened.skip()
      try write(path, "v2")
      await reopened.refresh()
      provider.model = "diagnose"
      fork.data.draft = "Cannot find score"
      _ = reopened.enqueue(fork, provider: provider)
      await reopened.job?.value
      let fresh = fork.data.entries.last!
      provider.model = "mock"
      fork.data.draft = "Unsent notes"
      try require(reopened.enqueue(fork, provider: provider, applying: fresh)
        && !reopened.enqueue(fork, provider: provider, applying: fresh), "ignore duplicate Apply Fix")
      await reopened.job?.value
      try require(try await disk.read(path) == "mock edit" && fork.data.draft == "Unsent notes"
        && !reopened.canApply(fresh, in: fork), "approved fix applied once and draft kept")
      let result = fork.data.entries.last!
      try await reopened.handOff(chat: fork, entry: result.id) { _ in true }
      try require(fork.pendingRun == result.id && fork.data.draft == "Unsent notes",
        "Run Again after Apply Fix leaves notes intact")
      try await reopened.apply(reopened.preview(reopened.runs[0]))
      try require(try await disk.read(path) == "v2" && fork.pendingRun == nil, "undo approved fix clears card")
      fork.data.mode = .review
      provider.model = "echo"
      reopened.foreground = false
      fork.data.draft = "First"
      _ = reopened.enqueue(fork, provider: provider)
      let next = reopened.newChat()
      next.data.draft = "Second"
      _ = reopened.enqueue(next, provider: provider)
      reopened.waiting.swapAt(0, 1)
      reopened.persist()
      let relaunched = Workspace(root, access: Access(root), storage: tmp)
      try await relaunched.load()
      try require(
        relaunched.needsRecovery && relaunched.job == nil
          && relaunched.waiting.first?.prompt == "Second", "restored queue waits for approval")
      relaunched.resumeQueue()
      while let job = relaunched.job { await job.value }
      try require(
        relaunched.chats[0].data.entries.last?.text == "Second"
          && relaunched.chats[1].data.entries.last?.text == "First",
        "queue preserves transcript ownership")
      try await libraryAndRecovery(root: root, other: other, tmp: tmp, path: path, provider: provider)
      try await streamingAndErrors(provider: provider)
    }
    // Vision can retain a large temporary model cache until this process exits.
    try await screenshotTest()
  }
}
