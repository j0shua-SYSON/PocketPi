import CoreLocation
import BackgroundTasks
import ActivityKit
import UserNotifications
import SwiftUI
import UIKit

@MainActor
final class BackgroundActivity: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey:"backgroundPiWithLocation")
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
    private var receivingUpdates = false
    private var grace = UIBackgroundTaskIdentifier.invalid

    func configure(_ value:Bool) {
        enabled = value
        UserDefaults.standard.set(value,forKey:"backgroundPiWithLocation")
        if value && location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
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
            self.receivingUpdates = true
            self.endGrace()
        }
    }
    nonisolated func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) {
        if (error as? CLError)?.code == .denied { Task { @MainActor [weak self] in self?.stopLocation() } }
    }
    private func reconcile() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake && running && foreground
        var useLocation = enabled
        if #available(iOS 26,*) { useLocation = false }
        if useLocation {
            authorization = location.authorizationStatus
            if running && foreground && authorization == .notDetermined { location.requestWhenInUseAuthorization() }
        }
        let allowed = authorization == .authorizedAlways || authorization == .authorizedWhenInUse
        if useLocation && allowed && running && !foreground {
            if !tracking && UIApplication.shared.applicationState != .background {
                location.allowsBackgroundLocationUpdates = true
                location.startUpdatingLocation()
                tracking = true
            }
        } else { stopLocation() }
        if running && !foreground && continued == nil && !receivingUpdates && grace == .invalid && !expired {
            grace = UIApplication.shared.beginBackgroundTask(withName:"Pi work") { [weak self] in
                MainActor.assumeIsolated { self?.endGrace(); self?.interrupted() }
            }
        } else if !running || foreground || continued != nil { endGrace() }
    }
    private func stopLocation() {
        receivingUpdates = false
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
            } else {
                Section {
                    Toggle("Keep running in background",isOn:Binding(get:{activity.enabled && activity.authorization != .denied && activity.authorization != .restricted},set:activity.configure))
                    if activity.enabled {
                        switch activity.authorization {
                        case .denied:
                            IssueLabel("Location access is off.")
                            if let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                        case .restricted: IssueLabel("Location access is restricted on this device.")
                        case .notDetermined: Text("Waiting for location permission.")
                        default: EmptyView()
                        }
                    }
                } footer: { Text("This option uses location updates while a task, package installation, or terminal job runs in the background. PocketPi discards the coordinates and stops the updates when work finishes.") }
            }
            if activity.expired { Text("Your device paused the last background task."); Button("Dismiss",action:activity.acknowledge) }
        }.navigationTitle("Background Activity").navigationBarTitleDisplayMode(.inline)
    }
}
