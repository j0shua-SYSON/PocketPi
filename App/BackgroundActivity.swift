import CoreLocation
import BackgroundTasks
import ActivityKit
import UserNotifications
import SwiftUI
import UIKit

@MainActor
final class BackgroundActivity: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let supportsLocation = Bundle.main.object(forInfoDictionaryKey:"PocketPiSideloadBackgroundLocation") as? Bool == true
    @Published private(set) var locationMode = BackgroundLocationMode.saved(in:.standard)
    @Published private(set) var authorization:CLAuthorizationStatus = .notDetermined
    @Published private(set) var expired = UserDefaults.standard.bool(forKey:"backgroundExpired")
    @Published var keepAwake = UserDefaults.standard.object(forKey:"keepScreenAwake") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepAwake,forKey:"keepScreenAwake"); reconcile() }
    }
    @Published private(set) var notifications = UserDefaults.standard.bool(forKey:"notifyWhenFinished")
    func setNotifications(_ value:Bool) {
        if !value { notifications = false; UserDefaults.standard.set(false,forKey:"notifyWhenFinished"); return }
        Task {
            notifications = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
            UserDefaults.standard.set(notifications,forKey:"notifyWhenFinished")
        }
    }
    func notify(_ message:String) {
        guard !foreground, notifications else { return }
        let content = UNMutableNotificationContent()
        content.title = "PocketPi"; content.body = message; content.sound = .default
        let request = UNNotificationRequest(identifier:"PocketPi.task",content:content,trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }
    func acknowledge() { expired = false; UserDefaults.standard.removeObject(forKey:"backgroundExpired") }
    var onExpire: (() -> Void)?
    var onInterruption: (() -> Void)?
    private var reasons = Set<String>()
    private static let identifier = "com.j0shua.PocketPi.turn"
    private var continued: BGTask?
    private var registered = false
    private var live: Activity<TurnActivity>?
    private var steps = 0
    private var subtitle = "Pi is working"
    override init() {
        super.init()
        if #available(iOS 26,*) {
            registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:Self.identifier,using:.main) { [weak self] raw in
                MainActor.assumeIsolated {
                    guard let self, self.reasons.contains("turn"), let task = raw as? BGContinuedProcessingTask else { raw.setTaskCompleted(success:false); return }
                    self.continued = task
                    self.endGrace()
                    task.progress.totalUnitCount = Int64(max(2,self.steps+2))
                    task.progress.completedUnitCount = Int64(self.steps)
                    task.updateTitle("PocketPi",subtitle:self.subtitle)
                    task.expirationHandler = { [weak self,weak task] in
                        task?.setTaskCompleted(success:false)
                        Task { @MainActor in self?.continued = nil; self?.interrupted(); self?.onExpire?() }
                    }
                }
            }
        } else {
            Task { for item in Activity<TurnActivity>.activities { await item.end(nil,dismissalPolicy:.immediate) } }
        }
    }
    func progress(_ status:String) {
        guard reasons.contains("turn") else { return }
        steps += 1; subtitle = status
        if #available(iOS 26,*), let task = continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = Int64(steps+1); task.progress.completedUnitCount = Int64(steps)
            task.updateTitle("PocketPi",subtitle:status)
        } else if let live {
            let state = TurnActivity.ContentState(status:status,steps:steps)
            Task { await live.update(ActivityContent(state:state,staleDate:nil)) }
        }
    }
    private func beginTurn() {
        steps = 0; subtitle = "Pi is working"
        if #available(iOS 26,*) {
            guard registered, foreground else { return }
            let request = BGContinuedProcessingTaskRequest(identifier:Self.identifier,title:"PocketPi",subtitle:subtitle)
            request.strategy = .fail
            try? BGTaskScheduler.shared.submit(request)
        } else if ActivityAuthorizationInfo().areActivitiesEnabled, foreground {
            live = try? Activity.request(attributes:TurnActivity(started:Date()),content:ActivityContent(state:.init(status:subtitle,steps:0),staleDate:nil))
        }
    }
    private func endTurn() {
        if #available(iOS 26,*) {
            if let task = continued as? BGContinuedProcessingTask { task.progress.completedUnitCount = task.progress.totalUnitCount; task.setTaskCompleted(success:!expired) }
            continued = nil; BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.identifier)
        }
        if let live { self.live = nil; Task { await live.end(nil,dismissalPolicy:.immediate) } }
        notify("Your chat is ready.")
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
        reconcile()
    }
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
        if running && !foreground && continued == nil && !receivingUpdates && grace == .invalid && !expired {
            grace = UIApplication.shared.beginBackgroundTask(withName:"Pi work") { [weak self] in
                MainActor.assumeIsolated { self?.endGrace(); self?.interrupted() }
            }
        } else if !running || foreground || continued != nil { endGrace() }
    }
    private func stopLocation() {
        if receivingUpdates { receivingUpdates = false }
        if tracking { location.stopUpdatingLocation(); location.allowsBackgroundLocationUpdates = false; tracking = false }
    }
    private func endGrace() {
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
                Toggle("Keep screen awake during tasks",isOn:$activity.keepAwake)
                Toggle("Notify when Pi needs attention or finishes",isOn:Binding(get:{activity.notifications},set:activity.setNotifications))
            }
            if #available(iOS 26,*) {
                Section { Label("Background tasks",systemImage:"clock") } footer: {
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
    }
}
