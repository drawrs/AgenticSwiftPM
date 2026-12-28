import Foundation

nonisolated struct WebSearch: Sendable {
  let query: String
  let terms: Set<String>
  let year: String?
  let seeds: [URL]
  let supplied: URL?
  let needsExample: Bool

  init(_ query: String, supplied: URL? = nil, requiresExample: Bool = false) {
    self.query = String(query.prefix(300))
    self.supplied = supplied.flatMap(WebCrawler.clean)
    let text = WebQuery.normalize(self.query)
    let ignore: Set<String> = [
      "cari", "tahu", "lalu", "buatkan", "sample", "code", "codenya", "contoh", "kode",
      "what", "new", "latest", "update", "updates", "the", "and", "find", "search", "web", "for",
      "terbaru", "whats", "https", "apple", "developer", "documentation", "highlights",
    ]
    terms = Set(
      text.split(whereSeparator: { !$0.isLetter }).map(String.init)
        .filter { $0.count >= 3 && !ignore.contains($0) }.prefix(12))
    year =
      text.firstMatch(of: #/20[0-9]{2}/#).map { String($0.output) }
      ?? text.firstMatch(of: #/wwdc\s*([0-9]{2})\b/#).map { "20" + $0.1 }
    needsExample =
      requiresExample
      || (text.contains("wwdc") && text.contains("swiftui") && text.contains("sample"))
    var roots = [
      "https://www.swift.org/blog/", "https://developer.apple.com/videos/",
      "https://developer.mozilla.org/en-US/", "https://en.wikipedia.org/wiki/Main_Page",
      "https://docs.github.com/en/",
    ]
    if text.contains("wwdc") || text.contains("swiftui") {
      let event = year.map { "wwdc\($0)/" } ?? ""
      roots.insert("https://developer.apple.com/videos/" + event, at: 0)
    }
    if terms == ["wwdc"], let year {
      roots.insert("https://developer.apple.com/wwdc\(year.suffix(2))/guides/highlights/", at: 0)
    }
    seeds = self.supplied.map { [$0] } ?? roots.compactMap { URL(string: $0) }
  }

  func score(_ value: String) -> Int {
    let lower = value.lowercased()
    return terms.reduce(0) { $0 + (lower.contains($1) ? 5 : 0) }
  }

  func rank(_ url: URL, _ title: String) -> Int {
    var points = score(title) * 2 + score(url.path)
    if let year, url.path.contains(year) || title.contains(year) { points += 4 }
    if title.localizedCaseInsensitiveContains("new in") { points += 3 }
    if ["developer.apple.com", "www.swift.org", "docs.github.com", "developer.mozilla.org"]
      .contains(url.host)
    {
      points += 1
    }
    return points
  }

  /// WWDC snippets often rely on types defined only in the presenter's project.
  /// Only carry across a simple modifier with enum arguments, never a web-supplied view body.
  static func scrollExample(_ code: String) -> String? {
    guard code.contains("ScrollView {"),
      let modifier = code.firstMatch(
        of: #/(?m)^\.[a-zA-Z]+\(\.[a-zA-Z]+(?:, [a-zA-Z]+: \.[a-zA-Z]+)*\)$/#)
    else { return nil }
    // The session predates the spelling in the iOS 27 release SDK.
    let call = String(modifier.output).replacingOccurrences(
      of: ".toolbarMinimizeBehavior(", with: ".toolbarMinimizationBehavior(")
    return """
      import SwiftUI

      struct SwiftUISample: View {
        var body: some View {
          NavigationStack {
            ScrollView {
              ForEach(0..<50) { index in
                Text("Item \\(index)").padding()
              }
            }
            \(call)
            .navigationTitle("Demo")
          }
        }
      }
      """
  }

  func hit(_ page: WebPage, _ url: URL) -> WebHit? {
    guard page.indexable else { return nil }
    let heading = page.title + " " + url.path
    var best = page.paragraphs.max { score($0) < score($1) } ?? ""
    if overview {
      let sessions = page.links.filter { $0.0.path.contains("/videos/play/wwdc") }
        .map { $0.1 }.filter { !$0.isEmpty }
      // Keep separate titles distinct and avoid treating generic session names as claims.
      let informative = sessions.filter {
        !$0.lowercased().hasPrefix("what") && $0.count >= 12 && $0.count <= 140
      }
      if !informative.isEmpty {
        best = String(
          (["Session topics:"] + informative.map { "- " + $0 }).joined(separator: "\n").prefix(1600)
        )
      }
    }
    // Prefer a short, annotated example that can stand on its own over a full app excerpt.
    func exampleRank(_ snippet: String) -> Int {
      var points = score(snippet) * 3
      if snippet.hasPrefix("//") { points += 3 }
      if snippet.contains("\n.") { points += 3 }
      if snippet.count < 250 { points += 2 }
      if snippet.contains("...") || snippet.contains("@main") { points -= 5 }
      return points
    }
    var code = page.examples.sorted { exampleRank($0) > exampleRank($1) }
      .prefix(needsExample ? 1 : 3).joined(separator: "\n")
    let demo = needsExample && url.host == "developer.apple.com" ? Self.scrollExample(code) : nil
    if let demo { code = "Adapted example for iOS 27:\n" + demo }
    guard !best.isEmpty || !code.isEmpty,
      supplied == url || relevant(url, title: page.title, excerpt: best + code)
    else { return nil }
    if needsExample {
      guard code.count > 40, !terms.contains("swiftui") || heading.lowercased().contains("swiftui"),
        !terms.contains("wwdc") || url.host == "developer.apple.com" || url == supplied
      else { return nil }
    }
    return WebHit(
      url: url, title: page.title, excerpt: best + "\n" + code.prefix(1500),
      fetched: Date(), standaloneExample: demo)
  }
}
