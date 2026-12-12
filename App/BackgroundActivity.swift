import CoreLocation
import BackgroundTasks
import ActivityKit
import UserNotifications
import SwiftUI
import UIKit

@MainActor
final class BackgroundActivity: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = BackgroundActivity()
    static let supportsLocation = Bundle.main.object(forInfoDictionaryKey:"PocketPiSideloadBackgroundLocation") as? Bool == true
    @Published private(set) var locationMode = BackgroundLocationMode.saved(in:.standard)
    @Published private(set) var authorization:CLAuthorizationStatus = .notDetermined
    @Published private(set) var expired = UserDefaults.standard.bool(forKey:"backgroundExpired")
    @Published var keepAwake = UserDefaults.standard.object(forKey:"keepScreenAwake") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepAwake,forKey:"keepScreenAwake"); reconcile() }
    }
    /// The person's choice in Background Activity; iOS can still block notifications in the Settings app.
    @Published private(set) var wantsNotifications = UserDefaults.standard.bool(forKey:"notifyWhenFinished")
    /// What iOS allows, read at launch, on return to PocketPi and when the setting is shown. Nil until read.
    @Published private(set) var notificationStatus:UNAuthorizationStatus?
    /// On only when the person wants notifications and iOS allows them.
    var notifications:Bool {
        guard wantsNotifications, let status = notificationStatus else { return false }
        return status == .authorized || status == .provisional
    }
    /// Notifications are turned off for PocketPi in the Settings app.
    var notificationsDenied:Bool { notificationStatus == .denied }
    func setNotifications(_ value:Bool) {
        wantsNotifications = value
        UserDefaults.standard.set(value,forKey:"notifyWhenFinished")
        guard value else { return }
        Task { await requestNotificationPermission() }
    }
    private func requestNotificationPermission() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do { _ = try await center.requestAuthorization(options:[.alert,.sound]) } catch {}
        }
        await refreshNotificationStatus()
    }
    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let status:UNAuthorizationStatus = settings.authorizationStatus
        if notificationStatus != status { notificationStatus = status }
    }
    func notify(_ message:String,title:String = "PocketPi",session:String? = nil) {
        guard !foreground, notifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = message; content.sound = .default
        // Tapping the notification opens this chat.
        if let session { content.userInfo = ["session":session]; content.threadIdentifier = session }
        let request = UNNotificationRequest(identifier:"PocketPi.task",content:content,trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }
    /// The chat's title, a preview of Pi's reply and the chat to open, for the notification when a task ends.
    var describeFinish: (() -> (title:String,body:String,session:String?))?
    func acknowledge() { expired = false; UserDefaults.standard.removeObject(forKey:"backgroundExpired") }
    var onExpire: (() -> Void)?
    var onInterruption: (() -> Void)?
    private var reasons = Set<String>()
    private static let identifier = "com.j0shua.PocketPi.turn"
    private var continued: BGTask?
    private var turnExpired = false
    private var graceID: UUID?
    private var registered = false
    private var live: Activity<TurnActivity>?
    private var steps = 0
    private var subtitle = "Pi is working"
    private var completedTools = 0, failedTools = 0
    private var detail: String?
    private var symbol = "sparkles"
    private var recent = [String]()
    private var activeTools = [String:String]()
    private var endedTools = Set<String>()
    override init() {
        super.init()
        if #available(iOS 26,*) {
            registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:Self.identifier,using:.main) { [weak self] raw in
                MainActor.assumeIsolated {
                    guard let self, self.continued == nil, self.reasons.contains("turn"), let task = raw as? BGContinuedProcessingTask else { raw.setTaskCompleted(success:false); return }
                    self.continued = task
                    self.endGrace()
                    task.progress.totalUnitCount = Int64(max(2,self.steps+2))
                    task.progress.completedUnitCount = Int64(self.completedTools)
                    task.updateTitle("PocketPi",subtitle:self.subtitle)
                    task.expirationHandler = { [weak self,weak task] in
                        Task { @MainActor in
                            guard let self, let task, self.continued === task else { return }
                            self.continued = nil
                            task.expirationHandler = nil
                            task.setTaskCompleted(success:false)
                            self.turnExpired = true
                            self.interrupted()
                            self.onExpire?()
                        }
                    }
                }
            }
        }
        let stale = Activity<TurnActivity>.activities
        Task { for item in stale { await item.end(nil,dismissalPolicy:.immediate) } }
        TurnControl.stop = { [weak self] id in
            guard let self, self.reasons.contains("turn"), self.live?.attributes.identifier == id else { return }
            self.onExpire?()
        }
        Task { [weak self] in await self?.refreshNotificationStatus() }
    }
    func phase(_ title:String, symbol icon:String, detail note:String? = nil) {
        guard reasons.contains("turn"), subtitle != title || detail != note else { return }
        subtitle = title; symbol = icon; detail = note
        publish()
    }
    func tool(_ name:String, id:String, args:[String:Any], ended:Bool, failed:Bool) {
        guard reasons.contains("turn"), !endedTools.contains(id) else { return }
        let labels:[String:(String,String)] = ["read":("Reading a file","doc.text"),"edit":("Editing a file","pencil"),"write":("Writing a file","doc.badge.plus"),"bash":("Running a command","terminal"),"browser":("Using the browser","safari"),"web_search":("Searching the web","magnifyingglass"),"ios_device":("Accessing device files","iphone")]
        let (label,icon) = labels[name] ?? ("Using " + String(name.prefix(40)),"wrench.and.screwdriver")
        if ended {
            endedTools.insert(id)
            let title = activeTools.removeValue(forKey:id) ?? label
            completedTools += 1; if failed { failedTools += 1 }
            recent = Array(([title + (failed ? " · failed" : " · done")] + recent).prefix(2))
            subtitle = activeTools.values.sorted().first ?? (failed ? "Reviewing a tool error" : "Reviewing results")
            detail = nil; symbol = failed ? "exclamationmark.circle" : "checkmark.circle"
        } else {
            guard activeTools[id] == nil else { return }
            activeTools[id] = label; steps += 1
            subtitle = label; symbol = icon
            detail = (args["path"] as? String).map { String(($0 as NSString).lastPathComponent.prefix(70)) }
        }
        publish()
    }
    private var content: TurnActivity.ContentState {
        .init(status:subtitle,steps:steps,completed:completedTools,failed:failedTools,detail:detail,recent:recent,symbol:symbol)
    }
    private func publish() {
        if #available(iOS 26,*), let task = continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = Int64(max(steps+1,2)); task.progress.completedUnitCount = Int64(completedTools)
            task.updateTitle("PocketPi",subtitle:subtitle + " · \(completedTools) actions finished")
        }
        if let live {
            let state = content
            Task { await live.update(ActivityContent(state:state,staleDate:Date().addingTimeInterval(180))) }
        }
    }
    private func beginTurn() {
        turnExpired = false
        steps = 0; completedTools = 0; failedTools = 0
        recent = []; activeTools = [:]; endedTools = []
        subtitle = "Starting Pi"; detail = nil; symbol = "sparkles"
        if ActivityAuthorizationInfo().areActivitiesEnabled, foreground {
            live = try? Activity.request(attributes:TurnActivity(started:Date(),identifier:UUID().uuidString),content:ActivityContent(state:content,staleDate:Date().addingTimeInterval(180)))
        }
        if #available(iOS 26,*), registered, foreground {
            let request = BGContinuedProcessingTaskRequest(identifier:Self.identifier,title:"PocketPi",subtitle:subtitle)
            request.strategy = .fail
            try? BGTaskScheduler.shared.submit(request)
        }
    }
    private func endTurn() {
        if #available(iOS 26,*) {
            if let task = continued as? BGContinuedProcessingTask {
                task.expirationHandler = nil
                task.progress.completedUnitCount = task.progress.totalUnitCount
                task.setTaskCompleted(success:!turnExpired)
            }
            continued = nil; BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.identifier)
        }
        if let live { self.live = nil; Task { await live.end(nil,dismissalPolicy:.immediate) } }
        guard !turnExpired else { return }
        if let finish = describeFinish?() { notify(finish.body,title:finish.title,session:finish.session) }
        else { notify("Your chat is ready.") }
    }
    func set(_ reason:String,active:Bool) {
        if active {
            guard reasons.insert(reason).inserted else { return }
            if reason == "turn" { beginTurn() }
        } else {
            guard reasons.remove(reason) != nil else { return }
            if reason == "turn" { endTurn() }
        }
        running = !reasons.isEmpty
        reconcile()
    }
    private func interrupted() {
        expired = true; UserDefaults.standard.set(true,forKey:"backgroundExpired"); onInterruption?()
        notify("Your device paused PocketPi. Open the chat to continue.")
    }
    private lazy var location:CLLocationManager = {
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 3000
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        manager.delegate = self
        return manager
    }()
    private var running = false
    private var tracking = false
    @Published private(set) var receivingUpdates = false
    private var requestedLocationPermission = false
    private var grace = UIBackgroundTaskIdentifier.invalid

    func configureLocation(_ mode:BackgroundLocationMode) {
        guard Self.supportsLocation else { return }
        locationMode = mode
        UserDefaults.standard.set(mode.rawValue,forKey:"backgroundLocationMode")
        reconcile()
    }
    func sceneChanged(_ phase:ScenePhase) {
        foreground = phase == .active
        // Each trip to the background gets its own grace period. A persisted "expired" flag used to block
        // every later request, across launches, after iOS ended background time once.
        if foreground { graceSpent = false }
        reconcile()
        // Notifications can be turned off or on in the Settings app while PocketPi is away.
        if foreground { Task { await refreshNotificationStatus() } }
    }
    private var graceSpent = false
    private var foreground = true
    nonisolated func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
        Task { @MainActor [weak self] in self?.reconcile() }
    }
    nonisolated func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {
        Task { @MainActor [weak self] in
            guard let self, self.tracking else { return }
            if !self.receivingUpdates { self.receivingUpdates = true }
            self.endGrace()
        }
    }
    nonisolated func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) {
        if (error as? CLError)?.code == .denied { Task { @MainActor [weak self] in self?.stopLocation() } }
    }
    private func reconcile() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake && running && foreground
        if Self.supportsLocation && locationMode != .off {
            let status = location.authorizationStatus
            if authorization != status { authorization = status }
            // Preparing the bundled runtime on first launch must not trigger a permission prompt.
            let userWork = reasons.contains { $0 != "install" }
            let wanted = locationMode.wantsUpdates(working:userWork || (running && status != .notDetermined))
            if wanted && foreground && status == .notDetermined && !requestedLocationPermission {
                requestedLocationPermission = true
                location.requestWhenInUseAuthorization()
            }
            if wanted && (status == .authorizedWhenInUse || status == .authorizedAlways) {
                if !tracking && UIApplication.shared.applicationState != .background {
                    location.allowsBackgroundLocationUpdates = true
                    location.startUpdatingLocation()
                    tracking = true
                }
            } else { stopLocation() }
        } else { stopLocation() }
        if running && !foreground && continued == nil && !receivingUpdates && grace == .invalid && !graceSpent {
            let id = UUID()
            graceID = id
            grace = UIApplication.shared.beginBackgroundTask(withName:"Pi work") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.graceID == id else { return }
                    self.graceSpent = true
                    self.endGrace()
                    self.interrupted()
                }
            }
        } else if !running || foreground || continued != nil { endGrace() }
    }
    private func stopLocation() {
        if receivingUpdates { receivingUpdates = false }
        if tracking { location.stopUpdatingLocation(); location.allowsBackgroundLocationUpdates = false; tracking = false }
    }
    private func endGrace() {
        graceID = nil
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }
}

struct BackgroundSettings: View {
    @ObservedObject var activity:BackgroundActivity
    var body:some View {
        Form {
            Section {
                Toggle("Keep Screen Awake During Tasks",isOn:$activity.keepAwake)
                Toggle("Notify When Pi Needs Attention or Finishes",isOn:Binding(get:{activity.notifications},set:activity.setNotifications))
                    .disabled(activity.notificationsDenied)
                if activity.notificationsDenied {
                    IssueLabel(String(localized:"Notifications are off for PocketPi. Turn them on in Settings to use this option."),warning:true)
                    if let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                }
            }
            if #available(iOS 26,*) {
                Section { Label("Background Tasks",systemImage:"clock") } footer: {
                    Text("Your device manages active tasks when you leave PocketPi. You can follow or stop a task from the system activity.")
                }
            }
            if BackgroundActivity.supportsLocation {
                Section {
                    Picker("Background Location",selection:Binding(get:{ activity.locationMode },set:activity.configureLocation)) {
                        ForEach(BackgroundLocationMode.allCases,id:\.self) { mode in Text(verbatim:mode.title).tag(mode) }
                    }.pickerStyle(.menu).accessibilityIdentifier("background-location-mode")
                    if activity.locationMode != .off {
                        switch activity.authorization {
                        case .denied:
                            IssueLabel("Location access is off.",warning:true)
                            if let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                        case .restricted: IssueLabel("Location access is restricted on this device.",warning:true)
                        case .notDetermined: Text("PocketPi asks for location access when it starts using this option.")
                        default:
                            Label(activity.receivingUpdates ? "Receiving location updates" : "Waiting for activity or a location update",
                                  systemImage:activity.receivingUpdates ? "location.fill" : "location")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("During Tasks uses location during Pi tasks, package changes, and terminal jobs. Always also requests updates while PocketPi is idle. Either option can use more battery. PocketPi discards the coordinates. Your device controls background runtime.")
                }
            }
            if activity.expired { Text("Your device paused the last background task."); Button("Dismiss",action:activity.acknowledge) }
        }.navigationTitle("Background Activity").navigationBarTitleDisplayMode(.inline)
        .task { await activity.refreshNotificationStatus() }
    }
}
