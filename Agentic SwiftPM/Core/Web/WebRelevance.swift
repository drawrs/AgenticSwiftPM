import Foundation

nonisolated extension WebSearch {
  var overview: Bool { terms.contains("wwdc") && terms.count == 1 && !needsExample }

  func relevant(_ url: URL, title: String, excerpt: String) -> Bool {
    let heading = WebQuery.normalize(title + " " + url.path)
    let body = WebQuery.normalize(excerpt)
    if let year {
      let years = heading.matches(of: #/\b20[0-9]{2}\b/#)
      if !years.isEmpty && !heading.contains(year) { return false }
      guard heading.contains(year) || body.contains(year) else { return false }
    }
    let content = heading + " " + body
    if terms.contains("wwdc") && !content.contains("wwdc") { return false }
    if overview {
      guard
        !url.path.contains("/videos/play/") || heading.contains("state of the union")
          || heading.contains("keynote")
      else { return false }
      return [
        "highlights", "overview", "recap", "announcements", "everything", "roundup", "keynote",
        "state of the union", "announced", "newsroom", "takeaways", "round-up",
      ].contains(where: heading.contains)
    }
    let topics = terms.subtracting(["wwdc"])
    return topics.isEmpty || topics.filter { content.contains($0) }.count >= min(2, topics.count)
  }

  func substantive(_ hit: WebHit) -> Bool {
    guard supplied == nil else { return true }
    guard relevant(hit.url, title: hit.title, excerpt: hit.excerpt) else { return false }
    if overview {
      let lower = hit.excerpt.lowercased()
      let areas = [
        "swift", "ios ", "xcode", "ipados", "macos", "watchos", "siri", "intelligence",
        "foundation models", "core ai", "visionos", "liquid glass", "tvos", "apple tv", "safari",
      ]
      return lower.count >= 120 && areas.filter { lower.contains($0) }.count >= 2
    }
    return hit.excerpt.count >= 40
  }

  static func official(_ url: URL) -> Bool {
    guard let host = url.host else { return false }
    return ["apple.com", "swift.org", "docs.github.com", "developer.mozilla.org"].contains {
      host == $0 || host.hasSuffix("." + $0)
    }
  }
}
