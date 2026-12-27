import Foundation
import Security

/// Apple's own models, run by the system instead of a web service.
nonisolated enum AppleMode: String, Codable, CaseIterable {
  case device, cloud
  var title: String { self == .device ? "Apple On-Device" : "Apple Cloud" }
  var address: String { self == .device ? "this device" : "Apple Private Cloud Compute" }
}

nonisolated struct Provider: Codable, Equatable {
  var custom = false
  var base = "https://api.openai.com/v1"
  var model = ""
  static let firstRun = Provider(apple: .device)
  static func savedOrDefault(_ data: Data?) -> Provider {
    guard let saved = data.flatMap({ try? JSONDecoder().decode(Self.self, from: $0) }),
      offersChatGPT || saved.chatgpt == nil
    else { return firstRun }
    return saved
  }
  /// Off until OpenAI confirms that its sign-in preview covers apps shared through TestFlight.
  static let offersChatGPT = false
  static let flash = "deepseek-v4.1-flash"
  /// Optional so that settings saved by earlier versions still load.
  var apple: AppleMode?
  /// The model to use with the student's own ChatGPT account, or empty before one is chosen.
  var chatgpt: String?
  var name: String { apple?.title ?? chatgpt ?? (custom ? model : Self.flash) }
  var address: String {
    if chatgpt != nil { return "ChatGPT" }
    return apple?.address ?? (custom ? base : "https://opencode.ai/inference/go/openai/v1")
  }
  /// Uses a key that someone pasted in Settings.
  var takesKey: Bool { apple == nil && chatgpt == nil }
  var needsKey: Bool { takesKey && !custom }
  /// Nothing can be sent until a key is added or an account is connected.
  @MainActor var disconnected: Bool {
    chatgpt != nil ? !ChatGPT.shared.signedIn : needsKey && key().isEmpty
  }
  /// Nothing leaves the iPad, so no consent is needed to send a chat here.
  var staysOnDevice: Bool { apple == .device }
  var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "AgenticSwiftPM",
      kSecAttrAccount as String: address,
    ]
  }
  func key() -> String {
    guard takesKey else { return "" }
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  /// The key in a scanned QR code, or nil for other codes, such as web links and Wi-Fi details.
  static func scannedKey(_ text: String) -> String? {
    let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (8...512).contains(key.count), key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      key.range(of: "^[A-Za-z]+:", options: .regularExpression) == nil
    else { return nil }
    return key
  }
  func store(_ key: String) throws {
    var q = query
    let status: OSStatus
    if key.isEmpty {
      status = SecItemDelete(q as CFDictionary)
      if status == errSecItemNotFound { return }
    } else {
      let value = [kSecValueData as String: Data(key.utf8)]
      let update = SecItemUpdate(q as CFDictionary, value as CFDictionary)
      if update == errSecItemNotFound {
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = SecItemAdd(q.merging(value) { _, v in v } as CFDictionary, nil)
      } else {
        status = update
      }
    }
    guard status == errSecSuccess else { throw Issue("Keychain error \(status)") }
  }
  func completionBody(_ messages: [JSON], tools: [JSON], stream: Bool) -> JSON {
    var body: JSON = ["model": name, "messages": messages, "tools": tools]
    if stream { body["stream"] = true }
    return body
  }

  func endpoint() throws -> URL {
    guard let url = URL(string: address), let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
      !name.isEmpty
    else { throw Issue("Enter an HTTPS base URL and model ID.") }
    return url.appendingPathComponent("chat/completions")
  }
}
