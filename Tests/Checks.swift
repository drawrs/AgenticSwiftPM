import Foundation

@main struct Checks {
  static func require(_ condition: Bool, _ label: String) throws {
    if !condition { throw Issue(label) }
    print("PASS", label)
  }
  static func main() async throws {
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
    func write(_ path: String, _ value: String) throws {
      try value.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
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
    let run = UUID()
    let path = "ContentView.swift"
    let doc = space.selected!
    _ = try await space.tool("read_file", ["path": path], run)
    space.edit(doc, "hello manual")
    _ = try await space.tool("replace_text", ["path": path, "old": "hello", "new": "world"], run)
    try require(doc.text == "world manual", "retry preserves typing")
    await space.undo()
    try require(doc.text == "hello manual", "undo preserves typing")
    _ = try await space.tool("read_file", ["path": path], run)
    _ = try await space.tool("replace_text", ["path": path, "old": "hello", "new": "world"], run)
    _ = try await space.tool("create_file", ["path": "Settings.swift", "text": "new"], run)
    try write(path, "edited externally")
    let reopened = Workspace(root, access: Access(root), storage: tmp)
    try await reopened.load()
    try require(reopened.history.count == 2, "relaunch restores checkpoint")
    await reopened.undo()
    try require(reopened.conflicts == [path], "conflict flagged")
    try require(try await disk.read("Settings.swift") == nil, "unchanged creation undone")
    try require(try await disk.read(path) == "edited externally", "external edits intact")
    await reopened.keep(path)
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
    await conflict.restore(path)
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
      let test = Client(provider: provider, key: "", sessionID: "test")
      try await test.test()
      print("PASS tool exchange")
      reopened.send("Change the view", provider: provider)
      await reopened.job?.value
      try require(try await disk.read(path) == "mock edit", "agent edit via mock server")
      try require(reopened.log.last?.text == "Done", "tool result returned")
      await reopened.undo()
      try require(try await disk.read(path) == "edited externally", "agent edit undone")
      provider.model = "resume"
      reopened.send("Edit once", provider: provider)
      await reopened.job?.value
      try require(
        reopened.canRetry(provider) && reopened.history.count == 1, "504 pauses after edit")
      let saved = reopened.history.first?.id
      reopened.retry(provider)
      await reopened.job?.value
      try require(
        reopened.log.last?.text == "Done" && !reopened.canRetry(provider), "resume after timeout")
      try require(
        reopened.history.count == 1 && reopened.history.first?.id == saved, "no duplicate writes")
      await reopened.undo()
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
}
