import Foundation

nonisolated enum SearchProvider: String, Sendable, CaseIterable {
  case you = "You.com"
  case exa = "Exa"
  case tavily = "Tavily"

  var endpoint: URL {
    switch self {
    case .you: URL(string: "https://api.you.com/mcp/free")!
    case .exa: URL(string: "https://mcp.exa.ai/mcp")!
    case .tavily: URL(string: "https://api.tavily.com/search")!
    }
  }
}

nonisolated enum SearchFailure: String, Error, Sendable {
  case quota = "Free limit reached"
  case malformed = "Invalid response"
  case service = "Service unavailable"
  case timeout = "Time limit reached"
  case offline = "Network unavailable"
  case empty = "No results"
  case irrelevant = "Insufficient evidence"
  case unsafe = "Public keywords needed"
  case denied = "Web access declined"
}

nonisolated struct SearchResult: Sendable {
  let provider: SearchProvider
  let url: URL
  let title: String
  let excerpt: String
  let date: String?
}

/// No shared model credentials, cookies, or automatic redirects to another host.
nonisolated struct SearchClient: Sendable {
  struct Reply: Sendable {
    let data: Data
    var sessionID: String?
  }
  typealias Transport = @Sendable (URLRequest) async throws -> Reply
  var send: Transport = { try await post($0) }

  static func post(_ request: URLRequest) async throws -> Reply {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 5
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    defer { bytes.task.cancel() }
    guard let http = response as? HTTPURLResponse else { throw SearchFailure.malformed }
    if http.statusCode == 429 { throw SearchFailure.quota }
    guard (200...299).contains(http.statusCode) else { throw SearchFailure.service }
    var body = Data()
    let streaming = http.mimeType == "text/event-stream"
    for try await byte in bytes {
      guard body.count < 1_000_000 else { throw SearchFailure.malformed }
      body.append(byte)
      if streaming, byte == 10,
        body.suffix(2).elementsEqual([10, 10]) || body.suffix(4).elementsEqual([13, 10, 13, 10]),
        let event = eventData(body)
      {
        body = event
        break
      }
    }
    return Reply(data: body, sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"))
  }

  static func eventData(_ data: Data) -> Data? {
    let events = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
    for event in events.components(separatedBy: "\n\n") {
      let payload = event.split(separator: "\n").filter { $0.hasPrefix("data:") }
        .map { String($0.dropFirst(5)) }.joined(separator: "\n")
      let bytes = Data(payload.utf8)
      if let obj = try? JSONSerialization.jsonObject(with: bytes) as? JSON, obj["id"] != nil {
        return bytes
      }
    }
    return nil
  }

  private func request(_ provider: SearchProvider, body: JSON) throws -> URLRequest {
    var req = URLRequest(url: provider.endpoint, timeoutInterval: 5)
    req.httpMethod = "POST"
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return req
  }

  func search(_ provider: SearchProvider, query: String) async throws -> [SearchResult] {
    try Task.checkCancellation()
    if provider == .tavily {
      var req = try request(provider, body: ["query": query, "max_results": 5])
      req.setValue("keyless", forHTTPHeaderField: "X-Tavily-Access-Mode")
      let reply = try await send(req)
      guard let json = try? JSONSerialization.jsonObject(with: reply.data) as? JSON else {
        throw SearchFailure.malformed
      }
      return try Self.results(provider, json)
    }

    let tool = provider == .you ? "you-search" : "web_search_exa"
    let version = "2025-06-18"
    var sessionID: String?
    func rpc(_ id: Int?, _ method: String, _ params: JSON) async throws -> JSON {
      try Task.checkCancellation()
      var body: JSON = ["jsonrpc": "2.0", "method": method, "params": params]
      if let id { body["id"] = id }
      var req = try request(provider, body: body)
      req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
      if method != "initialize" {
        req.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        req.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
      }
      let response = try await send(req)
      guard let id else { return [:] }
      guard let obj = try? JSONSerialization.jsonObject(with: response.data) as? JSON,
        obj["id"] as? Int == id
      else { throw SearchFailure.malformed }
      if obj["error"] != nil { throw SearchFailure.service }
      guard let result = obj["result"] as? JSON else { throw SearchFailure.malformed }
      if method == "initialize" {
        guard result["protocolVersion"] as? String == version else { throw SearchFailure.malformed }
        sessionID = response.sessionID
      }
      return result
    }
    _ = try await rpc(
      1, "initialize",
      [
        "protocolVersion": version, "capabilities": JSON(),
        "clientInfo": ["name": "AgenticSwiftPM", "version": "1.0"],
      ])
    _ = try await rpc(nil, "notifications/initialized", [:])
    let list = try await rpc(2, "tools/list", [:])
    guard (list["tools"] as? [JSON])?.contains(where: { $0["name"] as? String == tool }) == true
    else { throw SearchFailure.service }
    let args: JSON = ["query": query, provider == .you ? "count" : "numResults": 5]
    let result = try await rpc(3, "tools/call", ["name": tool, "arguments": args])
    return try Self.results(provider, result)
  }

  static func results(_ provider: SearchProvider, _ result: JSON) throws -> [SearchResult] {
    let text = (result["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(
      separator: "\n")
    if (result["_meta"] as? JSON)?["ai.exa/rateLimited"] as? Bool == true
      || text.lowercased().prefix(110).contains("rate limit")
    {
      throw SearchFailure.quota
    }
    guard result["isError"] as? Bool != true else { throw SearchFailure.service }
    let content =
      result["structuredContent"] as? JSON
      ?? (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON) ?? result
    let list = content["results"]
    var rows = list as? [JSON] ?? (list as? JSON)?["web"] as? [JSON] ?? []
    if let news = (list as? JSON)?["news"] as? [JSON] { rows += news }
    if rows.isEmpty && list == nil {
      guard !text.isEmpty else { throw SearchFailure.malformed }
      // Exa returns a sequence of labelled text records.
      for block in text.components(separatedBy: "Title: ").prefix(8) {
        let lines = block.components(separatedBy: "\n")
        func field(_ key: String) -> String? {
          lines.first { $0.hasPrefix(key) }.map {
            String($0.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
          }
        }
        guard let link = field("URL:") else { continue }
        rows.append([
          "url": link, "title": lines.first ?? "",
          "published_date": field("Published:") ?? field("Published Date:") ?? "",
          "content": block.components(
            separatedBy: block.contains("Highlights:") ? "Highlights:" : "Text:"
          ).dropFirst().joined(separator: " "),
        ])
      }
    }
    return rows.prefix(8).compactMap { row in
      guard let raw = row["url"] as? String, let url = URL(string: raw).flatMap(WebCrawler.clean),
        let title = row["title"] as? String
      else { return nil }
      let snippets = (row["snippets"] as? [String] ?? []).joined(separator: " ")
      let snippet =
        row["content"] as? String
        ?? (snippets.isEmpty ? row["description"] as? String ?? "" : snippets)
      return SearchResult(
        provider: provider, url: url, title: String(title.prefix(200)),
        excerpt: String(snippet.prefix(1500)),
        date: (row["published_date"] ?? row["page_age"]) as? String)
    }
  }
}
