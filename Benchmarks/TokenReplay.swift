import Foundation

private struct Call {
  let name: String
  let args: [String: String]
  init(_ name: String, _ args: [String: String] = [:]) {
    self.name = name
    self.args = args
  }
}

private enum Turn {
  case calls([Call]), text(String), busy
}

@main enum TokenReplay {
  // The queue runs one disposable workspace at a time on MainActor.
  private static var script = [Turn]()
  private static var rows = [String]()
  private static var stage = ""
  private static var expectedPlan: String?
  private static var total = 0

  private static func encode(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
  }

  static func reply(_ provider: Provider, _ messages: [JSON], _ tools: [JSON]) throws -> JSON {
    guard !script.isEmpty else { throw Issue("Unexpected request") }
    for message in messages where message["role"] as? String == "tool" {
      if let result = message["content"] as? String, result.hasPrefix("Error: ") {
        throw Issue(result)
      }
    }
    let responses = provider.chatgpt != nil
    // Apple has no public wire body here. Use a common transcript proxy for each generation.
    func size(_ input: [JSON]) throws -> Int {
      let body: JSON
      if responses {
        body = Responses.body(model: provider.name, messages: input, tools: tools)
      } else if provider.apple != nil {
        body = ["history": input, "tools": tools]
      } else {
        body = provider.completionBody(input, tools: tools, stream: !provider.custom)
      }
      return try encode(body).count
    }
    guard let promptIndex = messages.lastIndex(where: { $0["role"] as? String == "user" })
    else { throw Issue("Missing user prompt") }
    let priorCount = promptIndex - 1
    if let expectedPlan {
      let contents = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
      let prompt = messages[promptIndex]["content"] as? String
      guard contents.components(separatedBy: expectedPlan).count == 2,
        provider.apple == nil ? prompt == "Yes, build it." : prompt?.contains(expectedPlan) == true
      else { throw Issue("Expected one selected plan in Build") }
    }
    let bytes = try size(messages)
    let history = try bytes - size([messages[0]] + messages.dropFirst(1 + priorCount))
    let turn = script.removeFirst()
    var answer: JSON = ["role": "assistant", "content": ""]
    var items = [JSON]()
    let action: String
    switch turn {
    case .busy:
      action = "busy"
    case .text(let text):
      action = "answer"
      answer["content"] = text
      items = [["type": "message", "role": "assistant",
                "content": [["type": "output_text", "text": text]]]]
    case .calls(let calls):
      action = calls.map(\.name).joined(separator: "+")
      var functions = [JSON]()
      for (index, call) in calls.enumerated() {
        guard tools.contains(where: { ($0["function"] as? JSON)?["name"] as? String == call.name })
        else { throw Issue("Unavailable tool: " + call.name) }
        let id = "call_\(rows.count)_\(index)"
        let args = String(decoding: try encode(call.args), as: UTF8.self)
        functions.append(["id": id, "type": "function",
                          "function": ["name": call.name, "arguments": args]])
        items.append(["type": "function_call", "call_id": id, "name": call.name, "arguments": args])
      }
      answer["tool_calls"] = functions
    }
    let output = try action == "busy" ? 0 : (responses ? encode(items).count : encode(answer).count)
    let inputTokens = (bytes + 3) / 4
    let outputTokens = (output + 3) / 4
    total += inputTokens + outputTokens
    rows.append("\(stage),\(rows.count + 1),\(action),\(bytes),\(history),\(output),\(inputTokens),\(outputTokens),\(total)")
    if case .busy = turn { throw ReplyFailure.busy }
    if responses {
      var stream = ResponseStream()
      let event: JSON = ["type": "response.completed", "response": ["output": items]]
      try stream.accept(String(decoding: encode(event), as: UTF8.self))
      return try stream.message()
    }
    return answer
  }

  private static func run(_ label: String, _ provider: Provider, _ workflow: String) async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Greeting.swiftpm")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let view = "ContentView.swift", model = "Greeting.swift"
    let broken = workflow == "Fix"
    let source = """
      import SwiftUI
      struct ContentView: View {
        var body: some View {
          Text(\(broken ? "greting" : "greeting"))
            .font(.title)
            .padding()
        }
      }
      """
    let value = "let greeting = \"hello\""
    var expected = [view: source, model: value, "Package.swift": "// swift-tools-version: 6.0"]
    for (path, text) in expected {
      try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    let space = Workspace(root, access: Access(root), storage: tmp)
    try await space.load()
    let chat = space.chats[0]
    rows = []
    total = 0
    func send(_ mode: Behavior, _ prompt: String, _ turns: [Turn], applying: Entry? = nil,
      building: Entry? = nil) async throws {
      stage = applying == nil ? mode.title : "Apply"
      expectedPlan = building?.text
      chat.data.mode = mode
      chat.data.draft = prompt
      if let building { chat.data.prepareBuild(building) }
      script = turns
      guard space.enqueue(chat, provider: provider, applying: applying) else { throw Issue("Enqueue failed") }
      await space.job?.value
      guard script.isEmpty, space.current == nil, let last = chat.data.entries.last,
        last.role == "assistant", case .text(let reply) = turns.last,
        last.text == (mode == .plan ? plan : reply)
      else { throw Issue(space.paused ?? "Unexpected result for \(workflow) / \(stage)") }
    }

    var plan = "1. Read Greeting.swift. 2. Replace hello with welcome. 3. Run and check the label."
    if workflow == "LongPlanLegacy" || workflow == "LongPlan" {
      // Synthetic size stress test. Keep the requested edit and tool calls identical.
      for size in 1...40 {
        plan += " Check layout case \(size): confirm the greeting stays visible and readable with larger text enabled."
      }
    }
    let readView = Call("read_file", ["path": view])
    let readModel = Call("read_file", ["path": model])
    let welcome = Call("replace_text", ["path": model, "old": "hello", "new": "welcome"])
    let finish = Turn.text("I changed the greeting. Run the app to check the label.")
    var outcome = "unchanged"
    switch workflow {
    case "Ask":
      try await send(.ask, "Where does the greeting come from?", [
        .calls([readView]), .calls([readModel]), .text("Text shows the constant in Greeting.swift.")])
    case "Plan", "Small", "LongPlanLegacy", "LongPlan":
      var selected: Entry?
      var prompt = "Change hello to welcome in Greeting.swift."
      if workflow != "Small" {
        try await send(.plan, prompt, [.calls([readModel]), .text("{\"type\":\"plan\",\"markdown\":\"\(plan)\"}")])
        guard let entry = chat.data.entries.last, entry.planReply?.isFinished == true else {
          throw Issue("Missing plan")
        }
        if workflow == "LongPlanLegacy" {
          // Reproduce the old button on the same build for a paired comparison.
          prompt = "Implement this plan:\n" + entry.text
        } else {
          selected = entry
        }
      }
      try await send(.agent, prompt, [.calls([readModel]), .calls([welcome]), finish], building: selected)
      expected[model] = "let greeting = \"welcome\""
      outcome = "welcome"
    case "Multi", "Batched":
      let style = Call("replace_text", ["path": view, "old": ".title", "new": ".headline"])
      let steps: [Turn] = workflow == "Multi"
        ? [.calls([readView]), .calls([readModel]), .calls([welcome]), .calls([style])]
        : [.calls([readView, readModel]), .calls([welcome, style])]
      try await send(.agent, "Change hello to welcome and use a headline font.",
                     [.calls([Call("list_files")])] + steps + [finish])
      expected[model] = "let greeting = \"welcome\""
      expected[view] = source.replacingOccurrences(of: ".title", with: ".headline")
      outcome = "welcome+headline"
    case "Fix":
      try await send(.fix, "ContentView.swift: Cannot find 'greting' in scope", [
        .calls([readView]), .calls([readModel]),
        .text("The name has a typo.\nProposed fix: Change greting to greeting in ContentView.swift.")])
      guard let proposal = chat.data.entries.last, space.canApply(proposal, in: chat) else {
        throw Issue("Missing proposal")
      }
      let fix = Call("replace_text", ["path": view, "old": "greting", "new": "greeting"])
      try await send(.agent, "", [.calls([readView]), .calls([fix]), .text("I corrected the name.")],
                     applying: proposal)
      expected[view] = source.replacingOccurrences(of: "greting", with: "greeting")
      outcome = "corrected"
    case "Check", "Retry":
      let retry: [Turn] = workflow == "Retry" ? [.busy] : []
      try await send(.review, "Check how the greeting is displayed.",
        [.calls([Call("search", ["query": "greeting"])]), .calls([readView])] + retry +
        [.text("The view displays greeting. Check larger text sizes in the preview.")])
    case "Long":
      for feature in ["font", "padding", "color", "contrast", "alignment", "spacing", "weight", "size"] {
        try await send(.ask, "How could I test the greeting's \(feature)?",
          [.text("Try changing the \(feature) in the preview. Compare the greeting on two screen sizes before keeping the change.")])
      }
      try await send(.ask, "Where does the greeting come from?", [
        .calls([readView]), .calls([readModel]), .text("Text shows the constant in Greeting.swift.")])
    default: throw Issue("Unknown workflow")
    }
    guard Set(try await space.disk.paths()) == Set(expected.keys) else { throw Issue("Unexpected files") }
    for (path, text) in expected {
      guard try await space.disk.read(path) == text else { throw Issue("Wrong result in " + path) }
    }
    for row in rows { print("\(label),\(workflow),\(row),\(outcome),pass") }
  }

  static func main() async throws {
    print("provider,workflow,stage,step,action,input_bytes,prior_chat_bytes,output_bytes,input_est,output_est,cumulative_est,expected,observed")
    for (label, provider) in [
      ("Device", Provider(apple: .device)), ("Cloud", Provider(apple: .cloud)),
      ("ChatGPT", Provider(chatgpt: "fixture")), ("Go", Provider()),
      ("Advanced", Provider(custom: true, model: "fixture"))
    ] {
      for workflow in ["Ask", "Small", "Multi", "Plan", "Fix", "Check", "Long", "LongPlanLegacy", "LongPlan"] {
        try await run(label, provider, workflow)
      }
      try await run(label, provider, "Batched")
      if provider.apple == nil {
        try await run(label, provider, "Retry")
      }
    }
  }
}
