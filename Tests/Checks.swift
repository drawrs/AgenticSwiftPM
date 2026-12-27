import CoreText
import Foundation
import FoundationModels
import ImageIO
import SwiftUI

@main struct Checks {
  static func require(_ condition: Bool, _ label: String) throws {
    if !condition { throw Issue(label) }
    print("PASS", label)
  }
  static func pictures(_ root: URL, storage: URL, port: String) async throws {
    let old = try JSONDecoder().decode(
      Attachment.self,
      from: Data(#"{"id":"11111111-1111-1111-1111-111111111111","path":"A.swift"}"#.utf8))
    try require(old.image == nil && old.label == "A.swift", "old attachments still load")
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    let icon = try Data(
      contentsOf: URL(
        fileURLWithPath: "Agentic SwiftPM/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
    do {
      try await space.addPicture(Data("not a picture".utf8), to: chat)
      fatalError("accepted text as picture")
    } catch {}
    try await space.addPicture(icon, to: chat)
    let name = chat.data.attachments[0].image!
    let file = space.pictureURL(name)
    let properties =
      CGImageSourceCopyPropertiesAtIndex(
        CGImageSourceCreateWithURL(file as CFURL, nil)!, 0, nil) as! [CFString: Any]
    try require(
      (properties[kCGImagePropertyPixelWidth] as! Int) <= 1568
        && properties[kCGImagePropertyGPSDictionary] == nil, "picture shrunk and saved")
    for _ in 1..<Workspace.pictureLimit { try await space.addPicture(icon, to: chat) }
    do {
      try await space.addPicture(icon, to: chat)
      fatalError("too many pictures")
    } catch {}
    try require(chat.data.attachments.count == Workspace.pictureLimit, "picture limit")
    var provider = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "picture")
    try require(space.enqueue(chat, provider: provider), "picture without text can be sent")
    await space.job?.value
    try require(space.log.last?.text == "saw 4: Look at this picture.", "pictures reach the model")
    try require(
      try !String(contentsOf: space.archive, encoding: .utf8).contains("base64"),
      "history holds no picture data")
    chat.data.draft = "And now?"
    _ = space.enqueue(chat, provider: provider)
    await space.job?.value
    try require(space.log.last?.text == "text only, marked True", "follow-up is text only")
    let fork = space.branch(chat, from: chat.data.entries[0])
    space.deleteChat(chat)
    try require(FileManager.default.fileExists(atPath: file.path), "copied chat keeps pictures")
    provider.model = "blind"
    _ = space.enqueue(fork, provider: provider)
    await space.job?.value
    try require(space.paused?.contains("couldn't read the picture") == true, "clear picture error")
    try require(
      space.current?.turn.map { String(decoding: $0, as: UTF8.self).contains("base64") } == false,
      "pending request holds no picture data")
    space.skip()
    space.deleteChat(fork)
    try require(!FileManager.default.fileExists(atPath: file.path), "unused pictures deleted")
  }
  static func apple(_ root: URL, storage: URL) async throws {
    let old = try JSONDecoder().decode(
      Provider.self,
      from: Data(#"{"custom":false,"base":"https://api.openai.com/v1","model":""}"#.utf8))
    try require(old == Provider() && old.needsKey, "old settings still load")
    let device = Provider(apple: .device)
    try require(Provider.savedOrDefault(nil) == device, "first launch selects Apple On-Device")
    try require(Provider.savedOrDefault(try JSONEncoder().encode(old)) == old, "saved provider wins")
    var retry = Request(chat: UUID(), prompt: "Fix", mode: .fix, provider: device, attachments: [])
    let next = retry
    try require(!retry.approveRetry(with: Provider(apple: .cloud)), "ordinary failures cannot switch to cloud")
    retry.capacityExceeded = true
    retry.turn = Data([1])
    try require(retry.approveRetry(with: Provider(apple: .cloud)) && retry.provider.apple == .cloud &&
      retry.id == next.id && retry.turn == nil && next.provider == device &&
      !retry.approveRetry(with: Provider(apple: .cloud)), "cloud approval is scoped to one task and keeps the checkpoint ID")
    let cloud = Provider(apple: .cloud)
    try require(
      !device.needsKey && !cloud.needsKey && device.key().isEmpty && device.address != cloud.address,
      "Apple needs no key")
    let space = Workspace(root, access: Access(root), storage: storage)
    let chat = space.chats[0]
    chat.data.lastAddress = Provider().address
    try require(
      !space.needsConsent(chat, device) && space.needsConsent(chat, cloud),
      "only leaving the device asks for consent")

    chat.data.provider = device
    var paused = Request(chat: chat.id, prompt: "Explain", mode: .fix, provider: device,
      capacityExceeded: true, attachments: [], started: true, failure: "Too large")
    paused.turn = Data([1])
    space.current = paused
    space.waiting = [Request(chat: chat.id, prompt: "Next", mode: .ask, provider: device, attachments: [])]
    try require(!space.prepareRetry(paused.id, with: cloud, problem: "Quota reached")
      && space.current?.provider == device && space.current?.turn == paused.turn
      && space.paused == "Quota reached", "quota failure keeps the local task and its progress")
    try require(!space.prepareRetry(UUID(), with: cloud, problem: nil), "stale consent cannot switch another task")
    try require(space.prepareRetry(paused.id, with: cloud, problem: nil), "approve one cloud retry")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try restored.loadArchive()
    try require(restored.current?.provider == cloud && restored.current?.id == paused.id
      && restored.waiting.first?.provider == device && restored.owner.data.provider == device
      && restored.needsRecovery, "after interruption only the approved task uses cloud")

    for definition in Client.tools + [Client.reviewTool] {
      _ = try AppleTool(definition) { _, _ in "" }
    }
    print("PASS Apple tool schemas")

    typealias Entry = History.Entry
    func text(_ value: String) -> [History.Segment] { [.text(.init(content: value))] }
    func output(_ id: String, _ value: String) -> Entry {
      .toolOutput(.init(id: id, toolName: "read_file", segments: text(value)))
    }
    let call = History.ToolCall(
      id: "1", toolName: "read_file", arguments: GeneratedContent("x"))
    let long = String(repeating: "x", count: 5000)
    let entries: [Entry] = [
      .prompt(.init(segments: text("first"))), .response(.init(assetIDs: [], segments: text(long))),
      .prompt(.init(segments: text("second"))), .toolCalls(.init([call])), output("1", long),
      output("2", "latest"),
    ]
    let trimmed = AppleAgent.trim(entries, to: 3000)
    try require(
      trimmed.count == 4 && AppleAgent.size(trimmed[2]) < 1000 && trimmed[3] == entries[5],
      "history trimmed to fit, latest result kept")
    try require(AppleAgent.trim(entries, to: .max) == entries, "roomy history left alone")
    let record = try AppleAgent.record("read_file", ["path": "A.swift"], "body")
    let data = try JSONEncoder().encode(History(entries: record))
    let decoded = try JSONDecoder().decode(History.self, from: data)
    guard case .toolCalls(let calls) = decoded.first, case .toolOutput(let result) = decoded.last
    else { throw Issue("record lost") }
    try require(
      calls.first?.id == result.id
        && (try calls.first?.arguments.value(String.self, forProperty: "path")) == "A.swift",
      "finished tool call can be saved and resumed")
  }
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
  static func localBuild(_ root: URL, storage: URL) async throws {
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let build = Request(chat: space.chats[0].id, prompt: "Change hello to welcome", mode: .agent,
      provider: .firstRun, attachments: [], started: true)
    space.current = build
    let permission = "Let's open ContentView.swift to start. Would you like me to read it?"
    try require(build.asksToInspect(permission) && build.asksToInspect("May I open `MyApp.swift`?"),
      "on-device Build recognizes project read prompts")
    try require(!build.asksToInspect("Should I use red or blue?")
      && !build.asksToInspect("May I read and share your files?")
      && !build.asksToInspect("Would you like me to delete the file?"),
      "Build keeps decisions and unrelated permissions visible")
    for mode in [Behavior.ask, .plan, .review, .fix] {
      let other = Request(chat: build.chat, prompt: "Inspect", mode: mode, provider: .firstRun, attachments: [])
      try require(!other.asksToInspect(permission), "unchanged permission handling for " + mode.title)
    }
    var cloud = build
    cloud.provider = Provider(apple: .cloud)
    try require(!cloud.asksToInspect(permission), "cloud replies are unchanged")
    let path = "ContentView.swift"
    var turns = 0
    let answer = try await space.finishAppleReply(build) { followUp in
      turns += 1
      if turns == 1 { return "Let's see what files are in your project. Do you want me to check now?" }
      guard followUp?.contains(build.prompt) == true else { throw Issue("Lost original request") }
      if turns == 2 {
        _ = try await space.tool("list_files", [:], build.id)
        return permission
      }
      _ = try await space.tool("read_file", ["path": path], build.id)
      _ = try await space.tool("replace_text", ["path": path, "old": "hello", "new": "welcome"], build.id)
      return "Changed the greeting."
    }
    try require(try await space.disk.read(path) == "welcome" && turns == 3 && answer == "Changed the greeting."
      && space.current?.step == 2 && space.history.count == 1,
      "inspection questions continue to a real project edit with one checkpoint")
    space.current = nil
    try await space.apply(space.preview(build.id))
    try require(try await space.disk.read(path) == "hello", "continued Build can be undone")
    space.current = build
    do {
      _ = try await space.finishAppleReply(build) { _ in permission }
      throw Issue("repeated permission prompts did not stop")
    } catch ModelCapacityError.stalledBuild {
      try require(space.current?.step == 2, "stalled Build escalates before exhausting 32 steps")
    }
  }

  static func limitRecovery(_ root: URL, storage: URL, port: String) async throws {
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    let local = Provider.firstRun
    let remote = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "echo")
    let stopped = Request(chat: chat.id, prompt: "Continue the counter", mode: .agent,
      provider: local, attachments: [], turn: Data([0xff]), readVersions: ["old": Data([1])],
      step: 32, started: true, failure: "Task stopped at the 32 step limit.")
    space.current = stopped
    space.log.append(Entry(role: "user", text: stopped.prompt, run: stopped.id))
    chat.data.lastAddress = local.address
    try require(space.persist(), "save exhausted on-device task")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try await restored.load()
    try require(restored.limitPrompt == stopped.id && restored.current?.canOfferCloud == true,
      "restored 32-step stop prompts for cloud without a context error")
    var cloud = stopped
    try require(cloud.approveRetry(with: Provider(apple: .cloud))
      && cloud.step == 0 && cloud.readVersions == nil && cloud.turn == nil
      && cloud.id == stopped.id && cloud.failure == nil, "PCC gets a clean attempt for the same run")
    restored.owner.data.provider = remote
    try require(restored.current?.provider == local, "changing the picker alone sends nothing")
    restored.retry(stopped.id, with: remote)
    await restored.job?.value
    try require(restored.current == nil && restored.log.last?.text == stopped.prompt
      && restored.log.last?.role == "assistant" && restored.log.last?.run == stopped.id
      && restored.log.filter { $0.role == "user" }.count == 1,
      "approved remote retry finishes the original task without replaying Apple state")
    var exhausted = stopped
    exhausted.provider = remote
    exhausted.failure = "Task stopped at the 32 request limit."
    restored.current = exhausted
    try require(restored.current?.canOfferCloud == false, "remote limit does not suggest on-device escalation")
    restored.resumeQueue()
    await restored.job?.value
    try require(restored.current == nil && restored.log.last?.text == stopped.prompt,
      "same-provider retry starts with a fresh step budget")
  }

  static func screenshotTest() async throws {
    let bitmap = CGContext(data: nil, width: 960, height: 140, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 960, height: 140))
    func png() -> Data {
      let bytes = NSMutableData()
      let target = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
      CGImageDestinationAddImage(target, bitmap.makeImage()!, nil)
      precondition(CGImageDestinationFinalize(target))
      return bytes as Data
    }
    let empty = try? await Workspace.diagnosticText(png())
    try require(empty == nil, "empty screenshots need another input")
    let line = NSAttributedString(string: "Cannot find score in scope", attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 48, nil)
    ])
    bitmap.textPosition = CGPoint(x: 25, y: 50)
    CTLineDraw(CTLineCreateWithAttributedString(line), bitmap)
    let result = try await Workspace.diagnosticText(png())
    try require(result.contains("score"), "read compiler text from a screenshot locally")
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

  static func questions(_ root: URL, storage: URL, provider: Provider) async throws {
    let item = #"{"id":"x","prompt":"Pick","options":[{"id":"a","label":"A"}],"recommended":"a"}"#
    let single = #"{"type":"questions","questions":[\#(item)]}"#
    guard case .questions(let one) = PlanReply.parse(single), one.count == 1 else {
      throw Issue("Single question not recognized")
    }
    for invalid in [
      "Just text?", String(single.dropLast()), #"{"type":"plan","markdown":" "}"#,
      single.replacingOccurrences(of: item, with: item + "," + item),
      single.replacingOccurrences(of: #""recommended":"a""#, with: #""recommended":"b""#),
      single.replacingOccurrences(of: #""prompt":"Pick""#, with: #""prompt":" ""#),
    ] {
      try require(PlanReply.parse(invalid) == nil, "reject invalid Plan reply")
    }
    var service = provider
    service.model = "questions"
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    chat.data.mode = .plan
    chat.data.draft = "Start planning"
    try require(space.enqueue(chat, provider: service), "queue Plan interview")
    await space.job?.value
    guard var pending = chat.data.pendingPlan, let items = chat.data.pendingItems,
      items.count == 2 else { throw Issue("Missing Plan questions") }
    try require(space.current == nil && pending.answers.isEmpty, "questions release queue without defaults")
    pending.answers["db"] = .choice("a")
    pending.step = 1
    pending.answers["ui"] = .custom("  ")
    try require(pending.message(for: items) == nil, "reject blank custom answer")
    pending.answers["ui"] = .custom("Blue")
    pending.step = 0
    pending.answers["db"] = .choice("b")
    try require(pending.message(for: items) == nil, "no early submission after Back")
    pending.step = 1
    pending.collapsed = true
    chat.data.pendingPlan = pending
    try require(space.persist(), "save collapsed questions")
    // Use a file as the parent directory so this isolated archive cannot be written.
    let blocked = Workspace(root, access: Access(root), storage: space.archive)
    let blockedChat = blocked.chats[0]
    blockedChat.data = chat.data
    blockedChat.data.draft = "Change direction"
    try require(!blocked.enqueue(blockedChat, provider: service)
      && blockedChat.data.pendingPlan == pending && blocked.waiting.isEmpty,
      "failed save keeps questions and draft")
    try require(!blocked.enqueue(blockedChat, provider: service, answering: pending.id)
      && blockedChat.data.pendingPlan == pending && blocked.waiting.isEmpty,
      "failed save keeps answers")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try await restored.load()
    let target = restored.chats[0]
    try require(target.data.pendingPlan == pending, "restore Plan progress")
    let card = target.planBinding(for: pending)
    card.wrappedValue.collapsed = false
    try require(target.data.pendingPlan?.collapsed == false, "card edits reach the active questions")
    target.data.draft = "private draft"
    target.data.attachments = [Attachment(path: "Secrets.swift")]
    target.data.mode = .agent
    try require(!restored.enqueue(target, provider: Provider(), answering: pending.id)
      && target.data.pendingPlan != nil, "consent protects pending answers")
    try require(restored.enqueue(target, provider: service, answering: pending.id)
      && !restored.enqueue(target, provider: service, answering: pending.id), "send answers once")
    try require(card.wrappedValue.answers == pending.answers, "dismissed card can still read answers")
    card.wrappedValue.answers.removeAll()
    try require(target.data.pendingPlan == nil, "late edits cannot restore submitted questions")
    await restored.job?.value
    try require(target.data.entries.last?.planReply?.isFinished == true
      && target.data.entries.last?.text == "Build locally."
      && target.data.draft == "private draft" && target.data.attachments.count == 1,
      "Plan answers preserve draft and yield Markdown")
    for collapsed in [false, true] {
      target.data.mode = .plan
      target.data.attachments = []
      target.data.draft = "Start planning"
      _ = restored.enqueue(target, provider: service)
      await restored.job?.value
      target.data.pendingPlan?.collapsed = collapsed
      let replacement = target.data.pendingPlan
      try require(replacement != nil && card.wrappedValue.id == pending.id, "old card stays on its questions")
      card.wrappedValue.collapsed = !collapsed
      try require(target.data.pendingPlan == replacement, "old card cannot edit new questions")
      target.data.draft = "Change direction"
      try require(restored.enqueue(target, provider: service) && target.data.pendingPlan == nil,
        "new instructions replace pending questions")
      await restored.job?.value
      try require(target.data.entries.last?.text == "A plain reply"
        && target.data.entries.last?.planReply == nil, "plain text has no Plan controls")
    }
  }

  static func planControls() throws {
    func question(_ extra: String) -> PlanQuestion? {
      guard case .questions(let items) = PlanReply.parse(
        #"{"type":"questions","questions":[{"id":"q","prompt":"P",\#(extra)}]}"#) else { return nil }
      return items.first
    }
    try require(question(#""control":"range","minimum":9,"maximum":3,"options":[]"#) == nil,
      "reject broken range")
    let pair = #""options":[{"id":"a","label":"Add"},{"id":"b","label":"Times"}]"#
    guard let range = question(#""control":"range","minimum":3,"maximum":9,"options":[]"#),
      let multi = question(#""control":"multi","# + pair), let unknown = question(#""control":"dial","# + pair)
    else { throw Issue("Missing setting controls") }
    var pending = PendingPlanQuestions(id: UUID())
    pending.answers["q"] = .number(10)
    try require(pending.answer(for: range) == nil, "range rejects outside values")
    pending.answers["q"] = .number(9)
    try require(pending.answer(for: range) == "9", "range answer")
    pending.answers["q"] = .multiple(["b", "a"])
    try require(pending.answer(for: multi) == "Add, Times" && pending.answer(for: unknown) == nil,
      "several choices only where allowed")
    pending.answers["q"] = .multiple([])
    try require(pending.answer(for: multi) == nil, "at least one choice")
    pending.answers["q"] = .choice("a")
    try require(pending.answer(for: unknown) == "Add", "unknown control falls back to choices")
    pending.answers["q"] = .number(9)
    let saved = try JSONDecoder().decode(PendingPlanQuestions.self, from: JSONEncoder().encode(pending))
    try require(saved == pending && saved.message(for: [range]) == "P\n9", "number answer survives saving and is sent")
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

  static func invalidCalls(_ root: URL, storage: URL, port: String) async throws {
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    var service = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "bad-plan")
    chat.data.mode = .plan
    chat.data.draft = "Restyle the app"
    try require(space.enqueue(chat, provider: service), "start Plan with malformed tool fixture")
    await space.job?.value
    try require(space.current == nil && chat.data.entries.last?.planReply?.isFinished == true
      && chat.data.entries.filter { $0.text == "Read Package.swift" }.count == 1,
      "Plan corrects non-string arguments without repeating the prior read")
    service.model = "bad-batch"
    chat.data.mode = .agent
    chat.data.draft = "Add a file"
    try require(space.enqueue(chat, provider: service), "start malformed batch fixture")
    await space.job?.value
    let content = try await space.disk.read("Unexpected.swift")
    try require(content == nil && space.paused?.contains("invalid tool calls") == true
      && chat.data.entries.filter { $0.text.hasPrefix("Asking the AI to correct") }.count == 3,
      "invalid batch stops after two corrections without partial writes")
  }

  static func selectedPlan(_ root: URL, storage: URL, port: String) async throws {
    let service = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "selected-plan")
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    let blue = Entry(role: "assistant", text: "Make it blue.", planReply: .plan("Make it blue."), mode: .plan)
    let red = Entry(role: "assistant", text: "Make it red.", planReply: .plan("Make it red."), mode: .plan)
    chat.data.entries = [Entry(role: "user", text: "Pick a color"), blue]
    chat.data.prepareBuild(blue)
    space.foreground = false
    try require(space.enqueue(chat, provider: service), "queue selected plan")
    chat.data.entries.append(red)
    try require(space.persist(), "save queue after another plan arrives")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try await restored.load()
    try require(restored.waiting.first?.planID == blue.id, "restore selected plan ID")
    restored.resumeQueue()
    await restored.job?.value
    let target = restored.chats[0]
    guard let reply = target.data.entries.last, reply.text == "Blue selected",
      let action = target.data.entries.last(where: { $0.role == "user" }) else {
      throw Issue("Wrong plan after reload")
    }
    try require(action.planID == blue.id && action.text == "Build this plan",
      "older plan appears once in request and chat shows only the action")
    let copy = restored.branch(target, from: reply)
    try require(copy.data.draftPlanID == blue.id, "retry keeps selected plan")
    copy.data.draft = "Do something else"
    try require(copy.data.draftPlanID == nil, "editing the retry clears the selection")
    let edit = restored.branch(target, from: action)
    try require(edit.data.draft.contains(blue.text), "editing opens the selected plan")
    target.data.entries += (1...10).map { Entry(role: "user", text: "Follow-up \($0)") }
    target.data.prepareBuild(blue)
    try require(restored.enqueue(target, provider: service), "queue plan outside recent history")
    await restored.job?.value
    try require(target.data.entries.last?.text == "Blue selected", "old plan survives history limit")
    target.data.prepareBuild(red)
    target.data.entries.removeAll { $0.id == red.id }
    try require(!restored.enqueue(target, provider: service), "missing plan cannot build a different plan")
  }

  /// A session starts the calls of one reply together. They must still run in the model's order.
  static func toolOrder(_ tmp: URL) async throws {
    let root = tmp.appendingPathComponent("Order.swiftpm")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (path, text) in [("Package.swift", "manifest"), ("View.swift", "0")] {
      try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    let space = Workspace(root, access: Access(root), storage: tmp)
    try await space.load()
    let task = Request(chat: space.chats[0].id, prompt: "Count", mode: .agent,
      provider: Provider(custom: true, model: "script"), attachments: [], started: true)
    func call(_ id: Int, _ name: String, _ args: [String: String]) -> JSON {
      let data = try! JSONEncoder().encode(args)
      return ["id": "c\(id)", "type": "function",
        "function": ["name": name, "arguments": String(decoding: data, as: UTF8.self)]]
    }
    func edit(_ old: Int) -> JSON {
      call(old, "replace_text", ["path": "View.swift", "old": "\(old)", "new": "\(old + 1)"])
    }
    func run(_ replies: [[JSON]]) async throws -> [[JSON]] {
      var requests = [[JSON]]()
      space.current = task
      try await space.runRemote(task, messages: [
        ["role": "system", "content": "Rules"], ["role": "user", "content": "Count"],
      ], tools: Client.tools) { input in
        requests.append(input)
        let calls = requests.count <= replies.count ? replies[requests.count - 1] : []
        return calls.isEmpty ? ["role": "assistant", "content": "Counted"]
          : ["role": "assistant", "content": "Working", "reasoning_content": "why", "tool_calls": calls]
      }
      return requests
    }
    for _ in 0..<10 {
      try "0".write(to: root.appendingPathComponent("View.swift"), atomically: true, encoding: .utf8)
      await space.refresh()
      let requests = try await run([[call(100, "read_file", ["path": "View.swift"])] + (0..<8).map(edit)])
      guard try await space.disk.read("View.swift") == "8" else { throw Issue("edits ran out of order") }
      let sent = requests[1]
      guard sent.count == 12, sent[2]["content"] as? String == "Working",
        sent[2]["reasoning_content"] as? String == "why",
        (sent[2]["tool_calls"] as? [JSON])?.count == 9,
        sent[3...].map({ $0["tool_call_id"] as? String }) == ["c100"] + (0..<8).map({ "c\($0)" }),
        sent[4...].allSatisfy({ $0["content"] as? String == "Saved View.swift" })
      else { throw Issue("reply changed on its way through the session") }
    }
    print("PASS edits in one reply run in order, ten times")
    let missing = try await run([[call(1, "read_file", [:])]])
    try require(missing[1].last?["content"] as? String == "Error: Missing path.",
      "a missing argument is explained to the model")
    space.blocked.insert("View.swift")
    do {
      _ = try await run([[
        call(1, "read_file", ["path": "View.swift"]),
        call(2, "create_file", ["path": "Never.swift", "text": "x"]),
      ]])
      throw Issue("ran past a conflict")
    } catch {
      try require(error.localizedDescription.hasPrefix("Conflict."), "the real problem is reported")
    }
    try require(try await space.disk.read("Never.swift") == nil, "nothing runs after a failed call")
    let strange = try await run([[call(1, "run_shell", ["cmd": "ls"])]])
    try require((strange[1][0]["content"] as? String)?.contains("Use only the listed tools") == true,
      "an unknown tool is corrected")
    do {
      _ = try await run(Array(repeating: [call(1, "list_files", [:])], count: 40))
      throw Issue("no limit")
    } catch {
      try require(error.localizedDescription.contains("32 step limit") && space.current?.step == 32,
        "web services stop at the step limit")
    }
    space.current = nil
  }

  /// Interrupted tasks are saved as messages, so nothing may be lost on the way through a session.
  static func scannedKeys() throws {
    try require(Provider.scannedKey(" sk-test_123.abc\n") == "sk-test_123.abc", "QR key is trimmed")
    for text in [
      "", "short", "https://example.com/key", "WIFI:S:School;T:WPA;P:password;;",
      "mailto:a@example.com", "two words here", "sk-first-key\nsk-second-key",
      String(repeating: "a", count: 513),
    ] {
      try require(Provider.scannedKey(text) == nil, "QR code without a key is refused")
    }
  }

  static func messageHistory(_ tmp: URL) throws {
    let file = tmp.appendingPathComponent("a.jpg")
    let model = RemoteModel { _, _ in .init() }
    let messages: [JSON] = [
      ["role": "user", "content": "Hi"], ["role": "assistant", "content": "Hello"],
      ["role": "user", "content": [
        ["type": "text", "text": "Look"], ["type": "image_url", "image_url": ["url": "picture:a.jpg"]],
      ] as [JSON]],
      ["role": "assistant", "content": "Reading", "reasoning_content": "why", "tool_calls": [
        ["id": "1", "type": "function", "function": ["name": "search", "arguments": #"{"query": "a \"b\" é"}"#]]
          as JSON,
      ]],
      ["role": "tool", "tool_call_id": "1", "content": "found"],
      ["role": "assistant", "content": "", "tool_calls": [
        ["id": "2", "type": "function", "function": ["name": "list_files", "arguments": "{}"]] as JSON,
      ]],
      ["role": "tool", "tool_call_id": "2", "content": ""],
    ]
    var entries = try RemoteModel.history(messages) { _ in file }
    entries.append(.prompt(.init(segments: [.text(.init(content: model.resumePrompt))])))
    let back = try model.messages(History(entries: entries))
    try require((back as NSArray).isEqual(to: messages), "messages survive a session unchanged")
  }

  static func pairedBuild(_ tmp: URL, port: String) async throws {
    let root = tmp.appendingPathComponent("Pair.swiftpm")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (path, text) in [("Package.swift", "manifest"), ("One.swift", "one"), ("Two.swift", "two")] {
      try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    let space = Workspace(root, access: Access(root), storage: tmp)
    try await space.load()
    let chat = space.chats[0]
    chat.data.mode = .agent
    chat.data.draft = "Uppercase both files."
    let provider = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "paired")
    try require(space.enqueue(chat, provider: provider), "enqueue paired Build")
    await space.job?.value
    let one = try await space.disk.read("One.swift")
    let two = try await space.disk.read("Two.swift")
    try require(space.log.last?.text == "Both saved" && one == "ONE" && two == "TWO"
      && space.history.count == 2 && space.runs.count == 1, "paired reads and edits keep one Build run")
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
    try await screenshotTest()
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
      provider.model = "echo"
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
      provider.model = "text-stream"
      var streamed = ""
      let streamClient = Client(
        provider: provider, key: "", sessionID: "test", streamOverride: true,
        onText: { streamed = $0 })
      let response = try await streamClient.reply([], tools: Client.tools)
      try require(
        streamed == "Visible" && response["content"] as? String == "Visible reply",
        "visible content streams without reasoning")
      provider.model = "stream"
      let streaming = Client(
        provider: provider, key: "", sessionID: "test", idleTimeout: 1, streamOverride: true)
      var progress = 0
      let reply = try await streaming.reply([], tools: Client.tools) { progress = $0 }
      let call = (reply["tool_calls"] as? [JSON])?.first
      let function = call?["function"] as? JSON
      try require(
        progress > 0
          && function?["arguments"] as? String == #"{"path":"View.swift","text":"demo"}"#,
        "slow fragmented tool call")
      try require(reply["reasoning_content"] as? String == "check", "reasoning preserved")
      provider.model = "truncated"
      do {
        _ = try await Client(provider: provider, key: "", sessionID: "test", streamOverride: true)
          .reply([], tools: Client.tools)
        fatalError("expected interrupted stream")
      } catch ReplyFailure.interrupted { print("PASS incomplete stream discarded") }
      provider.model = "idle"
      do {
        _ = try await Client(provider: provider, key: "", sessionID: "test", idleTimeout: 0.5)
          .reply([], tools: Client.tools)
        fatalError("expected idle timeout")
      } catch ReplyFailure.timeout { print("PASS idle timeout detected") }
      provider.model = "quota"
      do {
        try await Client(provider: provider, key: "", sessionID: "test").test()
        fatalError("expected quota failure")
      } catch { try require(error.localizedDescription.contains("quota"), "quota failure") }
    }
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
