import Foundation

extension Checks {
  static func questions(_ root: URL, storage: URL, provider: Provider) async throws {
    let item = #"{"id":"x","prompt":"Pick","options":[{"id":"a","label":"A"}],"recommended":"a"}"#
    let single = #"{"type":"questions","questions":[\#(item)]}"#
    guard case .questions(let one) = PlanReply.parse(single), one.count == 1 else {
      throw Issue("Single question not recognized")
    }
    for invalid in [
      "Just text?", String(single.dropLast()), #"{"type":"plan","markdown":" "}"#,
      single.replacingOccurrences(of: item, with: item + "," + item),
      single.replacingOccurrences(of: #""recommended":"a""#, with: #""recommended":"b""#),
      single.replacingOccurrences(of: #""prompt":"Pick""#, with: #""prompt":" ""#),
    ] {
      try require(PlanReply.parse(invalid) == nil, "reject invalid Plan reply")
    }
    var service = provider
    service.model = "questions"
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    chat.data.mode = .plan
    chat.data.draft = "Start planning"
    try require(space.enqueue(chat, provider: service), "queue Plan interview")
    await space.job?.value
    guard var pending = chat.data.pendingPlan, let items = chat.data.pendingItems,
      items.count == 2 else { throw Issue("Missing Plan questions") }
    try require(space.current == nil && pending.answers.isEmpty, "questions release queue without defaults")
    pending.answers["db"] = .choice("a")
    pending.step = 1
    pending.answers["ui"] = .custom("  ")
    try require(pending.message(for: items) == nil, "reject blank custom answer")
    pending.answers["ui"] = .custom("Blue")
    pending.step = 0
    pending.answers["db"] = .choice("b")
    try require(pending.message(for: items) == nil, "no early submission after Back")
    pending.step = 1
    pending.collapsed = true
    chat.data.pendingPlan = pending
    try require(space.persist(), "save collapsed questions")
    // Use a file as the parent directory so this isolated archive cannot be written.
    let blocked = Workspace(root, access: Access(root), storage: space.archive)
    let blockedChat = blocked.chats[0]
    blockedChat.data = chat.data
    blockedChat.data.draft = "Change direction"
    try require(!blocked.enqueue(blockedChat, provider: service)
      && blockedChat.data.pendingPlan == pending && blocked.waiting.isEmpty,
      "failed save keeps questions and draft")
    try require(!blocked.enqueue(blockedChat, provider: service, answering: pending.id)
      && blockedChat.data.pendingPlan == pending && blocked.waiting.isEmpty,
      "failed save keeps answers")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try await restored.load()
    let target = restored.chats[0]
    try require(target.data.pendingPlan == pending, "restore Plan progress")
    let card = target.planBinding(for: pending)
    card.wrappedValue.collapsed = false
    try require(target.data.pendingPlan?.collapsed == false, "card edits reach the active questions")
    target.data.draft = "private draft"
    target.data.attachments = [Attachment(path: "Secrets.swift")]
    target.data.mode = .agent
    try require(!restored.enqueue(target, provider: Provider(), answering: pending.id)
      && target.data.pendingPlan != nil, "consent protects pending answers")
    try require(restored.enqueue(target, provider: service, answering: pending.id)
      && !restored.enqueue(target, provider: service, answering: pending.id), "send answers once")
    try require(card.wrappedValue.answers == pending.answers, "dismissed card can still read answers")
    card.wrappedValue.answers.removeAll()
    try require(target.data.pendingPlan == nil, "late edits cannot restore submitted questions")
    await restored.job?.value
    try require(target.data.entries.last?.planReply?.isFinished == true
      && target.data.entries.last?.text == "Build locally."
      && target.data.draft == "private draft" && target.data.attachments.count == 1,
      "Plan answers preserve draft and yield Markdown")
    for collapsed in [false, true] {
      target.data.mode = .plan
      target.data.attachments = []
      target.data.draft = "Start planning"
      _ = restored.enqueue(target, provider: service)
      await restored.job?.value
      target.data.pendingPlan?.collapsed = collapsed
      let replacement = target.data.pendingPlan
      try require(replacement != nil && card.wrappedValue.id == pending.id, "old card stays on its questions")
      card.wrappedValue.collapsed = !collapsed
      try require(target.data.pendingPlan == replacement, "old card cannot edit new questions")
      target.data.draft = "Change direction"
      try require(restored.enqueue(target, provider: service) && target.data.pendingPlan == nil,
        "new instructions replace pending questions")
      await restored.job?.value
      try require(target.data.entries.last?.text == "A plain reply"
        && target.data.entries.last?.planReply == nil, "plain text has no Plan controls")
    }
  }

  static func planControls() throws {
    func question(_ extra: String) -> PlanQuestion? {
      guard case .questions(let items) = PlanReply.parse(
        #"{"type":"questions","questions":[{"id":"q","prompt":"P",\#(extra)}]}"#) else { return nil }
      return items.first
    }
    try require(question(#""control":"range","minimum":9,"maximum":3,"options":[]"#) == nil,
      "reject broken range")
    let pair = #""options":[{"id":"a","label":"Add"},{"id":"b","label":"Times"}]"#
    guard let range = question(#""control":"range","minimum":3,"maximum":9,"options":[]"#),
      let multi = question(#""control":"multi","# + pair), let unknown = question(#""control":"dial","# + pair)
    else { throw Issue("Missing setting controls") }
    var pending = PendingPlanQuestions(id: UUID())
    pending.answers["q"] = .number(10)
    try require(pending.answer(for: range) == nil, "range rejects outside values")
    pending.answers["q"] = .number(9)
    try require(pending.answer(for: range) == "9", "range answer")
    pending.answers["q"] = .multiple(["b", "a"])
    try require(pending.answer(for: multi) == "Add, Times" && pending.answer(for: unknown) == nil,
      "several choices only where allowed")
    pending.answers["q"] = .multiple([])
    try require(pending.answer(for: multi) == nil, "at least one choice")
    pending.answers["q"] = .choice("a")
    try require(pending.answer(for: unknown) == "Add", "unknown control falls back to choices")
    pending.answers["q"] = .number(9)
    let saved = try JSONDecoder().decode(PendingPlanQuestions.self, from: JSONEncoder().encode(pending))
    try require(saved == pending && saved.message(for: [range]) == "P\n9", "number answer survives saving and is sent")
  }

  static func selectedPlan(_ root: URL, storage: URL, port: String) async throws {
    let service = Provider(custom: true, base: "http://127.0.0.1:" + port + "/v1", model: "selected-plan")
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    let blue = Entry(role: "assistant", text: "Make it blue.", planReply: .plan("Make it blue."), mode: .plan)
    let red = Entry(role: "assistant", text: "Make it red.", planReply: .plan("Make it red."), mode: .plan)
    chat.data.entries = [Entry(role: "user", text: "Pick a color"), blue]
    chat.data.prepareBuild(blue)
    space.foreground = false
    try require(space.enqueue(chat, provider: service), "queue selected plan")
    chat.data.entries.append(red)
    try require(space.persist(), "save queue after another plan arrives")
    let restored = Workspace(root, access: Access(root), storage: storage)
    try await restored.load()
    try require(restored.waiting.first?.planID == blue.id, "restore selected plan ID")
    restored.resumeQueue()
    await restored.job?.value
    let target = restored.chats[0]
    guard let reply = target.data.entries.last, reply.text == "Blue selected",
      let action = target.data.entries.last(where: { $0.role == "user" }) else {
      throw Issue("Wrong plan after reload")
    }
    try require(action.planID == blue.id && action.text == "Build this plan",
      "older plan appears once in request and chat shows only the action")
    let copy = restored.branch(target, from: reply)
    try require(copy.data.draftPlanID == blue.id, "retry keeps selected plan")
    copy.data.draft = "Do something else"
    try require(copy.data.draftPlanID == nil, "editing the retry clears the selection")
    let edit = restored.branch(target, from: action)
    try require(edit.data.draft.contains(blue.text), "editing opens the selected plan")
    target.data.entries += (1...10).map { Entry(role: "user", text: "Follow-up \($0)") }
    target.data.prepareBuild(blue)
    try require(restored.enqueue(target, provider: service), "queue plan outside recent history")
    await restored.job?.value
    try require(target.data.entries.last?.text == "Blue selected", "old plan survives history limit")
    target.data.prepareBuild(red)
    target.data.entries.removeAll { $0.id == red.id }
    try require(!restored.enqueue(target, provider: service), "missing plan cannot build a different plan")
  }
}
