import SwiftUI

/// Settings → Usage → Daily Limit: warns, or stops Pi, when today's estimated spending reaches a limit.
/// Today's total is read from the chats once, then each reply's cost is added as it arrives.
@MainActor @Observable final class SpendingGuard {
    static let shared = SpendingGuard()
    var enabled = UserDefaults.standard.bool(forKey:"budget.enabled") {
        didSet { UserDefaults.standard.set(enabled,forKey:"budget.enabled"); warnedDay = nil }
    }
    /// US dollars, as Pi estimates costs.
    var limit = UserDefaults.standard.object(forKey:"budget.limit") as? Double ?? 5 {
        didSet { UserDefaults.standard.set(limit,forKey:"budget.limit"); warnedDay = nil }
    }
    /// Stop Pi at the limit and don't start new tasks, rather than only warn.
    var stopsAtLimit = UserDefaults.standard.object(forKey:"budget.stop") as? Bool ?? true {
        didSet { UserDefaults.standard.set(stopsAtLimit,forKey:"budget.stop") }
    }
    private(set) var spent: Double = 0
    private(set) var loaded = false
    @ObservationIgnored private var day = Calendar.current.startOfDay(for:Date())
    @ObservationIgnored private var warnedDay: Date?

    func refresh(sessions:URL) async {
        let start = Calendar.current.startOfDay(for:Date())
        let total = await Task.detached(priority:.utility) {
            UsageLedger.load(sessions:sessions,since:start).reduce(0) { $0 + $1.cost }
        }.value
        day = start; spent = total; loaded = true
    }
    private func rollOver() {
        let today = Calendar.current.startOfDay(for:Date())
        if today != day { day = today; spent = 0; warnedDay = nil }
    }
    var reached: Bool {
        rollOver()
        return enabled && loaded && limit > 0 && spent >= limit
    }
    /// New tasks wait until tomorrow, or until the limit is raised.
    var blocksNewTasks: Bool { reached && stopsAtLimit }

    enum Outcome { case none, warn, stop }
    /// Adds a reply's cost; says whether to warn (once a day) or stop.
    func add(_ cost:Double) -> Outcome {
        rollOver()
        guard cost > 0 else { return .none }
        spent += cost
        guard reached else { return .none }
        if stopsAtLimit { return .stop }
        guard warnedDay != day else { return .none }
        warnedDay = day
        return .warn
    }

    static func money(_ value:Double) -> String { value.formatted(.currency(code:"USD")) }
    var message: String {
        String(localized:"Today’s estimated spending, \(Self.money(spent)), reached your daily limit of \(Self.money(limit)).")
    }
}

/// The Daily Limit section at the top of Usage.
struct SpendingLimitSection: View {
    @State private var guardrail = SpendingGuard.shared
    var body: some View {
        Section {
            Toggle("Daily Spending Limit",isOn:$guardrail.enabled)
            if guardrail.enabled {
                LabeledContent("Limit") {
                    TextField("Limit",value:$guardrail.limit,format:.currency(code:"USD"))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth:140)
                }
                Picker("At the Limit",selection:$guardrail.stopsAtLimit) {
                    Text("Stop Pi").tag(true)
                    Text("Warn Me").tag(false)
                }
                if guardrail.loaded {
                    VStack(alignment:.leading,spacing:6) {
                        ProgressView(value:min(guardrail.spent,guardrail.limit),total:max(guardrail.limit,0.01))
                            .tint(guardrail.spent >= guardrail.limit ? Color.red : Color.accentColor)
                        Text("\(SpendingGuard.money(guardrail.spent)) of \(SpendingGuard.money(guardrail.limit)) today")
                            .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .accessibilityElement(children:.combine)
                }
            }
        } header: { Text("Daily Limit") } footer: {
            Text(guardrail.enabled && guardrail.stopsAtLimit
                 ? "At the limit, Pi stops the current task and new messages wait until tomorrow or until you raise the limit. Uses Pi’s cost estimates, so subscriptions and local models don’t count."
                 : "Uses Pi’s cost estimates, so subscriptions and local models don’t count.")
        }
    }
}
