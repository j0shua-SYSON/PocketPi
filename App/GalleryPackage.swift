import Foundation

struct GalleryPackage: Identifiable, Hashable {
    let id: String
    let version: String
    let summary: String
    let homepage: URL?
    let repository: URL?
    var publisher: String?
    var published: String?
    var downloads: Int?
    func newer(than source:String) -> Bool {
        guard let spec = Self.npmIdentity(source)?.specification, Self.valid(name:id,version:spec) else { return false }
        func parts(_ value:String) -> ([Int],[String]) {
            let base = value.split(separator:"+",maxSplits:1)[0].split(separator:"-",maxSplits:1)
            return (base[0].split(separator:".").compactMap { Int($0) }, base.dropFirst().first?.split(separator:".").map(String.init) ?? [])
        }
        let (lhs,left) = parts(version), (rhs,right) = parts(spec)
        if lhs != rhs { return rhs.lexicographicallyPrecedes(lhs) }
        if left.isEmpty || right.isEmpty { return left.isEmpty && !right.isEmpty }
        for (a,b) in zip(left,right) where a != b {
            if let x = Int(a), let y = Int(b) { return x > y }
            if Int(a) != nil { return false }
            if Int(b) != nil { return true }
            return a > b
        }
        return left.count > right.count
    }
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
