import Foundation

nonisolated struct WebSearchCoordinator: Sendable {
  typealias Lookup = @Sendable (SearchProvider, String) async throws -> [SearchResult]
  var lookup: Lookup = { try await SearchClient().search($0, query: $1) }
  var providerLimit: Duration = .seconds(5)
  var crawlerLimit: Duration = .seconds(20)
  var external: Bool = {
    #if !TOKEN_BENCHMARK
      true
    #else
      false
    #endif
  }()

  private func bounded(
    _ deadline: ContinuousClock.Instant,
    operation: @escaping @Sendable () async throws -> [WebHit]
  ) async throws -> [WebHit] {
    guard deadline > .now else { throw SearchFailure.timeout }
    return try await withThrowingTaskGroup(of: [WebHit].self) { group in
      group.addTask { try await operation() }
      group.addTask {
        try await Task.sleep(until: deadline, clock: .continuous)
        throw SearchFailure.timeout
      }
      defer { group.cancelAll() }
      return try await group.next() ?? []
    }
  }

  private func candidates(_ provider: SearchProvider, query: WebQuery, crawler: WebCrawler)
    async throws -> [WebHit]
  {
    let request = query.request
    let rows = try await lookup(provider, query.keywords)
    guard !rows.isEmpty else { throw SearchFailure.empty }
    var hits = [WebHit]()
    let relevant = rows.filter {
      request.relevant($0.url, title: $0.title, excerpt: $0.excerpt)
    }.sorted {
      let left = WebSearch.official($0.url)
      let right = WebSearch.official($1.url)
      return left != right ? left : request.rank($0.url, $0.title) > request.rank($1.url, $1.title)
    }
    var seen = Set<URL>()
    for row in relevant where seen.insert(row.url).inserted {
      try Task.checkCancellation()
      let hit = WebHit(
        url: row.url, title: row.title, excerpt: row.excerpt, fetched: Date(),
        standaloneExample: nil)
      if !query.example, request.substantive(hit) { hits.append(hit) }
      if query.intent != .research && !hits.isEmpty { break }
      if hits.count >= 2 { break }
      // Inspect a single public source, without traversing links or caching provider responses.
      if seen.count <= 2, query.example || !request.substantive(hit),
        !request.terms.contains("wwdc") || WebSearch.official(row.url),
        let full = try? await crawler.readSource(row.url, request: request),
        request.substantive(full)
      {
        hits.append(full)
        if query.intent != .research || hits.count >= 2 { break }
      }
    }
    try Task.checkCancellation()
    guard !hits.isEmpty else { throw SearchFailure.irrelevant }
    return hits
  }

  @concurrent func search(
    _ query: WebQuery, crawler: WebCrawler, index: WebIndex,
    deadline: ContinuousClock.Instant, report: @escaping @Sendable (String) async -> Void
  ) async throws -> [WebHit] {
    let request = query.request
    let route = external && query.supplied == nil ? query.intent.route : []
    let required = query.intent == .research && query.supplied == nil ? 2 : 1
    var combined = [WebHit]()
    var failures = [SearchFailure]()
    for provider in route {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw SearchFailure.timeout }
      await report("Searching · \(provider.rawValue)")
      do {
        let hits = try await bounded(min(deadline, .now.advanced(by: providerLimit))) {
          try await candidates(provider, query: query, crawler: crawler)
        }
        try Task.checkCancellation()
        for hit in hits where !combined.contains(where: { $0.url == hit.url }) {
          combined.append(hit)
        }
        if combined.count >= required { return combined }
        await report("\(provider.rawValue) · More sources needed")
      } catch {
        try Task.checkCancellation()
        let failure = Self.failure(error)
        failures.append(failure)
        await report("\(provider.rawValue) · \(failure.rawValue)")
      }
    }
    try Task.checkCancellation()
    await report("Reading public pages · \(request.seeds.first?.host ?? "Swift crawler")")
    do {
      let hits = try await bounded(min(deadline, .now.advanced(by: crawlerLimit))) {
        try await crawler.search(request, index: index)
      }
      try Task.checkCancellation()
      for hit in hits where !combined.contains(where: { $0.url == hit.url }) {
        combined.append(hit)
      }
      if combined.count >= required { return Array(combined.prefix(3)) }
    } catch {
      try Task.checkCancellation()
      failures.append(Self.failure(error))
    }
    if failures.contains(.offline) { throw SearchFailure.offline }
    if failures.contains(.timeout) { throw SearchFailure.timeout }
    if failures.contains(.quota) { throw SearchFailure.quota }
    throw SearchFailure.irrelevant
  }

  static func failure(_ error: Error) -> SearchFailure {
    if let failure = error as? SearchFailure { return failure }
    switch (error as? URLError)?.code {
    case .timedOut: return .timeout
    case .notConnectedToInternet, .networkConnectionLost: return .offline
    default: return .service
    }
  }
}
