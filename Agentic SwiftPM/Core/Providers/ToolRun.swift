import Foundation
import FoundationModels

/// State shared between a running session and its tool calls.
final class ToolRun {
  /// The longest result an Apple model can take. Nil for web services, which have more room and
  /// save their progress as messages instead of in `done`.
  let limit: Int?
  weak var session: LanguageModelSession?
  /// Finished tool calls, saved with the task so it can carry on after an interruption. The
  /// session's own transcript only records a group of calls once all of them are done.
  var done = [History.Entry]()
  private var skillReads = [[String: String]: Int]()

  /// Count identical pages within this reply only. Different offsets are independent.
  func repeatedSkillRead(_ arguments: [String: String]) -> Bool {
    skillReads[arguments, default: 0] += 1
    return skillReads[arguments, default: 0] >= 3
  }

  /// Every reply with tool calls so far, as the service sent it.
  var replies = [JSON]()
  /// The first problem that ends the task. Calls after it must not run.
  private(set) var failure: Error?
  private(set) var next = 0
  private var group: String?
  private var unclaimed = [History.ToolCall?]()

  init(limit: Int?) { self.limit = limit }

  /// The session starts all calls of one reply together, in any order. This finds the place the
  /// model gave a call, so edits that build on each other can run in turn.
  func claim(_ name: String, _ args: [String: String]) -> Int {
    let calls = session?.transcript.reversed().lazy.compactMap { entry -> History.ToolCalls? in
      if case .toolCalls(let calls) = entry { calls } else { nil }
    }.first
    if let calls, calls.id != group {
      group = calls.id
      unclaimed = calls.map { $0 }
      next = 0
    }
    // Every call takes exactly one place, even if its arguments can't be matched.
    let place = unclaimed.firstIndex { call in
      call?.toolName == name && args.allSatisfy { field, value in
        (try? call?.arguments.value(String.self, forProperty: field)) == value
      }
    } ?? unclaimed.firstIndex { $0 != nil } ?? next
    if unclaimed.indices.contains(place) { unclaimed[place] = nil }
    return place
  }

  /// Services get their own replies back exactly as they sent them. ChatGPT requires this for its
  /// sealed reasoning, and a session would reformat the rest. Replies are matched by order, since
  /// a service may use a call ID again.
  func restoring(_ messages: [JSON]) throws -> [JSON] {
    var result = messages
    let places = result.indices.filter { result[$0]["tool_calls"] != nil }
    guard places.count == replies.count else { throw Issue("Could not continue this task. Try again.") }
    for (place, reply) in zip(places, replies) { result[place] = reply }
    return result
  }

  func finish() { next += 1 }
  func fail(_ error: Error) { failure = failure ?? error }
}
