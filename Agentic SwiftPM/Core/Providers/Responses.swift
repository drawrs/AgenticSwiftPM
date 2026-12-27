import Foundation

/// ChatGPT plans are used through OpenAI's Responses API. The rest of the app speaks
/// Chat Completions, so requests and replies are translated here.
enum Responses {
  static func body(model: String, messages: [JSON], tools: [JSON]) -> JSON {
    var input = [JSON]()
    var instructions = [String]()
    // This service takes an app's own tools as an input item, not in the usual `tools` field.
    if !tools.isEmpty {
      input.append([
        "type": "additional_tools", "role": "developer",
        "tools": tools.compactMap { $0["function"] as? JSON }.map {
          $0.merging(["type": "function"]) { _, new in new }
        },
      ])
    }
    for message in messages {
      let text = message["content"] as? String ?? ""
      switch message["role"] as? String {
      case "system": instructions.append(text)
      case "tool":
        input.append([
          "type": "function_call_output", "call_id": message["tool_call_id"] as? String ?? "",
          "output": text,
        ])
      case "assistant":
        // Nothing is stored at OpenAI, so its own items go back unchanged, reasoning included.
        if let output = message["output"] as? [JSON] {
          input += output
        } else if !text.isEmpty {
          input.append(["role": "assistant", "content": text])
        }
      default:
        guard let parts = message["content"] as? [JSON] else {
          input.append(["role": "user", "content": text])
          continue
        }
        input.append([
          "role": "user",
          "content": parts.map { part -> JSON in
            if let url = (part["image_url"] as? JSON)?["url"] as? String {
              return ["type": "input_image", "image_url": url]
            }
            return ["type": "input_text", "text": part["text"] as? String ?? ""]
          },
        ])
      }
    }
    var body: JSON = ["model": model, "input": input, "store": false, "stream": true]
    if !instructions.isEmpty { body["instructions"] = instructions.joined(separator: "\n\n") }
    return body
  }

  /// Plan problems come with a code, either instead of a reply or partway through one.
  static func failure(_ code: String, status: Int = 0, pictured: Bool = false) -> Error {
    switch code {
    case "subscription_sharing_usage_limit_exceeded":
      return Issue(
        "You've used up your ChatGPT plan's limit for now. See Settings, then Usage, in ChatGPT.")
    case "subscription_sharing_user_not_eligible":
      return Issue("This ChatGPT account can't be used here. It needs a Go, Plus, Pro or Business plan.")
    case "subscription_sharing_invalid_user": return Issue(ChatGPT.expired)
    case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable",
      "server_error", "server_is_overloaded":
      return ReplyFailure.busy
    case "context_length_exceeded":
      return Issue("This chat is too long for the model. Start a new chat and try again.")
    default: break
    }
    switch status {
    case 400 where pictured, 415 where pictured, 422 where pictured:
      return Issue(
        "This AI model couldn't read the picture. Skip this task, then send without the picture or choose another model."
      )
    case 401: return Issue(ChatGPT.expired)
    case 403: return Issue("ChatGPT didn't allow this request. Your plan, school or region may not support it.")
    case 404: return Issue("ChatGPT doesn't have this model any more. Choose another in Settings.")
    case 408, 504: return ReplyFailure.timeout
    case 429: return Issue("ChatGPT is limiting requests for now. Wait a few minutes and try again.")
    case 500...: return ReplyFailure.busy
    default:
      let detail = !code.isEmpty ? code : status > 0 ? "error \(status)" : "unknown error"
      return Issue("ChatGPT had a problem (\(detail)). Try again.")
    }
  }
}

/// Holds back tool calls until ChatGPT confirms the whole reply is complete.
struct ResponseStream: ReplyStream {
  var content = ""
  private var items = [JSON]()
  private(set) var done = false

  mutating func accept(_ payload: String) throws {
    guard let event = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? JSON,
      let type = event["type"] as? String
    else { throw Issue("Invalid provider stream.") }
    let response = event["response"] as? JSON
    switch type {
    case "response.output_text.delta", "response.refusal.delta":
      content += event["delta"] as? String ?? ""
    case "response.output_item.done":
      if let item = event["item"] as? JSON { items.append(item) }
    case "response.completed":
      if let output = response?["output"] as? [JSON], !output.isEmpty { items = output }
      done = true
    case "response.incomplete":
      let reason = (response?["incomplete_details"] as? JSON)?["reason"] as? String ?? "incomplete"
      throw Issue("Generation stopped (\(reason)). Try a smaller change.")
    case "response.failed", "error":
      let error = response?["error"] as? JSON ?? event["error"] as? JSON ?? event
      throw Responses.failure(error["code"] as? String ?? "")
    default: break
    }
  }

  func message() throws -> JSON {
    guard done else { throw ReplyFailure.interrupted }
    let text = items.filter { $0["type"] as? String == "message" }
      .flatMap { $0["content"] as? [JSON] ?? [] }
      .compactMap { $0["text"] as? String ?? $0["refusal"] as? String }.joined()
    let calls = try items.filter { $0["type"] as? String == "function_call" }.map { item -> JSON in
      guard let id = item["call_id"] as? String, let name = item["name"] as? String,
        let arguments = item["arguments"] as? String,
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is JSON
      else { throw ReplyFailure.interrupted }
      return [
        "id": id, "type": "function", "function": ["name": name, "arguments": arguments],
      ]
    }
    if text.isEmpty && calls.isEmpty { throw ReplyFailure.interrupted }
    var result: JSON = ["role": "assistant", "content": text, "output": items]
    if !calls.isEmpty { result["tool_calls"] = calls }
    return result
  }
}

extension Client {
  func planReply(_ messages: [JSON], tools: [JSON], progress: (Int) -> Void) async throws -> JSON {
    let account = ChatGPT.shared
    guard !provider.name.isEmpty else { throw Issue("Choose a ChatGPT model in Settings.") }
    var request = URLRequest(
      url: account.api.appendingPathComponent("responses"), timeoutInterval: idleTimeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue("AgenticSwiftPM/1.0", forHTTPHeaderField: "User-Agent")
    request.httpBody = try JSONSerialization.data(
      withJSONObject: Responses.body(model: provider.name, messages: messages, tools: tools))
    // A long task can outlast a token, so each request asks for a current one.
    var token = try await account.token()
    var renewed = false
    while true {
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      let (bytes, response) = try await Self.session.bytes(for: request)
      defer { bytes.task.cancel() }
      guard let http = response as? HTTPURLResponse else { throw Issue("No HTTP response.") }
      if http.statusCode == 200 {
        return try await read(bytes, into: ResponseStream(), progress: progress)
      }
      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        if data.count > 65536 { break }
      }
      let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON
      let code = (json?["error"] as? JSON)?["code"] as? String ?? ""
      if http.statusCode == 401 && !renewed {
        renewed = true
        token = try await account.token(replacing: token)
        continue
      }
      throw Responses.failure(code, status: http.statusCode, pictured: Self.pictured(messages))
    }
  }
}
