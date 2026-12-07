import SwiftUI

/// Settings → Haptics. Every haptic in PocketPi goes through here, so one switch turns them all off.
enum Haptics {
    static let key = "haptics"
    static var enabled: Bool { UserDefaults.standard.object(forKey:key) as? Bool ?? true }
}

extension View {
    /// `sensoryFeedback` that respects Settings → Haptics.
    func haptic<T:Equatable>(_ feedback:SensoryFeedback,trigger:T) -> some View {
        modifier(HapticModifier(feedback:feedback,trigger:trigger,condition:{ _,_ in true }))
    }
    /// `sensoryFeedback` with a condition, respecting Settings → Haptics.
    func haptic<T:Equatable>(_ feedback:SensoryFeedback,trigger:T,condition:@escaping (T,T) -> Bool) -> some View {
        modifier(HapticModifier(feedback:feedback,trigger:trigger,condition:condition))
    }
}

private struct HapticModifier<T:Equatable>: ViewModifier {
    @AppStorage(Haptics.key) private var enabled = true
    let feedback: SensoryFeedback
    let trigger: T
    let condition: (T,T) -> Bool
    func body(content:Content) -> some View {
        content.sensoryFeedback(feedback,trigger:trigger) { old,new in enabled && condition(old,new) }
    }
}
