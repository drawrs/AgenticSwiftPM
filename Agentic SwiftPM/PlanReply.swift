import Foundation

struct PlanQuestion: Codable, Identifiable {
  struct Option: Codable, Identifiable {
    let id: String
    let label: String
  }
  let id: String
  let prompt: String
  let options: [Option]
  let recommended: String?

  var valid: Bool {
    !id.isBlank && !prompt.isBlank && !options.isEmpty
      && Set(options.map(\.id)).count == options.count
      && options.allSatisfy { !$0.id.isBlank && !$0.label.isBlank }
      && (recommended == nil || options.contains { $0.id == recommended })
  }
}

private extension String {
  var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum PlanReply: Codable {
  case questions([PlanQuestion])
  case plan(String)

  var isFinished: Bool { if case .plan = self { return true } else { return false } }

  static let instruction = """
    Read only. Investigate the request. After using tools, return exactly one JSON object.
    When a decision matters, ask focused questions together. Example:
    {"type":"questions","questions":[{"id":"q1","prompt":"Where should notes live?","options":[{"id":"a","label":"On this device"},{"id":"b","label":"In iCloud"}],"recommended":"a"}]}
    Use unique string IDs, short choices and optional recommended option ID. The app adds custom input.
    Use submitted answers. New instructions replace unanswered questions. When ready, return
    {"type":"plan","markdown":"..."} with the actual ordered implementation and verification steps.
    Never put questions awaiting an answer in a finished plan. No text outside the JSON.
    """

  static func parse(_ text: String) -> Self? {
    struct Response: Decodable {
      let type: String
      let questions: [PlanQuestion]?
      let markdown: String?
    }
    var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if (body.hasPrefix("```json\n") || body.hasPrefix("```\n")), body.hasSuffix("\n```") {
      body = body.components(separatedBy: "\n").dropFirst().dropLast().joined(separator: "\n")
    }
    guard let value = try? JSONDecoder().decode(Response.self, from: Data(body.utf8)) else { return nil }
    switch (value.type, value.questions, value.markdown) {
    case ("questions", let items?, nil) where !items.isEmpty && items.allSatisfy(\.valid)
      && Set(items.map(\.id)).count == items.count:
      return .questions(items)
    case ("plan", nil, let markdown?) where !markdown.isBlank:
      return .plan(markdown)
    default: return nil
    }
  }
}

struct PendingPlanQuestions: Codable, Identifiable, Equatable {
  enum Answer: Codable, Equatable {
    case choice(String)
    case custom(String)
  }
  let id: UUID // Assistant entry that owns this set.
  var step = 0
  var collapsed = false
  var answers: [String: Answer] = [:]

  func answer(for question: PlanQuestion) -> String? {
    switch answers[question.id] {
    case .choice(let id): return question.options.first { $0.id == id }?.label
    case .custom(let text): return text.isBlank ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
    case nil: return nil
    }
  }

  func message(for items: [PlanQuestion]) -> String? {
    guard !items.isEmpty, step == items.count - 1 else { return nil }
    var pairs: [String] = []
    for question in items {
      guard let value = answer(for: question) else { return nil }
      pairs.append("\(question.prompt)\n\(value)")
    }
    return pairs.joined(separator: "\n\n")
  }
}

extension Transcript {
  var pendingItems: [PlanQuestion]? {
    guard let pending = pendingPlan,
      case .questions(let items) = entries.last(where: { $0.id == pending.id })?.planReply,
      items.indices.contains(pending.step)
    else { return nil }
    return items
  }

  mutating func finishPlan(run: UUID, superseded: Bool) {
    guard let index = entries.lastIndex(where: { $0.run == run && $0.role == "assistant" }),
      let reply = PlanReply.parse(entries[index].text)
    else { return }
    entries[index].planReply = reply
    switch reply {
    case .questions(let items):
      entries[index].text = items.map(\.prompt).joined(separator: "\n\n")
      if !superseded { pendingPlan = PendingPlanQuestions(id: entries[index].id) }
    case .plan(let markdown):
      entries[index].text = markdown
    }
  }
}
