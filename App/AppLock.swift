import SwiftUI
import UIKit
import LocalAuthentication

/// Settings → Privacy → Require Face ID. PocketPi holds secrets, chats and keys, so it can ask for Face ID,
/// Touch ID or the passcode when it opens, and hides its content in the app switcher.
@MainActor @Observable final class AppLock {
    static let shared = AppLock()
    private(set) var enabled = UserDefaults.standard.bool(forKey:"appLock")
    /// Seconds in the background before PocketPi locks again.
    var grace = UserDefaults.standard.object(forKey:"appLockGrace") as? Int ?? 0 {
        didSet { UserDefaults.standard.set(grace,forKey:"appLockGrace") }
    }
    private(set) var locked = UserDefaults.standard.bool(forKey:"appLock") {
        didSet { updateCover() }
    }
    /// Covers the content while PocketPi isn't active, so the app switcher doesn't show chats.
    private(set) var covered = false {
        didSet { updateCover() }
    }
    /// The lock screen is up, for the lock itself or for the app switcher.
    var hidden: Bool { locked || covered }
    private(set) var authenticating = false
    private(set) var problem: String?
    @ObservationIgnored private var leftAt: Date?
    /// Asks automatically at launch and on return, but not again after the person cancels.
    @ObservationIgnored private var promptOnActive = UserDefaults.standard.bool(forKey:"appLock")
    private let cover = AppLockWindow()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        // Scene notifications update the cover directly, without waiting for SwiftUI's scene phase, so it's up
        // before iOS takes the app switcher snapshot. Repeated phases change nothing.
        let center = NotificationCenter.default
        let phases: [(Notification.Name,ScenePhase)] = [
            (UIScene.willDeactivateNotification,.inactive),
            (UIScene.didEnterBackgroundNotification,.background),
            (UIScene.didActivateNotification,.active),
        ]
        for (name,phase) in phases {
            let observer = center.addObserver(forName:name,object:nil,queue:nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.sceneChanged(phase) }
            }
            observers.append(observer)
        }
    }

    /// The scene the lock window covers.
    func attach(_ scene:UIWindowScene) {
        cover.attach(scene)
        updateCover()
    }
    private func updateCover() {
        cover.update(shown:locked || covered,interactive:locked)
    }

    static var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) }
    static var methodName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return String(localized:"Passcode")
        }
    }

    func sceneChanged(_ phase:ScenePhase) {
        guard enabled else { covered = false; return }
        switch phase {
        case .background:
            covered = true
            if leftAt == nil { leftAt = Date() }
        case .inactive:
            covered = true
        case .active:
            // Lock before uncovering, so the content never shows in between.
            if let leftAt, Date().timeIntervalSince(leftAt) >= Double(grace) { locked = true; promptOnActive = true }
            leftAt = nil
            covered = false
            if locked && promptOnActive { promptOnActive = false; Task { await unlock() } }
        @unknown default: break
        }
    }

    func unlock() async {
        guard locked, !authenticating else { return }
        authenticating = true; problem = nil
        defer { authenticating = false }
        do {
            if try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:String(localized:"Unlock PocketPi")) { locked = false }
        } catch let error as LAError where [.userCancel,.appCancel,.systemCancel].contains(error.code) {
            // Cancelled: stay locked with the Unlock button.
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Turning the lock on or off asks first, so it can't lock out someone who can't unlock.
    func setEnabled(_ on:Bool) async {
        guard on != enabled, !authenticating else { return }
        authenticating = true; problem = nil
        defer { authenticating = false }
        let reason = on ? String(localized:"Turn on the lock for PocketPi") : String(localized:"Turn off the lock for PocketPi")
        guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason)) == true else { return }
        enabled = on
        UserDefaults.standard.set(on,forKey:"appLock")
        locked = false; covered = false; leftAt = nil
    }
}

/// Hides PocketPi behind the lock screen while it's locked or in the app switcher. The lock screen has its own
/// window above everything else, so sheets, full-screen covers and alerts are hidden and can't be used under it.
struct AppLockCover: ViewModifier {
    @State private var lock = AppLock.shared
    @Environment(\.scenePhase) private var scenePhase
    func body(content:Content) -> some View {
        content
            .accessibilityHidden(lock.hidden)
            .background { AppLockAnchor().frame(width:0,height:0).accessibilityHidden(true) }
            .onChange(of:scenePhase,initial:true) { _,phase in lock.sceneChanged(phase) }
    }
}

/// Tells the lock which window scene to cover once PocketPi's window exists.
private struct AppLockAnchor: UIViewRepresentable {
    final class Anchor: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { AppLock.shared.attach(scene) }
        }
    }
    func makeUIView(context:Context) -> Anchor {
        let view = Anchor(frame:.zero)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view:Anchor,context:Context) {}
}

/// The lock screen's window, at a level above PocketPi's own windows and its extension questions.
@MainActor private final class AppLockWindow {
    private weak var scene: UIWindowScene?
    private var window: UIWindow?
    private var wanted = false
    private var interactive = false
    private var hidePending = false
    private var keyObserver: NSObjectProtocol?
    /// The window that had, or last asked for, the keyboard while the lock held it; it gets it back on unlock.
    private weak var previous: UIWindow?

    init() {
        // While locked, nothing underneath may take the keyboard, such as an extension's question appearing.
        keyObserver = NotificationCenter.default.addObserver(forName:UIWindow.didBecomeKeyNotification,object:nil,queue:nil) { [weak self] note in
            let other = note.object as? UIWindow
            MainActor.assumeIsolated { self?.reclaimKey(from:other) }
        }
    }

    func attach(_ scene:UIWindowScene) { self.scene = scene }

    /// Shows the window at once; hides it a moment later, so a lock that follows straight on never uncovers.
    func update(shown:Bool,interactive:Bool) {
        wanted = shown
        self.interactive = interactive
        if shown { show(); return }
        guard window != nil, !hidePending else { return }
        hidePending = true
        DispatchQueue.main.async { [weak self] in self?.finishHiding() }
    }

    private func show() {
        if window == nil {
            guard let scene = scene ?? Self.foregroundScene() else { return }
            let created = UIWindow(windowScene:scene)
            created.windowLevel = UIWindow.Level(rawValue:UIWindow.Level.alert.rawValue + 1)
            let host = UIHostingController(rootView:AppLockScreen())
            host.view.backgroundColor = .systemBackground
            host.view.accessibilityViewIsModal = true
            created.rootViewController = host
            created.isHidden = false
            window = created
            UIAccessibility.post(notification:.screenChanged,argument:nil)
        }
        // Only the lock takes the keyboard; the app switcher cover leaves it where it was.
        guard interactive, let window, !window.isKeyWindow else { return }
        if let key = window.windowScene?.keyWindow, key !== window { previous = key }
        window.makeKey()
    }

    private func finishHiding() {
        hidePending = false
        guard !wanted, let window else { return }
        self.window = nil
        let wasKey = window.isKeyWindow
        let scene = window.windowScene
        window.isHidden = true
        window.rootViewController = nil
        let earlier = previous
        previous = nil
        // Hand the keyboard back to the window that last had or asked for it (an extension's question, or PocketPi
        // itself). Otherwise the topmost window up to alert level, below the keyboard's.
        guard wasKey, let scene else { return }
        let alert = UIWindow.Level.alert.rawValue
        let candidates:[UIWindow] = scene.windows.filter { (other:UIWindow) -> Bool in
            guard !other.isHidden, other !== window, other.rootViewController != nil, other.canBecomeKey else { return false }
            return other.windowLevel.rawValue <= alert
        }
        var next:UIWindow? = candidates.max { $0.windowLevel.rawValue < $1.windowLevel.rawValue }
        if let earlier, !earlier.isHidden, earlier.windowScene === scene { next = earlier }
        next?.makeKey()
        UIAccessibility.post(notification:.screenChanged,argument:nil)
    }

    private func reclaimKey(from other:UIWindow?) {
        guard interactive, wanted, let window, let other, other !== window, !window.isHidden else { return }
        if other.windowLevel.rawValue <= UIWindow.Level.alert.rawValue { previous = other }
        window.makeKey()
    }

    private static func foregroundScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

/// What the lock window shows. The Unlock button appears once PocketPi is back on screen.
private struct AppLockScreen: View {
    @State private var lock = AppLock.shared
    var body: some View {
        ZStack {
            Color(uiColor:.systemBackground).ignoresSafeArea()
            VStack(spacing:PocketSpacing.control) {
                Image(systemName:"lock.fill").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                Text("PocketPi Is Locked").font(.title3.weight(.semibold))
                if lock.locked && !lock.covered {
                    Button("Unlock with \(AppLock.methodName)") { Task { await lock.unlock() } }
                        .buttonStyle(.borderedProminent).disabled(lock.authenticating)
                        .keyboardShortcut(.defaultAction)
                }
                if let problem = lock.problem {
                    Text(verbatim:problem).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding()
        }
        .accessibilityAddTraits(.isModal)
    }
}

/// The Privacy section in Settings.
struct AppLockSettings: View {
    @State private var lock = AppLock.shared
    var body: some View {
        Section {
            Toggle(isOn:Binding(get:{ lock.enabled },set:{ on in Task { await lock.setEnabled(on) } })) {
                Label("Require \(AppLock.methodName)",systemImage:"lock")
            }
                .disabled(!AppLock.available || lock.authenticating)
            if lock.enabled {
                Picker(selection:$lock.grace) {
                    Text("Immediately").tag(0)
                    Text("1 Minute").tag(60)
                    Text("5 Minutes").tag(300)
                    Text("15 Minutes").tag(900)
                } label: { Label("Lock After",systemImage:"timer") }
            }
        } header: { Text("Privacy") } footer: {
            Text(AppLock.available
                 ? "PocketPi asks to unlock when it opens and hides your chats in the app switcher. Tasks, Night Shift and Pocket Server keep running while it’s locked."
                 : "Set up a passcode in the Settings app to lock PocketPi.")
        }
    }
}
