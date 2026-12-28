import Foundation

nonisolated struct WebQuery: Sendable {
  enum Intent: Sendable {
    case general, technical, research
    var route: [SearchProvider] {
      switch self {
      case .general: [.you, .exa, .tavily]
      case .technical: [.exa, .you, .tavily]
      case .research: [.tavily, .exa, .you]
      }
    }
  }
  let intent: Intent
  let keywords: String
  let example: Bool
  let supplied: URL?
  var key: String { "\(intent)-\(example)-\(supplied?.absoluteString ?? keywords.lowercased())" }
  var request: WebSearch { WebSearch(keywords, supplied: supplied, requiresExample: example) }

  // Never send model-generated terms that did not occur in the user's own public question.
  init?(_ prompt: String, refinement: String? = nil, supplied: URL? = nil) {
    self.supplied = supplied
    let lower = prompt.lowercased()
    let research = [
      "deep research", "in depth", "in-depth", "mendalam", "multiple sources", "beberapa sumber",
    ].contains(where: lower.contains)
    example = ["sample", "example", "contoh", "buatkan kode", "write code"].contains(
      where: lower.contains)
    let tech =
      example
      || lower.range(
        of:
          #"\b(swiftui|swift|xcode|api|sdk|code|kode|coding|python|javascript|programming|documentation|dokumentasi)\b"#,
        options: .regularExpression) != nil
    intent = research ? .research : tech ? .technical : .general
    if let supplied {
      keywords = supplied.host ?? "URL"
      return
    }
    let first = String(prompt.prefix(500).prefix { !$0.isNewline })
    guard !first.contains(where: { "@{};=/\\\u{60}".contains($0) }),
      first.range(
        of:
          #"(?i)\b(password|secret|token|credential|api[ _-]?key|bearer|alamat|sandi|email|private|keychain|passwords|passphrase|credentials|confidential|rahasia|authorization|cookie|func|import|struct|class|let|var|username|phone|address|nomor|nama|school|sekolah)\b|[0-9]{5,}|\S+\.swift\b|[a-zA-Z0-9_-]{32,}"#,
        options: .regularExpression) == nil
    else { return nil }
    guard
      first.range(
        of: #"\b\d{1,3}(?:\.\d{1,3}){3}\b|(?:\d[ .-]?){7,}|(?:[A-Za-z0-9]+-){3,}[A-Za-z0-9]+"#,
        options: .regularExpression) == nil
    else { return nil }
    let stop: Set<String> = [
      "in", "secara", "untuk", "on", "of", "from", "is", "at", "to", "an", "whats", "what", "new",
      "are", "can", "you", "please", "how", "the", "and", "for", "latest", "tell", "about", "show",
      "web", "search", "online", "browse", "find", "look", "up", "internet", "deep", "research",
      "sample", "code", "example", "write", "give", "with", "cari", "tahu", "update", "updates",
      "apa", "yang", "baru", "terbaru", "di", "buatkan", "buat", "tolong", "lalu", "contoh",
      "kodenya", "codenya", "kode", "dan", "dari", "tentang", "riset", "mendalam", "beberapa",
      "sumber", "ini", "dengan", "saya", "bandingkan", "compare",
    ]
    let normalized = Self.normalize(first)
    let tokens = normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    var words = [String]()
    let requested = refinement.map {
      Set(
        Self.normalize($0).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }
    for word in tokens where word.count >= 2 && word.count <= 26 && !stop.contains(word) {
      if word.allSatisfy(\.isNumber) && word.count != 4 { continue }
      if let requested, !requested.contains(word), word != "wwdc", !word.hasPrefix("20") {
        continue
      }
      if !words.contains(word) { words.append(word) }
      if words.count == 10 { break }
    }
    guard !words.isEmpty else { return nil }
    if words.contains("wwdc") {
      words.append(tech ? "Apple Developer" : "highlights Apple")
    } else if tech {
      words.append("documentation")
    }
    keywords = words.joined(separator: " ")
  }

  static func normalize(_ text: String) -> String {
    text.lowercased().replacingOccurrences(
      of: #"\bwwdc\s*(?:20)?([0-9]{2})\b"#,
      with: "wwdc 20$1", options: .regularExpression)
  }
}
