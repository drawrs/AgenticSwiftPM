import CryptoKit
import Foundation
import Network
import Observation
import Security

/// A student's own ChatGPT account, connected with OpenAI's "Sign in with ChatGPT".
/// https://developers.openai.com/siwc/token-sharing-open-source
@Observable final class ChatGPT {
  struct Saved: Codable {
    /// Identifies this installation to OpenAI. It says nothing about the person or device.
    var host = "urn:uuid:" + UUID().uuidString.lowercased()
    /// Issued by OpenAI at the first sign-in and tied to that account.
    var client: String?
    var access: String?
    var refresh: String?
    var identity: String?
    var email: String?
    var expires: Date?
  }
  struct Model: Identifiable, Hashable {
    let id: String
    let name: String
  }
  /// Where the account is kept. Tests replace it.
  struct Vault {
    var read: () -> Data?
    var write: (Data) throws -> Void
  }

  static var shared = ChatGPT()
  static let returnScheme = "agenticswiftpm"
  static let expired = "Your ChatGPT sign-in has ended. Sign in again in Settings."
  private static let issuer = "https://auth.openai.com"
  private static let tokenURL = URL(string: issuer + "/api/accounts/oauth/token")!
  private static let planScope = "chatgpt.tokens.use.direct"
  private static let resource = "https://api.openai.com/v1"

  let api: URL
  private(set) var models = [Model]()
  private var saved: Saved
  private let vault: Vault
  private let send: (URLRequest) async throws -> (Data, URLResponse)
  private var refreshing: Task<String, Error>?

  var signedIn: Bool { saved.refresh != nil }
  var email: String? { saved.email }

  init(
    vault: Vault = .keychain, api: URL = URL(string: resource)!,
    send: @escaping (URLRequest) async throws -> (Data, URLResponse) = {
      try await Client.session.data(for: $0)
    }
  ) {
    self.vault = vault
    self.api = api
    self.send = send
    saved = vault.read().flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
  }

  // MARK: Sign in

  /// One trip through OpenAI's page. Its secrets are never reused.
  private struct Attempt {
    let state = ChatGPT.random()
    let nonce = ChatGPT.random()
    let verifier = ChatGPT.random()
    var client: String?
  }
  private struct SpentCode: Error { let client: String }

  /// `browse` shows the page and returns when the browser is sent back to `returnScheme`.
  func signIn(callback: Callback, browse: (URL) async throws -> Void) async throws {
    var attempt = Attempt(client: saved.client)
    var retried = false
    var outcome: Result<Saved, Error>?
    defer { callback.stop() }
    // The code is exchanged while the page is still open, so a second try stays in the same
    // browser session and doesn't ask for the password again.
    let redirect = try await callback.start(state: attempt.state) { [self] answer in
      do {
        outcome = .success(try await exchange(answer, attempt, redirect: callback.address))
      } catch let spent as SpentCode where !retried {
        // OpenAI can refuse the first code after registering the app. The registration still
        // counts, so ask once more with the client it issued.
        retried = true
        attempt = Attempt(client: spent.client)
        callback.expect(attempt.state)
        return signInURL(attempt, redirect: callback.address)
      } catch is SpentCode {
        outcome = .failure(Issue("ChatGPT didn't accept the sign-in (invalid_grant). Try again."))
      } catch {
        outcome = .failure(error)
      }
      return nil
    }
    do {
      try await browse(signInURL(attempt, redirect: redirect))
    } catch {
      // Closing the page after the answer arrived changes nothing.
      if outcome == nil { throw error }
    }
    guard let outcome else { throw CancellationError() }
    try store(try outcome.get())
  }

  private func exchange(_ answer: [String: String], _ attempt: Attempt, redirect: String)
    async throws -> Saved
  {
    if let error = answer["error"] {
      throw Issue(
        error == "access_denied"
          ? "ChatGPT access wasn't allowed, so nothing was connected."
          : "ChatGPT couldn't sign you in (\(error)). Try again.")
    }
    guard let code = answer["code"],
      let client = answer["client_id"] ?? attempt.client, client.hasPrefix("oaiapp_")
    else { throw Issue("ChatGPT didn't finish the sign-in. Try again.") }

    let (json, status) = try await post([
      "grant_type": "authorization_code", "client_id": client, "code": code,
      "code_verifier": attempt.verifier, "redirect_uri": redirect, "resource": Self.resource,
    ])
    guard let access = json["access_token"] as? String, let identity = json["id_token"] as? String
    else {
      let reason = Self.problem(json)
      if reason == "invalid_grant" { throw SpentCode(client: client) }
      throw Issue(
        "ChatGPT didn't accept the sign-in (\(reason.isEmpty ? "error \(status)" : reason)). Try again."
      )
    }
    let person = try await verify(identity, client: client, nonce: attempt.nonce)
    let scopes = (json["scope"] as? String ?? answer["scope"] ?? "").split(separator: " ")
    guard let refresh = json["refresh_token"] as? String, scopes.contains(Substring(Self.planScope))
    else {
      throw Issue("Sign in again and allow this app to use your ChatGPT plan.")
    }
    var next = saved
    next.client = client
    next.access = access
    next.refresh = refresh
    next.identity = identity
    next.email = person["email"] as? String
    next.expires = Self.expiry(json)
    return next
  }

  private func signInURL(_ attempt: Attempt, redirect: String) -> URL {
    var url = URLComponents(string: Self.issuer + "/api/accounts/authorize")!
    let challenge = Data(SHA256.hash(data: Data(attempt.verifier.utf8))).base64URL
    var fields = [
      "client_id": attempt.client ?? "dynamic_agent_client", "ext_agent_host_id": saved.host,
      "response_type": "code", "redirect_uri": redirect, "resource": Self.resource,
      "scope": "openid profile email offline_access resource.invoke " + Self.planScope,
      "state": attempt.state, "nonce": attempt.nonce, "code_challenge": challenge, "code_challenge_method": "S256",
    ]
    if attempt.client == nil { fields["agent_name_hint"] = "Agentic SwiftPM" }
    // A sign-in that ended returns to the same account.
    if let identity = saved.identity { fields["id_token_hint"] = identity }
    url.percentEncodedQuery = Self.form(fields)
    return url.url!
  }

  /// Forgets the account, so someone else can sign in on a shared iPad.
  func signOut() async {
    let old = saved
    var next = Saved()
    next.host = old.host
    refreshing?.cancel()
    refreshing = nil
    models = []
    do { try store(next) } catch { saved = next }
    guard let refresh = old.refresh, let client = old.client else { return }
    // Best effort: the tokens are already gone from this device.
    _ = try? await send(
      Self.request(
        URL(string: Self.issuer + "/api/accounts/oauth/revoke")!,
        ["token": refresh, "token_type_hint": "refresh_token", "client_id": client]))
  }

  // MARK: Tokens

  /// A token that is good for the next request. Pass one the service refused to replace it.
  func token(replacing refused: String? = nil) async throws -> String {
    // The Keychain is unreadable until the device is first unlocked.
    if saved.refresh == nil,
      let stored = vault.read().flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) })
    {
      saved = stored
    }
    guard saved.refresh != nil else {
      throw Issue("Sign in to ChatGPT in Settings to start chatting.")
    }
    if let access = saved.access, access != refused, let expires = saved.expires,
      expires.timeIntervalSinceNow > 300
    {
      return access
    }
    // Each refresh token works once, so everyone waits for the same request.
    if let refreshing { return try await refreshing.value }
    let task = Task { try await refresh() }
    refreshing = task
    defer { if refreshing == task { refreshing = nil } }
    return try await task.value
  }

  private func refresh() async throws -> String {
    guard let old = saved.refresh, let client = saved.client else { throw Issue(Self.expired) }
    let (json, status) = try await post([
      "grant_type": "refresh_token", "client_id": client, "refresh_token": old,
      "resource": Self.resource,
    ])
    guard saved.refresh == old else { throw CancellationError() }
    guard let access = json["access_token"] as? String else {
      let code = Self.problem(json)
      let ended = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
      ]
      if ended.contains(code) {
        var next = saved
        next.access = nil
        next.refresh = nil
        next.expires = nil
        do { try store(next) } catch { saved = next }
        throw Issue(Self.expired)
      }
      if status >= 500 { throw ReplyFailure.busy }
      throw Issue("ChatGPT couldn't renew your sign-in (error \(status)). Try again.")
    }
    var next = saved
    next.access = access
    next.refresh = json["refresh_token"] as? String ?? old
    next.expires = Self.expiry(json)
    // The old token is already used up, so keep the new one even if saving fails.
    do { try store(next) } catch { saved = next }
    return access
  }

  func loadModels() async throws {
    var request = URLRequest(url: api.appendingPathComponent("models"), timeoutInterval: 30)
    request.setValue("Bearer " + (try await token()), forHTTPHeaderField: "Authorization")
    var (data, response) = try await send(request)
    if (response as? HTTPURLResponse)?.statusCode == 401 {
      let refused = request.value(forHTTPHeaderField: "Authorization")!.dropFirst(7)
      request.setValue(
        "Bearer " + (try await token(replacing: String(refused))),
        forHTTPHeaderField: "Authorization")
      (data, response) = try await send(request)
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON
    guard status == 200, let list = json?["models"] as? [JSON] else {
      throw Issue("Couldn't load your ChatGPT models (error \(status)). Try again.")
    }
    models = list.compactMap {
      guard $0["visibility"] as? String == "list", let slug = $0["slug"] as? String else {
        return nil
      }
      return Model(id: slug, name: $0["display_name"] as? String ?? slug)
    }
    if models.isEmpty { throw Issue("Your ChatGPT plan has no models for this app.") }
  }

  // MARK: Identity

  /// Checks that OpenAI signed this identity, for this app and this attempt.
  private func verify(_ token: String, client: String, nonce: String) async throws -> JSON {
    let failure = Issue("ChatGPT's reply couldn't be checked. Try signing in again.")
    let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3, let signature = Data(base64URL: parts[2]),
      let head = Self.object(parts[0]), let claims = Self.object(parts[1]),
      head["alg"] as? String == "RS256", let id = head["kid"] as? String
    else { throw failure }
    let (data, _) = try await send(
      URLRequest(url: URL(string: Self.issuer + "/.well-known/jwks.json")!, timeoutInterval: 30))
    guard let keys = ((try? JSONSerialization.jsonObject(with: data)) as? JSON)?["keys"] as? [JSON],
      let match = keys.first(where: { $0["kid"] as? String == id && $0["kty"] as? String == "RSA" }),
      let n = (match["n"] as? String).flatMap(Data.init(base64URL:)),
      let e = (match["e"] as? String).flatMap(Data.init(base64URL:)),
      let key = SecKeyCreateWithData(
        Self.der(0x30, Self.integer(n) + Self.integer(e)) as CFData,
        [
          kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ] as CFDictionary, nil),
      SecKeyVerifySignature(
        key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData,
        signature as CFData, nil)
    else { throw failure }
    let audience = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
    guard claims["iss"] as? String == Self.issuer, audience.contains(client),
      claims["nonce"] as? String == nonce, claims["sub"] is String,
      let expires = claims["exp"] as? Double, expires > Date().timeIntervalSince1970 - 60
    else { throw failure }
    return claims
  }
  private static func object(_ part: String) -> JSON? {
    Data(base64URL: part).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? JSON
  }
  // The system reads RSA keys as ASN.1, while OpenAI publishes the two bare numbers.
  private static func der(_ tag: UInt8, _ body: Data) -> Data {
    var length = Data()
    if body.count < 128 {
      length.append(UInt8(body.count))
    } else {
      let bytes = withUnsafeBytes(of: UInt32(body.count).bigEndian) { $0.drop { $0 == 0 } }
      length.append(0x80 | UInt8(bytes.count))
      length.append(contentsOf: bytes)
    }
    return Data([tag]) + length + body
  }
  private static func integer(_ value: Data) -> Data {
    der(0x02, (value.first ?? 0) & 0x80 == 0 ? value : Data([0]) + value)
  }

  // MARK: Plumbing

  private func store(_ next: Saved) throws {
    try vault.write(try JSONEncoder().encode(next))
    saved = next
  }
  private func post(_ fields: [String: String]) async throws -> (JSON, Int) {
    let (data, response) = try await send(Self.request(Self.tokenURL, fields))
    let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
    return (json, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
  private static func request(_ url: URL, _ fields: [String: String]) -> URLRequest {
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = Data(form(fields).utf8)
    return request
  }
  private static func form(_ fields: [String: String]) -> String {
    let plain = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    return fields.sorted { $0.key < $1.key }.map {
      $0.key + "=" + $0.value.addingPercentEncoding(withAllowedCharacters: plain)!
    }.joined(separator: "&")
  }
  private static func problem(_ json: JSON) -> String {
    json["error"] as? String ?? (json["error"] as? JSON)?["code"] as? String ?? ""
  }
  private static func expiry(_ json: JSON) -> Date {
    Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600)
  }
  private static func random() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64URL
  }
}

extension ChatGPT.Vault {
  /// Readable while locked, because a refresh token must be replaced each time it is used,
  /// including by a task that keeps running after the iPad locks.
  static let keychain: Self = {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: "AgenticSwiftPM.ChatGPT",
      kSecAttrAccount: "account",
    ]
    return Self(
      read: {
        var item: CFTypeRef?
        let search = query.merging([kSecReturnData: true]) { _, new in new }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess else {
          return nil
        }
        return item as? Data
      },
      write: { data in
        let value: [CFString: Any] = [kSecValueData: data]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
          let item = query.merging(value) { _, new in new }.merging([
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
          ]) { _, new in new }
          status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Issue("Keychain error \(status)") }
      })
  }()
}

/// Receives the browser's answer. OpenAI sends it to this device's own loopback address,
/// so nothing else on the network can reach it.
final class Callback {
  private var handle: (([String: String]) async -> URL?)?
  private var work: Task<String, Never>?
  private var listener: NWListener?
  private var port: UInt16 = 0
  private var state = ""

  var address: String { "http://127.0.0.1:\(port)/auth/callback" }

  /// `handle` gets the answer while the browser waits. It returns the page to show next,
  /// or nil to go back to the app.
  func start(state: String, handle: @escaping ([String: String]) async -> URL?) async throws
    -> String
  {
    self.handle = handle
    expect(state)
    for choice: UInt16 in [1455, 1457, 1459] {
      port = choice
      if await listen() { return address }
    }
    throw Issue("Couldn't start the sign-in. Close other apps that use ChatGPT and try again.")
  }
  func expect(_ state: String) {
    self.state = state
    work = nil
  }
  /// Leaving the app, for example to fetch a login code, can close the port.
  func resume() async {
    guard listener != nil, work == nil else { return }
    for _ in 0..<5 {
      if await listen() { return }
      try? await Task.sleep(for: .milliseconds(200))
    }
  }
  func stop() {
    listener?.cancel()
    listener = nil
    work?.cancel()
    handle = nil
  }

  private func listen() async -> Bool {
    listener?.cancel()
    let options = NWParameters.tcp
    options.allowLocalEndpointReuse = true
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)
    guard let next = try? NWListener(using: options) else { return false }
    listener = next
    next.newConnectionHandler = { [weak self] connection in
      MainActor.assumeIsolated {
        guard let self else { return connection.cancel() }
        connection.start(queue: .main)
        self.receive(connection, Data())
      }
    }
    return await withCheckedContinuation { done in
      var waiting = true
      next.stateUpdateHandler = { state in
        MainActor.assumeIsolated {
          guard waiting else { return }
          switch state {
          case .ready:
            waiting = false
            done.resume(returning: true)
          case .failed, .waiting, .cancelled:
            waiting = false
            next.cancel()
            done.resume(returning: false)
          default: break
          }
        }
      }
      next.start(queue: .main)
    }
  }

  private func receive(_ connection: NWConnection, _ earlier: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] data, _, ended, error in
      MainActor.assumeIsolated {
        let request = earlier + (data ?? Data())
        if let end = request.range(of: Data("\r\n\r\n".utf8)), let self {
          let work = self.accept(String(decoding: request[..<end.lowerBound], as: UTF8.self))
          Task {
            var reply = "404 Not Found"
            if let work { reply = "302 Found\r\nLocation: " + (await work.value) }
            connection.send(
              content: Data(
                "HTTP/1.1 \(reply)\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                  .utf8),
              completion: .contentProcessed { _ in connection.cancel() })
          }
        } else if ended || error != nil || request.count > 65536 || self == nil {
          connection.cancel()
        } else {
          self?.receive(connection, request)
        }
      }
    }
  }
  /// Other pages could also call this address, so only this attempt's answer counts.
  private func accept(_ request: String) -> Task<String, Never>? {
    let line = request.prefix { $0 != "\r\n" }.split(separator: " ")
    guard line.count == 3, line[0] == "GET",
      let url = URLComponents(string: "http://127.0.0.1" + line[1]), url.path == "/auth/callback",
      let query = url.percentEncodedQuery
    else { return nil }
    var fields = [String: String]()
    // OpenAI writes the spaces in `scope` as plus signs.
    for item in URLComponents(
      string: "?" + query.replacingOccurrences(of: "+", with: "%20"))?.queryItems ?? []
    {
      fields[item.name] = item.value
    }
    guard fields["state"] == state, let handle else { return nil }
    // A code works once, so a repeated request waits for the same result.
    if let work { return work }
    let answer = fields
    let next = Task {
      await handle(answer)?.absoluteString ?? ChatGPT.returnScheme + "://signed-in"
    }
    work = next
    return next
  }
}

extension Data {
  var base64URL: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }
  init?(base64URL text: String) {
    let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
      of: "_", with: "/")
    self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
  }
}
