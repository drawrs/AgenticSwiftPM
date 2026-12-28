import Foundation

private actor SearchLog {
  var messages = [String]()
  func add(_ value: String) { messages.append(value) }
}

extension Checks {
  static func searchProviders(_ tmp: URL) async throws {
    let summary =
      "At WWDC26 Apple introduced updates to SwiftUI and new capabilities for Siri, Apple Intelligence, Xcode and the Foundation Models framework."
    let url = URL(string: "https://developer.apple.com/wwdc26/guides/highlights/")!
    let general = WebQuery("whats new in wwdc 2026?")!
    let code = WebQuery("Cari tahu update SwiftUI di WWDC 2026 lalu buatkan sample codenya")!
    let deep = WebQuery("Bandingkan SwiftUI dan UIKit secara mendalam")!
    try require(
      general.key == WebQuery("WWDC26")!.key && general.request.overview,
      "WWDC aliases and broad query")
    try require(
      general.intent.route == [.you, .exa, .tavily] && code.intent.route == [.exa, .you, .tavily]
        && deep.intent.route == [.tavily, .exa, .you], "topic selects all three routes")
    try require(
      WebQuery("search online user@example.org") == nil && WebQuery("token: secret") == nil
        && WebQuery("search the web for SwiftUI\nlet secret = 123")?.keywords
          == "swiftui documentation"
        && WebQuery("look up Swift and UIKit", refinement: "UIKit protectedProject")?.keywords
          == "uikit documentation",
      "discard sensitive text and model-only terms")
    func asks(_ prompt: String) -> Bool {
      Request(
        chat: UUID(), prompt: prompt, mode: .agent, provider: .firstRun, attachments: []
      ).requestsWeb
    }
    try require(
      [
        "Build fireworks. Do not search the web.", "Don’t search online", "no web search, please",
        "Build it without searching the web", "Tidak perlu cari di internet",
        "Use the latest Swift, no need to do a web search",
      ].allSatisfy { !asks($0) }
        && [
          "Search the web for SwiftUI charts", "Don't forget to search the web",
          "I don't know, search online", "Tolong cari di internet", "No idea. Web search it",
        ].allSatisfy(asks),
      "declining a web search does not start one")
    try require(
      !general.request.relevant(
        URL(string: "https://example.org/wwdc25")!, title: "WWDC25 highlights", excerpt: summary)
        && !general.request.relevant(
          URL(string: "https://developer.apple.com/videos/play/wwdc2026/262/")!,
          title: "What's new in Swift", excerpt: summary),
      "wrong year and single session cannot answer event overview")

    for provider in SearchProvider.allCases {
      let client = SearchClient(send: { request in
        guard request.url == provider.endpoint,
          request.value(forHTTPHeaderField: "Authorization") == nil,
          let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? JSON
        else { throw SearchFailure.malformed }
        if provider == .tavily {
          guard request.value(forHTTPHeaderField: "X-Tavily-Access-Mode") == "keyless",
            body["query"] as? String == general.keywords
          else { throw SearchFailure.malformed }
          return .init(
            data: try JSONSerialization.data(withJSONObject: [
              "results": [
                ["url": url.absoluteString, "title": "WWDC26 highlights", "content": summary]
              ]
            ]))
        }
        guard let id = body["id"] as? Int else { return .init(data: Data()) }
        let tool = provider == .you ? "you-search" : "web_search_exa"
        var response: JSON
        if id == 1 {
          response = ["protocolVersion": "2025-06-18"]
        } else {
          guard request.value(forHTTPHeaderField: "Mcp-Session-Id") == "demo" else {
            throw SearchFailure.malformed
          }
          if id == 2 {
            response = ["tools": [["name": tool]]]
          } else {
            guard let parameters = body["params"] as? JSON, parameters["name"] as? String == tool,
              (parameters["arguments"] as? JSON)?["query"] as? String == general.keywords
            else { throw SearchFailure.malformed }
            response =
              provider == .you
              ? [
                "structuredContent": [
                  "results": [
                    "web": [
                      [
                        "url": url.absoluteString, "title": "WWDC26 highlights",
                        "snippets": [summary],
                      ]
                    ]
                  ]
                ]
              ]
              : [
                "content": [
                  [
                    "text":
                      "Title: WWDC26 highlights\nURL: \(url)\nPublished: 2026-06-08\nHighlights:\n\(summary)"
                  ]
                ]
              ]
          }
        }
        let json = try JSONSerialization.data(withJSONObject: ["id": id, "result": response])
        let sse = Data("event: message\ndata: \(String(decoding:json,as:UTF8.self))\n\n".utf8)
        return .init(
          data: provider == .exa ? SearchClient.eventData(sse)! : json, sessionID: "demo")
      })
      let hits = try await client.search(provider, query: general.keywords)
      try require(
        hits.first?.url == url && hits.first?.excerpt.contains(summary) == true,
        "\(provider.rawValue) keyless adapter")
    }
    for result: JSON in [
      ["_meta": ["ai.exa/rateLimited": true]],
      ["isError": true, "content": [["text": "Error: Rate limited by You.com API"]]],
    ] {
      do {
        _ = try SearchClient.results(.exa, result)
        throw Issue("quota accepted")
      } catch SearchFailure.quota {}
    }
    let good = SearchResult(
      provider: .exa, url: url, title: "WWDC26 highlights", excerpt: summary, date: nil)
    let index = WebIndex(storage: tmp)
    let crawler = WebCrawler(fetch: { _ in throw URLError(.notConnectedToInternet) })
    let events = SearchLog()
    var coordinator = WebSearchCoordinator(
      lookup: { provider, _ in
        switch provider {
        case .you:
          return [
            .init(
              provider: .you, url: URL(string: "https://example.org/wwdc25")!,
              title: "WWDC25 overview", excerpt: summary, date: nil)
          ]
        case .exa: return [good]
        case .tavily: throw Issue("Unneeded provider")
        }
      }, external: true)
    let hits = try await coordinator.search(
      general, crawler: crawler, index: index, deadline: .now.advanced(by: .seconds(1))
    ) { await events.add($0) }
    let log = await events.messages
    try require(
      hits.first?.url == url && log.count == 3 && log.last == "Searching · Exa",
      "irrelevant result triggers fallback and good answer stops requests")
    coordinator.lookup = { p, _ in
      if p == .you { try await Task.sleep(for: .seconds(2)) }
      if p == .exa { throw SearchFailure.quota }
      return []
    }
    coordinator.providerLimit = .milliseconds(20)
    let fallback = WebCrawler(fetch: { u in
      let html = u.path == "/robots.txt" ? "" : "<title>WWDC26 highlights</title><p>\(summary)</p>"
      return .init(data: Data(html.utf8))
    })
    let answer = try await coordinator.search(
      general, crawler: fallback, index: index, deadline: .now.advanced(by: .seconds(1))
    ) { await events.add($0) }
    let messages = await events.messages.joined()
    try require(
      answer.first?.url == url && messages.contains("Time limit") && messages.contains("Free limit")
        && messages.contains("No results"), "timeout, quota, empty result then native crawler")
    let direct = WebQuery("read", supplied: url)!
    let directLog = SearchLog()
    _ = try await coordinator.search(
      direct, crawler: fallback, index: index, deadline: .now.advanced(by: .seconds(1))
    ) { await directLog.add($0) }
    try require(await directLog.messages.count == 1, "direct link never reaches providers")
    do {
      _ = try await coordinator.search(general, crawler: crawler, index: index, deadline: .now) {
        _ in
      }
      throw Issue("Expired deadline ran")
    } catch SearchFailure.timeout {}
    let deepLog = SearchLog()
    let research = WebSearchCoordinator(
      lookup: { p, _ in
        let first = SearchResult(
          provider: p, url: URL(string: "https://one.example/comparison")!,
          title: "SwiftUI and UIKit",
          excerpt: "SwiftUI and UIKit have different approaches to managing application state.",
          date: nil)
        let second = SearchResult(
          provider: p, url: URL(string: "https://two.example/compare")!, title: "UIKit vs SwiftUI",
          excerpt:
            "SwiftUI and UIKit use different patterns for integrating a view into a hierarchy.",
          date: nil)
        return p == .tavily ? [first, first] : [first, second]
      }, external: true)
    let merged = try await research.search(
      deep, crawler: crawler, index: index, deadline: .now.advanced(by: .seconds(1))
    ) { await deepLog.add($0) }
    let researchLog = await deepLog.messages
    try require(
      merged.count == 2 && Set(merged.map(\.url)).count == 2
        && researchLog.last == "Searching · Exa",
      "deep research merges distinct sources and skips duplicate links")
    let checking = coordinator
    let pending = Task {
      try await checking.search(
        general, crawler: fallback, index: index, deadline: .now.advanced(by: .seconds(1))
      ) { _ in }
    }
    pending.cancel()
    do {
      _ = try await pending.value
      throw Issue("cancelled web request ran")
    } catch is CancellationError {}
    try require(true, "expired budget and cancellation stop routing")
  }
}
