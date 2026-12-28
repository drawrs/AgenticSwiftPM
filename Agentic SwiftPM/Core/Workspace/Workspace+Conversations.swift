import SwiftUI

extension Workspace {
  func latestChange(in chat: Conversation) -> UUID? {
    let runs = Set(history.map(\.run))
    return chat.data.entries.last {
      $0.role == "assistant" && $0.run != current?.id && $0.run.map(runs.contains) == true
    }?.id
  }

  func handOff(chat: Conversation? = nil, entry: UUID? = nil,
               open: (URL) async throws -> Bool) async throws {
    guard !openingProject else { return }
    openingProject = true
    defer { openingProject = false }
    let checkpoint = history.last?.id
    chat?.clearRun()
    for doc in tabs where doc.dirty { try await save(doc) }
    guard !tabs.contains(where: \.dirty) else {
      throw Issue("Your edits changed while saving. Tap Run again.")
    }
    guard try await open(disk.root) else {
      throw Issue("Couldn’t open the project. Check that Swift Playgrounds is installed and try Run again.")
    }
    if let chat, let entry, chats.contains(where: { $0 === chat }),
      history.last?.id == checkpoint, latestChange(in: chat) == entry {
      chat.pendingRun = entry
    }
  }

  @discardableResult
  func prepareReport(_ report: RunReport, in chat: Conversation, separate: Bool = false) -> Conversation? {
    guard chat.pendingRun != nil, separate || !chat.hasDraft else { return nil }
    let target: Conversation
    if separate {
      target = newChat(Transcript(draft: report.draft, mode: report.mode,
        provider: chat.data.provider, lastAddress: chat.data.lastAddress))
    } else {
      target = chat
      target.data.mode = report.mode
      target.data.draft = report.draft
      persist()
    }
    chat.clearRun()
    return target
  }

  func loadArchive() throws {
    guard FileManager.default.fileExists(atPath: archive.path) else { return }
    let snapshot = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: archive))
    guard snapshot.version == 1, !snapshot.chats.isEmpty else {
      throw Issue("Unsupported project history.")
    }
    chats = snapshot.chats.map { Conversation($0) }
    for chat in chats {
      chat.data.skillPins?.removeAll { id in !skills.items.contains { $0.id == id } }
    }
    waiting = snapshot.waiting
    current = snapshot.active
    needsRecovery = current != nil || !waiting.isEmpty
  }

  @discardableResult func persist() -> Bool {
    do {
      let snapshot = Archive(chats: chats.map(\.data), waiting: waiting, active: current)
      try FileManager.default.createDirectory(
        at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(snapshot).write(
        to: archive, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    } catch {
      self.error = "Could not save project history. \(error.localizedDescription)"
      return false
    }
  }

  func newChat(_ data: Transcript = Transcript()) -> Conversation {
    let chat = Conversation(data)
    chats.insert(chat, at: 0)
    persist()
    return chat
  }
  func branch(_ chat: Conversation, from entry: Entry) -> Conversation {
    var copy = chat.data
    var prefix = copy.entries.prefix { $0.id != entry.id }
    if entry.role != "user", let index = prefix.lastIndex(where: { $0.role == "user" }) {
      prefix = prefix[..<index]
    }
    guard prefix.endIndex < copy.entries.count else { return chat }
    let source = copy.entries[prefix.endIndex]
    // Retrying an approved change must go back through diagnosis, never replay a Build.
    if let proposalID = source.appliesTo,
      let proposal = prefix.first(where: { $0.id == proposalID }),
      let diagnostic = prefix.first(where: { $0.run == proposal.run && $0.role == "user" })
    {
      return branch(chat, from: diagnostic)
    }
    copy.pendingPlan = nil
    copy.entries = Array(prefix)
    copy.id = UUID()
    copy.title = "Copy of " + String(copy.title.prefix(48))
    copy.draft = ""
    if let planID = source.planID, let plan = prefix.first(where: { $0.id == planID }) {
      copy.prepareBuild(plan, editing: entry.role == "user")
    } else {
      copy.draft = source.text
      copy.mode = source.mode ?? copy.mode
    }
    copy.attachments = source.attachments ?? []
    copy.archived = false
    copy.finished = false
    copy.updated = Date()
    return newChat(copy)
  }
  func pendingWork(_ chat: Conversation) -> Bool {
    current?.chat == chat.id || waiting.contains { $0.chat == chat.id }
  }
  func deleteChat(_ chat: Conversation) {
    guard !pendingWork(chat) else { return }
    let pictures = (chat.data.attachments + chat.data.entries.flatMap { $0.attachments ?? [] })
      .compactMap(\.image)
    chats.removeAll { $0.id == chat.id }
    if chats.isEmpty { chats.append(Conversation()) }
    if persist() { discardPictures(pictures) }
  }
  func label(_ run: UUID) -> String {
    for chat in chats {
      if let item = chat.data.entries.first(where: { $0.run == run && $0.role == "user" }) {
        return String(item.text.prefix(72))
      }
    }
    return "Task " + run.uuidString.prefix(8)
  }
}
