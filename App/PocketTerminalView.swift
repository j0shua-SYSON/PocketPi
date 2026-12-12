import SwiftUI
import SwiftTerm
import GameController
import CoreHaptics

struct TerminalScreen: View {
    @ObservedObject var session:PocketTerminalSession
    let visible:Bool
    let workspaceReady:Bool
    let folderName:String
    let startupStatus:String
    let failure:Notebook.RuntimeFailure?
    let retry:() -> Void
    let openLink:(URL) -> Void
    /// In landscape the tab bar hides to give the terminal room; this leads back to the chat instead.
    var showChat:(() -> Void)? = nil
    @State private var query = ""
    @State private var searching = false
    @State private var matchFound = true
    @FocusState private var findFocused:Bool
    @State private var confirmEnd = false
    @State private var externalLink:URL?
    @AppStorage("terminalFontSize") private var fontSize = 14.0
    @AppStorage("terminalOptionMeta") private var optionMeta = false
    @Environment(\.openURL) private var systemOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    @Environment(\.verticalSizeClass) private var heightClass
    var body: some View {
        TerminalSurface(session:session,acceptsInput:visible && session.phase == .running,reduceMotion:reduceMotion,textSize:textSize,pointSize:fontSize,optionMeta:optionMeta,openLink:{ url in
            if ["http","https"].contains(url.scheme?.lowercased() ?? "") { openLink(url) } else { externalLink = url }
        })
        .padding(.horizontal,8)
        // Find floats over the output: a row above it resized the grid and cleared the match it had just found.
        .overlay(alignment:.top) {
            VStack(spacing:0) {
                if searching {
                    // Same find bar as Chat: a focused field, inline result, and full-size targets.
                    HStack(spacing:PocketSpacing.tight) {
                        HStack(spacing:6) {
                            Image(systemName:"magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                            TextField("Find in Terminal",text:$query).focused($findFocused).submitLabel(.search)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onSubmit { matchFound = session.display.findNext(query); findFocused = true }
                            if !matchFound && !query.isEmpty { Text("No matches").font(.footnote).foregroundStyle(.secondary).fixedSize() }
                        }.padding(.horizontal,10).frame(minHeight:36).background(PocketFill.inset,in:Capsule())
                        Button("Previous Match",systemImage:"chevron.up") { matchFound = session.display.findPrevious(query) }
                            .labelStyle(.iconOnly).frame(width:40,height:44).disabled(query.isEmpty)
                        Button("Next Match",systemImage:"chevron.down") { matchFound = session.display.findNext(query) }
                            .labelStyle(.iconOnly).frame(width:40,height:44).disabled(query.isEmpty)
                        Button("Done") { searching = false; query = ""; matchFound = true }.fontWeight(.semibold).frame(minHeight:44)
                    }.padding(.horizontal,12).padding(.vertical,2).background(.bar)
                     .onAppear { findFocused = true }
                     .onChange(of:query) { matchFound = true }
                     .transition(reduceMotion ? .opacity : .move(edge:.top).combined(with:.opacity))
                }
                if case .stopped(let message) = session.phase {
                    NoticeLayout {
                        Label { Text(verbatim:message) } icon: { Image(systemName:"stop.circle").foregroundStyle(.secondary) }
                        Spacer(minLength:0)
                        Button("Restart Shell",systemImage:"arrow.clockwise") { session.start() }.buttonStyle(.borderedProminent)
                    }.font(.callout).noticeBanner()
                }
            }
        }
        .animation(.pocketLayout(reduceMotion),value:session.phase == .running)
        .overlay {
            if !workspaceReady, let failure {
                ContentUnavailableView {
                    Label("Workspace Unavailable",systemImage:"terminal")
                } description: {
                    Text(failure.message)
                } actions: {
                    if failure.canRetry { Button("Restart Pi",action:retry) }
                }
            } else if session.phase == .idle || session.phase == .starting { ProgressView(workspaceReady ? "Starting shell…" : startupStatus) }
        }
        .navigationTitle(folderName.isEmpty ? "Terminal" : "Terminal · " + folderName)
        .toolbar(visible && heightClass == .compact ? .hidden : .automatic,for:.tabBar)
        .toolbar {
            if visible && heightClass == .compact, let showChat {
                ToolbarItem(placement:.topBarLeading) { Button("Chat",systemImage:"bubble.left",action:showChat) }
            }
            if visible && session.phase == .running {
                // The system Paste button reads the clipboard without asking for permission every time.
                ToolbarItem(placement:.primaryAction) {
                    PasteButton(payloadType:String.self) { strings in
                        let text = strings.joined(separator:"\n")
                        Task { @MainActor in session.display.pasteText(text) }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule)
                }
            }
            if visible {
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        Section {
                            Button("Copy Output",systemImage:"doc.on.doc") {
                                UIPasteboard.general.string = session.display.terminalContentSnapshot(region:.all)?.rows.map(\.text).joined(separator:"\n")
                            }
                            Button("Find in Terminal",systemImage:"magnifyingglass") { searching = true }.keyboardShortcut("f")
                            Button("Clear Output",systemImage:"eraser") {
                                // Clear the history and let the shell redraw its prompt, rather than resetting the
                                // terminal under a running program. A full-screen program keeps its screen.
                                session.display.clearScrollback()
                                if !session.programRunning { session.send([0x0c][...]) }
                            }.keyboardShortcut("k")
                        }
                        Section {
                            Button("Larger Text",systemImage:"textformat.size.larger") { fontSize = min(26,fontSize+1) }.keyboardShortcut("+").disabled(fontSize >= 26)
                            Button("Smaller Text",systemImage:"textformat.size.smaller") { fontSize = max(10,fontSize-1) }.keyboardShortcut("-").disabled(fontSize <= 10)
                            Toggle("Use Option as Meta",isOn:$optionMeta)
                        }
                        Section {
                            if session.phase == .running {
                                Button("End Shell",systemImage:"stop.circle",role:.destructive) { confirmEnd = true }
                            } else {
                                Button("Restart Shell",systemImage:"arrow.clockwise") { session.start() }
                            }
                        }
                    } label: {
                        if #available(iOS 26,*) { Label("Terminal Actions",systemImage:"ellipsis") } else { Label("Terminal Actions",systemImage:"ellipsis.circle") }
                    }
                }
            }
        }
        .confirmationDialog("End this shell and its running command?",isPresented:$confirmEnd,titleVisibility:.visible) {
            Button("End Shell",role:.destructive,action:session.end)
        }
        .alert("Open external link?",isPresented:Binding(get:{ externalLink != nil },set:{ if !$0 { externalLink = nil } }),presenting:externalLink) { url in
            Button("Open") { systemOpen(url) }
            Button("Cancel",role:.cancel) {}
        } message: { url in Text(verbatim:url.absoluteString) }
        .task(id:visible && workspaceReady) {
            if visible && workspaceReady && session.phase == .idle { session.start() }
        }
    }
}

private struct TerminalSurface:UIViewRepresentable {
    let session:PocketTerminalSession
    let acceptsInput:Bool
    let reduceMotion:Bool
    let textSize:DynamicTypeSize
    let pointSize:Double
    let optionMeta:Bool
    let openLink:(URL) -> Void
    func makeUIView(context:Context) -> PocketTerminalDisplay { session.display }
    func updateUIView(_ view:PocketTerminalDisplay,context:Context) {
        let font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.monospacedSystemFont(ofSize:pointSize,weight:UIAccessibility.isBoldTextEnabled ? .medium : .regular),maximumPointSize:32,compatibleWith:view.traitCollection)
        if view.font != font { view.font = font }
        if view.reduceMotionEnabled != reduceMotion {
            view.reduceMotionEnabled = reduceMotion
            view.setCursorStyle(reduceMotion ? .steadyBlock : .blinkBlock)
        }
        view.openLink = openLink
        view.optionAsMetaKey = optionMeta
        if acceptsInput && !view.acceptsInput && GCKeyboard.coalesced != nil {
            DispatchQueue.main.async { [weak view] in if view?.acceptsInput == true { _ = view?.becomeFirstResponder() } }
        }
        view.acceptsInput = acceptsInput
        if !acceptsInput && view.isFirstResponder { view.resignFirstResponder() }
    }
    static func dismantleUIView(_ view:PocketTerminalDisplay, coordinator:()) {
        view.acceptsInput = false
        view.openLink = nil
        view.resignFirstResponder()
    }
}

final class PocketTerminalDisplay:TerminalView, TerminalViewDelegate {
    private weak var session:PocketTerminalSession?
    var reduceMotionEnabled:Bool?
    var openLink:((URL) -> Void)?
    var acceptsInput = false
    private var announcement:DispatchWorkItem?
    private let feedback = UIImpactFeedbackGenerator(style:.light)
    private let bellLabel = UILabel()
    private var keyboardObservers:[NSObjectProtocol] = []
    private lazy var keys = TerminalKeys(display:self)
    private func updateKeys() {
        #if DEBUG && targetEnvironment(simulator)
        let softwareKeyboard = ProcessInfo.processInfo.environment["POCKETPI_TEST_SOFTWARE_KEYBOARD"] == "1"
        #else
        let softwareKeyboard = false
        #endif
        let next:UIView? = softwareKeyboard || GCKeyboard.coalesced == nil ? keys : nil
        guard inputAccessoryView !== next else { return }
        inputAccessoryView = next
        if isFirstResponder { reloadInputViews() }
    }
    override func becomeFirstResponder() -> Bool {
        feedback.prepare()
        return super.becomeFirstResponder()
    }
    deinit { keyboardObservers.forEach(NotificationCenter.default.removeObserver) }
    override var canBecomeFirstResponder:Bool { acceptsInput && super.canBecomeFirstResponder }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { controlModifier = false; metaModifier = false; (inputAccessoryView as? TerminalKeys)?.endRepeat() }
        return resigned
    }
    init(session:PocketTerminalSession) {
        self.session = session
        super.init(frame:CGRect(x:0,y:0,width:360,height:420),font:.monospacedSystemFont(ofSize:15,weight:.regular))
        terminalDelegate = self
        accessibilityIdentifier = "terminal-screen"
        accessibilityLabel = "Terminal"
        updateKeys()
        for name in [NSNotification.Name.GCKeyboardDidConnect,NSNotification.Name.GCKeyboardDidDisconnect] {
            keyboardObservers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in self?.updateKeys() })
        }
        keyboardDismissMode = .none
        optionAsMetaKey = false
        changeScrollback(10_000)
        linkHighlightMode = .always
        linkColor = .link
        indicatorStyle = .default
        accessibilityHint = "Double-tap to type"
        updateAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self]) { (view:PocketTerminalDisplay, _:UITraitCollection) in view.updateAppearance() }
    }
    private func updateAppearance() {
        nativeBackgroundColor = UIColor.systemBackground.resolvedColor(with:traitCollection)
        nativeForegroundColor = UIColor.label.resolvedColor(with:traitCollection)
        minimumContrastRatio = traitCollection.accessibilityContrast == .high ? 7 : 4.5
        selectedTextBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.28)
        // SwiftTerm defaults selected text to black, which vanishes on the dark-mode selection colour.
        selectedTextForegroundColor = UIColor.label.resolvedColor(with:traitCollection)
        let light = traitCollection.userInterfaceStyle != .dark
        let palette:[UInt32] = light
            ? [0x252528,0xA11A22,0x206036,0x79530A,0x174CAC,0x8B317E,0x06656D,0x66666A,0x535356,0xBF2938,0x287041,0x7D5900,0x1E61BD,0x873A94,0x00707A,0x353538]
            : [0x202024,0xFA7979,0x7BD690,0xE5C36D,0x85ADFF,0xDEA2F0,0x7ACED9,0xCDD0D3,0x8B8D91,0xFF9898,0x9EE4A9,0xF8D88C,0xA8C2FF,0xEBB6F9,0x9BE1E7,0xF4F5F6]
        installColors(palette.map { SwiftTerm.Color(red8:UInt16(($0 >> 16) & 255),green8:UInt16(($0 >> 8) & 255),blue8:UInt16($0 & 255)) })
        caretColor = .label
    }
    func requestOpenLink(source:TerminalView,request:TerminalLinkRequest) {
        if let url = URL(string:request.link), url.scheme != nil { openLink?(url) }
        // SwiftTerm treats file paths in the output as links; a tap on one should still bring up the keyboard.
        else if acceptsInput && !isFirstResponder { _ = becomeFirstResponder() }
    }
    /// Ctrl only modifies letters and a few symbols; any other key releases it instead of being swallowed.
    override func insertText(_ text:String) {
        if controlModifier, let first = text.first, text.count == 1,
           !(first.isASCII && first.isLetter), !"\\4_/7]5[3^6 @2?8".contains(first) { controlModifier = false }
        super.insertText(text)
    }
    required init?(coder:NSCoder) { return nil }
    override var accessibilityValue:String? {
        get { terminalContentSnapshot(region:.viewport)?.rows.map(\.text).joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines) }
        set { super.accessibilityValue = newValue }
    }
    func sizeChanged(source:TerminalView,newCols:Int,newRows:Int) { session?.resize(cols:newCols,rows:newRows) }
    func send(source:TerminalView,data:ArraySlice<UInt8>) { session?.send(data) }
    func setTerminalTitle(source:TerminalView,title:String) {}
    func hostCurrentDirectoryUpdate(source:TerminalView,directory:String?) {}
    func scrolled(source:TerminalView,position:Double) {}
    func rangeChanged(source:TerminalView,startY:Int,endY:Int) {
        guard window != nil, UIAccessibility.isVoiceOverRunning else { return }
        announcement?.cancel()
        let item = DispatchWorkItem { [weak self] in
            let line = self?.terminalContentSnapshot(region:.viewport)?.rows.last(where:{ !$0.text.trimmingCharacters(in:.whitespaces).isEmpty })?.text
            if let line { UIAccessibility.post(notification:.announcement,argument:line) }
        }
        announcement = item
        DispatchQueue.main.asyncAfter(deadline:.now()+0.7,execute:item)
    }
    func bell(source:TerminalView) {
        guard window != nil else { return }
        if Haptics.enabled, CHHapticEngine.capabilitiesForHardware().supportsHaptics { feedback.impactOccurred(); feedback.prepare() }
        else {
            bellLabel.text = "  Bell  "; bellLabel.font = .preferredFont(forTextStyle:.caption1)
            bellLabel.backgroundColor = .secondarySystemBackground; bellLabel.textColor = .label
            bellLabel.sizeToFit(); bellLabel.frame.origin = CGPoint(x:bounds.maxX-bellLabel.bounds.width-8,y:bounds.minY+8)
            addSubview(bellLabel)
            NSObject.cancelPreviousPerformRequests(withTarget:bellLabel)
            bellLabel.perform(#selector(UIView.removeFromSuperview),with:nil,afterDelay:0.7)
        }
        UIAccessibility.post(notification:.announcement,argument:"Terminal bell")
    }
    func clipboardCopy(source:TerminalView,content:Data) {
        if window != nil, content.count <= 65536, let value = String(data:content,encoding:.utf8) { UIPasteboard.general.string = value }
    }
    func clipboardRead(source:TerminalView) -> Data? { nil }
    func iTermContent(source:TerminalView,content:ArraySlice<UInt8>) {}
}

/// Lets a drag that starts on a key scroll the row instead of typing the key.
private final class KeyScroller:UIScrollView {
    override func touchesShouldCancel(in view:UIView) -> Bool { true }
}

final class TerminalKeys:UIInputView,UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible:Bool { true }
    private let feedback = UISelectionFeedbackGenerator()
    private weak var display:PocketTerminalDisplay?
    private let control = UIButton(type:.system)
    private let alt = UIButton(type:.system)
    private var repeating:Timer?
    private var repeated = false
    func endRepeat() { repeating?.invalidate(); repeating = nil }
    override var intrinsicContentSize:CGSize { CGSize(width:UIView.noIntrinsicMetric,height:traitCollection.verticalSizeClass == .compact ? 42 : max(48,min(64,UIFontMetrics.default.scaledValue(for:48)))) }
    init(display:PocketTerminalDisplay) {
        self.display = display
        super.init(frame:CGRect(x:0,y:0,width:360,height:50),inputViewStyle:.keyboard)
        autoresizingMask = [.flexibleWidth]
        addInteraction(UILargeContentViewerInteraction())
        let scroll = KeyScroller()
        scroll.delaysContentTouches = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 3
        row.alignment = .center
        for name in ["Esc","Tab","Ctrl","←","↑","↓","→","/","|","-","~","_","\\","Alt","Home","End","PgUp","PgDn"] {
            let button = name == "Ctrl" ? control : name == "Alt" ? alt : UIButton(type:.system)
            var config = UIButton.Configuration.gray()
            config.title = name
            config.baseForegroundColor = .label
            config.baseBackgroundColor = .secondarySystemBackground
            config.cornerStyle = .medium
            config.contentInsets = NSDirectionalEdgeInsets(top:3,leading:6,bottom:3,trailing:6)
            button.configuration = config
            let labels = ["Esc":"Escape","Tab":"Tab","Ctrl":"Control","Alt":"Option","←":"Left arrow","↑":"Up arrow","↓":"Down arrow","→":"Right arrow","/":"Slash","|":"Pipe","-":"Hyphen","~":"Tilde","_":"Underscore","\\":"Backslash"]
            button.accessibilityLabel = labels[name]
            button.accessibilityIdentifier = "terminal-key-" + (labels[name] ?? name)
            row.addArrangedSubview(button)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            button.heightAnchor.constraint(equalTo:row.heightAnchor,constant:-4).isActive = true
            button.addAction(UIAction { _ in UIDevice.current.playInputClick() },for:.touchDown)
            button.showsLargeContentViewer = true
            button.largeContentTitle = button.accessibilityLabel
            if ["←","↑","↓","→"].contains(name) {
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.endRepeat()
                    self.repeated = false
                    let timer = Timer(timeInterval:0.1,repeats:true) { [weak self] _ in self?.repeated = true; self?.press(name) }
                    timer.fireDate = Date().addingTimeInterval(0.45)
                    RunLoop.main.add(timer,forMode:.common)
                    self.repeating = timer
                },for:.touchDown)
                button.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    let held = self.repeated
                    self.endRepeat()
                    if !held { self.press(name) }
                },for:.touchUpInside)
                button.addAction(UIAction { [weak self] _ in self?.endRepeat() },for:[.touchUpOutside,.touchCancel,.touchDragExit])
            } else { button.addAction(UIAction { [weak self] _ in self?.press(name) },for:.touchUpInside) }
        }
        let hide = UIButton(type:.system)
        hide.setImage(UIImage(systemName:"keyboard.chevron.compact.down"),for:.normal)
        hide.accessibilityLabel = "Hide keyboard"
        hide.accessibilityIdentifier = "terminal-hide-keyboard"
        hide.addAction(UIAction { [weak display] _ in display?.resignFirstResponder() },for:.touchUpInside)
        addSubview(scroll); scroll.addSubview(row); addSubview(hide)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        row.translatesAutoresizingMaskIntoConstraints = false
        hide.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hide.trailingAnchor.constraint(equalTo:safeAreaLayoutGuide.trailingAnchor),
            hide.widthAnchor.constraint(equalToConstant:44),hide.topAnchor.constraint(equalTo:topAnchor),hide.bottomAnchor.constraint(equalTo:bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:hide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo:topAnchor),scroll.bottomAnchor.constraint(equalTo:bottomAnchor),
            row.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:5),
            row.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-5),
            row.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),row.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            row.heightAnchor.constraint(equalTo:scroll.frameLayoutGuide.heightAnchor)
        ])
        NotificationCenter.default.addObserver(self,selector:#selector(updateControl),name:.terminalViewControlModifierReset,object:display)
        NotificationCenter.default.addObserver(self,selector:#selector(updateAlt),name:.terminalViewMetaModifierReset,object:display)
    }
    @objc private func updateAlt() {
        alt.isSelected = display?.metaModifier == true
        alt.accessibilityValue = alt.isSelected ? "On" : "Off"
    }
    required init?(coder:NSCoder) { return nil }
    @objc private func updateControl() {
        control.isSelected = display?.controlModifier == true
        control.accessibilityValue = control.isSelected ? "On" : "Off"
    }
    private func press(_ name:String) {
        guard let display else { return }
        // Navigation and function keys consume both one-shot modifiers,
        // including combinations which send a raw escape sequence.
        if ["Esc","Tab","Home","End","PgUp","PgDn","←","↑","↓","→"].contains(name) {
            let control = display.controlModifier, alt = display.metaModifier
            display.controlModifier = false; display.metaModifier = false
            updateControl(); updateAlt()
            let directions = ["↑":"A","↓":"B","→":"C","←":"D","Home":"H","End":"F"]
            if control || alt {
                let modifier = 1 + (control ? 4 : 0) + (alt ? 2 : 0)
                if let end = directions[name] {
                    display.send(data:Array("\u{1b}[1;\(modifier)\(end)".utf8)[...])
                    return
                }
                if name == "PgUp" || name == "PgDn" {
                    let page = name == "PgUp" ? 5 : 6
                    display.send(data:Array("\u{1b}[\(page);\(modifier)~".utf8)[...])
                    return
                }
            }
        }
        switch name {
        case "Ctrl": display.controlModifier.toggle(); if Haptics.enabled { feedback.selectionChanged() }; updateControl()
        case "Alt": display.metaModifier.toggle(); if Haptics.enabled { feedback.selectionChanged() }; updateAlt()
        case "Home","End","PgUp","PgDn":
            let sequence = ["Home":"\u{1b}[H","End":"\u{1b}[F","PgUp":"\u{1b}[5~","PgDn":"\u{1b}[6~"]
            if let bytes = sequence[name]?.utf8 { display.send(data:Array(bytes)[...]) }
        case "Esc": display.send(data:[0x1b][...])
        case "Tab": display.send(data:[0x09][...])
        case "←": display.sendKeyLeft()
        case "→": display.sendKeyRight()
        case "↑": display.sendKeyUp()
        case "↓": display.sendKeyDown()
        default: display.insertText(name)
        }
    }
}
