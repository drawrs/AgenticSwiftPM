import Foundation
import ZIPFoundation

extension Checks {
  static func skillChecks(_ root: URL, storage: URL, port: String) async throws {
    func zip(_ files: [(String, String)]) throws -> Data {
      let archive = try ZIPFoundation.Archive(accessMode: .create)
      for (path, text) in files {
        let bytes = Data(text.utf8)
        try archive.addEntry(
          with: path, type: .file, uncompressedSize: Int64(bytes.count),
          compressionMethod: .deflate
        ) { offset, count in
          bytes.subdata(in: Int(offset)..<(Int(offset) + count))
        }
      }
      return archive.data!
    }
    let fixture = try zip([
      ("demo-main/ui/SKILL.md", "---\nname: SwiftUI\ndescription: Layout\n---\nPinBody"),
      (
        "demo-main/a/SKILL.md",
        "---\nname: Accessibility\ndescription: >\n  VoiceOver help\n---\nAutoBody"
      ),
      ("demo-main/a/references/example.md", "Detailed guidance"),
      ("demo-main/a/assets/template.swift", "template"),
      ("demo-main/a/scripts/run.py", "no"),
      ("demo-main/README.md", "NeverShare"),
    ])
    for (address, count) in [
      ("github.com/user/demo", 4), ("github.com/user/demo/tree/main/a", 2),
      ("github.com/user/demo/blob/main/a/SKILL.md", 1),
      ("raw.githubusercontent.com/user/demo/refs/heads/main/a/SKILL.md", 1),
    ] {
      let link = try GitHubSkillLink("https://" + address)
      let batch = try SkillImport.unzip(fixture, source: address, link: link)
      try require(
        batch.drafts.count == count && batch.resources(batch.drafts[0]).count == 2,
        "GitHub selection " + address)
    }
    for bad in [
      Data("broken".utf8), try zip([("../bad.md", "oops")]),
      try zip([("SKILL.md", "first"), ("skill.md", "second")]),
    ] {
      try require((try? SkillImport.unzip(bad, source: "bad")) == nil, "reject invalid ZIP")
    }
    let sibling = try SkillImport.unzip(
      try zip([
        ("pack/SKILL.md", "[Guide](./Guide.md) and NOTES.md."), ("pack/Guide.md", "help"),
        ("pack/NOTES.md", "notes"),
        ("pack/other.md", "private"),
      ]), source: "pack.zip")
    try require(
      sibling.resources(sibling.drafts[0]) == [
        "Guide.md": Data("help".utf8), "NOTES.md": Data("notes".utf8),
      ],
      "only referenced siblings are included")
    let store = SkillStore(storage: storage)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    let file = storage.appendingPathComponent("notes.md")
    try Data("Private instructions".utf8).write(to: file)
    var plain = try await SkillImport.local(file)
    try require((try? store.install(plain)) == nil, "plain Markdown needs metadata")
    plain.drafts[0].name = "NeverShare"
    plain.drafts[0].summary = "Database"
    try store.install(plain)
    var batch = try SkillImport.unzip(fixture, source: "test.zip")
    for i in batch.drafts.indices { batch.drafts[i].selected = batch.drafts[i].standard }
    try store.install(batch)
    try require(
      SkillStore(storage: storage).items.count == 3, "global skill library survives restart")
    let pin = store.existing("SwiftUI")!
    let space = Workspace(root, access: Access(root), storage: storage, skills: store)
    try await space.load()
    let chat = space.chats[0]
    chat.data.skillPins = [pin.id]
    chat.data.mode = .ask
    chat.data.draft = "Help with VoiceOver"
    let service = Provider(
      custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "skill-check")
    try require(space.enqueue(chat, provider: service), "enqueue hybrid skill request")
    await space.job?.value
    try require(
      chat.data.entries.last?.automaticSkills == ["Accessibility"]
        && chat.data.entries.last?.text == "Used reference",
      "activate skill and read reference \(space.paused ?? "")")
    chat.data.draft = "Change color"
    try require(space.enqueue(chat, provider: service), "follow up with pin")
    await space.job?.value
    try require(
      chat.data.entries.last?.text == "Only the pin"
        && chat.data.entries.last?.automaticSkills == nil,
      "automatic activation expires")
    let reopened = Workspace(root, access: Access(root), storage: storage)
    try await reopened.load()
    try require(
      reopened.chats[0].data.skillPins == [pin.id] && reopened.newChat().data.skillPins == nil,
      "pins persist in one chat")
    var pending = store.selection("VoiceOver", pins: [pin.id])!
    let reference = "references/example.md"
    try require(try pending.activeResource(reference, store: store) == nil,
      "read_file cannot open unactivated candidate resources")
    for alias in ["instructions", "SKILL.md", "instructions.md", "instructions.txt", "accessibility"] {
      var selection = pending
      let value = try selection.read(["number": "2", "path": alias, "offset": "0"], store: store)
      try require(value.contains("AutoBody") && selection.automatic == ["Accessibility"],
        "activate using \(alias)")
      try require(try selection.read(["number": "2", "path": reference, "offset": "0"], store: store)
        == "Detailed guidance", "numbered reference read after \(alias)")
    }
    try require((try? pending.read(["number": "2", "path": "NeverShare", "offset": "0"],
      store: store)) == nil && pending.activated.isEmpty, "unlisted name cannot activate a skill")
    let accessibility = store.existing("Accessibility")!
    let pinned = store.selection("", pins: [accessibility.id])!
    let request = Request(chat: chat.id, prompt: "Test", mode: .agent, provider: service,
      attachments: [], skills: pinned)
    space.current = request
    let fromSkill = try await space.tool("read_file", ["path": reference], request.id)
    try require(fromSkill == "Detailed guidance" && space.seen[reference] == nil,
      "pinned reference is readable without granting project edit access")
    let reads = ToolRun(limit: nil)
    for _ in 1...2 {
      _ = try await space.tool("read_file", ["path": reference], request.id, skillReads: reads)
    }
    _ = try await space.tool(
      "read_skill", ["number": "1", "path": "instructions", "offset": "0"], request.id,
      skillReads: reads)
    do {
      _ = try await space.tool("read_file", ["path": reference], request.id, skillReads: reads)
      throw Issue("A third read of the same skill page was not stopped")
    } catch let repeated as RepeatedSkillRead {
      try require(repeated.excerpt == "Detailed guidance", "third identical skill read stops the loop")
    }
    let projectFolder = root.appendingPathComponent("references")
    try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: projectFolder) }
    try Data("Project copy".utf8).write(to: root.appendingPathComponent(reference))
    await space.refresh()
    try require(try await space.tool("read_file", ["path": reference], request.id) == "Project copy",
      "a project file wins a path collision")
    space.current = nil
    try require(
      (try? pending.read(
        ["number": "2", "path": "references/example.md", "offset": "0"], store: store)) == nil,
      "candidate resource blocked before activation")
    try require(
      (try? pending.read(["number": "1", "path": "../a/SKILL.md", "offset": "0"], store: store))
        == nil,
      "no cross-skill access")
    try require(
      (try? store.install(batch)) == nil && store.items.count == 3, "no silent replacements")
    for i in batch.drafts.indices {
      batch.drafts[i].conflict = batch.drafts[i].name == "SwiftUI" ? .replace : .skip
    }
    try store.install(batch)
    let replaced = store.existing("SwiftUI")!
    try require(
      pin.id == replaced.id && pin.revision != replaced.revision && store.items.count == 3,
      "replace preserves identity and skip preserves library")
    try require(
      try pending.context(store, local: true).contains("PinBody"), "old revision still readable")
    for i in batch.drafts.indices { batch.drafts[i].conflict = .both }
    try store.install(batch)
    try require(store.items.count == 5 && store.existing("SwiftUI (2)") != nil, "keep both")
    let both = store.selection("", pins: [accessibility.id, store.existing("Accessibility (2)")!.id])!
    do {
      _ = try both.activeResource(reference, store: store)
      throw Issue("Ambiguous skill reference accepted")
    } catch is ToolError {}
    try store.remove(replaced)
    try require(
      (try? pending.context(store, local: true)) == nil, "removed skill stops queued request")
  }
}
