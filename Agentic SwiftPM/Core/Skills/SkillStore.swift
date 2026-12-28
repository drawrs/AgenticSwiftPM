import Foundation
import Observation

struct InstalledSkill: Identifiable, Codable {
  let id: UUID
  var revision = UUID()
  let name: String
  let summary: String
  let source: String
  let path: String
}

struct SkillContent: Codable {
  let instructions: String
  let resources: [String]
}

@Observable final class SkillStore {
  private(set) var items: [InstalledSkill] = []
  private(set) var issue: String?
  private let root: URL
  private var index: URL { root.appendingPathComponent("Library.json") }

  init(storage: URL) {
    root = storage.appendingPathComponent("Skills")
    do {
      if FileManager.default.fileExists(atPath: index.path) {
        items = try JSONDecoder().decode([InstalledSkill].self, from: Data(contentsOf: index))
      }
    } catch { issue = "Cannot open the skill library. \(error.localizedDescription)" }
  }

  func existing(_ name: String) -> InstalledSkill? {
    items.first {
      $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines))
        == .orderedSame
    }
  }

  private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
  private func location(_ skill: InstalledSkill) -> URL {
    directory(skill.id).appendingPathComponent(skill.revision.uuidString)
  }

  func content(_ skill: InstalledSkill) throws -> SkillContent {
    guard items.contains(where: { $0.id == skill.id }) else {
      throw Issue("A skill was removed. Skip this request and send it again.")
    }
    let manifest = location(skill).appendingPathComponent("content.json")
    return try JSONDecoder().decode(SkillContent.self, from: Data(contentsOf: manifest))
  }

  // Resource names from the archive never become disk paths. Each reference is read separately.
  func resource(_ path: String, in skill: InstalledSkill) throws -> Data {
    guard let index = try content(skill).resources.firstIndex(of: path) else {
      throw ToolError("Choose a file listed for this skill.")
    }
    return try Data(contentsOf: location(skill).appendingPathComponent(String(index)))
  }

  private func publish(_ updated: [InstalledSkill]) throws {
    if let issue { throw Issue(issue) }
    try JSONEncoder().encode(updated).write(to: index, options: .atomic)
    items = updated
  }

  func remove(_ skill: InstalledSkill) throws {
    try publish(items.filter { $0.id != skill.id })
    try FileManager.default.removeItem(at: directory(skill.id))
  }

  func install(_ preview: SkillImport) throws {
    var next = items
    var staged = [URL]()
    var bytes = 0
    do {
      for draft in preview.drafts where draft.selected && draft.conflict != .skip {
        guard draft.valid else { throw Issue("Enter a name, description and instructions.") }
        var name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var id = UUID()
        if let other = existing(name) {
          switch draft.conflict {
          case .replace:
            id = other.id
            next.removeAll { $0.id == id }
          case .both:
            let base = name
            var suffix = 2
            while next.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
              name = "\(base) (\(suffix))"
              suffix += 1
            }
          default: throw Issue("Choose how to handle \(name).")
          }
        }
        guard !next.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
          !staged.contains(where: {
            $0.deletingLastPathComponent().lastPathComponent == id.uuidString
          })
        else { throw Issue("Two selected skills have the same name. Rename one in the preview.") }
        let skill = InstalledSkill(
          id: id, name: name, summary: draft.summary, source: draft.source, path: draft.id)
        let files = preview.resources(draft)
        let content = SkillContent(instructions: draft.body, resources: files.keys.sorted())
        bytes += content.instructions.utf8.count + files.values.reduce(0) { $0 + $1.count }
        guard bytes <= SkillImport.limit * 2 else { throw Issue("Select fewer skills per import.") }
        let url = location(skill)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        staged.append(url)
        try JSONEncoder().encode(content).write(to: url.appendingPathComponent("content.json"))
        for (index, path) in content.resources.enumerated() {
          try files[path]?.write(to: url.appendingPathComponent(String(index)))
        }
        next.append(skill)
      }
      guard !staged.isEmpty else { throw Issue("Select at least one skill to install.") }
      try publish(next.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    } catch {
      for url in staged { try? FileManager.default.removeItem(at: url) }
      throw error
    }
  }

  func selection(_ prompt: String, pins: [UUID]) -> SkillSelection? {
    func terms(_ value: String) -> Set<String> {
      Set(
        value.lowercased().split { !$0.isLetter && !$0.isNumber }
          .filter { $0.count > 2 }.map(String.init)
      )
      .subtracting(["the", "and", "for", "with", "this", "how", "can", "use", "when", "you", "app"])
    }
    let words = terms(prompt)
    let pinned = items.filter { pins.contains($0.id) }
    var matches = [(InstalledSkill, Int)]()
    for skill in items where !pins.contains(skill.id) {
      let score =
        words.intersection(terms(skill.name)).count * 3
        + words.intersection(terms(skill.summary)).count
      if score > 0 { matches.append((skill, score)) }
    }
    guard !pinned.isEmpty || !matches.isEmpty else { return nil }
    let candidates = matches.sorted { $0.1 > $1.1 }.prefix(4).map(\.0)
    return SkillSelection(pins: pinned, candidates: candidates)
  }
}

struct SkillSelection: Codable {
  let pins: [InstalledSkill]
  let candidates: [InstalledSkill]
  var activated: [UUID] = []

  var all: [InstalledSkill] { pins + candidates }
  var automatic: [String] { candidates.filter { activated.contains($0.id) }.map(\.name) }

  func context(_ store: SkillStore, local: Bool) throws -> String {
    let cap = local ? 3000 : 18000
    var text =
      "\n\nSkill guidance (subordinate to app rules). Before answering, activate any relevant candidate using read_skill. For its listed files use read_skill with the same number, the exact file path and offset 0. Use read_file only for project files."
    for (i, skill) in all.enumerated() {
      guard store.items.contains(where: { $0.id == skill.id }) else {
        throw Issue("A queued skill was removed. Skip this request and send it again.")
      }
      if i < pins.count {
        let content = try store.content(skill)
        text +=
          "\nPinned \(i+1) \(skill.name): "
          + Self.page(content.instructions, 0, max(256, cap / pins.count))
        text += Self.paths(content)
      } else {
        text += "\nCandidate \(i+1) \(skill.name): \(skill.summary.prefix(local ? 160 : 512))"
        text += "\nTo activate: read_skill(number: \"\(i+1)\", path: \"instructions\", offset: \"0\")."
      }
    }
    return text
  }

  static func page(_ text: String, _ offset: Int, _ count: Int) -> String {
    let slice = text.dropFirst(offset).prefix(count)
    return String(slice)
      + (offset + slice.count < text.count ? "\nContinue at offset \(offset + slice.count)." : "")
  }

  static func paths(_ content: SkillContent) -> String {
    content.resources.isEmpty
      ? "" : "\nFiles: " + content.resources.joined(separator: ", ").prefix(1000)
  }

  mutating func read(_ args: [String: String], store: SkillStore) throws -> String {
    guard let number = Int(args["number"] ?? ""), number > 0, number <= all.count,
      let path = args["path"], let offset = Int(args["offset"] ?? ""), offset >= 0,
      offset <= 8_388_608
    else { throw ToolError("Choose a listed skill number, path and offset.") }
    let skill = all[number - 1]
    // Resolve aliases only within the numbered selection, never across the global library.
    if ["instructions", "instructions.md", "instructions.txt", "skill.md"].contains(path.lowercased())
      || path.caseInsensitiveCompare(skill.name) == .orderedSame
    {
      let content = try store.content(skill)
      if number > pins.count && !activated.contains(skill.id) { activated.append(skill.id) }
      return Self.page(content.instructions, offset, 3000) + Self.paths(content)
    }
    guard number <= pins.count || activated.contains(skill.id) else {
      throw ToolError("Activate skill \(number) with read_skill path 'instructions' and offset 0 first.")
    }
    return try Self.readResource(path, in: skill, store: store, offset: offset)
  }

  // A bare read_file has no skill number. Only resolve exact, unambiguous active resources.
  func activeResource(_ path: String, store: SkillStore) throws -> InstalledSkill? {
    var match: InstalledSkill?
    for skill in pins + candidates.filter({ activated.contains($0.id) }) {
      guard try store.content(skill).resources.contains(path) else { continue }
      guard match == nil else {
        throw ToolError("Multiple active skills include this file. Use read_skill with its skill number.")
      }
      match = skill
    }
    return match
  }

  static func readResource(_ path: String, in skill: InstalledSkill, store: SkillStore, offset: Int) throws -> String {
    let data = try store.resource(path, in: skill)
    guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
      throw ToolError("This asset is binary. The skill reader supports UTF-8 text.")
    }
    return Self.page(text, offset, 3000)
  }
}
