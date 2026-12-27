import Foundation
import Security

/// Apple's own models, run by the system instead of a web service.
nonisolated enum AppleMode: String, Codable, CaseIterable {
  case device, cloud
  var title: String { self == .device ? "Apple On-Device" : "Apple Cloud" }
  var address: String { self == .device ? "this device" : "Apple Private Cloud Compute" }
}

nonisolated struct Provider: Codable, Equatable {
  var custom = false
  var base = "https://api.openai.com/v1"
  var model = ""
  static let firstRun = Provider(apple: .device)
  static func savedOrDefault(_ data: Data?) -> Provider {
    data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? firstRun
  }
  static let flash = "deepseek-v4.1-flash"
  /// Optional so that settings saved by earlier versions still load.
  var apple: AppleMode?
  /// The model to use with the student's own ChatGPT account, or empty before one is chosen.
  var chatgpt: String?
  var name: String { apple?.title ?? chatgpt ?? (custom ? model : Self.flash) }
  var address: String {
    if chatgpt != nil { return "ChatGPT" }
    return apple?.address ?? (custom ? base : "https://opencode.ai/inference/go/openai/v1")
  }
  /// Uses a key that someone pasted in Settings.
  var takesKey: Bool { apple == nil && chatgpt == nil }
  var needsKey: Bool { takesKey && !custom }
  /// Nothing can be sent until a key is added or an account is connected.
  @MainActor var disconnected: Bool {
    chatgpt != nil ? !ChatGPT.shared.signedIn : needsKey && key().isEmpty
  }
  /// Nothing leaves the iPad, so no consent is needed to send a chat here.
  var staysOnDevice: Bool { apple == .device }
  var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "AgenticSwiftPM",
      kSecAttrAccount as String: address,
    ]
  }
  func key() -> String {
    guard takesKey else { return "" }
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  /// The key in a scanned QR code, or nil for other codes, such as web links and Wi-Fi details.
  static func scannedKey(_ text: String) -> String? {
    let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (8...512).contains(key.count), key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      key.range(of: "^[A-Za-z]+:", options: .regularExpression) == nil
    else { return nil }
    return key
  }
  func store(_ key: String) throws {
    var q = query
    let status: OSStatus
    if key.isEmpty {
      status = SecItemDelete(q as CFDictionary)
      if status == errSecItemNotFound { return }
    } else {
      let value = [kSecValueData as String: Data(key.utf8)]
      let update = SecItemUpdate(q as CFDictionary, value as CFDictionary)
      if update == errSecItemNotFound {
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = SecItemAdd(q.merging(value) { _, v in v } as CFDictionary, nil)
      } else {
        status = update
      }
    }
    guard status == errSecSuccess else { throw Issue("Keychain error \(status)") }
  }
  func completionBody(_ messages: [JSON], tools: [JSON], stream: Bool) -> JSON {
    var body: JSON = ["model": name, "messages": messages, "tools": tools]
    if stream { body["stream"] = true }
    return body
  }

  func endpoint() throws -> URL {
    guard let url = URL(string: address), let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
      !name.isEmpty
    else { throw Issue("Enter an HTTPS base URL and model ID.") }
    return url.appendingPathComponent("chat/completions")
  }
}

nonisolated final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

typealias JSON = [String: Any]
enum ReplyFailure: LocalizedError {
  case timeout, interrupted, busy
  var errorDescription: String? {
    switch self {
    case .timeout: return "The AI took too long to answer. Check your connection and try again."
    case .interrupted: return "The connection dropped before the answer finished. Try again."
    case .busy: return "The AI service is busy right now. Try again in a few minutes."
    }
  }
}

protocol ReplyStream {
  /// The visible text so far.
  var content: String { get }
  /// The provider has said that nothing more follows.
  var done: Bool { get }
  mutating func accept(_ payload: String) throws
  func message() throws -> JSON
}

// Buffer tool arguments until the provider confirms the entire turn is complete.
private struct StreamReply: ReplyStream {
  struct Call {
    var id = ""
    var name = ""
    var arguments = ""
  }
  var content = ""
  var reasoning = ""
  var calls = [Int: Call]()
  var finish: String?
  let done = false

  mutating func accept(_ payload: String) throws {
    guard let event = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? JSON,
      let choices = event["choices"] as? [JSON]
    else {
      throw Issue("Invalid provider stream.")
    }
    guard let first = choices.first else { return }
    if let reason = first["finish_reason"] as? String { finish = reason }
    guard let delta = first["delta"] as? JSON else { return }
    if let text = delta["content"] as? String { content += text }
    if let text = delta["reasoning_content"] as? String { reasoning += text }
    for part in delta["tool_calls"] as? [JSON] ?? [] {
      guard let index = part["index"] as? Int else { throw Issue("Tool call missing index.") }
      if let id = part["id"] as? String, !id.isEmpty { calls[index, default: Call()].id = id }
      if let fn = part["function"] as? JSON {
        calls[index, default: Call()].name += fn["name"] as? String ?? ""
        calls[index, default: Call()].arguments += fn["arguments"] as? String ?? ""
      }
    }
  }

  func message() throws -> JSON {
    guard let finish else { throw ReplyFailure.interrupted }
    guard finish == "stop" || finish == "tool_calls" else {
      throw Issue("Generation stopped (\(finish)). Try a smaller change.")
    }
    var result: JSON = ["role": "assistant", "content": content]
    if !reasoning.isEmpty { result["reasoning_content"] = reasoning }
    if !calls.isEmpty {
      result["tool_calls"] = try calls.keys.sorted().map { index -> JSON in
        guard let call = calls[index], !call.id.isEmpty, !call.name.isEmpty,
          (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) is JSON
        else { throw ReplyFailure.interrupted }
        return [
          "id": call.id, "type": "function",
          "function": ["name": call.name, "arguments": call.arguments],
        ]
      }
    } else if content.isEmpty {
      throw ReplyFailure.interrupted
    }
    return result
  }
}

struct Client {
  let provider: Provider
  let key: String
  let sessionID: String
  var idleTimeout: TimeInterval = 300
  var streamOverride: Bool? = nil
  var onText: ((String) -> Void)?
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 300
    config.timeoutIntervalForResource = 1200
    return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
  }()
  static func tool(_ name: String, _ info: String, _ fields: [String]) -> JSON {
    let props = Dictionary(uniqueKeysWithValues: fields.map { ($0, ["type": "string"]) })
    return [
      "type": "function",
      "function": [
        "name": name, "description": info,
        "parameters": [
          "type": "object", "properties": props, "required": fields, "additionalProperties": false,
        ],
      ] as JSON,
    ]
  }
  static let readTools = [
    tool("list_files", "List visible project paths.", []),
    tool("search", "Search project text.", ["query"]),
    tool("read_file", "Read a relative UTF-8 file before editing.", ["path"]),
  ]
  static let reviewTool = tool(
    "review_changes", "Show the most recent agent task's file diffs.", [])
  static let tools =
    readTools + [
      tool(
        "replace_text", "Replace exactly one unique literal in a previously read file.",
        ["path", "old", "new"]),
      tool("create_file", "Create a new text file in an existing directory. Fails if it exists; use replace_text.", ["path", "text"]),
    ]
  func reply(_ messages: [JSON], tools: [JSON], progress: (Int) -> Void = { _ in }) async throws
    -> JSON
  {
    do { return try await requestReply(messages, tools: tools, progress: progress) } catch let error
      as URLError
    {
      switch error.code {
      case .timedOut: throw ReplyFailure.timeout
      case .networkConnectionLost, .notConnectedToInternet: throw ReplyFailure.interrupted
      default: throw error
      }
    }
  }

  private func requestReply(_ messages: [JSON], tools: [JSON], progress: (Int) -> Void) async throws
    -> JSON
  {
    if provider.chatgpt != nil {
      return try await planReply(messages, tools: tools, progress: progress)
    }
    guard !provider.needsKey || !key.isEmpty else {
      throw Issue("Add your AI key in Settings to start chatting.")
    }
    var request = URLRequest(url: try provider.endpoint(), timeoutInterval: idleTimeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("AgenticSwiftPM/1.0", forHTTPHeaderField: "User-Agent")
    request.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
    if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    let stream = streamOverride ?? !provider.custom
    let body = provider.completionBody(messages, tools: tools, stream: stream)
    if stream {
      request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (bytes, response) = try await Self.session.bytes(for: request)
    defer { bytes.task.cancel() }
    guard let http = response as? HTTPURLResponse else { throw Issue("No HTTP response.") }
    let pictured = Self.pictured(messages)
    switch http.statusCode {
    case 200..<300: break
    case 400 where pictured, 415 where pictured, 422 where pictured:
      throw Issue(
        "This AI model couldn't read the picture. Skip this task, then send without the picture or use a model that accepts images."
      )
    case 401, 403: throw Issue("That key didn't work. Check it in Settings, or ask your teacher.")
    case 408, 504: throw ReplyFailure.timeout
    case 429: throw Issue("You've reached your AI quota for now. Wait a few minutes, or ask whoever manages your key.")
    default:
      throw Issue("The AI service had a problem (error \(http.statusCode)). Try again. If it keeps happening, check the Advanced settings.")
    }
    if http.mimeType == "text/event-stream" {
      return try await read(bytes, into: StreamReply(), progress: progress)
    }
    var data = Data()
    for try await line in bytes.lines { data.append(contentsOf: line.utf8) }
    try Task.checkCancellation()
    guard let json = try JSONSerialization.jsonObject(with: data) as? JSON,
      let message = (json["choices"] as? [JSON])?.first?["message"] as? JSON,
      message["role"] as? String == "assistant"
    else { throw Issue("Invalid Chat Completions response.") }
    return message.filter {
      ["role", "content", "tool_calls", "reasoning_content"].contains($0.key)
    }
  }

  static func pictured(_ messages: [JSON]) -> Bool {
    messages.contains {
      ($0["content"] as? [JSON])?.contains { $0["type"] as? String == "image_url" } == true
    }
  }

  func read(
    _ bytes: URLSession.AsyncBytes, into start: some ReplyStream, progress: (Int) -> Void
  ) async throws -> JSON {
    var reply = start
    var lastText = Date.distantPast
    var received = 0
    var lastUpdate = 0
    for try await line in bytes.lines {
      try Task.checkCancellation()
      guard line.hasPrefix("data:") else { continue }
      let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { break }
      if payload.isEmpty { continue }
      try reply.accept(payload)
      if !reply.content.isEmpty, Date().timeIntervalSince(lastText) > 0.06 {
        onText?(reply.content)
        lastText = Date()
      }
      received += payload.utf8.count
      if lastUpdate == 0 || received - lastUpdate >= 4096 {
        progress(received)
        lastUpdate = received
      }
      if reply.done { break }
    }
    try Task.checkCancellation()
    return try reply.message()
  }

  func test() async throws {
    if let mode = provider.apple { return try await AppleAgent.test(mode) }
    let tools = [Self.tool("lookup", "Get test code.", [])]
    var messages: [JSON] = [
      ["role": "user", "content": "Call lookup once. Then return the exact code you receive."]
    ]
    let answer = try await reply(messages, tools: tools)
    guard let calls = answer["tool_calls"] as? [JSON], calls.count == 1,
      let id = calls[0]["id"] as? String,
      (calls[0]["function"] as? JSON)?["name"] as? String == "lookup"
    else { throw Issue("No compatible tool call returned.") }
    let code = UUID().uuidString
    messages += [answer, ["role": "tool", "tool_call_id": id, "content": code]]
    let final = try await reply(messages, tools: tools)
    guard (final["content"] as? String)?.contains(code) == true else {
      throw Issue("Model did not use the tool result.")
    }
  }
}
