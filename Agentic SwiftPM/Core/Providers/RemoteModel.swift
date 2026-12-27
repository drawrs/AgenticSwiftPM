import Foundation
import FoundationModels

/// A tool call from a web service, checked before any call of the same reply runs.
nonisolated struct ProjectCall: Sendable {
  let id: String
  let name: String
  let args: [String: String]
}

/// Lets a web service answer in the same kind of session as Apple's models. This type only
/// translates. `exchange` talks to the service and returns a reply once it is complete and checked,
/// so the session never runs a tool from a reply that was cut off.
nonisolated struct RemoteModel: LanguageModel {
  struct Reply: Sendable {
    var text = ""
    var reasoning = ""
    var calls = [ProjectCall]()
  }

  let id = UUID()
  let exchange: @MainActor @Sendable (RemoteModel, History) async throws -> Reply

  /// A session can't go on without a new prompt. After an interruption the service already has
  /// everything it needs, so this one stays out of the request.
  var resumePrompt: String { id.uuidString }
  var capabilities: LanguageModelCapabilities { .init([.vision, .toolCalling, .reasoning]) }
  var executorConfiguration: UUID { id }

  struct Executor: LanguageModelExecutor {
    typealias Model = RemoteModel
    init(configuration: UUID) {}

    nonisolated(nonsending) func respond(
      to request: LanguageModelExecutorGenerationRequest, model: RemoteModel,
      streamingInto channel: LanguageModelExecutorGenerationChannel
    ) async throws {
      let reply = try await model.exchange(model, request.transcript)
      // The app doesn't use these token counts, and not every service reports them.
      if !reply.reasoning.isEmpty {
        await channel.send(.reasoning(action: .appendText(reply.reasoning, tokenCount: 1)))
      }
      if !reply.text.isEmpty {
        await channel.send(.response(action: .appendText(reply.text, tokenCount: 1)))
      }
      let group = UUID().uuidString
      for call in reply.calls {
        let args = String(decoding: try JSONEncoder().encode(call.args), as: UTF8.self)
        await channel.send(
          .toolCalls(
            entryID: group,
            action: .toolCall(
              id: call.id, name: call.name, action: .appendArguments(args, tokenCount: 1))))
      }
    }
  }
}

/// Chat Completions messages and session history hold the same conversation. Pictures stay file
/// names in messages, so saved tasks remain small.
extension RemoteModel {
  @MainActor func messages(_ history: History) throws -> [JSON] {
    var result = [JSON]()
    var reasoning = ""
    // Text and tool calls from one reply are separate entries, but a single message.
    var open = false
    func text(_ segments: [History.Segment]) -> String {
      segments.compactMap { if case .text(let text) = $0 { text.content } else { nil } }
        .joined(separator: "\n")
    }
    func answer(_ fields: JSON) {
      if !open { result.append(["role": "assistant", "content": ""]) }
      result[result.count - 1].merge(fields) { _, new in new }
      if !reasoning.isEmpty { result[result.count - 1]["reasoning_content"] = reasoning }
      reasoning = ""
    }
    for entry in history {
      switch entry {
      case .instructions(let item):
        result.append(["role": "system", "content": text(item.segments)])
      case .prompt(let item):
        open = false
        let words = text(item.segments)
        if words == resumePrompt { continue }
        let pictures = item.segments.compactMap { segment -> String? in
          guard case .attachment(let item) = segment, case .image(let image) = item.content
          else { return nil }
          return image.url?.lastPathComponent
        }
        let parts: [JSON] =
          [["type": "text", "text": words]]
          + pictures.map { ["type": "image_url", "image_url": ["url": "picture:" + $0]] }
        result.append(["role": "user", "content": pictures.isEmpty ? words : parts])
      case .reasoning(let item):
        open = false
        reasoning += text(item.segments)
      case .response(let item):
        open = false
        answer(["content": text(item.segments)])
        open = true
      case .toolCalls(let calls):
        answer([
          "tool_calls": calls.map { call -> JSON in
            [
              "id": call.id, "type": "function",
              "function": ["name": call.toolName, "arguments": call.arguments.jsonString],
            ]
          }
        ])
        open = false
      case .toolOutput(let item):
        open = false
        result.append([
          "role": "tool", "tool_call_id": item.id, "content": text(item.segments),
        ])
      @unknown default:
        throw Issue("This chat has content the AI service can't read. Start a new chat.")
      }
    }
    return result
  }

  /// The opposite direction, for earlier chat and interrupted tasks. Instructions go in separately.
  @MainActor static func history(_ messages: [JSON], picture: (String) throws -> URL) throws
    -> [History.Entry]
  {
    var names = [String: String]()
    return try messages.flatMap { message -> [History.Entry] in
      let words = message["content"] as? String ?? ""
      let text: [History.Segment] = words.isEmpty ? [] : [.text(.init(content: words))]
      switch message["role"] as? String {
      case "assistant":
        var entries = [History.Entry]()
        if let reasoning = message["reasoning_content"] as? String, !reasoning.isEmpty {
          entries.append(.reasoning(.init(segments: [.text(.init(content: reasoning))])))
        }
        if !text.isEmpty { entries.append(.response(.init(assetIDs: [], segments: text))) }
        let calls = try (message["tool_calls"] as? [JSON] ?? []).map { call in
          let function = call["function"] as? JSON
          guard let id = call["id"] as? String, let name = function?["name"] as? String,
            let arguments = function?["arguments"] as? String
          else { throw Issue("Saved progress can't be read. Skip this task and send it again.") }
          names[id] = name
          return History.ToolCall(
            id: id, toolName: name, arguments: try GeneratedContent(json: arguments))
        }
        if !calls.isEmpty { entries.append(.toolCalls(.init(calls))) }
        return entries
      case "tool":
        let id = message["tool_call_id"] as? String ?? ""
        return [.toolOutput(.init(id: id, toolName: names[id] ?? "", segments: text))]
      default:
        guard let parts = message["content"] as? [JSON] else {
          return [.prompt(.init(segments: text))]
        }
        return [
          .prompt(
            .init(
              segments: try parts.map { part in
                guard let url = (part["image_url"] as? JSON)?["url"] as? String else {
                  return .text(.init(content: part["text"] as? String ?? ""))
                }
                let file = try picture(String(url.dropFirst("picture:".count)))
                return .attachment(.init(content: .image(.init(imageURL: file))))
              }))
        ]
      }
    }
  }
}

extension Workspace {
  /// Runs one task with a web service. `send` makes a single request.
  func runRemote(
    _ task: Request, messages: [JSON], tools: [JSON],
    send: @escaping ([JSON]) async throws -> JSON
  ) async throws {
    let run = ToolRun(limit: nil)
    run.replies = messages.filter { $0["tool_calls"] != nil }
    let model = RemoteModel { [weak self] model, history in
      guard let self else { throw CancellationError() }
      let (answer, calls) = try await nextReply(
        task, messages: try run.restoring(model.messages(history)), tools: tools, send: send)
      if !calls.isEmpty { run.replies.append(answer) }
      return .init(
        text: answer["content"] as? String ?? "",
        reasoning: answer["reasoning_content"] as? String ?? "", calls: calls)
    }
    // An interrupted task ends with a tool result. Otherwise the last message is the new prompt.
    let fresh = messages.last?["role"] as? String == "user"
    let past = messages.dropFirst()
    let session = LanguageModelSession(
      profile: AppleAgent(
        model: model, instructions: messages.first?["content"] as? String ?? "",
        tools: try sessionTools(tools, task: task, run: run), budget: .max),
      history: try RemoteModel.history(Array(fresh ? past.dropLast() : past), picture: savedPicture))
    run.session = session
    do {
      _ = try await session.respond(
        to: fresh ? try applePrompt(messages.last, model: model) : Prompt(model.resumePrompt))
    } catch {
      try Task.checkCancellation()
      if let failure = run.failure { throw failure }
      throw (error as? LanguageModelSession.ToolCallError)?.underlyingError ?? error
    }
  }
}
