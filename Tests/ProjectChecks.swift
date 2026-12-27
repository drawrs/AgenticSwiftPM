import Foundation

extension Checks {
  static func undoReachesAI(_ root: URL, storage: URL, provider: Provider) async throws {
    let original = try String(contentsOf: root.appendingPathComponent("ContentView.swift"), encoding: .utf8)
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    func send(_ text: String, _ model: String) async throws -> String {
      var provider = provider
      provider.model = model
      chat.data.draft = text
      try require(space.enqueue(chat, provider: provider), "queue " + text)
      await space.job?.value
      try require(space.paused == nil, space.paused ?? "")
      return chat.data.entries.last?.text ?? ""
    }
    _ = try await send("Make it blue", "mock")
    try require(try await send("Hi", "earlier") == "Make it blue|Done", "kept change has no undo note")
    let copy = space.branch(chat, from: chat.data.entries.last!)
    var keep = try await space.preview(space.runs[0])
    let run = keep.id
    try await space.apply(keep)
    let note = "\n(I later used Undo to take back this task's changes to ContentView.swift."
      + " They are no longer in the project. Don't add them again unless I ask for them.)"
    let told = try await send("Add a list", "earlier")
    try require(told == "Make it blue" + note + "|Done|Hi|Make it blue|Done", "undone change reported to AI once")
    try require(
      copy.data.entries.contains { $0.run == run && $0.undone == ["ContentView.swift"] }
        && chat.data.entries.filter { $0.role == "user" }.map(\.text) == ["Make it blue", "Hi", "Add a list"],
      "copied chat knows about undo, visible messages unchanged")
    let reopened = Workspace(root, access: Access(root), storage: storage)
    try reopened.loadArchive()
    try require(reopened.chats.contains { $0.id == chat.id && $0.data.entries[0].undone == ["ContentView.swift"] },
      "undo note survives relaunch")
    // Choosing to keep the current file is not an undo.
    _ = try await send("Make it red", "mock")
    keep = try await space.preview(space.runs[0])
    keep.files[0].restore = false
    try await space.apply(keep)
    try require(chat.data.entries.last?.undone == nil, "kept file is not reported as undone")
    try original.write(to: root.appendingPathComponent("ContentView.swift"), atomically: true, encoding: .utf8)
  }

  static func runCopies(_ tmp: URL) async throws {
    let fm = FileManager.default
    let documents = tmp.appendingPathComponent("Documents")
    let root = tmp.appendingPathComponent("Elsewhere/Quiz.swiftpm")
    try fm.createDirectory(at: root.appendingPathComponent(".build"), withIntermediateDirectories: true)
    try fm.createDirectory(at: documents, withIntermediateDirectories: true)
    try "// swift-tools-version: 6.0".write(
      to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
    let source = root.appendingPathComponent("App.swift")
    func write(_ text: String, to url: URL) throws {
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    try write("one", to: source)
    try write("cache", to: root.appendingPathComponent(".build/cache"))
    let storage = tmp.appendingPathComponent("Storage")
    let space = Workspace(root, access: Access(root), storage: storage)
    let library = Library(storage: storage)
    library.opened = [space]
    var sent: [URL] = []
    func run(reopen: Bool = false) async throws {
      try await space.handOff { _ in
        try await library.openPlayground(space, reopen: reopen, open: { sent.append($0); return true },
          showMenu: { _ in false }, documents: documents)
      }
    }
    func refused(_ label: String) async throws {
      let count = sent.count
      var message: String?
      do { try await run() } catch { message = error.localizedDescription }
      try require(message != nil && sent.count == count && !space.openingProject, label)
    }
    try require(!space.disk.isLocal(to: documents)
      && !Project(tmp.appendingPathComponent("Documents 2/A.swiftpm"), storage: storage).isLocal(to: documents)
      && Project(documents.appendingPathComponent("A.swiftpm"), storage: storage).isLocal(to: documents),
      "only projects inside Documents run in place")
    try await run()
    let copy = sent[0]
    let copied = copy.appendingPathComponent("App.swift")
    try require(copy.lastPathComponent == "Quiz - Run.swiftpm"
      && copy.path.hasPrefix(documents.path + "/Run Previews/")
      && (try String(contentsOf: copied, encoding: .utf8)) == "one"
      && !fm.fileExists(atPath: copy.appendingPathComponent(".build").path),
      "outside project runs from a clean local copy")
    try write("two", to: source)
    try await run()
    let app = URL(string: "x-com-apple-playgrounds://")!
    try require(sent == [copy, app] && (try String(contentsOf: copied, encoding: .utf8)) == "two",
      "repeat Run refreshes the copy without opening another window")
    try await run(reopen: true)
    try require(sent.last == copy, "Reopen sends the copy again")
    try write("cache", to: copy.appendingPathComponent(".swiftpm"))
    try write("three", to: source)
    try await run()
    try require(try String(contentsOf: copied, encoding: .utf8) == "three",
      "Playground's own files don't block a refresh")
    try write("student edit", to: copied)
    try write("four", to: source)
    try await refused("Run won't replace an edited copy")
    try require(try String(contentsOf: copied, encoding: .utf8) == "student edit"
      && String(contentsOf: source, encoding: .utf8) == "four", "both edits survive")
    try write("student edit", to: source)
    try await run()
    try write("five", to: source)
    try await run()
    try require(try String(contentsOf: copied, encoding: .utf8) == "five",
      "bringing the copy's edits into the original allows Run")
    try write("student edit", to: copied)
    try write("four", to: source)
    try fm.moveItem(at: copy, to: copy.deletingLastPathComponent().appendingPathComponent("Kept.swiftpm"))
    try await run()
    try require(try String(contentsOf: copied, encoding: .utf8) == "four", "renaming the copy allows Run")
    let link = root.appendingPathComponent("Link.swift")
    try fm.createSymbolicLink(at: link, withDestinationURL: source)
    try await refused("Run won't copy links")
    try fm.removeItem(at: link)
    let leftovers = try fm.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path)
    try require(Set(leftovers) == [".baseline", "Kept.swiftpm", "Quiz - Run.swiftpm"],
      "failed copies leave nothing behind")
  }
  static func runFeedback(_ root: URL, storage: URL) async throws {
    let space = Workspace(root, access: Access(root), storage: storage)
    let chat = space.chats[0]
    let launchLibrary = Library(storage: storage)
    let other = Workspace(root.appendingPathComponent("Other.swiftpm"), access: Access(root), storage: storage)
    launchLibrary.opened = [space, other]
    var destinations: [URL] = []
    func launch(_ project: Workspace, reopen: Bool = false, supportsSwitch: Bool = true) async throws {
      try await project.handOff { _ in
        try await launchLibrary.openPlayground(project, reopen: reopen, open: { url in
          destinations.append(url)
          return url.isFileURL || supportsSwitch
        }, showMenu: { _ in false }, documents: root.deletingLastPathComponent())
      }
    }
    try await launch(space)
    try await launch(space)
    try await launch(space, reopen: true)
    try await launch(space, supportsSwitch: false)
    try await launch(other)
    try await launch(space)
    let app = URL(string: "x-com-apple-playgrounds://")!
    let package = space.disk.root
    try require(destinations == [package, app, package, app, package, other.disk.root, package],
      "repeat Run switches apps, with document opens for explicit reopen, fallback and project changes")
    let run = UUID()
    let reply = Entry(role: "assistant", text: "Built quiz", run: run)
    chat.data.entries = [reply, Entry(role: "assistant", text: "Explanation", run: UUID())]
    space.history = [Change(id: UUID(), run: run, path: "Quiz.swift", before: nil, after: "Quiz", pending: false)]
    try require(space.latestChange(in: chat) == reply.id, "read-only reply keeps the latest Run")
    let doc = Document("Quiz.swift", "")
    doc.text = "draft"
    doc.conflict = true
    space.tabs = [doc]
    var opens = 0
    do {
      try await space.handOff(chat: chat, entry: reply.id) { _ in opens += 1; return true }
      fatalError("opened with a conflict")
    } catch {}
    try require(opens == 0 && chat.pendingRun == nil && !space.openingProject, "failed save stops Run")
    let file = root.appendingPathComponent("Quiz.swift")
    try "".write(to: file, atomically: true, encoding: .utf8)
    doc.conflict = false
    try await space.handOff { _ in
      (try? String(contentsOf: file, encoding: .utf8)) == "draft"
    }
    try require(!doc.dirty && chat.pendingRun == nil, "toolbar saves before opening without a card")
    space.tabs = []
    try FileManager.default.removeItem(at: file)
    do {
      try await space.handOff(chat: chat, entry: reply.id) { _ in false }
      fatalError("ignored failed handoff")
    } catch {}
    try require(chat.pendingRun == nil && !space.openingProject, "failed open allows retry")
    try await space.handOff(chat: chat, entry: reply.id) { url in
      opens += 1
      _ = space.newChat()
      try? await space.handOff(chat: chat, entry: reply.id) { _ in opens += 1; return true }
      return url == root.standardizedFileURL
    }
    try require(opens == 1 && chat.pendingRun == reply.id && space.chats[0].pendingRun == nil,
      "one handoff stays with the original chat")
    try require(Conversation(chat.data).pendingRun == nil, "no card in saved history")
    chat.clearRun()
    try require(chat.pendingRun == nil && chat.acknowledgedRun == nil, "dismiss without a result")
    chat.data.provider = Provider(apple: .device)
    chat.data.lastAddress = chat.data.provider?.address
    for choice in [RunReport.compilerError, .unexpectedResult] {
      for input in ["", "draft", "image"] {
        chat.data.mode = .agent
        chat.data.draft = input == "draft" ? "notes" : ""
        chat.data.attachments = input == "image" ? [Attachment(path: "", image: "quiz.jpg")] : []
        let original = chat.data
        try await space.handOff(chat: chat, entry: reply.id) { _ in true }
        chat.acknowledgeRun()
        try require(chat.pendingRun == nil && chat.acknowledgedRun == reply.id &&
          chat.data.draft == original.draft && chat.data.attachments.first?.id == original.attachments.first?.id,
          "success is local and preserves composer")
        try await space.handOff(chat: chat, entry: reply.id) { _ in true }
        var target = space.prepareReport(choice, in: chat)
        if !input.isEmpty {
          try require(target == nil && chat.pendingRun == reply.id, "cancel keeps the card")
          target = space.prepareReport(choice, in: chat, separate: true)
          try require(target !== chat && chat.data.mode == .agent && chat.data.draft == original.draft &&
            chat.data.attachments.first?.id == original.attachments.first?.id, "separate report protects " + input)
        } else {
          try require(target === chat, "empty composer reused")
        }
        guard let target else { throw Issue("Missing report") }
        try require(target.data.mode == (choice == .compilerError ? .fix : .ask) &&
          (choice == .compilerError ? target.data.draft.isEmpty : target.data.draft.contains("What happened")) &&
          target.data.attachments.isEmpty && target.data.provider == original.provider &&
          space.needsConsent(target, Provider()) && chat.pendingRun == nil &&
          space.current == nil && space.waiting.isEmpty && chat.data.entries.count == 2,
          "report waits for review and keeps consent checks")
      }
    }
    try await space.handOff(chat: chat, entry: reply.id) { _ in true }
    let next = UUID()
    chat.data.entries.append(Entry(role: "assistant", text: "New change", run: next))
    space.history.append(Change(id: UUID(), run: next, path: "Quiz.swift", before: "Quiz", after: "New", pending: false))
    try require(chat.pendingRun == nil, "newer change clears card")
    try await space.handOff(chat: chat, entry: chat.data.entries.last!.id) { _ in true }
    let library = Library(storage: storage)
    library.opened = [space]
    try await library.close(space)
    try require(chat.pendingRun == nil, "closing project clears card")
  }

  static func versions(in tmp: URL) async throws {
    let fm = FileManager.default
    let root = tmp.appendingPathComponent("Versions/Test.swiftpm")
    try fm.createDirectory(at: root.appendingPathComponent("Lib"), withIntermediateDirectories: true)
    func write(_ path: String, _ body: String) throws {
      try Data(body.utf8).write(to: root.appendingPathComponent(path))
    }
    try write("Package.swift", "manifest")
    try write("ContentView.swift", "start")
    try write("Lib/test.swift", "nested")
    try write("Secrets.swift", "private")
    try write("image", "\0binary")
    let id = UUID()
    let space = Workspace(root, access: Access(root), storage: tmp, identity: id)
    try await space.load()
    let doc = space.selected!
    space.edit(doc, "manual")
    let first = try await space.versionReview()
    try require(first.scan.files.count == 3 && first.scan.excluded == ["Secrets.swift", "image"]
      && first.scan.files[doc.path] == "manual", "version scan flushes drafts and skips unsafe files")
    try await space.commitVersion(first, message: "Working")
    let run = UUID()
    _ = try await space.tool("read_file", ["path": doc.path], run)
    _ = try await space.tool("replace_text", ["path": doc.path, "old": "manual", "new": "AI"], run)
    try write("Extra.swift", "external")
    try fm.removeItem(at: root.appendingPathComponent("Lib/test.swift"))
    let second = try await space.versionReview()
    let baseline = second.history[0]
    let store = space.disk.versions
    try require(try store.sources(baseline).differences(from: second.scan.files)
      == ["ContentView.swift", "Extra.swift", "Lib/test.swift"], "Git snapshot detects edits, additions and deletions")
    try await space.commitVersion(second, message: "Experiment")
    let stale = try await space.versionReview()
    try write("Extra.swift", "later")
    do {
      try await space.restore(stale, target: baseline, selected: [doc.path])
      fatalError("stale restore")
    } catch {}
    try require(doc.text == "AI", "stale preview leaves workspace alone")
    let fresh = try await space.versionReview()
    try await space.restore(fresh, target: baseline, selected: [doc.path])
    let restored = try await space.versionReview()
    try require(restored.history.count == 4 && doc.text == "manual"
      && restored.scan.files["Extra.swift"] == "later" && space.history.count == 1,
      "selective restore keeps later edits and AI undo")
    try require(try store.sources(restored.history[1])[doc.path] == "AI", "safety commit stores previous contents")
    let record = RestoreRecord(target: baseline.id, safety: restored.history[1].id,
      paths: [doc.path, "Extra.swift", "Lib/test.swift"])
    try JSONEncoder().encode(record).write(to: store.root.appendingPathComponent("restore.json"))
    let reopened = Workspace(root, access: Access(root), storage: tmp, identity: id)
    try await reopened.load()
    let interrupted = try await reopened.versionReview()
    try require(interrupted.interruption?.contains("Still different: Extra.swift, Lib/test.swift") == true,
      "interrupted restore identifies remaining files after relaunch")
    try await reopened.restore(interrupted, target: baseline, selected: ["Extra.swift", "Lib/test.swift"])
    let complete = try await reopened.versionReview()
    try require(complete.interruption == nil && complete.scan.files == first.scan.files,
      "restore recreates and removes files and clears recovery record")
    try write("ContentView.swift", "\0unsupported")
    do {
      _ = try await reopened.versionReview()
      fatalError("unsupported file read as deletion")
    } catch {}
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    check.arguments = ["--git-dir=" + store.root.path, "fsck", "--strict"]
    try check.run()
    check.waitUntilExit()
    try require(check.terminationStatus == 0, "desktop Git validates local commits")
  }

  static func starters(in folder: URL) async throws {
    let library = Library(storage: folder.appendingPathComponent("library"))
    for kind in Starter.allCases {
      let url = try kind.create(name: "My " + kind.rawValue, in: folder)
      let space = try await library.open(url, grant: Access(url))
      try require(
        space.files == ["ContentView.swift", "MyApp.swift", "Package.swift"]
          && space.selected?.path == "ContentView.swift", "starter opens: " + kind.rawValue)
      try "student work".write(
        to: url.appendingPathComponent("ContentView.swift"), atomically: true, encoding: .utf8)
      do {
        _ = try kind.create(name: " My \(kind.rawValue) ", in: folder)
        fatalError("starter overwrote a project")
      } catch {}
      try require(
        try await space.disk.read("ContentView.swift") == "student work",
        "starter never overwrites: " + kind.rawValue)
    }
    for name in ["", "  ", "../Up", "a/b", ".hidden", "Quote\"", "1st", "A\nB", "Back\\slash",
      String(repeating: "a", count: 41)]
    {
      do {
        _ = try Starter.validated(name)
        fatalError("accepted name \(name)")
      } catch {}
    }
    try require(try Starter.validated(" Café-Quiz 2 ") == "Café-Quiz 2", "project names checked")
  }

  static func wording() throws {
    let saved = try JSONDecoder().decode(
      [Behavior].self, from: Data(#"["Ask","Plan","Agent","Review"]"#.utf8))
    try require(saved == [.ask, .plan, .agent, .review], "saved chats keep their behaviors")
    for (text, mode) in [
      ("/agent go", Behavior.agent), ("/Build go", .agent), ("/review go", .review),
      ("/check go", .review), ("/ask go", .ask), ("/plan go", .plan),
    ] {
      let match = Behavior.command(in: text)
      try require(match?.mode == mode && match?.prompt == "go", "command " + text)
    }
    try require(Behavior.command(in: "/builder go") == nil, "unknown command ignored")
    try require(
      Step.friendly("Read ContentView.swift") == "Looked at ContentView.swift", "friendly steps")
  }
}
