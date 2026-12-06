import SwiftUI
import WebKit

@MainActor
final class PocketBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var location = ""
    @Published private var addressDraft: String?
    private var editingLocation: String?
    private var locationObservation: NSKeyValueObservation?
    @Published var title = ""
    @Published var loading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var errorMessage: String?
    private let world = WKContentWorld.world(name: "PocketPi.Browser")
    private var watch: DispatchSourceFileSystemObject?
    private var processing = false
    private var pendingPage:(navigation:WKNavigation,reply:CheckedContinuation<Void,Error>)?
    private var pageTimeout:Task<Void,Never>?
    private let epoch = UUID().uuidString
    private let directory = Workspace().state.appendingPathComponent("browser-ipc", isDirectory: true)
    private lazy var script = Bundle.main.url(forResource:"PocketBrowser", withExtension:"js").flatMap { try? String(contentsOf:$0, encoding:.utf8) }

    lazy var web: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        if let script {
            config.userContentController.addUserScript(WKUserScript(source:script, injectionTime:.atDocumentStart,
                                                                      forMainFrameOnly:true, in:world))
        }
        // Pi can open a page while Chat is visible. Give WebKit the scene's
        // viewport until SwiftUI lays it out in the Browser tab.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        let frame = scene?.keyWindow?.bounds ?? CGRect(x:0,y:0,width:390,height:700)
        let view = WKWebView(frame:frame, configuration:config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        locationObservation = view.observe(\.url) { [weak self] view, _ in
            Task { @MainActor [weak self, weak view] in
                guard let view else { return }
                self?.updateLocation(view.url)
            }
        }
        return view
    }()

    var address: String {
        get { addressDraft ?? location }
        set { addressDraft = newValue }
    }

    func setAddressEditing(_ editing: Bool) {
        if editing {
            editingLocation = location
        } else {
            if let editingLocation, editingLocation != location { addressDraft = nil }
            editingLocation = nil
        }
    }

    func submitAddress() throws {
        try navigate(address)
        addressDraft = nil
    }

    private func updateLocation(_ url: URL?) {
        let current = url?.absoluteString ?? ""
        guard current != location else { return }
        location = current
        if editingLocation == nil { addressDraft = nil }
    }

    func start() throws {
        guard watch == nil else { return }
        let files = FileManager.default
        try files.createDirectory(at:directory, withIntermediateDirectories:true)
        for url in try files.contentsOfDirectory(at:directory, includingPropertiesForKeys:nil)
            where UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil {
                try? files.removeItem(at:url)
        }
        try Data(epoch.utf8).write(to:directory.appendingPathComponent("epoch"), options:.atomic)
        let fd = open(directory.path,O_EVTONLY)
        guard fd >= 0 else { throw PocketError("The browser connection could not start.") }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:.write,queue:.main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.scan() }
        watch = source
        source.resume()
        scan()
    }

    private func scan() {
        guard !processing else { return }
        let files = FileManager.default
        let requests = (try? files.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? []
        guard let file = requests.first(where: {
            $0.pathExtension == "request" && UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil
            && !files.fileExists(atPath:$0.deletingPathExtension().appendingPathExtension("reply").path)
        }) else { return }
        processing = true
        Task {
            let reply = file.deletingPathExtension().appendingPathExtension("reply")
            do {
                guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 131072,
                      let req = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any],
                      req["epoch"] as? String == epoch, let deadline = req["deadline"] as? Double,
                      deadline > Date().timeIntervalSince1970 * 1000, let args = req["args"] as? [String:Any] else {
                    throw PocketError("Expired or unreadable browser request.")
                }
                let result:[String:Any]
                switch req["tool"] as? String ?? "browser" {
                case "browser": result = try await perform(args)
                case "web_search":
                    let page = try await WebSearch.lookup(args["query"] as? String ?? "",limit:args["count"] as? Int ?? 5)
                    result = ["result":page.record]
                default: throw PocketError("Unknown native tool.")
                }
                guard JSONSerialization.isValidJSONObject(result) else { throw PocketError("WebKit returned an unreadable result.") }
                if files.fileExists(atPath:file.path) { try JSONSerialization.data(withJSONObject:result).write(to:reply,options:.atomic) }
            } catch {
                if files.fileExists(atPath:file.path) {
                    try? JSONSerialization.data(withJSONObject:["error":error.localizedDescription]).write(to:reply,options:.atomic)
                }
            }
            processing = false
            scan()
        }
    }

    @discardableResult func navigate(_ address: String) throws -> WKNavigation {
        let text = address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, let url = URL(string:text.contains(":") ? text : "https://" + text),
              ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw PocketError("Enter an HTTP or HTTPS address.")
        }
        errorMessage = nil
        guard let navigation = web.load(URLRequest(url:url)) else { throw PocketError("WebKit could not open that address.") }
        loading = true
        return navigation
    }

    private func perform(_ args: [String:Any]) async throws -> [String:Any] {
        let action = args["action"] as? String
        let navigation:WKNavigation
        switch action {
        case "open": navigation = try navigate(args["url"] as? String ?? "")
        case "back":
            guard let previous = web.goBack() else { throw PocketError("No previous page.") }
            navigation = previous
        case "forward":
            guard let next = web.goForward() else { throw PocketError("No next page.") }
            navigation = next
        case "screenshot":
            guard web.bounds.width > 0 else { throw PocketError("Open the Browser tab to capture its visible contents.") }
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 800
            let picture = try await web.takeSnapshot(configuration:config)
            guard let bytes = picture.jpegData(compressionQuality:0.72) else { throw PocketError("The page could not be captured.") }
            return ["image":bytes.base64EncodedString()]
        case "snapshot","click","fill":
            guard let scheme = web.url?.scheme, ["https","http"].contains(scheme), script != nil else { throw PocketError("Open a web page first.") }
            let result: Any = try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript("return globalThis.pocketBrowser.perform(request)",
                    arguments:["request":args], in:nil, in:world) { reply in
                        if case let .failure(error) = reply,
                           let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String {
                            continuation.resume(throwing:PocketError(detail))
                        } else { continuation.resume(with:reply) }
                    }
            }
            return ["result":result]
        default: throw PocketError("Unknown browser operation.")
        }
        try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Void,Error>) in
            pendingPage = (navigation,reply)
            pageTimeout = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(25)) } catch { return }
                self?.completePage(navigation,error:PocketError("The page is still loading."))
            }
        }
        return ["result":["url":web.url?.absoluteString ?? "", "title":web.title ?? ""]]
    }

    private func completePage(_ navigation:WKNavigation?,error:Error? = nil) {
        guard let pending = pendingPage, pending.navigation === navigation else { return }
        pendingPage = nil
        pageTimeout?.cancel()
        pageTimeout = nil
        if let error { pending.reply.resume(throwing:error) } else { pending.reply.resume() }
    }
    private func update(_ view: WKWebView) {
        updateLocation(view.url)
        title = view.title ?? ""
        loading = view.isLoading
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { errorMessage=nil; update(webView) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { update(webView); completePage(navigation) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { didFail(webView,navigation,error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { didFail(webView,navigation,error) }
    private func didFail(_ webView: WKWebView,_ navigation:WKNavigation?,_ error: Error) {
        update(webView)
        if (error as NSError).code != NSURLErrorCancelled { errorMessage = error.localizedDescription }
        completePage(navigation,error:error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let message = "The web page closed. Reload it to continue."
        update(webView); errorMessage = message
        completePage(pendingPage?.navigation,error:PocketError(message))
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let scheme = action.request.url?.scheme?.lowercased(), ["http","https","about"].contains(scheme)
        else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url { try? navigate(url.absoluteString) }
        return nil
    }
}

private struct WebPage: UIViewRepresentable {
    let web: WKWebView
    let editingAddress:Bool
    let dismissAddress:() -> Void
    final class Coordinator:NSObject {
        var dismiss:(() -> Void)?
        var bounces = false
        @objc func scrollEnded(_ pan:UIPanGestureRecognizer) {
            guard pan.state == .ended, let view = pan.view else { return }
            let travel = pan.translation(in:view)
            if travel.y > 40 && travel.y > abs(travel.x)*1.35 && pan.velocity(in:view).y >= -40 { dismiss?() }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.bounces = web.scrollView.alwaysBounceVertical
        web.scrollView.panGestureRecognizer.addTarget(context.coordinator,action:#selector(Coordinator.scrollEnded(_:)))
        return web
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.dismiss = editingAddress ? dismissAddress : nil
        view.scrollView.alwaysBounceVertical = editingAddress || context.coordinator.bounces
        view.scrollView.keyboardDismissMode = editingAddress ? .interactive : .none
    }
    static func dismantleUIView(_ view:WKWebView,coordinator:Coordinator) {
        view.scrollView.panGestureRecognizer.removeTarget(coordinator,action:#selector(Coordinator.scrollEnded(_:)))
        view.scrollView.alwaysBounceVertical = coordinator.bounces
        view.scrollView.keyboardDismissMode = .none
    }
}

struct BrowserView: View {
    @ObservedObject var browser: PocketBrowser
    @FocusState private var editing: Bool
    var body: some View {
            ZStack {
                WebPage(web:browser.web,editingAddress:editing,dismissAddress:{ editing = false })
                if browser.location.isEmpty && !browser.loading {
                    ContentUnavailableView("Browse with Pi",systemImage:"safari",
                          description:Text("Open a page here or ask Pi to open one in the conversation.")).allowsHitTesting(false)
                }
            }
            .navigationTitle(browser.title.isEmpty ? "Browser" : browser.title).navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge:.bottom) {
                VStack(spacing:6) {
                    if let issue = browser.errorMessage { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                    HStack {
                        Button("Back",systemImage:"chevron.backward") { browser.web.goBack() }.disabled(!browser.canGoBack)
                        Button("Forward",systemImage:"chevron.forward") { browser.web.goForward() }.disabled(!browser.canGoForward)
                        TextField("Website address",text:$browser.address).focused($editing).keyboardType(.URL).submitLabel(.go)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            .onSubmit {
                                do { try browser.submitAddress(); editing = false }
                                catch { browser.errorMessage=error.localizedDescription }
                            }
                        Button(browser.loading ? "Stop loading" : "Reload",systemImage:browser.loading ? "xmark" : "arrow.clockwise") {
                            if browser.loading { browser.web.stopLoading() } else { browser.web.reload() }
                        }
                    }.labelStyle(.iconOnly).controlSize(.large)
                }.padding(.horizontal).padding(.vertical,8).background(.bar)
            }
            .dismissKeyboardOnDownwardSwipe(while:editing) { editing = false }
            .onChange(of:editing) { browser.setAddressEditing(editing) }
            .onDisappear { editing = false; browser.setAddressEditing(false) }
    }
}
