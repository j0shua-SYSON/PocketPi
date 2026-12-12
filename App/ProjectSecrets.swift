import Foundation

/// Environment variables for Pi and the terminal: API tokens and the like. They live in this device's Keychain,
/// never in the workspace, chats or backups, and reach the guest only as environment variables when Pi or a
/// shell starts. A project's own value wins over one set for every project.
enum ProjectSecrets {
    static let reviewKey = "reviewSecretsAfterRestore"
    private static func account(_ folder:UUID?,everyProject:Bool) -> String {
        everyProject ? "environment.all" : "environment." + (folder?.uuidString ?? "workspace")
    }
    static func load(_ folder:UUID?,everyProject:Bool) -> [String:String] {
        guard !UserDefaults.standard.bool(forKey:reviewKey) else { return [:] }
        return (try? read(folder,everyProject:everyProject)) ?? [:]
    }
    static func read(_ folder:UUID?,everyProject:Bool) throws -> [String:String] {
        guard let data = try DeviceSecret.get(account(folder,everyProject:everyProject)) else { return [:] }
        return try JSONDecoder().decode([String:String].self,from:data)
    }
    static func save(_ values:[String:String],folder:UUID?,everyProject:Bool) throws {
        try DeviceSecret.set(values.isEmpty ? nil : JSONEncoder().encode(values),account:account(folder,everyProject:everyProject))
    }

    /// Names PocketPi, Pi and the shell set themselves; secrets can't replace them.
    static let reserved:Set<String> = ["PATH","HOME","TERM","COLORTERM","LANG","ENV","TMPDIR","PWD","OLDPWD","SHELL","USER","LOGNAME","DO_NOT_TRACK"]
    /// Why a name or value can't be used, or nil when it can.
    static func problem(name:String,value:String) -> String? {
        guard name.range(of:"^[A-Za-z_][A-Za-z0-9_]{0,127}$",options:.regularExpression) != nil else {
            return String(localized:"Use letters, digits and underscores, not starting with a digit.")
        }
        if reserved.contains(name) || name.hasPrefix("PI_") || name.hasPrefix("BUN_") || name.hasPrefix("POCKETPI_") {
            return String(localized:"\(name) is set by PocketPi itself.")
        }
        if value.contains("\0") { return String(localized:"Values can’t contain a null character.") }
        if value.utf8.count > 16_384 { return String(localized:"Values can be up to 16 KB.") }
        return nil
    }

    /// The variables for a folder (every-project values, then the folder's own), then `extra`,
    /// as NUL-terminated "NAME=value" strings followed by an empty string, the form Guest.c expects.
    static func environment(for folder:UUID?,extra:[String:String] = [:]) -> [CChar] {
        var merged = load(nil,everyProject:true)
        merged.merge(load(folder,everyProject:false)) { _,project in project }
        // Explicit command settings take precedence. execve accepts duplicate
        // keys but different runtimes disagree on which value wins.
        for name in extra.keys { merged.removeValue(forKey:name) }
        var block:[CChar] = []
        var size = 0
        for (name,value) in merged.sorted(by:{ $0.key < $1.key }) where problem(name:name,value:value) == nil {
            let entry = Array((name + "=" + value).utf8CString)
            // Keep the whole environment well under the guest's argument and environment limit.
            guard size + entry.count < 96_000 else { break }
            block += entry; size += entry.count
        }
        for (name,value) in extra.sorted(by:{ $0.key < $1.key }) { block += Array((name + "=" + value).utf8CString) }
        block.append(0)
        return block
    }

    /// Parses `NAME=value` lines, as in a .env file. Comments, blank lines and `export ` prefixes are ignored,
    /// and matching quotes around a value are removed.
    static func parse(_ text:String) -> [(String,String)] {
        text.split(whereSeparator:\.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in:.whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in:.whitespaces) }
            guard let equals = line.firstIndex(of:"=") else { return nil }
            let name = line[..<equals].trimmingCharacters(in:.whitespaces)
            var value = line[line.index(after:equals)...].trimmingCharacters(in:.whitespaces)
            if value.count >= 2, let first = value.first, let last = value.last, first == last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            return name.isEmpty ? nil : (name,value)
        }
    }
}

/// Quoting for commands the app runs in the guest's sh.
enum Shell {
    static func quote(_ text:String) -> String { "'" + text.replacingOccurrences(of:"'",with:"'\\''") + "'" }
}
