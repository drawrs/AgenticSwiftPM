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
    for field in fields {
      values[field] = try arguments.value(String.self, forProperty: field)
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
        text = "This is too much for the model to read at once. Start a new chat or ask about less."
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
private final class AppleRun {
  var calling = false
  /// Finished tool calls, saved with the task so it can carry on after an interruption. The
  /// session's own transcript only records a group of calls once all of them are done.
  var done = [History.Entry]()
}

extension Workspace {
  /// Runs a task as an agent: the session decides which tools to call and when it is done.
  func runApple(_ task: Request, mode: AppleMode, messages: [JSON], tools: [JSON]) async throws {
    while !mayRun { try await Task.sleep(for: .milliseconds(300)) }
    let model = try AppleAgent.model(mode)
    let context = try await AppleAgent.contextSize(mode)
    let run = AppleRun()
    // Roughly three characters fit in a token. Leave room for tools and the answer.
    let budget = context * 3 / 2

    let offered: [any Tool] = try tools.map { definition in
      try AppleTool(definition) { [weak self] name, args in
        guard let self else { throw CancellationError() }
        return try await self.appleCall(name, args, task: task, run: run, limit: budget / 2)
      }
    }
    var agent = AppleAgent(
      model: model, instructions: messages.first?["content"] as? String ?? "", tools: offered,
      budget: budget)
    if mode == .cloud, model.capabilities.contains(.reasoning),
      task.mode == .agent || task.mode == .plan
    {
      agent.reasoning = .moderate
    }
    agent.onCall = { [weak self] in try await self?.appleStep() }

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
      past.append(.prompt(.init(segments: [.text(.init(content: task.prompt))])))
      past += run.done
      prompt = Prompt(
        "You were interrupted. The tool results above already happened, so do not repeat those changes. Check every part of this request and do each part that is still missing: \(task.prompt)"
      )
    }
    let session = LanguageModelSession(profile: agent, history: past)

    activity = "Thinking…"
    partial = ""
    var reply = ""
    do {
      for try await snapshot in session.streamResponse(to: prompt) {
        try Task.checkCancellation()
        reply = snapshot.content
        partial = reply
      }
    } catch {
      try Task.checkCancellation()
      throw AppleAgent.explain(error)
    }
    try Task.checkCancellation()
    current?.turn = nil
    partial = ""
    guard !reply.isEmpty else { throw Issue("Model returned no response.") }
    log.append(Entry(role: "assistant", text: reply, run: task.id, mode: task.mode))
  }

  private func applePrompt(_ message: JSON?, model: any LanguageModel) throws -> Prompt {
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
      let file = pictureURL(String($0.dropFirst("picture:".count)))
      guard FileManager.default.fileExists(atPath: file.path) else {
        throw Issue("A picture is missing. Skip this task and add the picture again.")
      }
      return file
    }
    return Prompt {
      text
      for picture in pictures { FoundationModels.Attachment(imageURL: picture) }
    }
  }

  private func appleStep() throws {
    try Task.checkCancellation()
    let step = current?.step ?? 0
    guard step < 32 else { throw Issue("Task stopped at the 32 step limit.") }
    current?.step = step + 1
    activity = "Applying tools…"
    // Never lose track of a write that has already been asked for.
    guard persist() else { throw Issue("Could not save task progress.") }
  }

  private func appleCall(
    _ name: String, _ args: [String: String], task: Request, run: AppleRun, limit: Int
  ) async throws -> String {
    // One at a time, so two edits can't interleave.
    while run.calling || !mayRun { try await Task.sleep(for: .milliseconds(100)) }
    try Task.checkCancellation()
    run.calling = true
    defer { run.calling = false }
    let output: String
    do { output = try await tool(name, args, task.id) } catch let error as ToolError {
      note(error.localizedDescription)
      output = "Error: " + error.localizedDescription
    }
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
