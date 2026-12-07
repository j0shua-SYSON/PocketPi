import Foundation

struct ShareInbox:Codable {
    static let group = "group.com.j0shua.PocketPi"
    let text:[String]
    let files:[String]
    static func directory() throws -> URL {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:group) else {
            throw NSError(domain:"PocketPi.Share",code:1,userInfo:[NSLocalizedDescriptionKey:"Enable the PocketPi App Group in the app and share extension signing profiles."])
        }
        let url = base.appendingPathComponent("Inbox",isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        return url
    }
}
