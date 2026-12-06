import Foundation

struct Workspace {
    struct ReopenRequired:LocalizedError {
        let status:Int32
        var errorDescription:String? { "Linux could not start (\(status)). Close and reopen PocketPi to restart the workspace." }
    }
    let files = FileManager.default
    var documents: URL { files.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    var support: URL { files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    var state: URL { support.appendingPathComponent("Pi") }
    var hasConfiguration: Bool {
        if let data = try? Data(contentsOf:state.appendingPathComponent("models.json")),
           let config = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let providers = config["providers"] as? [String:Any], !providers.isEmpty { return true }
        guard let data = try? Data(contentsOf: state.appendingPathComponent("auth.json")),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return !auth.isEmpty
    }

    func boot(progress: (String) -> Void) throws {
        for directory in [support, documents, state] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try ProviderLibrary(state:state).recover()
        let settings = PiSettingsFile(url:state.appendingPathComponent("settings.json"))
        let saved = try settings.read()
        var defaults = PiSettingsFile.Values()
        // The composer already resizes and encodes photos to the selected model's limits.
        if PiSettingsFile.value("images.autoResize",in:saved) == nil { defaults["images.autoResize"] = false }
        if saved["npmCommand"] == nil { defaults["npmCommand"] = ["bun"] }
        if !defaults.isEmpty { try settings.apply(defaults) }
        let bundledRoot = support.appendingPathComponent("Linux-1.8.0-v1")
        let previousRoot = support.appendingPathComponent("Linux-1.0.2-v3")
        let upgrading = !files.fileExists(atPath:bundledRoot.path) && files.fileExists(atPath:previousRoot.path)
        let root = upgrading ? previousRoot : bundledRoot
        let modules = support.appendingPathComponent("PiModules-1.8.0")
        let install = upgrading ? modules : root
        if !files.fileExists(atPath:install.path) {
            progress(upgrading ? "Updating Pi…" : "Installing Linux and Pi…")
            guard let archive = Bundle.main.url(forResource: "root.tar", withExtension: "gz") else {
                throw PocketError("The bundled Linux filesystem is missing.")
            }
            let stage = support.appendingPathComponent(UUID().uuidString)
            defer { try? files.removeItem(at: stage) }
            var message = [CChar](repeating: 0, count: 1024)
            let result:Int32
            if upgrading {
                try files.createDirectory(at:stage,withIntermediateDirectories:false)
                result = pp_extract_modules(archive.path,stage.resolvingSymlinksInPath().path,&message,1024)
            } else { result = pp_import(archive.path,stage.path,&message,1024) }
            guard result == 0 else {
                throw PocketError(String(cString: message))
            }
            try files.moveItem(at:stage,to:install)
        }
        progress("Starting the Linux workspace…")
        guard let tools = Bundle.main.url(forResource:"NativeTools",withExtension:nil) else { throw PocketError("The bundled Pi tools are missing.") }
        let status = pp_boot(root.appendingPathComponent("data").path,documents.path,state.path,tools.path,upgrading ? modules.path : "")
        if status != 0 { throw ReopenRequired(status:status) }
    }
}
