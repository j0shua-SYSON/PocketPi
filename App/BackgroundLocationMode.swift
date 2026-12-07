import Foundation

enum BackgroundLocationMode:String,CaseIterable {
    case off, duringTasks, includingIdle

    static func saved(in defaults:UserDefaults) -> Self {
        if let raw = defaults.string(forKey:"backgroundLocationMode"), let mode = Self(rawValue:raw) { return mode }
        if let legacy = defaults.object(forKey:"backgroundPiWithLocation") as? Bool { return legacy ? .duringTasks : .off }
        return .duringTasks
    }

    func wantsUpdates(working:Bool) -> Bool {
        self == .includingIdle || (self == .duringTasks && working)
    }

    var title:String {
        switch self {
        case .off:String(localized:"Off")
        case .duringTasks:String(localized:"During Tasks")
        case .includingIdle:String(localized:"Always, Including Idle")
        }
    }
}
