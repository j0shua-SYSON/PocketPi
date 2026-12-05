import CoreLocation
import SwiftUI
import UIKit

@MainActor
final class BackgroundActivity: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey:"backgroundPiWithLocation")
    @Published private(set) var authorization:CLAuthorizationStatus = .notDetermined
    @Published private(set) var expired = false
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
    func update(workInProgress:Bool) {
        if !running && workInProgress { expired = false }
        running = workInProgress
        reconcile()
    }
    func resume() {
        if running { expired = false }
        reconcile()
    }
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
        if enabled {
            authorization = location.authorizationStatus
        }
        let allowed = authorization == .authorizedAlways || authorization == .authorizedWhenInUse
        if enabled && allowed && running {
            if !tracking && UIApplication.shared.applicationState != .background {
                location.allowsBackgroundLocationUpdates = true
                location.startUpdatingLocation()
                tracking = true
            }
        } else { stopLocation() }
        if running && !receivingUpdates && grace == .invalid && !expired {
            grace = UIApplication.shared.beginBackgroundTask(withName:"Pi work") { [weak self] in
                Task { @MainActor in self?.expired = true; self?.endGrace() }
            }
        } else if !running { endGrace() }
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
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use location during Pi tasks",isOn:Binding(get:{activity.enabled},set:activity.configure))
                } footer: {
                    Text("Keep an active turn or shell command running when you switch apps. iOS may display the location indicator and use additional battery. PocketPi discards every location update and stops requesting updates when the work finishes.")
                }
                if activity.enabled && (activity.authorization == .denied || activity.authorization == .restricted) {
                    Text("Location access is unavailable. Pi can use the short background time iOS grants.")
                    if let url = URL(string:UIApplication.openSettingsURLString) { Link("Open Settings",destination:url) }
                }
                if activity.expired { Text("iOS ended the background time for this task. Check its result in the conversation.") }
            }.navigationTitle("Background activity").navigationBarTitleDisplayMode(.inline)
             .toolbar { Button("Done") { dismiss() } }
        }
    }
}
