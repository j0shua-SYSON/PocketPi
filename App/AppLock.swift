import SwiftUI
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
    private(set) var locked = UserDefaults.standard.bool(forKey:"appLock")
    /// Covers the content while PocketPi isn't active, so the app switcher doesn't show chats.
    private(set) var covered = false
    private(set) var authenticating = false
    private(set) var problem: String?
    @ObservationIgnored private var leftAt: Date?
    /// Asks automatically at launch and on return, but not again after the person cancels.
    @ObservationIgnored private var promptOnActive = UserDefaults.standard.bool(forKey:"appLock")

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
            covered = false
            if let leftAt, Date().timeIntervalSince(leftAt) >= Double(grace) { locked = true; promptOnActive = true }
            leftAt = nil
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

/// Hides PocketPi behind the lock screen while it's locked or in the app switcher.
struct AppLockCover: ViewModifier {
    @State private var lock = AppLock.shared
    @Environment(\.scenePhase) private var scenePhase
    func body(content:Content) -> some View {
        let hidden = lock.locked || lock.covered
        content
            .accessibilityHidden(hidden)
            .overlay {
                if hidden {
                    ZStack {
                        Color(uiColor:.systemBackground).ignoresSafeArea()
                        VStack(spacing:PocketSpacing.control) {
                            Image(systemName:"lock.fill").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                            Text("PocketPi Is Locked").font(.title3.weight(.semibold))
                            if lock.locked && !lock.covered {
                                Button("Unlock with \(AppLock.methodName)") { Task { await lock.unlock() } }
                                    .buttonStyle(.borderedProminent).disabled(lock.authenticating)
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
            .onChange(of:scenePhase,initial:true) { _,phase in lock.sceneChanged(phase) }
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
