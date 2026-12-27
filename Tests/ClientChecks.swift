import Foundation

extension Checks {
  static func streamingAndErrors(provider: Provider) async throws {
    var provider = provider
    provider.model = "text-stream"
    var streamed = ""
    let streamClient = Client(
      provider: provider, key: "", sessionID: "test", streamOverride: true,
      onText: { streamed = $0 })
    let response = try await streamClient.reply([], tools: Client.tools)
    try require(
      streamed == "Visible" && response["content"] as? String == "Visible reply",
      "visible content streams without reasoning")
    provider.model = "stream"
    let streaming = Client(
      provider: provider, key: "", sessionID: "test", idleTimeout: 1, streamOverride: true)
    var progress = 0
    let reply = try await streaming.reply([], tools: Client.tools) { progress = $0 }
    let call = (reply["tool_calls"] as? [JSON])?.first
    let function = call?["function"] as? JSON
    try require(
      progress > 0
        && function?["arguments"] as? String == #"{"path":"View.swift","text":"demo"}"#,
      "slow fragmented tool call")
    try require(reply["reasoning_content"] as? String == "check", "reasoning preserved")
    provider.model = "truncated"
    do {
      _ = try await Client(provider: provider, key: "", sessionID: "test", streamOverride: true)
        .reply([], tools: Client.tools)
      fatalError("expected interrupted stream")
    } catch ReplyFailure.interrupted { print("PASS incomplete stream discarded") }
    provider.model = "idle"
    do {
      _ = try await Client(provider: provider, key: "", sessionID: "test", idleTimeout: 0.5)
        .reply([], tools: Client.tools)
      fatalError("expected idle timeout")
    } catch ReplyFailure.timeout { print("PASS idle timeout detected") }
    provider.model = "quota"
    do {
      try await Client(provider: provider, key: "", sessionID: "test").test()
      fatalError("expected quota failure")
    } catch { try require(error.localizedDescription.contains("quota"), "quota failure") }
  }
}
