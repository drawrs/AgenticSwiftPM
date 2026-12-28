import Foundation

nonisolated struct WebHit: Codable, Sendable {
  let url: URL
  let title: String
  let excerpt: String
  let fetched: Date
  let standaloneExample: String?

  var citation: String { "\(title)\n\(url.absoluteString)" }
}

/// Only small extracts are cached. A previous search is a starting point, never proof of freshness.
actor WebIndex {
  let file: URL
  init(storage: URL) {
    file = storage.appendingPathComponent("WebIndex/pages.json")
  }
  func recent() -> [WebHit] {
    guard let data = try? Data(contentsOf: file),
      let hits = try? JSONDecoder().decode([WebHit].self, from: data)
    else { return [] }
    return hits.filter { $0.fetched.timeIntervalSinceNow > -7 * 86400 }
  }
  func update(_ hits: [WebHit]) {
    let urls = Set(hits.map(\.url))
    let saved = (hits + recent().filter { !urls.contains($0.url) }).prefix(80)
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(Array(saved)).write(to: file, options: .atomic)
    } catch {
      // The current results remain usable if the system cache is unavailable.
    }
  }
}
