import SwiftUI
import WebKit

struct CanvasEvent: Identifiable {
    let id = UUID()
    let name: String
    let payload: String
    let isPrompt: Bool
    let session: UUID
    let folder: UUID?
}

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
        queue.async { [files,policy] in
            let result = Result { try files.read(path) }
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
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(CanvasScheme(directory:directory),forURLScheme:"pocketpi-canvas")
        config.userContentController.add(context.coordinator,name:"pocketpiCanvas")
        let view = WKWebView(frame:.zero,configuration:config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.accessibilityIdentifier = "canvas-preview"
        // Not opaque white: every live reload flashed white in dark mode.
        view.isOpaque = false
        view.backgroundColor = .systemBackground
        view.scrollView.backgroundColor = .systemBackground
        view.underPageBackgroundColor = .systemBackground
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        let changed = c.revision != revision || c.owner.session != session
        c.owner = self
        guard changed else { return }
        // A live reload keeps the reader where they were instead of jumping back to the top.
        if c.revision != nil, view.url != nil { c.restoreOffset = view.scrollView.contentOffset; c.announceReload = true }
        c.revision = revision; c.token = UUID().uuidString
        let script = """
        (() => {
          const post = (type,name,value) => window.webkit.messageHandlers.pocketpiCanvas.postMessage({token:"\(c.token)",type,name,value});
          const deliver = (type,name,value) => {
            if (!navigator.userActivation.isActive) throw Error("Interact with the canvas first");
            const data = JSON.stringify(value);
            if (typeof data !== "string" || data.length > 8192) throw Error("Canvas event is too large");
            post(type,name,data);
          };
          let reported = 0;
          const report = message => {
            if (reported++ > 4) return;
            try { post("error","error",String(message).slice(0,2000)); } catch (_) {}
          };
          window.addEventListener("error",event => report((event.message || "Script error") + (event.filename ? " (" + event.filename.split("/").pop() + ":" + event.lineno + ")" : "")));
          window.addEventListener("unhandledrejection",event => report("Unhandled promise rejection: " + ((event.reason && event.reason.message) || event.reason)));
          Object.defineProperty(window,"pocketpi",{value:Object.freeze({
            emit:(name,value=null)=>deliver("event",name,value),
            prompt:text=>deliver("prompt","prompt",text)
          })});
        })();
        """
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source:script,injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let token = c.token
        let rules = #"""
        [
          {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}
        ]
        """#
        let page = URLRequest(url:URL(string:"pocketpi-canvas://workspace/index.html")!,cachePolicy:.reloadIgnoringLocalCacheData)
        // The offline rules are compiled once per view; recompiling on every live reload delayed each update.
        if let list = c.ruleList {
            controller.removeAllContentRuleLists(); controller.add(list)
            view.load(page)
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"PocketPiCanvasOfflineV1",encodedContentRuleList:rules) { [weak view,weak c] list,error in
            guard let view, let c, c.token == token else { return }
            guard let list else { c.owner.failure(error?.localizedDescription ?? "Could not isolate the canvas."); return }
            c.ruleList = list
            controller.removeAllContentRuleLists(); controller.add(list)
            view.load(page)
        }
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.token = ""; view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName:"pocketpiCanvas")
    }
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var owner: CanvasWebView, revision: Int?, token = ""
        var ruleList: WKContentRuleList?
        var restoreOffset: CGPoint?
        var announceReload = false
        init(_ owner: CanvasWebView) { self.owner = owner }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            decisionHandler(action.targetFrame?.isMainFrame == true && url?.scheme == "pocketpi-canvas" && url?.host == "workspace" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { owner.failure(error.localizedDescription) }
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "workspace",
                  message.frameInfo.request.url?.scheme == "pocketpi-canvas",
                  let body = message.body as? [String:String], !token.isEmpty, body["token"] == token,
                  let kind = body["type"], ["prompt","event","error"].contains(kind),
                  let name = body["name"], name.range(of:"^[A-Za-z0-9_.-]{1,64}$",options:.regularExpression) != nil,
                  let raw = body["value"], raw.utf8.count <= 8192 else { return }
            // Errors are only shown to the user; nothing reaches Pi unless they choose to send it.
            if kind == "error" { owner.pageError(raw); return }
            var payload = raw
            if kind == "prompt" {
                guard let text = try? JSONDecoder().decode(String.self,from:Data(raw.utf8)), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
                payload = text
            }
            owner.receive(CanvasEvent(name:name,payload:payload,isPrompt:kind == "prompt",session:owner.session,folder:owner.folder))
        }
    }
}
