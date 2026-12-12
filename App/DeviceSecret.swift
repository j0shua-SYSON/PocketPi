import Foundation
import Security

extension Notification.Name {
    static let webSearchChanged = Notification.Name("PocketPi.WebSearchChanged")
}

enum DeviceSecret {
    static let service = (Bundle.main.bundleIdentifier ?? "com.j0shua.PocketPi") + ".secrets"
    private static func query(_ account:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:service,
         kSecAttrAccount as String:account]
    }
    static func get(_ account:String) throws -> Data? {
        var fields = query(account)
        fields[kSecReturnData as String] = true
        var result:CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PocketError(String(localized:"Unlock this device to access saved credentials.")) }
        return result as? Data
    }
    static func set(_ data:Data?,account:String) throws {
        let fields = query(account)
        guard let data else {
            let status = SecItemDelete(fields as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PocketError(String(localized:"Couldn’t remove the saved credential.")) }
            return
        }
        let value:[String:Any] = [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(fields as CFDictionary,value as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(fields.merging(value) { _,new in new } as CFDictionary,nil) }
        guard status == errSecSuccess else { throw PocketError(String(localized:"Couldn’t save this credential in the device Keychain.")) }
    }
}
