import CryptoKit
import Foundation
import FoundationModels

/// The app has its own `Transcript`, so Apple's goes by another name here.
typealias History = FoundationModels.Transcript

/// A project tool offered to an Apple model. The session calls it on its own.
nonisolated struct AppleTool: Tool {
  let name: String
  let description: String
  let parameters: GenerationSchema
  let fields: [String]
  let run: @Sendable (String, [String: String]) async throws -> String

  /// Built from the same definitions the web services get, so the two never drift apart.
  init(
    _ definition: JSON,
    run: @escaping @Sendable (String, [String: String]) async throws -> String
  ) throws {
    guard let function = definition["function"] as? JSON,
      let name = function["name"] as? String, let info = function["description"] as? String,
      let fields = (function["parameters"] as? JSON)?["required"] as? [String]
    else { throw Issue("Invalid tool definition.") }
    self.name = name
    description = info
    self.fields = fields
    self.run = run
    parameters = try GenerationSchema(
      root: DynamicGenerationSchema(
        name: name,
        properties: fields.map { .init(name: $0, schema: DynamicGenerationSchema(type: String.self)) }
      ), dependencies: [])
  }

  @concurrent func call(arguments: GeneratedContent) async throws -> String {
    var values = [String: String]()
    // A web service can leave a field out. The project tool explains that, so the model can fix it.
    for field in fields {
      values[field] = try? arguments.value(String.self, forProperty: field)
    }
    return try await run(name, values)
  }
}

/// The agent for one task: its model, instructions, tools and how it manages its memory.
nonisolated struct AppleAgent: LanguageModelSession.DynamicProfile {
  let model: any LanguageModel
  let instructions: String
  let tools: [any Tool]
  /// How many characters of history fit in the model's context.
  let budget: Int
  var reasoning: ContextOptions.ReasoningLevel?
  var onCall: @Sendable () async throws -> Void = {}

  var body: some LanguageModelSession.DynamicProfile {
    LanguageModelSession.Profile {
      Instructions(instructions)
      tools
    }
    .model(model)
    .toolCallingMode(.allowed)
    .reasoningLevel(reasoning)
    .historyTransform { [budget] in AppleAgent.trim($0, to: budget) }
    .transcriptErrorHandlingPolicy(.preserveTranscript)
    .onToolCall { [onCall] in try await onCall() }
  }

  static func size(_ entry: History.Entry) -> Int { String(describing: entry).count }

  /// Drops old tool results, then old turns, until the history fits. The stored transcript is
  /// left alone; only what the model sees gets shorter.
  static func trim(_ entries: [History.Entry], to budget: Int) -> [History.Entry] {
    var result = entries
    var total = result.reduce(0) { $0 + size($1) }
    let latest = result.lastIndex { if case .toolOutput = $0 { true } else { false } }
    for index in result.indices where total > budget && index != latest {
      guard case .toolOutput(let output) = result[index] else { continue }
      let short = History.Entry.toolOutput(
        History.ToolOutput(
          id: output.id, toolName: output.toolName,
          segments: [
            .text(.init(content: "(Old result removed. Call the tool again if you need it.)"))
          ]))
      let saved = size(result[index]) - size(short)
      guard saved > 0 else { continue }
      result[index] = short
      total -= saved
    }
    // Whole earlier turns go together, so a tool call never loses its result.
    while total > budget {
      let prompts = result.indices.filter { if case .prompt = result[$0] { true } else { false } }
      guard prompts.count > 1 else { break }
      let turn = prompts[0]..<prompts[1]
      total -= result[turn].reduce(0) { $0 + size($1) }
      result.removeSubrange(turn)
    }
    return result
  }

  /// One finished tool call and its result, as the session would have written it down.
  static func record(_ name: String, _ args: [String: String], _ output: String) throws
    -> [History.Entry]
  {
    let id = UUID().uuidString
    let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
    return [
      .toolCalls(
        History.ToolCalls(
          [History.ToolCall(id: id, toolName: name, arguments: try GeneratedContent(json: json))])),
      .toolOutput(
        History.ToolOutput(id: id, toolName: name, segments: [.text(.init(content: output))])),
    ]
  }

  /// Why the model can't be used right now, in words for a student. Nil when it is ready.
  static func problem(_ mode: AppleMode) -> String? {
    switch mode {
    case .device:
      guard case .unavailable(let reason) = SystemLanguageModel.default.availability else {
        return nil
      }
      switch reason {
      case .deviceNotEligible: return "This device doesn't support Apple Intelligence."
      case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in the Settings app."
      case .modelNotReady: return "Apple's model is still downloading. Try again later."
      @unknown default: return "Apple's on-device model isn't available."
      }
    case .cloud:
      let model = PrivateCloudComputeLanguageModel()
      if case .unavailable(let reason) = model.availability {
        switch reason {
        case .deviceNotEligible: return "This device doesn't support Apple's cloud model."
        case .systemNotReady: return "Apple's cloud model isn't ready yet. Try again later."
        @unknown default: return "Apple's cloud model isn't available."
        }
      }
      return model.quotaUsage.isLimitReached ? quotaMessage(model.quotaUsage.resetDate) : nil
    }
  }

  private static func quotaMessage(_ reset: Date?) -> String {
    "You've used today's Apple Cloud allowance."
      + (reset.map { " It resets \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "")
  }

  static func model(_ mode: AppleMode) throws -> any LanguageModel {
    if let problem = problem(mode) { throw Issue(problem) }
    return mode == .device ? SystemLanguageModel.default : PrivateCloudComputeLanguageModel()
  }

  static func contextSize(_ mode: AppleMode) async throws -> Int {
    mode == .device
      ? SystemLanguageModel.default.contextSize
      : try await PrivateCloudComputeLanguageModel().contextSize
  }

  static func explain(_ error: Error) -> Error {
    if let call = error as? LanguageModelSession.ToolCallError {
      return explain(call.underlyingError)
    }
    let text: String
    switch error {
    case let error as LanguageModelError:
      switch error {
      case .contextSizeExceeded:
        return ModelCapacityError.context
      case .rateLimited: text = "Apple's model is busy. Wait a little, then try again."
      case .guardrailViolation, .refusal:
        text = "Apple's model won't help with that. Try asking a different way."
      case .unsupportedLanguageOrLocale: text = "Apple's model doesn't support this language."
      case .timeout: return ReplyFailure.timeout
      default: return error
      }
    case let error as PrivateCloudComputeLanguageModel.Error:
      switch error {
      case .networkFailure: text = "Couldn't reach Apple's cloud. Check your connection."
      case .quotaLimitReached(let limit): text = quotaMessage(limit.resetDate)
      case .serviceUnavailable: text = "Apple's cloud is unavailable. Try again later."
      @unknown default: return error
      }
    default: return error
    }
    return Issue(text)
  }

  /// A tiny tool exchange without any project data.
  @MainActor static func test(_ mode: AppleMode) async throws {
    // Keep the wording ordinary: asking for a secret "code" trips Apple's safety filter.
    let animal = ["otter", "panda", "falcon", "turtle"].randomElement()!
    let lookup = try AppleTool(
      Client.tool("class_mascot", "Get the name of the class mascot animal.", [])
    ) { _, _ in animal }
    let session = LanguageModelSession(
      profile: AppleAgent(
        model: try model(mode), instructions: "Use the tool to answer.", tools: [lookup],
        budget: .max))
    do {
      let answer = try await session.respond(to: "Which animal is our class mascot?")
      guard answer.content.localizedCaseInsensitiveContains(animal) else {
        throw Issue("Model did not use the tool result.")
      }
    } catch { throw explain(error) }
  }
}

/// State shared between a running session and its tool calls.
final class ToolRun {
  /// The longest result an Apple model can take. Nil for web services, which have more room and
  /// save their progress as messages instead of in `done`.
  let limit: Int?
  weak var session: LanguageModelSession?
  /// Finished tool calls, saved with the task so it can carry on after an interruption. The
  /// session's own transcript only records a group of calls once all of them are done.
  var done = [History.Entry]()
  /// Every reply with tool calls so far, as the service sent it.
  var replies = [JSON]()
  /// The first problem that ends the task. Calls after it must not run.
  private(set) var failure: Error?
  private(set) var next = 0
  private var group: String?
  private var unclaimed = [History.ToolCall?]()

  init(limit: Int?) { self.limit = limit }

  /// The session starts all calls of one reply together, in any order. This finds the place the
  /// model gave a call, so edits that build on each other can run in turn.
  func claim(_ name: String, _ args: [String: String]) -> Int {
    let calls = session?.transcript.reversed().lazy.compactMap { entry -> History.ToolCalls? in
      if case .toolCalls(let calls) = entry { calls } else { nil }
    }.first
    if let calls, calls.id != group {
      group = calls.id
      unclaimed = calls.map { $0 }
      next = 0
    }
    // Every call takes exactly one place, even if its arguments can't be matched.
    let place = unclaimed.firstIndex { call in
      call?.toolName == name && args.allSatisfy { field, value in
        (try? call?.arguments.value(String.self, forProperty: field)) == value
      }
    } ?? unclaimed.firstIndex { $0 != nil } ?? next
    if unclaimed.indices.contains(place) { unclaimed[place] = nil }
    return place
  }

  /// ChatGPT needs its own items back unchanged, sealed reasoning included, and a session can't
  /// hold those. Replies are matched by order, since a service may use a call ID again.
  func restoring(_ messages: [JSON]) throws -> [JSON] {
    var result = messages
    let places = result.indices.filter { result[$0]["tool_calls"] != nil }
    guard places.count == replies.count else { throw Issue("Could not continue this task. Try again.") }
    for (place, reply) in zip(places, replies) {
      if let output = reply["output"] { result[place]["output"] = output }
    }
    return result
  }

  func finish() { next += 1 }
  func fail(_ error: Error) { failure = failure ?? error }
}

enum ModelCapacityError: LocalizedError {
  case context, stalledBuild

  var errorDescription: String? {
    switch self {
    case .context: "This request is too large for the model. Try a shorter message or a new chat."
    case .stalledBuild: "Apple On-Device kept asking to inspect files without making progress. Try another model or a smaller change."
    }
  }
}

extension Request {
  var isLocalBuild: Bool { provider.staysOnDevice && mode == .agent }

  static let buildInstructions = """
    Build mode: the student has already authorized project inspection. Use list_files, search and
    read_file directly. Never ask whether to open, read or check a project file. Use the results
    to make the requested edits now. Keep going until the requested work is complete or blocked.
    Ask only for a missing decision you cannot resolve by inspecting the project.
    """

  // Only intercept routine inspection prompts. Never answer a product decision or approve
  // a proposed change through a generic "yes".
  func asksToInspect(_ reply: String) -> Bool {
    guard isLocalBuild else { return false }
    let text = reply.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    let request = #"(?:would you like me to|do you want me to|shall i|should i|may i|can i|could i|is it (?:ok|okay) (?:for me )?to|i need (?:your )?permission to)\s+(?:go ahead and )?(?:read|open|inspect|check|list|search|look (?:at|through)|review)\b"#
    guard let range = text.range(of: request, options: .regularExpression, range: nil, locale: nil)
    else { return false }
    let target = String(text[range.upperBound...])
    guard !target.contains(" or "), !target.contains(" and "), !target.contains("\n"),
      !target.contains("cloud"), !target.contains("send"), !target.contains("share")
    else { return false }
    return target.range(of: #"\b(?:files?|project|folder|code|contents|it|them|these|that|now)\b|\.swift\b"#,
      options: .regularExpression) != nil || target == "?"
  }
}

extension Workspace {
  // Continue in the same session, so the model retains tool results and the original request.
  func finishAppleReply(_ task: Request, respond: (String?) async throws -> String) async throws -> String {
    var followUp: String?
    var stalled = 0
    while true {
      try Task.checkCancellation()
      let before = current?.step
      let reply = try await respond(followUp)
      try Task.checkCancellation()
      guard task.asksToInspect(reply) else { return reply }
      stalled = current?.step == before ? stalled + 1 : 0
      guard stalled < 3 else { throw ModelCapacityError.stalledBuild }
      while !mayRun { try await Task.sleep(for: .milliseconds(300)) }
      try appleStep()
      followUp = """
        Inspect the relevant project files directly using the tools. Continue the original Build
        without asking for file access. Keep completed edits and finish the remaining work.
        Original request: \(task.prompt)
        """
    }
  }

  func runApple(_ task: Request, mode: AppleMode, messages: [JSON], tools: [JSON],
    resumePrompt: String) async throws {
    while !mayRun { try await Task.sleep(for: .milliseconds(300)) }
    let model = try AppleAgent.model(mode)
    let context = try await AppleAgent.contextSize(mode)
    // Roughly three characters fit in a token. Leave room for tools and the answer.
    let budget = context * 3 / 2
    let run = ToolRun(limit: budget / 2)

    var instructions = messages.first?["content"] as? String ?? ""
    if task.isLocalBuild { instructions += "\n" + Request.buildInstructions }
    var agent = AppleAgent(
      model: model, instructions: instructions, tools: try sessionTools(tools, task: task, run: run),
      budget: budget)
    if mode == .cloud, model.capabilities.contains(.reasoning),
      task.mode == .agent || task.mode == .plan
    {
      agent.reasoning = .moderate
    }
    agent.onCall = { [weak self] in
      do { try await self?.appleStep() } catch {
        await run.fail(error)
        throw error
      }
    }

    run.done =
      task.turn.flatMap { try? JSONDecoder().decode(History.self, from: $0) }.map(Array.init) ?? []
    var past: [History.Entry] = messages.dropFirst().dropLast().map { message in
      let text = History.Segment.text(.init(content: message["content"] as? String ?? ""))
      return message["role"] as? String == "assistant"
        ? .response(.init(assetIDs: [], segments: [text]))
        : .prompt(.init(segments: [text]))
    }
    let prompt: Prompt
    if run.done.isEmpty {
      prompt = try applePrompt(messages.last, model: model)
    } else {
      // A resumed plan is supplied once in the new prompt, even if earlier history is trimmed.
      past.append(.prompt(.init(segments: [.text(.init(content: task.prompt))])))
      past += run.done
      prompt = Prompt(
        "You were interrupted. The tool results above already happened, so do not repeat those changes. Check every part of this request and do each part that is still missing: \(resumePrompt)"
      )
    }
    let session = LanguageModelSession(profile: agent, history: past)
    run.session = session

    let reply = try await finishAppleReply(task) { followUp in
      activity = "Thinking…"
      partial = ""
      let input = followUp.map { Prompt($0) } ?? prompt
      var answer = ""
      do {
        for try await snapshot in session.streamResponse(to: input) {
          try Task.checkCancellation()
          answer = snapshot.content
          // Local Build may need another turn. Only show its final answer.
          if !task.isLocalBuild && task.mode != .plan { partial = answer }
        }
      } catch {
        try Task.checkCancellation()
        throw AppleAgent.explain(run.failure ?? error)
      }
      return answer
    }
    current?.turn = nil
    partial = ""
    guard !reply.isEmpty else { throw Issue("Model returned no response.") }
    log.append(Entry(role: "assistant", text: reply, run: task.id, mode: task.mode))
  }

  func applePrompt(_ message: JSON?, model: any LanguageModel) throws -> Prompt {
    guard let parts = message?["content"] as? [JSON] else {
      return Prompt(message?["content"] as? String ?? "")
    }
    guard model.capabilities.contains(.vision) else {
      throw Issue(
        "This AI model couldn't read the picture. Skip this task, then send without the picture or use a model that accepts images."
      )
    }
    let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
    let pictures = try parts.compactMap { ($0["image_url"] as? JSON)?["url"] as? String }.map {
      try savedPicture(String($0.dropFirst("picture:".count)))
    }
    return Prompt {
      text
      for picture in pictures { FoundationModels.Attachment(imageURL: picture) }
    }
  }

  func savedPicture(_ name: String) throws -> URL {
    let file = pictureURL(name)
    guard FileManager.default.fileExists(atPath: file.path) else {
      throw Issue("A picture is missing. Skip this task and add the picture again.")
    }
    return file
  }

  private func appleStep() throws {
    try Task.checkCancellation()
    let step = current?.step ?? 0
    guard step < Request.stepLimit else {
      throw Issue("Task stopped at the \(Request.stepLimit) step limit.")
    }
    current?.step = step + 1
    activity = "Applying tools…"
    // Never lose track of a write that has already been asked for.
    guard persist() else { throw Issue("Could not save task progress.") }
  }

  /// The project tools for a session, run one at a time in the order the model asked for them.
  func sessionTools(_ definitions: [JSON], task: Request, run: ToolRun) throws -> [any Tool] {
    try definitions.map { definition in
      try AppleTool(definition) { [weak self] name, args in
        guard let self else { throw CancellationError() }
        return try await self.sessionCall(name, args, task: task, run: run)
      }
    }
  }

  private func sessionCall(
    _ name: String, _ args: [String: String], task: Request, run: ToolRun
  ) async throws -> String {
    let place = run.claim(name, args)
    while run.failure == nil, run.next != place || !mayRun {
      try await Task.sleep(for: .milliseconds(20))
    }
    try Task.checkCancellation()
    guard run.failure == nil else { throw CancellationError() }
    defer { run.finish() }
    let output: String
    do { output = try await tool(name, args, task.id) } catch let error as ToolError {
      note(error.localizedDescription)
      output = "Error: " + error.localizedDescription
    } catch {
      run.fail(error)
      throw error
    }
    guard let limit = run.limit else { return String(output.prefix(60000)) }
    let cap = min(60000, max(1000, limit))
    let result = output.count > cap ? output.prefix(cap) + "\n(cut off: too long to show)" : output
    run.done += try AppleAgent.record(name, args, result)
    if current?.id == task.id {
      current?.turn = try JSONEncoder().encode(History(entries: run.done))
      persist()
    }
    return result
  }
}
