import Foundation
import ZIPFoundation

nonisolated struct GitHubSkillLink {
  let download: URL
  let path: String
  let file: Bool

  init(_ input: String) throws {
    let invalid = Issue("Paste a public GitHub repository, folder or Markdown link.")
    guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
      url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
      let host = url.host()?.lowercased(),
      ["github.com", "raw.githubusercontent.com"].contains(host)
    else { throw invalid }
    var parts = url.path().split(separator: "/").map { String($0).removingPercentEncoding ?? "" }
    guard parts.count >= 2, parts.allSatisfy({ SkillImport.safe($0) && !$0.contains("/") }) else {
      throw invalid
    }
    let owner = parts.removeFirst()
    var repo = parts.removeFirst()
    if repo.hasSuffix(".git") { repo.removeLast(4) }
    guard SkillImport.safe(repo) else { throw invalid }
    let kind =
      host == "raw.githubusercontent.com" ? "raw" : parts.isEmpty ? "repo" : parts.removeFirst()
    guard ["repo", "tree", "blob", "raw"].contains(kind) else { throw invalid }
    if parts.starts(with: ["refs", "heads"]) || parts.starts(with: ["refs", "tags"]) {
      parts.removeFirst(2)
    }
    guard kind == "repo" ? parts.isEmpty : !parts.isEmpty else { throw invalid }
    let ref = kind == "repo" ? "HEAD" : parts.removeFirst()
    path = parts.joined(separator: "/")
    file = kind == "blob" || kind == "raw"
    guard !file || path.lowercased().hasSuffix(".md") else { throw invalid }
    download = URL(string: "https://codeload.github.com")!.appending(
      components: owner, repo, "zip", ref)
  }
}

nonisolated struct SkillDraft: Identifiable {
  enum Conflict: String, CaseIterable {
    case ask = "Choose"
    case replace = "Replace"
    case both = "Keep Both"
    case skip = "Skip"
  }
  let id: String
  let source: String
  let body: String
  let linked: Set<String>
  var folder: String {
    guard let slash = id.lastIndex(of: "/") else { return "" }
    return String(id[...slash])
  }
  var name = ""
  var summary = ""
  var selected = false
  var conflict = Conflict.ask
  var standard: Bool { id.split(separator: "/").last?.lowercased() == "skill.md" }
  var valid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 100
      && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary.count <= 1024
      && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  init(path: String, source: String, text: String) {
    id = path
    self.source = source
    var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
      let end = lines.indices.dropFirst().first(where: {
        lines[$0].trimmingCharacters(in: .whitespaces) == "---"
      })
    {
      for i in 1..<end {
        let pair = lines[i].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2, pair[0] == "name" || pair[0] == "description" else { continue }
        var value = pair[1].trimmingCharacters(in: .whitespaces)
        if value.isEmpty || ["|", ">", ">-", "|-", ">+", "|+"].contains(value) {
          value = lines[(i + 1)..<end].prefix { $0.first?.isWhitespace == true || $0.isEmpty }
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        } else if value.count >= 2, value.first == value.last,
          value.first == "\"" || value.first == "'"
        {
          value = String(value.dropFirst().dropLast())
        }
        if pair[0] == "name" { name = value } else { summary = value }
      }
      lines.removeFirst(end + 1)
    }
    let instructions = lines.joined(separator: "\n")
    body = instructions
    // Some skills name adjacent guides in prose without using Markdown links.
    let guides = instructions.matches(of: #/(?:^|[\s`"'(])([\w-]+\.md)\b/#).map { String($0.1) }
      .filter { $0.lowercased() != "skill.md" }
    linked = Set(guides).union(
      instructions.matches(of: #/\]\(([^)\n]+)\)/#).compactMap { match in
        var path = String(match.1.prefix { $0 != "#" && $0 != "?" })
        if path.hasPrefix("./") { path.removeFirst(2) }
        path = path.removingPercentEncoding ?? path
        guard SkillImport.safe(path), !path.hasPrefix("scripts/"),
          !path.lowercased().hasSuffix("skill.md")
        else { return nil }
        return path
      })
  }
}

/// Files stay in bounded memory until the user confirms. Archive paths are never filesystem paths.
nonisolated struct SkillImport {
  static let limit = 24 * 1024 * 1024
  var drafts: [SkillDraft]
  let files: [String: Data]
  static func safe(_ path: String) -> Bool {
    !path.contains("\\") && !path.contains(":") && path.utf8.count <= 1024
      && path.rangeOfCharacter(from: .controlCharacters) == nil
      && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
        !$0.isEmpty && $0 != "." && $0 != ".."
      }
  }

  @concurrent static func local(_ url: URL) async throws -> Self {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var data = Data()
    while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
      try Task.checkCancellation()
      data.append(chunk)
      if data.count > limit { throw Issue("Choose a file under 24 MB.") }
    }
    let name = url.lastPathComponent

    if url.pathExtension.lowercased() == "zip" { return try unzip(data, source: name) }
    return try Self(files: [name: data], source: name, target: name)
  }

  @concurrent static func github(_ input: String) async throws -> Self {
    let link = try GitHubSkillLink(input)
    let (bytes, response) = try await URLSession.shared.bytes(from: link.download)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      response.url?.host() == "codeload.github.com"
    else {
      throw Issue(
        "GitHub couldn’t provide this public link. Check the address, retry later or import a ZIP.")
    }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else {
        throw Issue("Repository exceeds 24 MB. Import a smaller ZIP.")
      }
      data.append(byte)
    }
    // Use one snapshot for preview and install, even when the branch changes.
    return try unzip(data, source: link.download.absoluteString, link: link)
  }

  static func unzip(_ data: Data, source: String, link: GitHubSkillLink? = nil) throws -> Self {
    let archive = try ZIPFoundation.Archive(data: data, accessMode: .read)
    var seen = Set<String>()
    var files = [String: Data]()
    var total = 0
    for entry in archive {
      try Task.checkCancellation()
      var path = entry.path
      if entry.type == .directory && path.hasSuffix("/") { path.removeLast() }
      guard safe(path), entry.type != .symlink, seen.count < 4096,
        seen.insert(path.lowercased()).inserted
      else {
        throw Issue("Unsafe, duplicate or excessive ZIP entries. Check \(path.prefix(120)).")
      }
      guard entry.type == .file else { continue }
      if let link {
        path = String(path.drop(while: { $0 != "/" }).dropFirst())
        if !link.file && !link.path.isEmpty && !path.hasPrefix(link.path + "/") { continue }
        if link.file, let slash = link.path.lastIndex(of: "/"), !path.hasPrefix(link.path[...slash])
        {
          continue
        }
      }
      let components = path.split(separator: "/")
      guard !components.contains("__MACOSX"), !components.contains(".git"),
        components.last?.hasPrefix(".") == false
      else { continue }
      let size = 8 * 1024 * 1024
      guard entry.uncompressedSize <= size, safe(path) else {
        throw Issue("Invalid or oversized ZIP entry.")
      }
      var content = Data()
      let crc = try archive.extract(entry) { chunk in
        total += chunk.count
        guard total <= limit * 2, content.count + chunk.count <= size else {
          throw Issue("ZIP expands beyond the limit.")
        }
        content.append(chunk)
      }
      guard content.count == entry.uncompressedSize, crc == entry.checksum else {
        throw Issue("Corrupt ZIP file.")
      }
      files[path] = content
    }
    return try Self(files: files, source: source, target: link?.file == true ? link?.path : nil)
  }

  init(files: [String: Data], source: String, target: String? = nil) throws {
    self.files = files
    drafts = []
    for path in files.keys.sorted()
    where path.lowercased().hasSuffix(".md") && (target == nil || target == path) {
      guard let data = files[path], data.count <= 1_048_576,
        let text = String(data: data, encoding: .utf8)
      else { continue }
      var draft = SkillDraft(path: path, source: source, text: text)
      draft.selected = target != nil
      drafts.append(draft)
    }
    guard !drafts.isEmpty else {
      throw Issue(
        "No UTF-8 Markdown files up to 1 MB found. Check the path or choose another file.")
    }
    drafts.sort { $0.standard && !$1.standard }
    if drafts.filter(\.standard).count == 1 { drafts[0].selected = true }
  }

  func resources(_ draft: SkillDraft) -> [String: Data] {
    let folder = draft.folder
    var result = [String: Data]()
    for (path, data) in files where path.hasPrefix(folder) {
      let relative = String(path.dropFirst(folder.count))
      if relative.hasPrefix("references/") || relative.hasPrefix("assets/")
        || (!relative.contains("/") && draft.linked.contains(relative))
      {
        result[relative] = data
      }
    }
    return result
  }
}
