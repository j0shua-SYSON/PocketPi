import SwiftUI
import SwiftTerm

struct TerminalScreen: View {
    @ObservedObject var session:PocketTerminalSession
    let visible:Bool
    let workspaceReady:Bool
    let failure:Notebook.RuntimeFailure?
    let retry:() -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing:0) {
            if case .stopped(let message) = session.phase {
                HStack {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Start shell") { session.start() }
                }.padding(.horizontal).padding(.vertical,6)
            }
            TerminalSurface(session:session,acceptsInput:visible && session.phase == .running,reduceMotion:reduceMotion,textSize:textSize)
                .padding(.horizontal,5)
        }
        .overlay {
            if !workspaceReady, let failure {
                ContentUnavailableView {
                    Label("Workspace unavailable",systemImage:"terminal")
                } description: {
                    Text(failure.message)
                } actions: {
                    if failure.canRetry { Button("Retry",action:retry) }
                }
            } else if session.phase == .idle || session.phase == .starting { ProgressView("Opening terminal…") }
        }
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
    func makeUIView(context:Context) -> PocketTerminalDisplay { session.display }
    func updateUIView(_ view:PocketTerminalDisplay,context:Context) {
        let font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.monospacedSystemFont(ofSize:15,weight:.regular),compatibleWith:view.traitCollection)
        if view.font != font { view.font = font }
        if view.reduceMotionEnabled != reduceMotion {
            view.reduceMotionEnabled = reduceMotion
            view.setCursorStyle(reduceMotion ? .steadyBlock : .blinkBlock)
        }
        view.acceptsInput = acceptsInput
        if !acceptsInput && view.isFirstResponder { view.resignFirstResponder() }
    }
    static func dismantleUIView(_ view:PocketTerminalDisplay, coordinator:()) { view.resignFirstResponder() }
}

final class PocketTerminalDisplay:TerminalView, TerminalViewDelegate {
    private weak var session:PocketTerminalSession?
    var reduceMotionEnabled:Bool?
    var acceptsInput = false
    override var canBecomeFirstResponder:Bool { acceptsInput && super.canBecomeFirstResponder }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { controlModifier = false }
        return resigned
    }
    init(session:PocketTerminalSession) {
        self.session = session
        super.init(frame:CGRect(x:0,y:0,width:360,height:420),font:.monospacedSystemFont(ofSize:15,weight:.regular))
        terminalDelegate = self
        accessibilityIdentifier = "terminal-screen"
        accessibilityLabel = "Terminal"
        inputAccessoryView = TerminalKeys(display:self)
        keyboardDismissMode = .interactive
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
    func rangeChanged(source:TerminalView,startY:Int,endY:Int) {}
    func bell(source:TerminalView) { if window != nil { UIImpactFeedbackGenerator(style:.light).impactOccurred() } }
    func clipboardCopy(source:TerminalView,content:Data) {}
    func clipboardRead(source:TerminalView) -> Data? { nil }
    func iTermContent(source:TerminalView,content:ArraySlice<UInt8>) {}
}

private final class TerminalKeys:UIInputView {
    private weak var display:PocketTerminalDisplay?
    private let control = UIButton(type:.system)
    override var intrinsicContentSize:CGSize { CGSize(width:UIView.noIntrinsicMetric,height:50) }
    init(display:PocketTerminalDisplay) {
        self.display = display
        super.init(frame:CGRect(x:0,y:0,width:360,height:50),inputViewStyle:.keyboard)
        autoresizingMask = [.flexibleWidth]
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 3
        row.alignment = .center
        for name in ["Esc","Tab","Ctrl","←","↑","↓","→","/","|","-","~","_","\\"] {
            let button = name == "Ctrl" ? control : UIButton(type:.system)
            var config = UIButton.Configuration.gray()
            config.title = name
            config.cornerStyle = .medium
            config.contentInsets = NSDirectionalEdgeInsets(top:3,leading:6,bottom:3,trailing:6)
            button.configuration = config
            let labels = ["Esc":"Escape","Tab":"Tab","Ctrl":"Control","←":"Left arrow","↑":"Up arrow","↓":"Down arrow","→":"Right arrow","/":"Slash","|":"Pipe","-":"Hyphen","~":"Tilde","_":"Underscore","\\":"Backslash"]
            button.accessibilityLabel = labels[name]
            button.accessibilityIdentifier = "terminal-key-" + (labels[name] ?? name)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            button.heightAnchor.constraint(equalToConstant:44).isActive = true
            button.addAction(UIAction { [weak self] _ in self?.press(name) },for:.touchUpInside)
            row.addArrangedSubview(button)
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
    }
    required init?(coder:NSCoder) { return nil }
    @objc private func updateControl() {
        control.isSelected = display?.controlModifier == true
        control.accessibilityValue = control.isSelected ? "On" : "Off"
    }
    private func press(_ name:String) {
        guard let display else { return }
        if display.controlModifier && name != "Ctrl" {
            let directions = ["↑":"A","↓":"B","→":"C","←":"D"]
            if let end = directions[name] {
                display.controlModifier = false
                display.send(data:Array(("\u{1b}[1;5" + end).utf8)[...])
                return
            }
            if name == "Esc" || name == "Tab" { display.controlModifier = false }
        }
        switch name {
        case "Ctrl": display.controlModifier.toggle(); updateControl()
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
