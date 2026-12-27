import CryptoKit
import Foundation
import Security

/// Stands in for OpenAI's sign-in service. Makes real signatures with a throwaway key.
final class FakeOpenAI {
  let key: SecKey
  let other: SecKey
  var forged = false
  var nonce = ""
  var wrongNonce = false
  var scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
  var lifetime = 3600.0
  var refreshError: (Int, String)?
  /// How many codes to refuse, as OpenAI can right after registering an app.
  var spent = 0
  var refreshes = 0
  var requests = [(url: URL, fields: [String: String])]()
  var disk: Data?
  /// What each page the browser opened was asked for.
  var pages = [[String: String]]()

  init() {
    func make() -> SecKey {
      SecKeyCreateRandomKey(
        [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
    }
    key = make()
    other = make()
  }
  var vault: ChatGPT.Vault { .init(read: { self.disk }, write: { self.disk = $0 }) }
  func account(api: String = "https://api.openai.com/v1") -> ChatGPT {
    ChatGPT(vault: vault, api: URL(string: api)!, send: { try await self.answer($0) })
  }
  func fields(_ text: String) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: (URLComponents(string: "?" + text)?.queryItems ?? []).map {
        ($0.name, $0.value ?? "")
      })
  }
  func identity() -> String {
    func part(_ json: JSON) -> String { try! JSONSerialization.data(withJSONObject: json).base64URL }
    let body =
      part(["alg": "RS256", "kid": "k1"]) + "."
      + part([
        "iss": "https://auth.openai.com", "aud": "oaiapp_test", "sub": "user", "email": "kid@example.com",
        "nonce": wrongNonce ? "old" : nonce, "exp": Date().timeIntervalSince1970 + 600,
      ])
    let signature =
      SecKeyCreateSignature(
        forged ? other : key, .rsaSignatureMessagePKCS1v15SHA256, Data(body.utf8) as CFData, nil)!
      as Data
    return body + "." + signature.base64URL
  }
  func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url!
    let sent = fields(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
    requests.append((url, sent))
    var status = 200
    var json: JSON = [:]
    switch url.path {
    case "/.well-known/jwks.json":
      // PKCS#1: 30 82 xx xx, 02 82 01 01, then 257 bytes of modulus, then 02 03 01 00 01.
      let raw = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
      json = ["keys": [["kty": "RSA", "kid": "k1", "n": Data(raw[9..<265]).base64URL, "e": "AQAB"]]]
    case "/api/accounts/oauth/token" where sent["grant_type"] == "refresh_token":
      refreshes += 1
      try await Task.sleep(for: .milliseconds(50))
      if let (code, error) = refreshError {
        status = code
        json = ["error": error]
      } else {
        json = [
          "access_token": "access-\(refreshes)", "refresh_token": "refresh-\(refreshes)",
          "expires_in": lifetime,
        ]
      }
    case "/api/accounts/oauth/token" where spent > 0:
      spent -= 1
      status = 400
      json = ["error": "invalid_grant"]
    case "/api/accounts/oauth/token":
      json = [
        "access_token": "access-0", "refresh_token": "refresh-0", "id_token": identity(),
        "expires_in": lifetime, "scope": scope,
      ]
    case "/v1/models":
      json = [
        "models": [
          ["slug": "gpt-a", "display_name": "GPT A", "visibility": "list"],
          ["slug": "gpt-hidden", "visibility": "hide"],
        ]
      ]
    default: break
    }
    return (
      try JSONSerialization.data(withJSONObject: json),
      HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    )
  }
  /// Plays the browser: OpenAI sends it back to the app with `reply`.
  func browse(_ url: URL, reply: (([String: String]) -> String)? = nil) async throws {
    let asked = fields(url.query(percentEncoded: true)!)
    nonce = asked["nonce"]!
    let query =
      reply?(asked) ?? "code=abc&scope=openid+email&state=\(asked["state"]!)&client_id=oaiapp_test"
    let back = URL(string: asked["redirect_uri"]! + "?" + query)!
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    let (_, response) = try await session.data(from: back)
    let http = response as! HTTPURLResponse
    guard http.statusCode == 302 else { return }
    let next = http.value(forHTTPHeaderField: "Location") ?? ""
    if next.hasPrefix("https://auth.openai.com/api/accounts/authorize?") {
      pages.append(asked)
      return try await browse(URL(string: next)!, reply: reply)
    }
    guard next == "agenticswiftpm://signed-in" else { throw Issue("Unexpected redirect") }
    pages.append(asked)
  }
}

extension Checks {
  static func fails(_ label: String, _ text: String, _ work: () async throws -> Void) async throws {
    do { try await work() } catch {
      try require(error.localizedDescription.contains(text), label)
      return
    }
    throw Issue("Expected failure: " + label)
  }

  static func signIn() async throws {
    let fake = FakeOpenAI()
    let account = fake.account()
    var asked = [String: String]()
    try await account.signIn(callback: Callback()) { url in
      try require(
        url.absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?"),
        "sign-in opens OpenAI")
      asked = fake.fields(url.query(percentEncoded: true)!)
      try await fake.browse(url)
    }
    let exchange = fake.requests.first { $0.url.path.hasSuffix("/token") }!.fields
    try require(
      asked["client_id"] == "dynamic_agent_client" && asked["agent_name_hint"] != nil
        && asked["ext_agent_host_id"]!.hasPrefix("urn:uuid:")
        && asked["redirect_uri"]!.hasPrefix("http://127.0.0.1:")
        && asked["code_challenge"]
          == Data(SHA256.hash(data: Data(exchange["code_verifier"]!.utf8))).base64URL,
      "first sign-in registers this app with PKCE")
    try require(
      exchange["client_id"] == "oaiapp_test" && exchange["code"] == "abc"
        && exchange["redirect_uri"] == asked["redirect_uri"], "code exchanged with issued client")
    try require(account.signedIn && account.email == "kid@example.com", "identity verified")
    try await account.loadModels()
    try require(account.models.map(\.id) == ["gpt-a"], "only listed models offered")
    try require(fake.account().signedIn, "sign-in survives relaunch")

    func attempt(_ reply: (([String: String]) -> String)? = nil) async throws {
      fake.disk = nil
      let fresh = fake.account()
      do {
        try await fresh.signIn(callback: Callback()) { try await fake.browse($0, reply: reply) }
      } catch {
        try require(!fresh.signedIn && fake.disk == nil, "failed sign-in saves nothing")
        throw error
      }
    }
    do {
      try await attempt { _ in "code=abc&state=wrong&client_id=oaiapp_test" }
      throw Issue("accepted a stranger's answer")
    } catch is CancellationError { print("PASS wrong state ignored") }
    try await fails("denied access explained", "wasn't allowed") {
      try await attempt { "error=access_denied&state=\($0["state"]!)" }
    }
    fake.forged = true
    try await fails("forged identity refused", "couldn't be checked") { try await attempt() }
    fake.forged = false
    fake.wrongNonce = true
    try await fails("replayed identity refused", "couldn't be checked") { try await attempt() }
    fake.wrongNonce = false
    fake.scope = "openid profile email"
    try await fails("plan permission required", "allow this app") { try await attempt() }
    fake.scope = "offline_access chatgpt.tokens.use.direct"
    fake.spent = 1
    fake.pages = []
    try await attempt()
    try require(
      fake.pages.map { $0["client_id"] } == ["dynamic_agent_client", "oaiapp_test"]
        && fake.pages[1]["agent_name_hint"] == nil
        && ["state", "nonce", "code_challenge"].allSatisfy {
          fake.pages[0][$0] != fake.pages[1][$0]
        }, "refused first code retried with the issued client")
    fake.spent = 2
    fake.pages = []
    try await fails("refused twice stops and says why", "invalid_grant") { try await attempt() }
    try require(fake.pages.count == 2 && fake.spent == 0, "retried only once")

    let callback = Callback()
    fake.disk = nil
    let away = fake.account()
    try await away.signIn(callback: callback) {
      await callback.resume()
      try await fake.browse($0)
    }
    try require(away.signedIn, "sign-in continues after leaving the app")

    fake.lifetime = 60
    try await away.signIn(callback: Callback()) { url in
      let again = fake.fields(url.query(percentEncoded: true)!)
      try require(
        again["client_id"] == "oaiapp_test" && again["agent_name_hint"] == nil,
        "later sign-in reuses the registration")
      try await fake.browse(url)
    }
    fake.lifetime = 3600
    fake.refreshes = 0
    async let one = away.token()
    async let two = away.token()
    let both = try await [one, two]
    try require(both == ["access-1", "access-1"] && fake.refreshes == 1, "one shared refresh")
    try require(
      try JSONDecoder().decode(ChatGPT.Saved.self, from: fake.disk!).refresh == "refresh-1",
      "replacement refresh token saved")
    _ = try await away.token()
    try require(fake.refreshes == 1, "valid token reused")
    let renewed = try await away.token(replacing: "access-1")
    try require(renewed == "access-2", "refused token replaced")
    fake.refreshError = (503, "unavailable")
    try await fails("outage keeps the sign-in", "busy") {
      _ = try await away.token(replacing: "access-2")
    }
    try require(away.signedIn, "still signed in after an outage")
    fake.refreshError = (400, "invalid_grant")
    try await fails("ended sign-in explained", "Sign in again") {
      _ = try await away.token(replacing: "access-2")
    }
    try require(!away.signedIn, "ended sign-in cleared")
    fake.refreshError = nil
    try await away.signIn(callback: Callback()) { try await fake.browse($0) }
    await away.signOut()
    try require(
      !away.signedIn && !fake.account().signedIn && away.email == nil
        && fake.requests.last!.url.path.hasSuffix("/revoke")
        && fake.requests.last!.fields["token"] == "refresh-0", "sign out forgets and revokes")
  }

  /// Whole tasks through a ChatGPT plan, against the local server.
  static func plan(_ root: URL, storage: URL) async throws {
    let old = try JSONDecoder().decode(
      Provider.self,
      from: Data(#"{"custom":false,"base":"https://api.openai.com/v1","model":"","apple":"device"}"#.utf8))
    try require(old == Provider(apple: .device), "settings from before ChatGPT still load")
    let fake = FakeOpenAI()
    ChatGPT.shared = fake.account(
      api: "http://127.0.0.1:" + CommandLine.arguments[1] + "/v1")
    var provider = Provider(chatgpt: "plan")
    try require(
      provider.disconnected && !provider.needsKey && provider.key().isEmpty
        && provider.address != Provider(custom: true).address,
      "ChatGPT needs an account, not a key")
    try await ChatGPT.shared.signIn(callback: Callback()) { try await fake.browse($0) }
    try require(!provider.disconnected, "ChatGPT ready after sign-in")
    try await Client(provider: provider, key: "", sessionID: "test").test()
    print("PASS plan tool exchange")

    let file = root.appendingPathComponent("ContentView.swift")
    try "start".write(to: file, atomically: true, encoding: .utf8)
    let space = Workspace(root, access: Access(root), storage: storage)
    try await space.load()
    let chat = space.chats[0]
    chat.data.lastAddress = Provider().address
    try require(space.needsConsent(chat, provider), "switching to ChatGPT asks for consent")
    chat.data.lastAddress = nil
    chat.data.draft = "Change the view"
    try require(space.enqueue(chat, provider: provider), "plan task queued")
    await space.job?.value
    try require(
      try String(contentsOf: file, encoding: .utf8) == "plan edit"
        && space.log.last?.text == "Plan done",
      "plan edits a file and replays its reasoning: " + (space.log.last?.text ?? ""))

    let icon = try Data(
      contentsOf: URL(
        fileURLWithPath: "Agentic SwiftPM/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
    try await space.addPicture(icon, to: chat)
    provider.chatgpt = "plan-picture"
    _ = space.enqueue(chat, provider: provider)
    await space.job?.value
    try require(space.log.last?.text == "saw it", "picture sent to plan")

    provider.chatgpt = "interactive-plan"
    chat.data.mode = .plan
    chat.data.draft = "Plan a test"
    try require(space.enqueue(chat, provider: provider), "queue Responses planning request")
    await space.job?.value
    try require(chat.data.entries.last?.planReply?.isFinished == true
      && chat.data.entries.last?.text == "1. Test the view.", "Responses stream yields a finished plan")

    try "start".write(to: file, atomically: true, encoding: .utf8)
    let batchStorage = storage.appendingPathComponent("Batch")
    let before = Workspace(root, access: Access(root), storage: batchStorage)
    try await before.load()
    before.chats[0].data.draft = "Edit twice"
    try require(
      before.enqueue(before.chats[0], provider: Provider(chatgpt: "plan-batch")), "plan batch queued")
    await before.job?.value
    try require(
      try String(contentsOf: file, encoding: .utf8) == "end"
        && before.paused?.contains("limiting requests") == true && before.history.count == 2,
      "ChatGPT edits in one reply run in order: " + (before.paused ?? "not paused"))
    let after = Workspace(root, access: Access(root), storage: batchStorage)
    try await after.load()
    try require(after.needsRecovery, "interrupted ChatGPT task waits on relaunch")
    after.resumeQueue()
    await after.job?.value
    try require(
      after.log.last?.text == "Batch done" && after.paused == nil && after.history.count == 2
        && after.log.filter { $0.role == "assistant" }.map(\.text) == ["Step 1 ✓", "Step 2 ✓", "Batch done"],
      "resumed ChatGPT task returns every item unchanged: " + (after.paused ?? ""))

    func ask(_ model: String) async throws -> JSON {
      try await Client(provider: Provider(chatgpt: model), key: "", sessionID: "test").reply(
        [["role": "user", "content": "Hi"]], tools: Client.tools)
    }
    try await fails("plan limit explained", "plan's limit") { _ = try await ask("plan-limit") }
    try await fails("ineligible plan explained", "Go, Plus") { _ = try await ask("plan-blocked") }
    try await fails("cut-off reply runs no tools", "dropped") { _ = try await ask("plan-cut") }
    try await fails("missing model explained", "Choose a ChatGPT model") { _ = try await ask("") }
    fake.refreshes = 0
    let renewed = try await ask("plan-renew")
    try require(
      renewed["tool_calls"] != nil && fake.refreshes == 1, "refused token renewed once mid-task")
  }
}
