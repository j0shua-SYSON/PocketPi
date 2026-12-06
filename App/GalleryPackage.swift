import Foundation

struct GalleryPackage: Identifiable, Hashable {
    let id: String
    let version: String
    let summary: String
    let homepage: URL?
    let repository: URL?
    var source: String { "npm:" + id + "@" + version }

    static func npmIdentity(_ source: String) -> (name:String, specification:String?)? {
        guard source.hasPrefix("npm:") else { return nil }
        let spec = source.dropFirst(4)
        let suffix = spec.dropFirst().firstIndex(of:"@")
        let name = String(suffix.map { spec[..<$0] } ?? spec[...])
        guard validName(name) else { return nil }
        return (name,suffix.map { String(spec[spec.index(after:$0)...]) })
    }
    func matches(source: String) -> Bool { Self.npmIdentity(source)?.name == id }

    private static func validName(_ name: String) -> Bool {
        let pattern = #"^(@[A-Za-z0-9][A-Za-z0-9._-]*/)?[A-Za-z0-9][A-Za-z0-9._-]*\z"#
        return name.utf8.count <= 214 && name.range(of:pattern,options:.regularExpression) != nil
    }
    static func valid(name: String, version: String) -> Bool {
        guard validName(name), version.utf8.count <= 256 else { return false }
        let number = #"(?:0|[1-9][0-9]*)"#
        // Numeric prerelease identifiers use the same leading-zero rule as major/minor/patch.
        let prerelease = "(?:\(number)|[0-9]*[A-Za-z-][A-Za-z0-9-]*)"
        let build = "[A-Za-z0-9-]+"
        let pattern = #"^\#(number)\.\#(number)\.\#(number)(?:-\#(prerelease)(?:\.\#(prerelease))*)?(?:\+\#(build)(?:\.\#(build))*)?\z"#
        return version.range(of:pattern,options:.regularExpression) != nil
    }
}
