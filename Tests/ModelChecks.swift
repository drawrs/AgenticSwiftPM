import Foundation
import FoundationModels

extension Checks {
  static func apple(_ root: URL, storage: URL) async throws {
    let old = try JSONDecoder().decode(
      Provider.self,
      from: Data(#"{"custom":false,"base":"https://api.openai.com/v1","model":""}"#.utf8))
    try require(old == Provider() && old.needsKey, "old settings still load")
    let device = Provider(apple: .device)
    try require(Provider.savedOrDefault(nil) == device, "first launch selects Apple On-Device")
    try require(Provider.savedOrDefault(try JSONEncoder().encode(old)) == old, "saved provider wins")
    let plan = Provider(chatgpt: "plan")
    try require(
      Provider.savedOrDefault(try JSONEncoder().encode(plan))
        == (Provider.offersChatGPT ? plan : device), "hidden ChatGPT falls back to Apple On-Device")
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

  /// Interrupted tasks are saved as messages, so nothing may be lost on the way through a session.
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
}
