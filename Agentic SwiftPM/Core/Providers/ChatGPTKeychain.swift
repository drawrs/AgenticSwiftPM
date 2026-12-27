import Foundation
import Security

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
