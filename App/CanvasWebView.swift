import SwiftUI
import WebKit
import CryptoKit

struct CanvasEvent: Identifiable {
    let id = UUID()
    let name: String
    let payload: String
    let isPrompt: Bool
    let session: UUID
    let folder: UUID?
}

/// An element the user picked on the canvas, so they can tell Pi what to change about it.
struct CanvasPick: Identifiable, Equatable {
    let id = UUID()
    let selector: String
    let html: String
    let text: String
}

/// A console line or page error from the canvas.
struct CanvasLogEntry: Identifiable {
    let id = UUID()
    let level: String
    let text: String
    let date = Date()
}

/// LiveCanvas reaches the live web view through this (export, printing) without re-rendering for it.
@MainActor final class CanvasHandle {
    weak var webView: WKWebView?
}

/// Native colours and fonts as CSS custom properties, for light and dark, so canvases look at home in the app.
enum CanvasTheme {
    private static func css(_ color: UIColor, dark: Bool) -> String {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        if a < 0.999 { return "rgba(\(byte(r)),\(byte(g)),\(byte(b)),\(String(format: "%.3f", a)))" }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
    static var accentHex: String { css(UIColor(named: "AccentColor") ?? .systemBlue, dark: false) }
    static var script: String {
        let tokens: [(String, UIColor)] = [
            ("accent", UIColor(named: "AccentColor") ?? .systemBlue),
            ("background", .systemBackground), ("secondary-background", .secondarySystemBackground),
            ("grouped-background", .systemGroupedBackground), ("text", .label), ("secondary-text", .secondaryLabel),
            ("tertiary-text", .tertiaryLabel), ("separator", .separator), ("fill", .tertiarySystemFill),
            ("red", .systemRed), ("orange", .systemOrange), ("green", .systemGreen), ("blue", .systemBlue), ("purple", .systemPurple)
        ]
        func block(_ dark: Bool) -> String { tokens.map { "--pocketpi-\($0.0):\(css($0.1, dark: dark));" }.joined() }
        let sheet = ":root{color-scheme:light dark;--pocketpi-font:-apple-system,system-ui,sans-serif;--pocketpi-mono:ui-monospace,Menlo,monospace;--pocketpi-radius:12px;"
            + block(false) + "}@media (prefers-color-scheme: dark){:root{" + block(true) + "}}"
        let literal = (try? JSONEncoder().encode(sheet)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return "(() => { const style = document.createElement('style'); style.id = 'pocketpi-theme'; style.textContent = " + literal
            + "; (document.head || document.documentElement).appendChild(style); })();"
    }
}

/// `pocketpi.state`: a small JSON object per canvas, kept by the app so it survives reloads and launches.
enum CanvasState {
    static let limit = 256 * 1024
    private static func file(for directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(directory.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return Workspace().support.appendingPathComponent("CanvasState", isDirectory: true).appendingPathComponent(digest + ".json")
    }
    /// Writes run in order on one queue; the latest state is also kept in memory so a reload never reads a stale file.
    private static let queue = DispatchQueue(label: "PocketPi.Canvas.State", qos: .utility)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var latest: [URL: String] = [:]
    static func load(_ directory: URL) -> String {
        let target = file(for: directory)
        lock.lock(); let cached = latest[target]; lock.unlock()
        if let cached { return cached }
        guard let data = try? Data(contentsOf: target), data.count <= limit,
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any],
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
    static func save(_ json: String, for directory: URL) {
        let data = Data(json.utf8)
        guard data.count <= limit, (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return }
        let target = file(for: directory)
        lock.lock(); latest[target] = json; lock.unlock()
        queue.async {
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

/// Libraries bundled with the app, served offline under a reserved path.
private let canvasLibraries = ["_pocketpi/chart.js":"CanvasLib-chart","_pocketpi/marked.js":"CanvasLib-marked"]

private final class CanvasScheme: NSObject, WKURLSchemeHandler {
    let files: CanvasFiles
    init(directory: URL) { files = CanvasFiles(directory:directory) }
    private var active = Set<ObjectIdentifier>()
    private let queue = DispatchQueue(label:"PocketPi.Canvas.Resources",qos:.userInitiated)
    private let policy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; media-src 'self' blob:; connect-src 'self'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; worker-src 'none'"
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == "pocketpi-canvas", url.host == "workspace", task.request.httpMethod == "GET" else { task.didFailWithError(URLError(.unsupportedURL)); return }
        let id = ObjectIdentifier(task as AnyObject)
        active.insert(id)
        let path = String(url.path.dropFirst())
        let library = canvasLibraries[path]
        queue.async { [files,policy] in
            let result = Result { () throws -> Data in
                if let name = library {
                    guard let file = Bundle.main.url(forResource:name,withExtension:"js") else { throw PocketError("This library isn’t included in this build.") }
                    return try Data(contentsOf:file)
                }
                return try files.read(path)
            }
            DispatchQueue.main.async {
                guard self.active.remove(id) != nil else { return }
                do {
                    let data = try result.get()
                    let headers = ["Content-Type":CanvasFiles.mime(path),"Cache-Control":"no-store","Content-Security-Policy":policy,"X-Content-Type-Options":"nosniff"]
                    guard let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:headers) else { throw URLError(.badServerResponse) }
                    task.didReceive(response); task.didReceive(data); task.didFinish()
                } catch { task.didFailWithError(error) }
            }
        }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { active.remove(ObjectIdentifier(task as AnyObject)) }
}

/// Answers `pocketpi.read(path)` with UTF-8 text from the working folder (read-only, size-capped).
/// Used by both the live canvas and Pi's inspector, so a page that loads data renders the same for both.
@MainActor private final class CanvasDataReader: NSObject, WKScriptMessageHandlerWithReply {
    let directory: () -> URL?
    let token: () -> String
    var watch: (String) -> Void = { _ in }
    init(directory: @escaping () -> URL?, token: @escaping () -> String) {
        self.directory = directory; self.token = token
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let expected = token()
        guard let directory = directory(), message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "pocketpi-canvas",
              let body = message.body as? [String:Any], let sent = body["token"] as? String, !expected.isEmpty, sent == expected,
              let path = body["path"] as? String, path.utf8.count <= 1024 else { return (nil,"This read isn’t allowed.") }
        let files = CanvasFiles(directory:directory)
        let result = await Task.detached(priority:.userInitiated) { () -> Result<String,Error> in
            Result<String,Error> { () throws -> String in
                let data = try files.readWorkspace(path)
                guard let text = String(data:data,encoding:.utf8) else { throw PocketError("Only UTF-8 text files can be read.") }
                return text
            }
        }.value
        switch result {
        case .success(let text):
            // A reload while the file was being read belongs to a different page; don't watch for it.
            if token() == expected { watch(path) }
            return (text,nil)
        case .failure(let error):
            return (nil,error.localizedDescription)
        }
    }
}

struct CanvasWebView: UIViewRepresentable {
    let directory: URL
    let revision: Int
    let session: UUID
    let folder: UUID?
    let receive: (CanvasEvent) -> Void
    let failure: (String) -> Void
    /// A JavaScript error or unhandled rejection in the page, so a broken canvas never just looks blank.
    var pageError: (String) -> Void = { _ in }
    /// A live reload (not the first load) finished.
    var reloaded: () -> Void = {}
    /// While true, the next tap on the page picks an element instead of activating it.
    var picking = false
    var picked: (CanvasPick) -> Void = { _ in }
    var logged: (CanvasLogEntry) -> Void = { _ in }
    var copied: () -> Void = {}
    var handle: CanvasHandle? = nil
    /// False while the canvas is off screen; file watchers close until it returns.
    var active = true

    /// WebKit content-blocker filters don't support alternation, so each scheme gets its own rule.
    static let offlineRules = #"""
    [
      {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}
    ]
    """#

    /// The page-side bridge: `window.pocketpi` plus error and console capture and element picking.
    static func bootstrap(token: String, state: String, handler: String, reader: String?) -> String {
        #"""
        (() => {
          const handlers = window.webkit.messageHandlers;
          const post = (type,name,value) => handlers.__HANDLER__.postMessage({token:"__TOKEN__",type,name,value:String(value)});
          const active = () => !!(navigator.userActivation && navigator.userActivation.isActive);
          // Limits are in UTF-8 bytes, the way the app measures them.
          const bytes = text => new TextEncoder().encode(text).length;
          // Cuts on whole characters, so an emoji is never split into an invalid half.
          const clip = (text,count) => {
            const cut = Array.from(String(text)).slice(0,count).join("");
            return cut.toWellFormed ? cut.toWellFormed() : cut;
          };
          const deliver = (type,name,value) => {
            if (!active()) throw Error("Interact with the canvas first");
            const data = JSON.stringify(value);
            if (typeof data !== "string" || bytes(data) > 8192) throw Error("Canvas event is too large");
            post(type,name,data);
          };
          const describe = value => {
            if (value instanceof Error) return String(value) + (value.stack ? "\n" + value.stack : "");
            try { return typeof value === "string" ? value : JSON.stringify(value); } catch (_) { return String(value); }
          };
          let reported = 0;
          const report = message => {
            if (reported++ > 4) return;
            try { post("error","error",clip(message,2000)); } catch (_) {}
          };
          window.addEventListener("error",event => report((event.message || "Script error") + (event.filename ? " (" + event.filename.split("/").pop() + ":" + event.lineno + ")" : "")));
          window.addEventListener("unhandledrejection",event => report("Unhandled promise rejection: " + ((event.reason && event.reason.message) || event.reason)));
          let logged = 0, windowStart = Date.now();
          for (const level of ["log","info","warn","error"]) {
            const original = console[level];
            console[level] = function(...args) {
              try {
                const now = Date.now();
                if (now - windowStart > 1000) { windowStart = now; logged = 0; }
                if (logged++ < 40) post("console",level,clip(args.map(describe).join(" "),1000));
              } catch (_) {}
              return original.apply(this,args);
            };
          }
          const store = __STATE__;
          // Saves right away, then at most every 250 ms while changes keep coming, and once more as the page goes away.
          let timer = null, lastSave = 0, dirty = false;
          const flush = () => {
            clearTimeout(timer); timer = null;
            if (!dirty) return;
            dirty = false; lastSave = Date.now();
            const data = JSON.stringify(store);
            if (bytes(data) <= 262144) post("state","state",data);
            else report("pocketpi.state is larger than 256 KB, so the latest change wasn't saved.");
          };
          const persist = () => {
            dirty = true;
            if (timer) return;
            timer = setTimeout(flush,Math.max(0,250 - (Date.now() - lastSave)));
          };
          window.addEventListener("pagehide",flush);
          const clone = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value));
          const state = Object.freeze({
            get:(key,fallback=null) => Object.prototype.hasOwnProperty.call(store,key) ? clone(store[key]) : fallback,
            set:(key,value) => {
              if (typeof key !== "string" || !key) throw Error("State keys must be non-empty strings");
              if (value === undefined) delete store[key]; else store[key] = clone(value);
              persist();
            },
            remove:key => { delete store[key]; persist(); },
            keys:() => Object.keys(store),
            clear:() => { for (const key of Object.keys(store)) delete store[key]; persist(); }
          });
          const read = path => {
            if (typeof path !== "string" || !path || path.length > 1024) return Promise.reject(Error("Pass a path relative to the working folder"));
            const reader = "__READER__";
            if (!reader || !handlers[reader]) return Promise.reject(Error("Reading files isn't available here"));
            return handlers[reader].postMessage({token:"__TOKEN__",path});
          };
          const haptics = ["light","medium","heavy","soft","rigid","selection","success","warning","error"];
          let picking = false, outline = null;
          const selectorFor = element => {
            if (element.id) return "#" + CSS.escape(element.id);
            const parts = [];
            for (let node = element; node && node.nodeType === 1 && node !== document.documentElement && parts.length < 5; node = node.parentElement) {
              if (node.id) { parts.unshift("#" + CSS.escape(node.id)); break; }
              let part = node.localName + [...node.classList].slice(0,2).map(name => "." + CSS.escape(name)).join("");
              const parent = node.parentElement;
              if (parent) {
                const same = [...parent.children].filter(child => child.localName === node.localName);
                if (same.length > 1) part += ":nth-of-type(" + (same.indexOf(node) + 1) + ")";
              }
              parts.unshift(part);
            }
            return parts.join(" > ");
          };
          const highlight = element => {
            if (!outline) {
              outline = document.createElement("div");
              outline.style.cssText = "position:fixed;pointer-events:none;z-index:2147483647;border:2px solid __ACCENT__;border-radius:6px;background:rgba(127,127,127,.14);transition:all .08s ease-out";
              document.documentElement.appendChild(outline);
            }
            const box = element.getBoundingClientRect();
            Object.assign(outline.style,{left:(box.left-3)+"px",top:(box.top-3)+"px",width:(box.width+6)+"px",height:(box.height+6)+"px",display:"block"});
          };
          const swallow = event => { if (picking) { event.preventDefault(); event.stopPropagation(); } };
          document.addEventListener("pointermove",event => {
            if (!picking) return;
            const element = document.elementFromPoint(event.clientX,event.clientY);
            if (element && element !== outline) highlight(element);
          },true);
          document.addEventListener("pointerdown",swallow,true);
          document.addEventListener("pointerup",swallow,true);
          document.addEventListener("click",event => {
            if (!picking) return;
            event.preventDefault(); event.stopPropagation();
            const element = document.elementFromPoint(event.clientX,event.clientY) || event.target;
            if (!element || element === outline || element.nodeType !== 1) return;
            highlight(element);
            picking = false;
            post("pick","pick",JSON.stringify({selector:selectorFor(element),html:clip(element.outerHTML,1500),text:clip((element.innerText || "").trim(),300)}));
            setTimeout(() => { if (outline && !picking) outline.style.display = "none"; },1200);
          },true);
          Object.defineProperty(window,"__pocketpiNative",{value:Object.freeze({
            pick:on => { picking = !!on; if (!picking && outline) outline.style.display = "none"; }
          })});
          Object.defineProperty(window,"pocketpi",{value:Object.freeze({
            emit:(name,value=null)=>deliver("event",name,value),
            prompt:text=>deliver("prompt","prompt",text),
            state,
            read,
            onChange:callback => window.addEventListener("pocketpi-change",event => callback(event.detail.path)),
            haptic:(style="light") => { if (haptics.includes(style)) post("haptic",style,""); },
            copy:value => {
              if (!active()) throw Error("Interact with the canvas first");
              const text = String(value);
              if (bytes(text) > 65536) throw Error("Text is too long to copy");
              post("copy","copy",text);
            }
          })});
        })();
        """#
        .replacingOccurrences(of:"__HANDLER__",with:handler)
        .replacingOccurrences(of:"__TOKEN__",with:token)
        .replacingOccurrences(of:"__READER__",with:reader ?? "")
        .replacingOccurrences(of:"__ACCENT__",with:CanvasTheme.accentHex)
        .replacingOccurrences(of:"__STATE__",with:state)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(CanvasScheme(directory:directory),forURLScheme:"pocketpi-canvas")
        config.userContentController.add(context.coordinator,name:"pocketpiCanvas")
        let coordinator = context.coordinator
        let reader = CanvasDataReader(directory:{ [weak coordinator] in coordinator?.owner.directory },token:{ [weak coordinator] in coordinator?.token ?? "" })
        reader.watch = { [weak coordinator] path in coordinator?.watchFile(path) }
        config.userContentController.addScriptMessageHandler(reader,contentWorld:.page,name:"pocketpiCanvasData")
        let view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.accessibilityIdentifier = "canvas-preview"
        // Not opaque white: every live reload flashed white in dark mode.
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        view.scrollView.backgroundColor = .systemBackground
        view.underPageBackgroundColor = .systemBackground
        context.coordinator.webView = view
        handle?.webView = view
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        let changed = c.revision != revision || c.owner.session != session
        c.owner = self
        handle?.webView = view
        c.setActive(active)
        if c.picking != picking {
            c.picking = picking
            c.sendPicking(to:view)
        }
        guard changed else { return }
        // A live reload keeps the reader where they were instead of jumping back to the top.
        if c.revision != nil, view.url != nil { c.restoreOffset = view.scrollView.contentOffset; c.announceReload = true }
        // The new page reads its own files; the old page may still save its state once as it unloads.
        c.stopWatching()
        c.revision = revision; c.lastToken = c.token; c.token = UUID().uuidString
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source:CanvasTheme.script,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        controller.addUserScript(WKUserScript(source:Self.bootstrap(token:c.token,state:CanvasState.load(directory),handler:"pocketpiCanvas",reader:"pocketpiCanvasData"),
                                              injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let token = c.token
        let page = URLRequest(url:URL(string:"pocketpi-canvas://workspace/index.html")!,cachePolicy:.reloadIgnoringLocalCacheData)
        // The offline rules are compiled once per view; recompiling on every live reload delayed each update.
        if let list = c.ruleList {
            controller.removeAllContentRuleLists(); controller.add(list)
            view.load(page)
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"PocketPiCanvasOfflineV1",encodedContentRuleList:Self.offlineRules) { [weak view,weak c] list,error in
            guard let view, let c, c.token == token else { return }
            guard let list else { c.owner.failure(error?.localizedDescription ?? "Could not isolate the canvas."); return }
            c.ruleList = list
            controller.removeAllContentRuleLists(); controller.add(list)
            view.load(page)
        }
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.token = ""; view.stopLoading()
        coordinator.stopWatching()
        view.configuration.userContentController.removeScriptMessageHandler(forName:"pocketpiCanvas")
        view.configuration.userContentController.removeScriptMessageHandler(forName:"pocketpiCanvasData",contentWorld:.page)
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var owner: CanvasWebView, revision: Int?, token = "", lastToken = ""
        var ruleList: WKContentRuleList?
        var restoreOffset: CGPoint?
        var announceReload = false
        var picking = false
        weak var webView: WKWebView?
        /// Paths the page has read (at most 16), their open watchers, and what each file looked like.
        private var wanted = Set<String>()
        private var watched: [String:[DispatchSourceFileSystemObject]] = [:]
        private var signatures: [String:String] = [:]
        private var watching = true
        private var pendingChanges = Set<String>()
        private var changeGeneration = 0
        private var lastHaptic = Date.distantPast
        init(_ owner: CanvasWebView) { self.owner = owner }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            decisionHandler(action.targetFrame?.isMainFrame == true && url?.scheme == "pocketpi-canvas" && url?.host == "workspace" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { owner.failure(error.localizedDescription) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // A fresh page starts with picking off; turn it back on if the user is still choosing an element.
            if picking { sendPicking(to:webView) }
            let offset = restoreOffset; restoreOffset = nil
            if announceReload { announceReload = false; owner.reloaded() }
            guard let offset else { return }
            // Restore after layout, and once more for pages that finish drawing a moment later.
            func restore() {
                let scroll = webView.scrollView, inset = scroll.adjustedContentInset
                let bottom = max(-inset.top,scroll.contentSize.height - scroll.bounds.height + inset.bottom)
                scroll.setContentOffset(CGPoint(x:max(-inset.left,offset.x),y:min(max(-inset.top,offset.y),bottom)),animated:false)
            }
            DispatchQueue.main.async { restore() }
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.25) { [weak webView] in
                if let webView, webView.scrollView.contentOffset.y < offset.y - 1 { restore() }
            }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { owner.failure(error.localizedDescription) }
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "workspace",
                  message.frameInfo.request.url?.scheme == "pocketpi-canvas",
                  let body = message.body as? [String:String], let sent = body["token"], let kind = body["type"],
                  !token.isEmpty, sent == token || (kind == "state" && !lastToken.isEmpty && sent == lastToken),
                  ["prompt","event","error","console","state","pick","haptic","copy"].contains(kind),
                  let name = body["name"], name.range(of:"^[A-Za-z0-9_.-]{1,64}$",options:.regularExpression) != nil,
                  let raw = body["value"] else { return }
            let limit = kind == "state" ? CanvasState.limit : kind == "copy" ? 65536 : 8192
            guard raw.utf8.count <= limit else { return }
            switch kind {
            // Errors and console lines are only shown to the user; nothing reaches Pi unless they send it.
            case "error": owner.pageError(raw); owner.logged(CanvasLogEntry(level:"error",text:raw)); return
            case "console": owner.logged(CanvasLogEntry(level:name,text:raw)); return
            case "state": CanvasState.save(raw,for:owner.directory); return
            case "pick":
                guard picking else { return }
                guard let data = raw.data(using:.utf8), let fields = try? JSONSerialization.jsonObject(with:data) as? [String:String] else {
                    // The page already left picking mode; let the person tap again instead of leaving the prompt stuck.
                    if let webView { sendPicking(to:webView) }
                    return
                }
                picking = false
                owner.picked(CanvasPick(selector:fields["selector"] ?? "",html:fields["html"] ?? "",text:fields["text"] ?? ""))
                return
            case "haptic": playHaptic(name); return
            case "copy": UIPasteboard.general.string = raw; owner.copied(); return
            default: break
            }
            var payload = raw
            if kind == "prompt" {
                guard let text = try? JSONDecoder().decode(String.self,from:Data(raw.utf8)), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
                payload = text
            }
            owner.receive(CanvasEvent(name:name,payload:payload,isPrompt:kind == "prompt",session:owner.session,folder:owner.folder))
        }
        private func playHaptic(_ style:String) {
            // At most twenty a second, so a page can't buzz continuously.
            guard Date().timeIntervalSince(lastHaptic) > 0.05 else { return }
            lastHaptic = Date()
            switch style {
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
            case "selection": UISelectionFeedbackGenerator().selectionChanged()
            case "medium": UIImpactFeedbackGenerator(style:.medium).impactOccurred()
            case "heavy": UIImpactFeedbackGenerator(style:.heavy).impactOccurred()
            case "soft": UIImpactFeedbackGenerator(style:.soft).impactOccurred()
            case "rigid": UIImpactFeedbackGenerator(style:.rigid).impactOccurred()
            default: UIImpactFeedbackGenerator(style:.light).impactOccurred()
            }
        }
        func sendPicking(to view:WKWebView) {
            view.evaluateJavaScript("window.__pocketpiNative && window.__pocketpiNative.pick(" + (picking ? "true" : "false") + ")")
        }
        private func location(_ path:String) -> URL { CanvasFiles(directory:owner.directory).workspace.appendingPathComponent(path) }
        /// Modification date, size and file number, so a neighbour changing in the same folder isn't reported as this file.
        private func signature(_ path:String) -> String {
            guard let values = try? FileManager.default.attributesOfItem(atPath:location(path).path) else { return "missing" }
            let date = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(date)|\((values[.size] as? NSNumber)?.int64Value ?? -1)|\((values[.systemFileNumber] as? NSNumber)?.int64Value ?? -1)"
        }
        /// Files the page has read are watched; a change fires `pocketpi-change` so dashboards update in place.
        func watchFile(_ path:String) {
            guard !token.isEmpty, wanted.contains(path) || wanted.count < 16 else { return }
            if wanted.insert(path).inserted { signatures[path] = signature(path) }
            if watching && watched[path] == nil { openWatch(path) }
        }
        private func openWatch(_ path:String) {
            let file = location(path)
            var sources:[DispatchSourceFileSystemObject] = []
            for url in [file,file.deletingLastPathComponent()] {
                let fd = open(url.path,O_EVTONLY)
                guard fd >= 0 else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.extend],queue:.main)
                source.setCancelHandler { close(fd) }
                source.setEventHandler { [weak self] in self?.fileChanged(path) }
                source.resume(); sources.append(source)
            }
            watched[path] = sources
        }
        private func closeWatches() {
            for sources in watched.values { sources.forEach { $0.cancel() } }
            watched.removeAll(); pendingChanges.removeAll()
        }
        func stopWatching() {
            closeWatches()
            wanted.removeAll(); signatures.removeAll()
        }
        /// Off screen the watchers close; back on screen they reopen and report anything that changed meanwhile.
        func setActive(_ now:Bool) {
            guard now != watching else { return }
            watching = now
            if !now { closeWatches(); return }
            for path in wanted {
                openWatch(path)
                announceIfChanged(path)
            }
        }
        private func announceIfChanged(_ path:String) {
            let now = signature(path)
            guard signatures[path] != now else { return }
            signatures[path] = now
            guard let data = try? JSONSerialization.data(withJSONObject:[path]), let list = String(data:data,encoding:.utf8) else { return }
            webView?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('pocketpi-change',{detail:{path:" + list + "[0]}}))")
        }
        private func fileChanged(_ path:String) {
            pendingChanges.insert(path); changeGeneration += 1
            let generation = changeGeneration
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.2) { [weak self] in
                guard let self, self.changeGeneration == generation else { return }
                let paths = self.pendingChanges; self.pendingChanges.removeAll()
                for path in paths where self.watching && self.wanted.contains(path) {
                    // A save that replaces the file needs a fresh watch on the new one.
                    self.watched.removeValue(forKey:path)?.forEach { $0.cancel() }
                    self.openWatch(path)
                    self.announceIfChanged(path)
                }
            }
        }
    }
}

/// Lets Pi see the canvas the way the user does: renders it offscreen, then returns a screenshot with the
/// page's title, visible text, console output and JavaScript errors.
@MainActor enum CanvasInspector {
    @MainActor private final class Capture: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var errors:[String] = []
        var console:[[String:String]] = []
        var finished:CheckedContinuation<Void,Error>?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String:String], let type = body["type"] else { return }
            if type == "error", errors.count < 20 { errors.append(body["value"] ?? "") }
            if type == "console", console.count < 60 { console.append(["level":body["name"] ?? "log","text":body["value"] ?? ""]) }
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Same rule as the live canvas: frames stay blank there, so Pi mustn't see them working here.
            let url = action.request.url
            decisionHandler(action.targetFrame?.isMainFrame == true && url?.scheme == "pocketpi-canvas" && url?.host == "workspace" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(error) }
        func finish(_ error:Error?) {
            guard let continuation = finished else { return }
            finished = nil
            if let error { continuation.resume(throwing:error) } else { continuation.resume() }
        }
    }

    /// Resolves once, from the callback or the timer, whichever comes first.
    @MainActor private final class Reply<Value> {
        var continuation: CheckedContinuation<Value,Error>?
        func resolve(_ result:Result<Value,Error>) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(with:result)
        }
    }
    /// A page stuck in a script loop never answers WebKit callbacks; without a limit Pi's native tools would wait forever.
    private static func bounded<T>(_ seconds:TimeInterval, _ start:(@escaping (Result<T,Error>) -> Void) -> Void) async throws -> T {
        let reply = Reply<T>()
        return try await withCheckedThrowingContinuation { continuation in
            reply.continuation = continuation
            DispatchQueue.main.asyncAfter(deadline:.now() + max(0.5,seconds)) {
                reply.resolve(.failure(PocketError(String(localized:"The canvas stopped responding. A script on the page may be stuck in a loop."))))
            }
            start { result in reply.resolve(result) }
        }
    }

    static func inspect(directory:URL?, args:[String:Any], deadline:Date) async throws -> [String:Any] {
        guard let directory, FileManager.default.fileExists(atPath:directory.appendingPathComponent("index.html").path) else {
            throw PocketError(String(localized:"There is no canvas yet. Create .pocketpi/canvas/index.html in the working folder first."))
        }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive })?.keyWindow else {
            throw PocketError(String(localized:"Open PocketPi to inspect the canvas."))
        }
        let width = CGFloat(min(1280,max(320,(args["width"] as? Int) ?? 390)))
        let dark = (args["appearance"] as? String) == "dark"
        let rules:WKContentRuleList = try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"PocketPiCanvasOfflineV1",encodedContentRuleList:CanvasWebView.offlineRules) { list,error in
                if let list { continuation.resume(returning:list) }
                else { continuation.resume(throwing:error ?? PocketError(String(localized:"Could not isolate the canvas."))) }
            }
        }
        let capture = Capture()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(CanvasScheme(directory:directory),forURLScheme:"pocketpi-canvas")
        config.userContentController.add(capture,name:"pocketpiInspect")
        config.userContentController.addScriptMessageHandler(CanvasDataReader(directory:{ directory },token:{ "inspect" }),contentWorld:.page,name:"pocketpiInspectData")
        config.userContentController.add(rules)
        config.userContentController.addUserScript(WKUserScript(source:CanvasTheme.script,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        config.userContentController.addUserScript(WKUserScript(source:CanvasWebView.bootstrap(token:"inspect",state:CanvasState.load(directory),handler:"pocketpiInspect",reader:"pocketpiInspectData"),
                                                                injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let view = WKWebView(frame:CGRect(x:0,y:0,width:width,height:844),configuration:config)
        view.overrideUserInterfaceStyle = dark ? .dark : .light
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        view.navigationDelegate = capture
        // WebKit only paints web views that are in a window, so render it behind everything else.
        let host = UIView(frame:view.frame)
        host.isUserInteractionEnabled = false
        host.accessibilityElementsHidden = true
        host.addSubview(view)
        window.insertSubview(host,at:0)
        defer {
            view.stopLoading()
            host.removeFromSuperview()
            config.userContentController.removeScriptMessageHandler(forName:"pocketpiInspect")
            config.userContentController.removeScriptMessageHandler(forName:"pocketpiInspectData",contentWorld:.page)
        }
        let wait = max(2,min(15,deadline.timeIntervalSinceNow - 8))
        try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<Void,Error>) in
            capture.finished = continuation
            view.load(URLRequest(url:URL(string:"pocketpi-canvas://workspace/index.html")!,cachePolicy:.reloadIgnoringLocalCacheData))
            DispatchQueue.main.asyncAfter(deadline:.now() + wait) {
                capture.finish(PocketError(String(localized:"The canvas didn’t finish loading in time.")))
            }
        }
        // Give scripts, charts and fonts a moment to settle, as they would on screen.
        try? await Task.sleep(for:.milliseconds(700))
        let summary:String = try await bounded(min(5,deadline.timeIntervalSinceNow - 3)) { done in
            view.evaluateJavaScript("JSON.stringify({title:document.title,height:Math.ceil(Math.max(document.documentElement.scrollHeight,document.body ? document.body.scrollHeight : 0)),text:(document.body ? document.body.innerText : '').slice(0,6000)})") { value,_ in
                done(.success(value as? String ?? "{}"))
            }
        }
        let info = (try? JSONSerialization.jsonObject(with:Data(summary.utf8))) as? [String:Any] ?? [:]
        let pageHeight = (info["height"] as? Int) ?? 844
        let height = CGFloat(min(2400,max(400,pageHeight)))
        view.frame.size.height = height; host.frame.size.height = height
        view.layoutIfNeeded()
        try? await Task.sleep(for:.milliseconds(200))
        let image:UIImage = try await bounded(min(8,deadline.timeIntervalSinceNow - 1)) { done in
            let snapshot = WKSnapshotConfiguration()
            snapshot.snapshotWidth = NSNumber(value:Double(min(width,800)))
            view.takeSnapshot(with:snapshot) { image,error in
                if let image { done(.success(image)) }
                else { done(.failure(error ?? PocketError(String(localized:"Couldn’t capture the canvas.")))) }
            }
        }
        // Snapshots come at screen scale (3× on most iPhones). Model providers limit image size, so keep the
        // long side at 2000 pixels and at most 2× the page's points.
        let factor = min(2,2000 / max(1,max(image.size.width,image.size.height)))
        let size = CGSize(width:(image.size.width * factor).rounded(),height:(image.size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        let scaled = UIGraphicsImageRenderer(size:size,format:format).image { context in
            (dark ? UIColor.black : UIColor.white).setFill()
            context.fill(CGRect(origin:.zero,size:size))
            image.draw(in:CGRect(origin:.zero,size:size))
        }
        guard let jpeg = scaled.jpegData(compressionQuality:0.72) else { throw PocketError(String(localized:"Couldn’t capture the canvas.")) }
        let result:[String:Any] = [
            "title":info["title"] as? String ?? "", "width":Int(width), "height":pageHeight, "appearance":dark ? "dark" : "light",
            "errors":capture.errors, "console":capture.console, "text":info["text"] as? String ?? "",
            "note":pageHeight > 2400 ? "The screenshot shows the first 2400 points of a taller page." : ""
        ]
        return ["image":jpeg.base64EncodedString(),"result":result]
    }
}
