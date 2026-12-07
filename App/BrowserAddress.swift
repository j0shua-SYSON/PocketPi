import Foundation
import Darwin

enum BrowserAddress {
    static func isAddressLiteral(_ host:String) -> Bool {
        var ipv4 = in_addr(), ipv6 = in6_addr()
        let raw = host.trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
        return inet_pton(AF_INET,raw,&ipv4) == 1 || inet_pton(AF_INET6,raw,&ipv6) == 1
    }

    static func isLocal(_ host:String) -> Bool {
        let value = host.trimmingCharacters(in:CharacterSet(charactersIn:"[]")).lowercased()
        if value == "localhost" || value.hasSuffix(".local") { return true }
        if !value.contains(".") && !value.contains(":") { return true }
        if value.contains(":") { return value == "::1" || value.hasPrefix("fc") || value.hasPrefix("fd") || value.hasPrefix("fe80:") }
        guard isAddressLiteral(value) else { return false }
        let n = value.split(separator:".").compactMap { UInt8($0) }
        return n.count == 4 && (n[0] == 10 || n[0] == 127 || (n[0] == 192 && n[1] == 168) || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 169 && n[1] == 254))
    }

    static func resolve(_ input:String,search:((String) throws -> URL)? = nil) throws -> URL {
        let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw PocketError(String(localized:"Enter a website address or search query.")) }
        let explicit = text.range(of:"://") != nil
        let lower = text.lowercased()
        if explicit && !(lower.hasPrefix("https://") || lower.hasPrefix("http://")) { throw PocketError(String(localized:"Only HTTP and HTTPS pages can be opened here.")) }
        let parts = URLComponents(string:explicit ? text : "//" + text)
        if var parts, let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
           host.rangeOfCharacter(from:.whitespacesAndNewlines) == nil {
            let local = isAddressLiteral(host) || host.lowercased() == "localhost" || host.lowercased().hasSuffix(".local")
            if explicit || local || host.contains(".") || parts.port != nil || (search == nil && !text.contains(" ")) {
                if !explicit { parts.scheme = local || !host.contains(".") ? "http" : "https" }
                if let url = parts.url { return url }
            }
        }
        if let search, !explicit, !text.contains("://") { return try search(text) }
        throw PocketError(String(localized:"Check the website address and try again."))
    }
}
