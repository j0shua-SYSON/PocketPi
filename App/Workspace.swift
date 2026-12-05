import Foundation

struct PocketError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Workspace {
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
        if PiSettingsFile.value("images.autoResize",in:try settings.read()) == nil {
            // Photos from the composer are already encoded to the selected model's limits by ImageIO.
            try settings.apply(["images.autoResize":false])
        }
        let root = support.appendingPathComponent("Linux-1.0.2-v3")
        if !files.fileExists(atPath: root.path) {
            progress("Installing Linux and Pi…")
            guard let archive = Bundle.main.url(forResource: "root.tar", withExtension: "gz") else {
                throw PocketError("The bundled Linux filesystem is missing.")
            }
            let stage = support.appendingPathComponent(UUID().uuidString)
            defer { try? files.removeItem(at: stage) }
            var message = [CChar](repeating: 0, count: 1024)
            guard pp_import(archive.path, stage.path, &message, 1024) == 0 else {
                throw PocketError(String(cString: message))
            }
            try files.moveItem(at: stage, to: root)
        }
        progress("Starting the Linux workspace…")
        guard let tools = Bundle.main.url(forResource:"NativeTools",withExtension:nil) else { throw PocketError("The bundled Pi tools are missing.") }
        let status = pp_boot(root.appendingPathComponent("data").path, documents.path, state.path, tools.path)
        if status != 0 { throw PocketError("Linux could not start (\(status)).") }
    }
}
