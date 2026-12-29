import Foundation
import Security

/// What the app hands the home screen widget (`WidgetBridge` in Dart).
struct WidgetConfig: Codable {
  struct Tile: Codable, Identifiable {
    let id: String
    let name: String
    let icon: String
    /// Opens Rift instead of running on its own.
    let open: Bool
    /// `running` or `failed`, when the app last knew.
    let run: String?
  }

  let url: String
  /// The computer's Tailscale IP.
  let ip: String?
  let token: String
  let tiles: [Tile]
  /// When the app wrote this, in ms.
  let at: Double?
}

/// Shared by the app and the widget (compiled into both) through a keychain access group: it holds
/// the widget's token, and unlike App Groups it needs no paid Apple developer account.
enum WidgetStore {
  static let kind = "RiftActions"

  private static let shared = "com.droxx.rift.shared"

  /// `<team>.com.droxx.rift.shared`. The build fills in its own team, but an IPA signed again with
  /// someone else's Apple ID gets theirs, and an unsigned build has none, so the team is read from
  /// where the keychain puts an item.
  private static let group: String? = {
    guard let built = Bundle.main.object(forInfoDictionaryKey: "RiftKeychainGroup") as? String, built.hasSuffix(shared) else { return nil }
    let probe: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "rift-team",
      kSecAttrAccount as String: "probe",
      kSecReturnAttributes as String: true,
    ]
    var out: CFTypeRef?
    if SecItemCopyMatching(probe as CFDictionary, &out) == errSecItemNotFound {
      SecItemAdd(probe.merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, &out)
    }
    guard let own = (out as? [String: Any])?[kSecAttrAccessGroup as String] as? String, let team = own.split(separator: ".").first else { return built }
    return "\(team).\(shared)"
  }()

  private static var item: [String: Any]? {
    guard let group, !group.isEmpty else { return nil }
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "rift-widget",
      kSecAttrAccount as String: "config",
      kSecAttrAccessGroup as String: group,
    ]
  }

  static func save(_ json: String) -> Bool {
    let data = Data(json.utf8)
    guard let item, (try? JSONDecoder().decode(WidgetConfig.self, from: data)) != nil else { return false }
    let values: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound { status = SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil) }
    return status == errSecSuccess
  }

  static func clear() {
    if let item { SecItemDelete(item as CFDictionary) }
  }

  static func load() -> WidgetConfig? {
    guard let item else { return nil }
    var out: CFTypeRef?
    let query = item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
    guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
    return try? JSONDecoder().decode(WidgetConfig.self, from: data)
  }
}
