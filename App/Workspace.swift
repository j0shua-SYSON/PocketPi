import Foundation

enum RuntimePhase {
    case starting,updating,preparing,opening,providerNeeded,loading,signingIn,stopping,stopped,restarting,newChat,installing,removing,providers,settings,ready
    var title:String {
        switch self {
        case .starting:String(localized:"Starting Pi…")
        case .updating:String(localized:"Updating the on-device workspace…")
        case .preparing:String(localized:"Preparing your on-device workspace for the first time…")
        case .opening:String(localized:"Opening your workspace…")
        case .providerNeeded:String(localized:"Connect a provider to start")
        case .loading:String(localized:"Loading Pi…")
        case .signingIn:String(localized:"Starting sign-in…")
        case .stopping:String(localized:"Pi is taking longer than usual to stop…")
        case .stopped:String(localized:"Pi stopped")
        case .restarting:String(localized:"Restarting Pi…")
        case .newChat:String(localized:"Opening a new chat…")
        case .installing:String(localized:"Installing package…")
        case .removing:String(localized:"Removing package…")
        case .providers:String(localized:"Loading Pi providers…")
        case .settings:String(localized:"Applying settings…")
        case .ready:String(localized:"Ready")
        }
    }
}

struct Workspace {
    struct ReopenRequired:LocalizedError {
        let status:Int32
        var errorDescription:String? { String(localized:"The workspace could not start. Swipe PocketPi away in the App Switcher, then open it again.") }
    }
    let files = FileManager.default
    let documents: URL
    let support: URL
    init(documents: URL = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0],
         support: URL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]) {
        self.documents = documents
        self.support = support
    }
    var state: URL { support.appendingPathComponent("Pi") }
    var hasConfiguration: Bool {
        // The local provider is registered by the bundled Pi extension without an API key.
        if let data = try? Data(contentsOf:state.appendingPathComponent("browser-ipc/local.json")),
           let entries = try? JSONSerialization.jsonObject(with:data) as? [[String:Any]], !entries.isEmpty { return true }
        if let data = try? Data(contentsOf:state.appendingPathComponent("models.json")),
           let config = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let providers = config["providers"] as? [String:Any], !providers.isEmpty { return true }
        guard let data = try? Data(contentsOf: state.appendingPathComponent("auth.json")),
              let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return !auth.isEmpty
    }

    func boot(notice:(String) -> Void,progress: (RuntimePhase) -> Void) throws {
        for directory in [support, documents, state] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        do { try ProviderLibrary(state:state,deviceCredentials:true).recover() } catch {
            // Leave the journal intact for replay. Terminal must still be available.
            notice("A provider change could not be restored. Open Models and Providers to review your connections.")
        }
        let settings = PiSettingsFile(url:state.appendingPathComponent("settings.json"))
        if let backup = try settings.recoverForBoot() {
            notice("Pi started with default settings. Your previous settings are saved in /state/" + backup.lastPathComponent + ".")
        }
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
        // Dedicated staging names make an interrupted extraction recoverable on next launch.
        let stage = support.appendingPathComponent("PocketPi-Install-Staging",isDirectory:true)
        if files.fileExists(atPath:stage.path) { try files.removeItem(at:stage) }
        if !files.fileExists(atPath:install.path) {
            progress(upgrading ? .updating : .preparing)
            guard let archive = Bundle.main.url(forResource: "root.tar", withExtension: "gz") else {
                throw PocketError(String(localized:"The bundled Linux filesystem is missing."))
            }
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
        for installed in [root,modules] where files.fileExists(atPath:installed.path) {
            var url = installed
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try url.setResourceValues(attributes)
        }
        progress(.opening)
        guard let tools = Bundle.main.url(forResource:"NativeTools",withExtension:nil) else { throw PocketError(String(localized:"The bundled Pi tools are missing.")) }
        let status = pp_boot(root.appendingPathComponent("data").path,documents.path,state.path,tools.path,upgrading ? modules.path : "") {
            NotificationCenter.default.post(name:Notification.Name("PocketPiGuestActivityChanged"),object:nil)
        }
        if status != 0 { throw ReopenRequired(status:status) }
    }
}
