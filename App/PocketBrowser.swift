import SwiftUI
import WebKit
import QuickLook
import Security

@MainActor
final class PocketBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    enum Profile:String,CaseIterable {
        case agent,personal,privatePage
        var title:String {
            switch self {
            case .agent:String(localized:"Pi’s Page")
            case .personal:String(localized:"My Page")
            case .privatePage:String(localized:"Private Page")
            }
        }
        fileprivate var legacyKey:String {
            switch self { case .agent:"Pi’s page"; case .personal:"My page"; case .privatePage:"Private page" }
        }
    }
    static let personalStoreID = UUID(uuidString:"485F5D4F-C7BC-426E-9F52-8E4336C923C8")!
    let profile:Profile
    init(profile:Profile = .agent) {
        self.profile = profile
        super.init()
        guard profile != .privatePage else { return }
        let defaults = UserDefaults.standard
        let old = "browserSession." + profile.legacyKey
        if defaults.data(forKey:stateKey) == nil, let previous = defaults.data(forKey:old) {
            defaults.set(previous,forKey:stateKey)
        }
        defaults.removeObject(forKey:old)
        if profile == .agent, defaults.stringArray(forKey:historyKey) == nil, let shared = defaults.stringArray(forKey:"browserHistory") {
            defaults.set(shared,forKey:historyKey)
            defaults.removeObject(forKey:"browserHistory")
        }
        visits = defaults.stringArray(forKey:historyKey) ?? []
    }
    private var historyKey:String { "browserHistory." + profile.rawValue }
    var downloadDirectory: () -> URL = { Workspace().documents }
    private var downloadTargets: [ObjectIdentifier: URL] = [:]
    @Published var downloads: [ObjectIdentifier: Progress] = [:]
    @Published var downloaded: URL?
    @Published var child: WKWebView?
    private var dialogDismiss: (() -> Void)?
    private var lastTermination: Date?
    private var sessionTrust: [String: Data] = [:]
    private var agentDialog: String?
    private var parking: UIView?
    private var activeSearches = Set<URL>()
    private var pageReadyMessage: String?
    private var privateMode: Bool { profile == .privatePage }
    private var hasWebView = false
    private var stateKey: String { "browserSession." + profile.rawValue }
    func parkIfNeeded() {
        guard web.window == nil, let window = Self.window else { return }
        let host = parking ?? UIView(frame: window.bounds)
        host.frame = window.bounds; host.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        host.isUserInteractionEnabled = false; host.accessibilityElementsHidden = true
        if host.superview == nil { window.insertSubview(host, at:0) }
        web.frame = host.bounds; web.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        host.addSubview(web); parking = host
    }
    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }?.keyWindow
    }
    func hide() { visible = false; dialogDismiss?(); dialogDismiss = nil }
    func saveInteraction() {
        guard !privateMode, hasWebView, let interaction = web.interactionState as? Data else { return }
        UserDefaults.standard.set(interaction,forKey:stateKey)
    }

    @Published private(set) var location = ""
    @Published private var addressDraft: String?
    private var editingLocation: String?
    // SwiftUI can drop focus while the finger is still pulling. Remember
    // which pan began with address editing until the *next* pan starts.
    private var dismissingAddress = false
    private var keyboardDropLine:CGFloat?
    private var pageKeyboardVisible = false
    private var restoreRefresh:Task<Void,Never>?

    func keyboardChanged(visible:Bool) {
        pageKeyboardVisible = visible
        restoreRefresh?.cancel()
        restoreRefresh = nil
        guard let view = storedWeb else { return }
        if visible {
            // Disabling an attached UIRefreshControl does not cancel an
            // already tracked pull. Keep it out of this gesture entirely.
            syncRefreshControl(view)
        } else {
            restoreRefresh = Task { @MainActor [weak self, weak view] in
                guard let view else { return }
                repeat {
                    do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
                } while view.scrollView.isTracking || view.scrollView.isDragging || view.scrollView.isDecelerating
                guard let self, self.storedWeb === view else { return }
                self.restoreRefresh = nil
                self.syncRefreshControl(view)
            }
        }
    }
    @objc private func pagePan(_ gesture:UIPanGestureRecognizer) {
        guard let scroll = gesture.view as? UIScrollView, let window = scroll.window else { return }
        if gesture.state == .began {
            let top = window.keyboardLayoutGuide.layoutFrame.minY
            let docked = top > 0 && top < window.bounds.maxY - 80
            dismissingAddress = pageKeyboardVisible || editingLocation != nil || scroll.keyboardDismissMode == .interactive || docked
            // Keep the initial threshold while the keyboard tracks the finger.
            // On iPad the toolbar and page can be in separate responder chains.
            keyboardDropLine = dismissingAddress ? (docked ? top : scroll.convert(scroll.bounds,to:window).maxY) + 80 : nil
        } else if gesture.state == .ended, let line = keyboardDropLine {
            keyboardDropLine = nil
            let travel = gesture.translation(in:window)
            if travel.y > max(100,abs(travel.x)), gesture.location(in:window).y > line {
                // Finish after WebKit releases the touch. A toolbar field
                // can otherwise reclaim focus at the end of the same event.
                DispatchQueue.main.async { [weak window] in window?.endEditing(true) }
            }
        }
    }
    private var observations = [NSKeyValueObservation]()
    @Published private(set) var progress = 0.0
    @Published private(set) var agentAction:String?
    @Published private(set) var failedAddress:URL?
    @Published private(set) var secure = false
    /// Whether the current page loaded as a desktop website, which sets the label of Request Desktop/Mobile Website.
    @Published private(set) var showsDesktopSite = false
    private var preferredContentMode:WKWebpagePreferences.ContentMode = .recommended
    private var attemptedAddress:URL?
    @Published private(set) var visits:[String] = []
    var visible = false
    func clearHistory() {
        visits = []
        UserDefaults.standard.removeObject(forKey:stateKey)
        UserDefaults.standard.removeObject(forKey:historyKey)
        if let old = storedWeb {
            if let operation = pendingPage { completePage(operation.navigation,error:PocketError(String(localized:"Page history was cleared."))) }
            old.navigationDelegate = nil; old.uiDelegate = nil
            old.stopLoading(); old.removeFromSuperview()
            observations.removeAll(); parking?.removeFromSuperview(); parking = nil
            child = nil; storedWeb = nil; hasWebView = false
            title = ""; location = ""; addressDraft = nil; canGoBack = false; canGoForward = false
            errorMessage = nil; failedAddress = nil; loading = false
            webGeneration = UUID()
        }
    }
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

    @Published private(set) var webGeneration = UUID()
    private var storedWeb:WKWebView?
    var web:WKWebView {
        if let storedWeb { return storedWeb }
        let created = makeWebView()
        storedWeb = created
        return created
    }
    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = privateMode ? .nonPersistent() : profile == .personal ? WKWebsiteDataStore(forIdentifier:Self.personalStoreID) : .default()
        config.allowsInlineMediaPlayback = true
        config.ignoresViewportScaleLimits = true
        config.applicationNameForUserAgent = "PocketPi/" + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1")
        if let script {
            let consoleBridge = """
            (() => { const original = console.error; console.error = function(...args) {
                try { window.dispatchEvent(new CustomEvent("pocketpi-console-error", {detail: args.filter(v => typeof v === "string").join(" ").slice(0,300)})); } catch {}
                return original.apply(this,args);
            }; })()
            """
            config.userContentController.addUserScript(WKUserScript(source:consoleBridge,injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.page))
            config.userContentController.addUserScript(WKUserScript(source:script, injectionTime:.atDocumentStart,
                                                                      forMainFrameOnly:true, in:world))
        }
        // Pi can open a page while Chat is visible. Give WebKit the scene's
        // viewport until SwiftUI lays it out in the Browser tab.
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        let frame = scene?.keyWindow?.bounds ?? CGRect(x:0,y:0,width:390,height:700)
        let view = WKWebView(frame:frame, configuration:config)
        view.isOpaque = false; view.backgroundColor = .systemBackground; view.scrollView.backgroundColor = .systemBackground
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.panGestureRecognizer.addTarget(self,action:#selector(pagePan(_:)))
        view.allowsBackForwardNavigationGestures = true
        view.isInspectable = UserDefaults.standard.object(forKey:"webInspector") as? Bool ?? true
        view.isFindInteractionEnabled = true
        view.underPageBackgroundColor = .systemBackground
        func observe<Value>(_ key:KeyPath<WKWebView,Value>) {
            observations.append(view.observe(key,options:[.new]) { [weak self] view,_ in
                Task { @MainActor in self?.update(view) }
            })
        }
        observe(\.url)
        observe(\.title)
        observe(\.canGoBack)
        observe(\.canGoForward)
        observe(\.estimatedProgress)
        observe(\.hasOnlySecureContent)
        if !privateMode, let state = UserDefaults.standard.data(forKey:stateKey) { view.interactionState = state }
        syncRefreshControl(view)
        hasWebView = true
        return view
    }

    var address: String {
        get { addressDraft ?? location }
        set { addressDraft = newValue }
    }

    var hasAddressDraft:Bool { addressDraft != nil }
    func cancelAddressEdit() { addressDraft = nil; editingLocation = nil }
    func setAddressEditing(_ editing: Bool) {
        if editing {
            editingLocation = location
        } else {
            if let original = editingLocation, original != location { addressDraft = nil }
            editingLocation = nil
        }
    }

    func submitAddress() throws {
        try loadAddress(BrowserAddress.resolve(address,search:{ try SearchConfiguration.load().resultsURL(for:$0) }))
        addressDraft = nil
    }

    private func updateLocation(_ url: URL?) {
        let current = url?.absoluteString ?? ""
        guard current != location else { return }
        location = current
        if editingLocation == nil { addressDraft = nil }
    }

    var deviceFolders: () -> [MountedFolder] = { [] }
    /// The working folder's `.pocketpi/canvas`, for Pi's canvas tool.
    var canvasDirectory: () -> URL? = { nil }

    func start() throws {
        guard watch == nil else { return }
        let files = FileManager.default
        try files.createDirectory(at:directory, withIntermediateDirectories:true)
        for url in try files.contentsOfDirectory(at:directory, includingPropertiesForKeys:nil)
            where UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil {
                try? files.removeItem(at:url)
        }
        try LocalLibrary.shared.publish(in:directory)
        try Data(epoch.utf8).write(to:directory.appendingPathComponent("epoch"), options:.atomic)
        let fd = open(directory.path,O_EVTONLY)
        guard fd >= 0 else { throw PocketError(String(localized:"The browser connection could not start.")) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:.write,queue:.main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.scan() }
        watch = source
        source.resume()
        scan()
    }

    private func scan() {
        let files = FileManager.default
        let requests = (try? files.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)) ?? []
        LocalLibrary.shared.scan(requests,epoch:epoch)
        for file in requests where file.pathExtension == "request" && UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil {
            guard !activeSearches.contains(file), !files.fileExists(atPath:file.deletingPathExtension().appendingPathExtension("reply").path) else { continue }
            let search = (try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize).map { $0 <= 131072 } == true &&
                ((try? Data(contentsOf:file)).flatMap { try? JSONSerialization.jsonObject(with:$0) as? [String:Any] }?["tool"] as? String == "web_search")
            if !search && processing { continue }
            if !search { processing = true }
            activeSearches.insert(file)
            handle(file, search:search)
        }
    }
    private func handle(_ file:URL, search:Bool) {
        let files = FileManager.default
        Task {
            defer { activeSearches.remove(file); if !search { processing = false }; scan() }
            let reply = file.deletingPathExtension().appendingPathExtension("reply")
            do {
                guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 131072,
                      let req = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any],
                      req["epoch"] as? String == epoch, let deadline = req["deadline"] as? Double,
                      deadline > Date().timeIntervalSince1970 * 1000, let args = req["args"] as? [String:Any] else {
                    throw PocketError(String(localized:"Expired or unreadable browser request."))
                }
                let result:[String:Any]
                switch req["tool"] as? String ?? "browser" {
                case "browser":
                    agentAction = (args["action"] as? String ?? "browse").capitalized
                    defer { agentAction = nil }
                    parkIfNeeded()
                    agentDialog = nil
                    var reply = try await perform(args,deadline: Date(timeIntervalSince1970:deadline / 1000))
                    if let agentDialog { reply["dialog"] = agentDialog; self.agentDialog = nil }
                    result = reply
                case "ios_device":
                    result = ["result":try await DeviceBridge.run(args,folders:deviceFolders())]
                case "canvas":
                    result = try await CanvasInspector.inspect(directory:canvasDirectory(),args:args,deadline:Date(timeIntervalSince1970:deadline / 1000))
                case "phone":
                    result = try await PhoneTools.run(args,deadline:Date(timeIntervalSince1970:deadline / 1000)) {
                        files.fileExists(atPath:file.path) && (req["epoch"] as? String) == self.epoch
                    }
                case "web_search":
                    let page = try await WebSearch.lookup(args["query"] as? String ?? "",limit:args["count"] as? Int ?? 5)
                    result = ["result":page.record]
                default: throw PocketError(String(localized:"Unknown native tool."))
                }
                guard JSONSerialization.isValidJSONObject(result) else { throw PocketError(String(localized:"WebKit returned an unreadable result.")) }
                if files.fileExists(atPath:file.path) { try JSONSerialization.data(withJSONObject:result).write(to:reply,options:.atomic) }
            } catch {
                if files.fileExists(atPath:file.path) {
                    try? JSONSerialization.data(withJSONObject:["error":error.localizedDescription]).write(to:reply,options:.atomic)
                }
            }
        }
    }

    @discardableResult func navigate(_ address: String) throws -> WKNavigation {
        try loadAddress(BrowserAddress.resolve(address))
    }

    func dismissFailure() {
        errorMessage = nil
        failedAddress = nil
    }

    func retry() {
        if let failedAddress { _ = try? loadAddress(failedAddress) }
        else { web.reload() }
    }

    @discardableResult private func loadAddress(_ url:URL) throws -> WKNavigation {
        attemptedAddress = url
        failedAddress = nil
        errorMessage = nil
        guard let navigation = web.load(URLRequest(url:url)) else { throw PocketError(String(localized:"WebKit could not open that address.")) }
        loading = true
        return navigation
    }

    private func perform(_ args: [String:Any],deadline:Date) async throws -> [String:Any] {
        let action = args["action"] as? String
        let navigation:WKNavigation
        switch action {
        case "open": navigation = try navigate(args["url"] as? String ?? "")
        case "back":
            guard let previous = web.goBack() else { throw PocketError(String(localized:"No previous page.")) }
            navigation = previous
        case "forward":
            guard let next = web.goForward() else { throw PocketError(String(localized:"No next page.")) }
            navigation = next
        case "screenshot":
            guard web.window != nil else { throw PocketError(String(localized:"Open the Browser tab to capture its visible contents.")) }
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 800
            let picture: UIImage = try await bounded(until:deadline) { done in
                web.takeSnapshot(with:config) { image,error in
                    if let image { done(.success(image)) } else { done(.failure(error ?? PocketError(String(localized:"Couldn’t capture this page.")))) }
                }
            }
            guard let bytes = picture.fittedForModels().jpegData(compressionQuality:0.72) else { throw PocketError(String(localized:"The page could not be captured.")) }
            return ["image":bytes.base64EncodedString()]
        case "snapshot","click","fill":
            guard let scheme = web.url?.scheme, ["https","http"].contains(scheme), script != nil else { throw PocketError(String(localized:"Open a webpage first.")) }
            if action == "click" || action == "fill" { try authorizeAction(args) }
            let result: Any = try await bounded(until:deadline) { done in
                web.callAsyncJavaScript("return globalThis.pocketBrowser.perform(request)", arguments:["request":args], in:nil, in:world) { reply in
                    if case let .failure(error) = reply, let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String {
                        done(.failure(PocketError(detail)))
                    } else { done(reply) }
                }
            }
            return ["result":result]
        default: throw PocketError(String(localized:"Unknown browser operation."))
        }
        pageReadyMessage = nil
        try await withCheckedThrowingContinuation { (reply:CheckedContinuation<Void,Error>) in
            pendingPage = (navigation,reply)
            pageTimeout = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(max(0,min(12,deadline.timeIntervalSinceNow-0.5)))) } catch { return }
                self?.pageReadyMessage = "The page is still loading."
                self?.completePage(navigation)
            }
        }
        var result = ["url":web.url?.absoluteString ?? "", "title":web.title ?? ""]
        if let pageReadyMessage { result["status"] = pageReadyMessage }
        return ["result":result]
    }

    private func completePage(_ navigation:WKNavigation?,error:Error? = nil) {
        guard let pending = pendingPage, pending.navigation === navigation else { return }
        pendingPage = nil
        pageTimeout?.cancel()
        pageTimeout = nil
        if let error { pending.reply.resume(throwing:error) } else { pending.reply.resume() }
    }
    /// Pull to refresh only exists once there is a page; on a blank view it would spin forever.
    private func syncRefreshControl(_ view:WKWebView) {
        if view.url == nil || pageKeyboardVisible || restoreRefresh != nil {
            view.scrollView.refreshControl?.endRefreshing()
            view.scrollView.refreshControl = nil
        } else if view.scrollView.refreshControl == nil {
            let refresh = UIRefreshControl()
            refresh.addAction(UIAction { [weak self, weak view, weak refresh] _ in
                guard let self, !self.dismissingAddress, self.editingLocation == nil else {
                    refresh?.endRefreshing()
                    return
                }
                if view?.reload() == nil { refresh?.endRefreshing() }
            },for:.valueChanged)
            view.scrollView.refreshControl = refresh
        }
    }
    private func update(_ view: WKWebView) {
        let old = location
        syncRefreshControl(view)
        updateLocation(view.url)
        if !old.isEmpty && location != old && !view.isLoading { completePage(pendingPage?.navigation) }
        title = view.title ?? ""
        progress = view.estimatedProgress
        secure = view.url?.scheme == "https" && view.hasOnlySecureContent
        loading = view.isLoading
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { dismissFailure(); update(webView) }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let navigation, webView === storedWeb { showsDesktopSite = navigation.effectiveContentMode == .desktop }
        webView.evaluateJavaScript("document.readyState",in:nil,in:world) { [weak self] result in
            if case .success(let state) = result, state as? String != "loading" { self?.completePage(navigation) }
        }
        // DOMContentLoaded can precede subresource completion by many seconds.
        webView.callAsyncJavaScript("if (document.readyState === 'loading') await new Promise(r => document.addEventListener('DOMContentLoaded', r, {once:true})); return true",arguments:[:],in:nil,in:world) { [weak self] result in
            if case .success = result { self?.completePage(navigation) }
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        dismissFailure()
        update(webView)
        webView.scrollView.refreshControl?.endRefreshing()
        if !privateMode, let url = webView.url, ["http","https"].contains(url.scheme?.lowercased() ?? "") {
            visits = Array(([url.absoluteString] + visits.filter { $0 != url.absoluteString }).prefix(100))
            UserDefaults.standard.set(visits,forKey:historyKey)
            saveInteraction()
        }
        completePage(navigation)
    }
    func webView(_ webView:WKWebView,requestMediaCapturePermissionFor origin:WKSecurityOrigin,initiatedByFrame frame:WKFrameInfo,type:WKMediaCaptureType,decisionHandler:@escaping (WKPermissionDecision) -> Void) {
        decisionHandler(visible && frame.isMainFrame ? .prompt : .deny)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { didFail(webView,navigation,error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { didFail(webView,navigation,error) }
    private func didFail(_ webView: WKWebView,_ navigation:WKNavigation?,_ error: Error) {
        update(webView)
        webView.scrollView.refreshControl?.endRefreshing()
        if (error as NSError).code != NSURLErrorCancelled {
            failedAddress = ((error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? attemptedAddress
            errorMessage = "Couldn’t load " + (failedAddress?.host ?? "this page") + ". " + error.localizedDescription
            UIAccessibility.post(notification:.announcement,argument:errorMessage)
        }
        completePage(navigation,error:error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if visible && (lastTermination == nil || Date().timeIntervalSince(lastTermination!) > 60) {
            lastTermination = Date(); webView.reload(); return
        }
        let message = "The webpage closed. Reload it to continue."
        update(webView); errorMessage = message
        completePage(pendingPage?.navigation,error:PocketError(message))
    }
    /// Request Desktop or Mobile Website: WebKit applies the content mode per navigation, here, so changing a
    /// copy of the web view's configuration would do nothing.
    func requestDesktopSite(_ desktop:Bool) {
        preferredContentMode = desktop ? .desktop : .mobile
        showsDesktopSite = desktop
        web.reload()
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = preferredContentMode
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { decisionHandler(.cancel,preferences); return }
        if action.shouldPerformDownload && ["http","https","blob","data"].contains(scheme) { decisionHandler(.download,preferences); return }
        if ["http","https","about"].contains(scheme) && url.host != "apps.apple.com" || (action.targetFrame?.isMainFrame == false && ["blob","data"].contains(scheme)) {
            decisionHandler(.allow,preferences); return
        }
        decisionHandler(.cancel,preferences)
        guard visible, action.navigationType == .linkActivated else { return }
        if ["mailto","tel","sms"].contains(scheme) || url.host == "apps.apple.com" {
            presentQuestion(title:url.host ?? scheme.capitalized,message:"Open this link in another app?",fields:[],accept:"Open") { answer in
                if answer != nil { UIApplication.shared.open(url) }
            }
        } else { errorMessage = "This link can’t be opened here." }
    }
    func webView(_ webView:WKWebView, decidePolicyFor response:WKNavigationResponse, decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
        let attachment = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField:"Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        decisionHandler(attachment || !response.canShowMIMEType ? .download : .allow)
    }
    func webView(_ webView:WKWebView,navigationAction:WKNavigationAction,didBecome download:WKDownload) { download.delegate = self }
    func webView(_ webView:WKWebView,navigationResponse:WKNavigationResponse,didBecome download:WKDownload) { download.delegate = self }
    func download(_ download:WKDownload,decideDestinationUsing response:URLResponse,suggestedFilename:String,completionHandler:@escaping (URL?)->Void) {
        let root = downloadDirectory().appendingPathComponent("Downloads",isDirectory:true)
        let name = (suggestedFilename as NSString).lastPathComponent
        guard !["",".","..","/"].contains(name), Folders.workspacePath(root,root:downloadDirectory()) != nil else { completionHandler(nil); return }
        do {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            var file = root.appendingPathComponent(name)
            let base = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
            var i = 2
            while FileManager.default.fileExists(atPath:file.path) || downloadTargets.values.contains(file) {
                file = root.appendingPathComponent("\(base) (\(i))" + (ext.isEmpty ? "" : "." + ext)); i += 1
            }
            downloadTargets[ObjectIdentifier(download)] = file
            downloads[ObjectIdentifier(download)] = download.progress
            completionHandler(file)
        } catch { errorMessage = error.localizedDescription; completionHandler(nil) }
    }
    func downloadDidFinish(_ download:WKDownload) {
        downloaded = downloadTargets.removeValue(forKey:ObjectIdentifier(download))
        downloads.removeValue(forKey:ObjectIdentifier(download))
        UIAccessibility.post(notification:.announcement,argument:"Download finished")
    }
    func download(_ download:WKDownload,didFailWithError error:Error,resumeData:Data?) {
        if let file = downloadTargets.removeValue(forKey:ObjectIdentifier(download)) { try? FileManager.default.removeItem(at:file) }
        downloads.removeValue(forKey:ObjectIdentifier(download)); errorMessage = error.localizedDescription
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard action.targetFrame == nil else { return nil }
        // Off screen (Pi browsing) or with a popup already open, follow the link in place.
        guard visible, child == nil else { webView.load(action.request); return nil }
        let page = WKWebView(frame:.zero,configuration:configuration)
        page.uiDelegate = self; child = page
        return page
    }
    func webViewDidClose(_ webView:WKWebView) { if child === webView { child = nil } }
}

@MainActor private final class BrowserReply<Value> {
    var completion: CheckedContinuation<Value,Error>?
    var timer: Task<Void,Never>?
    func resolve(_ result:Result<Value,Error>) {
        guard let completion else { return }
        self.completion = nil; timer?.cancel(); timer = nil; completion.resume(with:result)
    }
}

extension UIImage {
    /// Snapshots come at screen scale (3× on most iPhones), and model providers limit image size.
    /// Redraws at most 2000 pixels on the long side and at most 2× the image's points, on an opaque background.
    func fittedForModels(background:UIColor = .white) -> UIImage {
        let factor = min(2,2000 / max(1,max(size.width,size.height)))
        let target = CGSize(width:max(1,(size.width * factor).rounded()),height:max(1,(size.height * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size:target,format:format).image { context in
            background.setFill()
            context.fill(CGRect(origin:.zero,size:target))
            draw(in:CGRect(origin:.zero,size:target))
        }
    }
}

extension PocketBrowser {
    private func bounded<T>(until deadline:Date, _ start: (@escaping (Result<T,Error>)->Void)->Void) async throws -> T {
        let reply = BrowserReply<T>()
        return try await withCheckedThrowingContinuation { continuation in
            reply.completion = continuation
            reply.timer = Task {
                do { try await Task.sleep(for:.seconds(max(0,deadline.timeIntervalSinceNow - 0.4))) } catch { return }
                reply.resolve(.failure(PocketError(String(localized:"The page didn’t respond in time."))))
            }
            start { result in reply.resolve(result) }
        }
    }
    var origin: String? {
        guard let url = web.url, let scheme = url.scheme, let host = url.host else { return nil }
        return scheme + "://" + host.lowercased() + (url.port.map { ":\($0)" } ?? "")
    }
    /// A site's own setting for Pi's clicks and form input: "allow", "ask", "deny", or "default" to follow
    /// Settings. Kept in Pi's permissions file (AgentControls), so Pi's permission gate can read it too.
    func policy(_ origin:String) -> String {
        let legacy = UserDefaults.standard.dictionary(forKey:AgentControls.legacySitesKey)?[origin] as? String
        guard let saved = AgentControls.load().browserSites[origin] ?? legacy, ["allow","ask","deny"].contains(saved) else { return "default" }
        return saved
    }
    func setPolicy(_ value:String,for origin:String) {
        let stored:String? = value == "default" ? nil : value
        do {
            try AgentControls.update { controls in controls.browserSites[origin] = stored }
            var legacy = UserDefaults.standard.dictionary(forKey:AgentControls.legacySitesKey) as? [String:String] ?? [:]
            if legacy.removeValue(forKey:origin) != nil { UserDefaults.standard.set(legacy,forKey:AgentControls.legacySitesKey) }
        } catch { errorMessage = error.localizedDescription }
        objectWillChange.send()
    }
    /// Pi's permission gate (Browser/pi.mjs) asks in the chat before clicks and form input, and sends the site it
    /// checked as `site`. This is the hard limit: Never Allow, a page that changed site, and requests that
    /// skipped the gate where asking is required.
    private func authorizeAction(_ args:[String:Any]) throws {
        guard let site = origin else { throw PocketError(String(localized:"Open a website first.")) }
        let global = AgentControls.load().browserChanges, own = policy(site)
        if global == "deny" {
            throw PocketError(String(localized:"Browser clicks and form input are set to Never Allow in Settings > Permissions, so no site’s own setting applies."))
        }
        if own == "deny" { throw PocketError(String(localized:"Pi’s access to this site is set to Never Allow in the browser’s page menu.")) }
        let checked = args["site"] as? String
        if let checked, checked != site { throw PocketError(String(localized:"The page moved to another site. Take another snapshot.")) }
        let asks = own == "ask" || (own == "default" && global == "ask")
        if asks && checked == nil {
            throw PocketError(String(localized:"This site needs your approval first. Take another snapshot, then try again so PocketPi can ask in the chat."))
        }
    }
    private func presentQuestion(title:String,message:String,fields:[(name:String,value:String,secure:Bool)],accept:String,completion:@escaping ([String]?)->Void) {
        guard dialogDismiss == nil, var presenter = Self.window?.rootViewController else { completion(nil); return }
        while let child = presenter.presentedViewController { presenter = child }
        guard !presenter.isBeingDismissed, !(presenter is UIAlertController) else { completion(nil); return }
        let alert = UIAlertController(title:title,message:String(message.prefix(1200)),preferredStyle:.alert)
        for field in fields { alert.addTextField { text in text.placeholder = field.name; text.text = field.value; text.isSecureTextEntry = field.secure } }
        var answered = false
        func answer(_ values:[String]?) {
            guard !answered else { return }
            answered = true; self.dialogDismiss = nil; completion(values)
        }
        alert.addAction(UIAlertAction(title:"Cancel",style:.cancel) { _ in answer(nil) })
        alert.addAction(UIAlertAction(title:accept,style:.default) { [weak alert] _ in answer(alert?.textFields?.map { $0.text ?? "" } ?? []) })
        dialogDismiss = { [weak alert] in alert?.dismiss(animated:false); answer(nil) }
        presenter.present(alert,animated:true)
    }
    func webView(_ webView:WKWebView,runJavaScriptAlertPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping ()->Void) {
        guard visible else { agentDialog = String(message.prefix(600)); completionHandler(); return }
        presentQuestion(title:frame.securityOrigin.host,message:message,fields:[],accept:"OK") { _ in completionHandler() }
    }
    func webView(_ webView:WKWebView,runJavaScriptConfirmPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping (Bool)->Void) {
        guard visible else { agentDialog = String(message.prefix(600)); completionHandler(false); return }
        presentQuestion(title:frame.securityOrigin.host,message:message,fields:[],accept:"Confirm") { completionHandler($0 != nil) }
    }
    func webView(_ webView:WKWebView,runJavaScriptTextInputPanelWithPrompt prompt:String,defaultText:String?,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping (String?)->Void) {
        guard visible else { agentDialog = String(prompt.prefix(600)); completionHandler(nil); return }
        presentQuestion(title:frame.securityOrigin.host,message:prompt,fields:[("Response",defaultText ?? "",false)],accept:"Submit") { completionHandler($0?.first) }
    }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace, host = space.host
        if [NSURLAuthenticationMethodHTTPBasic,NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod) {
            guard visible, challenge.previousFailureCount < 2 else { completionHandler(.cancelAuthenticationChallenge,nil); return }
            presentQuestion(title:host,message:space.realm ?? "Sign in to this website.",fields:[("Username","",false),("Password","",true)],accept:"Sign in") { values in
                guard let values, values.count == 2 else { completionHandler(.cancelAuthenticationChallenge,nil); return }
                completionHandler(.useCredential,URLCredential(user:values[0],password:values[1],persistence:.none))
            }
        } else if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
                  !SecTrustEvaluateWithError(trust,nil), BrowserAddress.isLocal(host), visible,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first {
            let key = host + ":" + String(space.port), pin = SecCertificateCopyData(leaf) as Data
            if sessionTrust[key] == pin { completionHandler(.useCredential,URLCredential(trust:trust)); return }
            presentQuestion(title:"Untrusted certificate",message:"Visit \(host) with this certificate for this session?",fields:[],accept:"Visit anyway") { answer in
                if answer != nil { self.sessionTrust[key] = pin; completionHandler(.useCredential,URLCredential(trust:trust)) }
                else { completionHandler(.cancelAuthenticationChallenge,nil) }
            }
        } else { completionHandler(.performDefaultHandling,nil) }
    }
}

private struct WebPage: UIViewRepresentable {
    let web: WKWebView
    let editingAddress:Bool
    var scrolling: ((Bool)->Void)? = nil
    final class Coordinator:NSObject {
        var scrolling:((Bool)->Void)?
        var bounces = false
        @objc func scrollEnded(_ pan:UIPanGestureRecognizer) {
            guard pan.state == .ended, let view = pan.view else { return }
            let travel = pan.translation(in:view)
            if abs(travel.y) > 55 { scrolling?(travel.y < 0) }
        }
    }
    /// Pi can drive the page while the Browser tab is off screen, which parks the web view elsewhere in the window.
    /// The host takes it back whenever it is on screen again, so the page is never left blank.
    final class Host:UIView {
        let web:WKWebView
        init(web:WKWebView) { self.web = web; super.init(frame:.zero); adopt(force:true) }
        required init?(coder:NSCoder) { fatalError("init(coder:) is not supported") }
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { adopt(force:true) } }
        override func layoutSubviews() {
            super.layoutSubviews()
            adopt(force:false)
            if web.superview === self { web.frame = bounds }
        }
        private func adopt(force:Bool) {
            guard web.superview !== self else { return }
            // Never pull the page out of another host that is showing it.
            if !force, web.superview is Host, web.window != nil { return }
            web.removeFromSuperview()
            web.frame = bounds; web.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            addSubview(web)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Host {
        context.coordinator.bounces = web.scrollView.alwaysBounceVertical
        web.scrollView.panGestureRecognizer.addTarget(context.coordinator,action:#selector(Coordinator.scrollEnded(_:)))
        web.accessibilityElementsHidden = false
        return Host(web:web)
    }
    func updateUIView(_ host: Host, context: Context) {
        let view = host.web
        context.coordinator.scrolling = scrolling
        view.scrollView.alwaysBounceVertical = editingAddress || context.coordinator.bounces
        view.scrollView.keyboardDismissMode = editingAddress ? .interactive : .none
        view.scrollView.refreshControl?.isEnabled = !editingAddress
    }
    static func dismantleUIView(_ host:Host,coordinator:Coordinator) {
        let view = host.web
        view.scrollView.panGestureRecognizer.removeTarget(coordinator,action:#selector(Coordinator.scrollEnded(_:)))
        view.scrollView.alwaysBounceVertical = coordinator.bounces
        view.scrollView.keyboardDismissMode = .none
        view.scrollView.refreshControl?.isEnabled = true
    }
}

struct BrowserView: View {
    @ObservedObject var browser: PocketBrowser
    @Binding var profile:PocketBrowser.Profile
    let reportDestination:ReportDestination
    let backToChat:()->Void
    @State private var reporting = false
    @FocusState private var editing:Bool
    @State private var showHistory = false
    @State private var confirmClear = false
    @State private var preview:URL?
    @State private var keyboardVisible = false
    @State private var collapsed = false
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var detailWidth:CGFloat = 0
    private var regular:Bool {
        width == .regular && UIDevice.current.userInterfaceIdiom == .pad &&
        WorkspaceLayout.browserToolbar(width:detailWidth,largeText:textSize.isAccessibilitySize)
    }
    private var title:String { browser.title.isEmpty ? profile.title : browser.title }
    var body:some View {
        ZStack {
            WebPage(web:browser.web,editingAddress:editing || keyboardVisible,scrolling:{ down in
                if !regular && !editing && !keyboardVisible && collapsed != down { collapsed = down }
            }).id(browser.webGeneration)
              .overlay {
                  ReportPicker(selecting:$reporting,destination:reportDestination,source:"Browser viewport") { browser.web }
              }
            if browser.location.isEmpty && !browser.loading {
                ContentUnavailableView(profile == .privatePage ? "Private Browsing" : "Open a Website",systemImage:profile == .privatePage ? "hand.raised" : "globe",
                    description:Text(profile == .agent ? "Pi can navigate and interact with this page during a chat." : profile == .privatePage ? "Pages you open here aren’t saved to history and leave no data behind." : "Enter a website address or search with your chosen service.")).allowsHitTesting(false)
            }
        }
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        .onChange(of:regular) {
            collapsed = false
            browser.web.allowsBackForwardNavigationGestures = !regular
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        // Tapping the title switches between Pi’s Page, My Page and Private Page.
        .toolbarTitleMenu {
            Picker("Page",selection:$profile) { ForEach(PocketBrowser.Profile.allCases,id:\.self) { Text($0.title).tag($0) } }
        }
        .toolbar {
            // On iPhone the tab bar already leads back to Chat.
            if regular {
                ToolbarItemGroup(placement:.topBarLeading) {
                    Button("Back to Chat",systemImage:"bubble.left") { backToChat() }.labelStyle(.iconOnly)
                    historyButton(back:true); historyButton(back:false)
                }
            }
            if regular { ToolbarItem(placement:.principal) { addressField.frame(minWidth:190,idealWidth:380,maxWidth:480) } }
            ToolbarItemGroup(placement:.primaryAction) {
                if regular { reload }
                pageMenu
            }
        }
        .sheet(isPresented:$showHistory) {
            NavigationStack {
                List(browser.visits,id:\.self) { address in Button(address) { navigate(address); showHistory = false }.foregroundStyle(.primary) }
                .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
                .overlay { if browser.visits.isEmpty { ContentUnavailableView("No Browsing History",systemImage:"clock") } }
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) { Button("Clear",role:.destructive) { confirmClear = true }.disabled(browser.visits.isEmpty) }
                    ToolbarItem(placement:.topBarTrailing) { SheetClose { showHistory = false } }
                }
                .confirmationDialog("Clear browsing history?",isPresented:$confirmClear,titleVisibility:.visible) {
                    Button("Clear History",role:.destructive,action:browser.clearHistory)
                }
            }
        }
        .sheet(isPresented:Binding(get:{ browser.child != nil },set:{ if !$0 { browser.child = nil } })) {
            if let popup = browser.child {
                NavigationStack {
                    WebPage(web:popup,editingAddress:false)
                        .navigationTitle(popup.url?.host ?? "Website").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { browser.child = nil } } }
                }
            }
        }
        .quickLookPreview($preview)
        .overlay(alignment:.top) {
            // Overlays, not insets: status changes never resize the page under the reader's finger.
            VStack(spacing:PocketSpacing.small) {
                if browser.loading && browser.errorMessage == nil {
                    ProgressView(value:browser.progress).progressViewStyle(.linear).accessibilityLabel("Loading page")
                }
                if let issue = browser.errorMessage {
                    HStack(spacing:PocketSpacing.small) {
                        IssueLabel(issue)
                        Spacer(minLength:0)
                        if browser.failedAddress != nil { Button("Try Again",action:browser.retry).buttonStyle(.bordered).controlSize(.small) }
                        Button("Dismiss",systemImage:"xmark") { browser.dismissFailure() }.labelStyle(.iconOnly).frame(width:44,height:44)
                    }
                    .font(.footnote).padding(.leading,PocketSpacing.control).background(.regularMaterial,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
                    .padding(.horizontal,PocketSpacing.control).transition(reduceMotion ? .opacity : .move(edge:.top).combined(with:.opacity))
                }
                if let action = browser.agentAction {
                    Label("Pi is using this page · \(action)",systemImage:"cursorarrow.motionlines")
                        .font(.footnote.weight(.medium)).padding(.horizontal,PocketSpacing.control).padding(.vertical,6)
                        .background(.regularMaterial,in:Capsule()).transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }.animation(.pocketLayout(reduceMotion),value:browser.errorMessage).animation(.pocketLayout(reduceMotion),value:browser.agentAction)
        }
        .safeAreaInset(edge:.bottom,spacing:0) { bottomBar }
        .onChange(of:editing) { browser.setAddressEditing(editing); if editing { collapsed = false } }
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardWillShowNotification)) { _ in
            guard browser.visible else { return }
            keyboardVisible = true
            browser.keyboardChanged(visible:true)
        }
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
            browser.keyboardChanged(visible:false)
        }
        .onChange(of:browser.loading) { if browser.loading { reporting = false } }
        .onChange(of:browser.webGeneration) { reporting = false }
        .onChange(of:scene) { if scene != .active { browser.saveInteraction() } }
        .onAppear { browser.visible = true; browser.web.allowsBackForwardNavigationGestures = !regular }
        .onDisappear {
            reporting = false
            browser.hide()
            editing = false
            keyboardVisible = false
            browser.keyboardChanged(visible:false)
            browser.setAddressEditing(false)
            browser.saveInteraction()
        }
    }
    @ViewBuilder private var bottomBar:some View {
        let showsAddress = !regular && (!keyboardVisible || editing)
        let notices = !browser.downloads.isEmpty || browser.downloaded != nil
        if showsAddress || notices {
            VStack(spacing:PocketSpacing.tight) {
                ForEach(Array(browser.downloads.keys),id:\.self) { key in
                    if let progress = browser.downloads[key] { ProgressView(progress).accessibilityLabel("Downloading").padding(.horizontal,PocketSpacing.small) }
                }
                if let file = browser.downloaded {
                    HStack(spacing:PocketSpacing.small) {
                        Label(file.lastPathComponent,systemImage:"arrow.down.circle").font(.footnote).lineLimit(1)
                        Spacer(minLength:0)
                        Button("Open") { preview = file }
                        ShareLink(item:file) { Image(systemName:"square.and.arrow.up").frame(width:44,height:44) }.accessibilityLabel("Share Download")
                        Button("Dismiss",systemImage:"xmark") { browser.downloaded = nil }.labelStyle(.iconOnly).frame(width:44,height:44)
                    }.padding(.leading,PocketSpacing.small)
                }
                if showsAddress {
                    if collapsed && !editing {
                        Button { collapsed = false; editing = true } label: {
                            Text(verbatim:browser.web.url?.host ?? String(localized:"Website Address"))
                                .font(.footnote.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                                .frame(maxWidth:.infinity,minHeight:32).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityHint("Shows the address bar")
                    } else {
                        KeyboardDragSurface(enabled:editing) {
                            HStack(spacing:0) {
                                if !editing { historyButton(back:true); historyButton(back:false) }
                                addressField.padding(.horizontal,PocketSpacing.tight)
                                if editing {
                                    Button { editing = false } label: { Image(systemName:"keyboard.chevron.compact.down").pocketIconTarget() }
                                        .accessibilityLabel("Dismiss Keyboard")
                                } else { reload }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal,PocketSpacing.tight).padding(.vertical,PocketSpacing.tight)
            .browserBar()
            .animation(.pocketLayout(reduceMotion),value:collapsed)
        }
    }
    private var pageMenu:some View {
        Menu {
            Section {
                Picker("Page",selection:$profile) { ForEach(PocketBrowser.Profile.allCases,id:\.self) { Text($0.title).tag($0) } }
            }
            Section {
                Button("Website Address",systemImage:"link") { collapsed = false; editing = true }.keyboardShortcut("l")
                Button("Point at a Bug",systemImage:"pencil.tip.crop.circle") {
                    editing = false
                    browser.web.endEditing(true)
                    reporting = true
                }.disabled(browser.web.url == nil || browser.loading || reporting).accessibilityIdentifier("report-browser")
                Button("Find on Page",systemImage:"magnifyingglass") { browser.web.findInteraction?.presentFindNavigator(showingReplace:false) }.keyboardShortcut("f")
                Button("History",systemImage:"clock") { showHistory = true }.keyboardShortcut("y").disabled(profile == .privatePage)
                // No shortcut: Command-period stops Pi's task app-wide; the Reload/Stop button keeps Command-R.
                if browser.loading { Button("Stop Loading",systemImage:"xmark") { browser.web.stopLoading() } }
            }
            // Servers running in PocketPi's Linux guest, such as a dev server Pi started.
            let servers = GuestPorts.shared.servers
            if !servers.isEmpty {
                Section("Running on This Device") {
                    ForEach(servers) { server in
                        Button { navigate(server.url.absoluteString) } label: { Label { Text(verbatim:server.title) } icon: { Image(systemName:"network") } }
                    }
                }
            }
            if let url = browser.web.url {
                Section {
                    ShareLink(item:url)
                    Button("Copy Link",systemImage:"doc.on.doc") { UIPasteboard.general.url = url }
                    Button("Open in Default Browser",systemImage:"arrow.up.forward.app") { openURL(url) }
                }
                if profile == .agent, let origin = browser.origin {
                    // Never Allow in Settings (including Read Only) wins over every site, so the site's setting can't apply.
                    let blocked = AgentControls.load().browserChanges == "deny"
                    Section {
                        Picker(selection:Binding(get:{ browser.policy(origin) },set:{ browser.setPolicy($0,for:origin) })) {
                            Text("Use Default").tag("default"); Text("Ask First").tag("ask"); Text("Always Allow").tag("allow"); Text("Never Allow").tag("deny")
                        } label: { Label("Pi Access to \(url.host ?? String(localized:"This Site"))",systemImage:"hand.raised") }
                        .pickerStyle(.menu)
                        .disabled(blocked)
                    } header: {
                        if blocked { Text("Browser clicks and form input are set to Never Allow in Settings > Permissions, so this site’s setting doesn’t apply.") }
                    }
                }
            }
            Section {
                let desktop = browser.showsDesktopSite
                Button(desktop ? "Request Mobile Website" : "Request Desktop Website",systemImage:desktop ? "iphone" : "desktopcomputer") {
                    browser.requestDesktopSite(!desktop)
                }
                ControlGroup {
                    Button("Zoom Out",systemImage:"minus.magnifyingglass") { browser.web.pageZoom = max(0.5,browser.web.pageZoom - 0.25) }.keyboardShortcut("-")
                    Button("Zoom In",systemImage:"plus.magnifyingglass") { browser.web.pageZoom = min(3,browser.web.pageZoom + 0.25) }.keyboardShortcut("+")
                }
            }
        } label: {
            if #available(iOS 26,*) { Label("Page Actions",systemImage:"ellipsis") } else { Label("Page Actions",systemImage:"ellipsis.circle") }
        }
    }
    private var addressField: some View {
        HStack(spacing:PocketSpacing.tight) {
            if !editing && browser.hasAddressDraft {
                Image(systemName:"pencil").font(.caption).accessibilityLabel("Unsubmitted address")
            } else if !editing && !browser.location.isEmpty {
                Image(systemName:browser.secure ? "lock.fill" : "lock.open").font(.caption).accessibilityLabel(browser.secure ? "Secure" : "Not secure")
            }
            TextField("Search or enter address",text:$browser.address)
                .accessibilityIdentifier("Website Address").focused($editing).keyboardType(.webSearch).submitLabel(.go)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onKeyPress(.escape) { guard editing else { return .ignored }; editing = false; browser.cancelAddressEdit(); return .handled }
                .onSubmit { do { try browser.submitAddress(); editing = false } catch { browser.errorMessage = error.localizedDescription } }
                .onReceive(NotificationCenter.default.publisher(for:UITextField.textDidBeginEditingNotification)) { note in
                    if editing, let field = note.object as? UITextField { DispatchQueue.main.async { field.selectAll(nil) } }
                }
            if !editing && browser.hasAddressDraft {
                Button("Discard Address",systemImage:"xmark.circle.fill") { browser.cancelAddressEdit() }
                    .labelStyle(.iconOnly).frame(minWidth:44,minHeight:44)
            } else if editing && !browser.address.isEmpty {
                Button("Clear Address",systemImage:"xmark.circle.fill") { browser.address = "" }.labelStyle(.iconOnly).frame(minWidth:44,minHeight:44)
            }
        }.padding(.horizontal,10).frame(minHeight:44).background(.quaternary,in:Capsule())
         .contextMenu {
             Button("Paste and Go") { if let value = UIPasteboard.general.string { browser.address = value; do { try browser.submitAddress(); editing = false } catch { browser.errorMessage = error.localizedDescription } } }
             ForEach(browser.visits.prefix(4),id:\.self) { address in Button(address) { navigate(address) } }
         }
    }
    private func historyButton(back:Bool) -> some View {
        let entries = back ? Array(browser.web.backForwardList.backList.reversed()) : browser.web.backForwardList.forwardList
        return Button { if back { browser.web.goBack() } else { browser.web.goForward() } } label: {
            Image(systemName:back ? "chevron.backward" : "chevron.forward").frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel(back ? "Back" : "Forward").disabled(back ? !browser.canGoBack : !browser.canGoForward)
         .keyboardShortcut(back ? "[" : "]",modifiers:.command)
         .contextMenu { ForEach(entries,id:\.self) { item in Button(item.title ?? item.url.absoluteString) { browser.web.go(to:item) } } }
    }
    private var reload:some View {
        Button { if browser.loading { browser.web.stopLoading() } else { browser.web.reload() } } label: {
            Image(systemName:browser.loading ? "xmark" : "arrow.clockwise").contentTransition(.symbolEffect(.replace))
                .animation(.pocketLayout(reduceMotion),value:browser.loading)
                .frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel(browser.loading ? "Stop Loading" : "Reload").keyboardShortcut("r")
         .disabled(browser.web.url == nil && !browser.loading)
    }
    private func navigate(_ value:String) { do { try browser.navigate(value); editing = false } catch { browser.errorMessage = error.localizedDescription } }
}

private extension View {
    /// iOS 26 floats the address bar as glass above the tab bar; earlier systems use a full-width bar.
    @ViewBuilder func browserBar() -> some View {
        if #available(iOS 26,*) {
            glassEffect(.regular,in:RoundedRectangle(cornerRadius:26,style:.continuous))
                .padding(.horizontal,PocketSpacing.control).padding(.bottom,PocketSpacing.small)
        } else {
            frame(maxWidth:.infinity).background(.bar)
        }
    }
}
