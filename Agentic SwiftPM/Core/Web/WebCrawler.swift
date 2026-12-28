import Darwin
import Foundation

nonisolated struct WebCrawler: Sendable {
  struct Response: Sendable {
    let data: Data
    var redirect: URL?
    var cacheable = true
  }
  typealias Fetch = @Sendable (URL) async throws -> Response
  var fetch: Fetch = { try await download($0) }
  var limit = 12
  var seconds = 20

  static func clean(_ url: URL) -> URL? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
      parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
      parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
      host.contains("."), host.last?.isLetter == true,
      host.utf8.allSatisfy({ $0 < 128 }), !host.hasSuffix(".local"),
      !host.hasSuffix(".localhost"), !host.hasSuffix(".internal"),
      host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
      url.absoluteString.utf8.count < 1024
    else { return nil }
    parts.fragment = nil
    parts.host = host
    parts.port = nil
    return parts.url?.standardized
  }

  static func isPublic(_ host: String) -> Bool {
    var list: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, nil, &list) == 0, let first = list else { return false }
    defer { freeaddrinfo(first) }
    var entry = list
    while let info = entry?.pointee {
      defer { entry = info.ai_next }
      guard let addr = info.ai_addr else { return false }
      let raw = UnsafeRawPointer(addr)
      if info.ai_family == AF_INET {
        let ip = UInt32(bigEndian: raw.load(as: sockaddr_in.self).sin_addr.s_addr)
        let a = ip >> 24
        let b = ip >> 16 & 255
        if [0, 10, 127].contains(a) || a >= 224 || (a == 169 && b == 254)
          || (a == 172 && (16...31).contains(b)) || (a == 192 && [0, 168].contains(b))
          || (a == 100 && (64...127).contains(b)) || (a == 198 && [18, 19].contains(b))
        {
          return false
        }
      } else if info.ai_family == AF_INET6 {
        let ip = raw.load(as: sockaddr_in6.self).sin6_addr
        guard withUnsafeBytes(of: ip, { $0[0] & 0xe0 == 0x20 }) else { return false }
      } else {
        return false
      }
    }
    return true
  }

  static func download(_ url: URL) async throws -> Response {
    guard let host = clean(url)?.host, isPublic(host) else { throw URLError(.badURL) }
    try Task.checkCancellation()
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 8
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("AgenticSwiftPM/1.0", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await session.bytes(for: request)
    defer { bytes.task.cancel() }
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if (300...399).contains(http.statusCode), let path = http.value(forHTTPHeaderField: "Location"),
      let next = URL(string: path, relativeTo: url)?.absoluteURL
    {
      return Response(data: Data(), redirect: next)
    }
    if http.statusCode == 404 && url.path == "/robots.txt" { return Response(data: Data()) }
    guard http.statusCode == 200, http.expectedContentLength <= 1_000_000,
      ["text/html", "text/plain", "application/xhtml+xml"].contains(http.mimeType),
      http.value(forHTTPHeaderField: "X-Robots-Tag") == nil
    else { throw URLError(.badServerResponse) }
    var data = Data()
    for try await byte in bytes {
      guard data.count < 1_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    let cache = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
    return Response(
      data: data, cacheable: !cache.contains("no-store") && !cache.contains("private"))
  }

  static func allowed(_ url: URL, rules: String) -> Bool {
    var active = false
    var hadRule = false
    let path = url.path(percentEncoded: true) + (url.query.map { "?" + $0 } ?? "")
    for line in rules.components(separatedBy: .newlines) {
      let pair = line.prefix { $0 != "#" }.split(
        separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { continue }
      let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
      let value = pair[1].trimmingCharacters(in: .whitespaces)
      if key == "user-agent" {
        if hadRule {
          active = false
          hadRule = false
        }
        active = active || ["*", "agenticswiftpm"].contains(value.lowercased())
      } else if key == "disallow" || key == "allow" {
        hadRule = true
        guard active, key == "disallow", !value.isEmpty else { continue }
        // Conservatively skip the whole prefix for wildcard exclusions.
        let prefix = value.prefix { $0 != "*" && $0 != "$" }
        if path.hasPrefix(prefix) || url.path.hasPrefix(prefix) { return false }
      }
    }
    return true
  }

  func readSource(_ url: URL, request: WebSearch) async throws -> WebHit? {
    guard let clean = Self.clean(url), let host = clean.host,
      let robots = URL(string: "https://\(host)/robots.txt")
    else { return nil }
    let policy = try await fetch(robots)
    guard policy.redirect == nil, policy.data.count < 128_000,
      Self.allowed(clean, rules: String(decoding: policy.data, as: UTF8.self))
    else { return nil }
    try Task.checkCancellation()
    let response = try await fetch(clean)
    guard response.redirect == nil, let page = WebPage(response.data, at: clean) else { return nil }
    return request.hit(page, clean)
  }

  @concurrent func search(_ request: WebSearch, index: WebIndex) async throws -> [WebHit] {
    try await withThrowingTaskGroup(of: [WebHit].self) { group in
      group.addTask { try await crawl(request, index: index) }
      group.addTask {
        try await Task.sleep(for: .seconds(seconds))
        return []
      }
      defer { group.cancelAll() }
      return try await group.next() ?? []
    }
  }

  private func crawl(_ request: WebSearch, index: WebIndex) async throws -> [WebHit] {
    let cached = await index.recent()
    var queue = request.seeds.enumerated().map {
      (url: $0.element, depth: 0, rank: $0.offset == 0 ? 50 : 2)
    }
    if request.supplied == nil {
      for hit in cached where request.score(hit.title) > 0 {
        queue.append((hit.url, 0, request.rank(hit.url, hit.title)))
      }
    }
    var seen = Set<URL>()
    var rules = [String: String]()
    var hits = [WebHit]()
    var saved = [WebHit]()
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while !queue.isEmpty, seen.count < limit, ContinuousClock.now < deadline {
      try Task.checkCancellation()
      let next = queue.remove(at: queue.indices.max { queue[$0].rank < queue[$1].rank }!)
      guard let url = Self.clean(next.url), let host = url.host, seen.insert(url).inserted else {
        continue
      }
      do {
        if rules[host] == nil {
          rules[host] = "User-agent: *\nDisallow: /"
          let policy = try await fetch(URL(string: "https://\(host)/robots.txt")!)
          guard policy.redirect == nil, policy.data.count < 128_000 else { continue }
          rules[host] = String(decoding: policy.data, as: UTF8.self)
        }
        guard Self.allowed(url, rules: rules[host]!), ContinuousClock.now < deadline else {
          continue
        }
        let response = try await fetch(url)
        if let redirect = response.redirect {
          if let clean = Self.clean(redirect) { queue.append((clean, next.depth, next.rank)) }
          continue
        }
        guard let page = WebPage(response.data, at: url) else { continue }
        if let hit = request.hit(page, url), request.substantive(hit) {
          hits.append(hit)
          if response.cacheable, request.supplied == nil, url.query == nil { saved.append(hit) }
          if request.needsExample || request.overview || hits.count >= 3 || request.supplied == url
          {
            break
          }
        }
        if next.depth < 2 {
          for (link, title) in page.links where !seen.contains(link) {
            let score = request.rank(link, title)
            if score >= 5 { queue.append((link, next.depth + 1, score)) }
          }
        }
      } catch {
        try Task.checkCancellation()
        if (error as? URLError)?.code == .notConnectedToInternet { throw SearchFailure.offline }
      }
    }
    try Task.checkCancellation()
    if !saved.isEmpty { await index.update(saved) }
    return hits.sorted { request.rank($0.url, $0.title) > request.rank($1.url, $1.title) }
  }
}
