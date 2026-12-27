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
