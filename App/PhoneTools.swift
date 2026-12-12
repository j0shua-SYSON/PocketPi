import Foundation
import UIKit
import EventKit
import Contacts
import Photos
import CoreLocation
import UserNotifications

/// Pi's `phone` tool: the person's calendar, reminders, contacts, photos, location, notifications and
/// Shortcuts. iOS asks for each kind of data the first time it's used; Settings → Permissions can turn the
/// tool off or make Pi ask first.
@MainActor enum PhoneTools {
    private static let store = EKEventStore()

    static func run(_ args:[String:Any],deadline:Date,isActive:() -> Bool = { true }) async throws -> [String:Any] {
        func check() throws {
            try Task.checkCancellation()
            guard Date() < deadline, isActive() else { throw PocketError("The phone request expired.") }
        }
        try check()
        switch args["action"] as? String ?? "" {
        case "calendar_events": return ["result":try await calendarEvents(args)]
        case "calendar_create": return ["result":try await createEvent(args,check:check)]
        case "reminders": return ["result":try await reminders(args)]
        case "reminder_create": return ["result":try await createReminder(args,check:check)]
        case "reminder_complete": return ["result":try await completeReminder(args,check:check)]
        case "contacts": return ["result":try await contacts(args)]
        case "photos": return try await photos(args)
        case "location": return ["result":try await location(deadline:deadline)]
        case "notify": return ["result":try await notify(args,check:check)]
        case "shortcut": return ["result":try await shortcut(args,deadline:deadline)]
        default: throw PocketError(String(localized:"Unknown phone action."))
        }
    }

    // MARK: Dates

    private static let output: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        format.formatOptions = [.withInternetDateTime]
        return format
    }()
    /// ISO 8601 with or without a time zone or seconds, or a plain date; times without a zone are local.
    static func date(_ value:Any?) -> Date? {
        guard let text = (value as? String)?.trimmingCharacters(in:.whitespaces), !text.isEmpty else { return nil }
        for options:ISO8601DateFormatter.Options in [[.withInternetDateTime,.withFractionalSeconds],[.withInternetDateTime]] {
            let format = ISO8601DateFormatter()
            format.formatOptions = options
            if let date = format.date(from:text) { return date }
        }
        // XXXXX reads "Z" or "+01:00" and XX reads "+0100", for times written without seconds.
        let patterns:[String] = ["yyyy-MM-dd'T'HH:mmXXXXX","yyyy-MM-dd'T'HH:mmXX","yyyy-MM-dd'T'HH:mm:ssXX",
                                 "yyyy-MM-dd'T'HH:mm:ss","yyyy-MM-dd'T'HH:mm","yyyy-MM-dd HH:mm:ss","yyyy-MM-dd HH:mm","yyyy-MM-dd"]
        for pattern in patterns {
            let format = DateFormatter()
            format.locale = Locale(identifier:"en_US_POSIX")
            format.timeZone = .current
            format.dateFormat = pattern
            if let date = format.date(from:text) { return date }
        }
        return nil
    }
    private static func text(_ date:Date?) -> Any { date.map { output.string(from:$0) } ?? NSNull() }
    /// A date the caller may leave out, but that must be readable when it's given.
    private static func optionalDate(_ value:Any?,field:String) throws -> Date? {
        guard let raw = value as? String, !raw.trimmingCharacters(in:.whitespaces).isEmpty else { return nil }
        guard let parsed = date(raw) else {
            throw PocketError(String(localized:"The \(field) value “\(raw)” isn’t a date PocketPi can read. Use ISO 8601, such as 2026-05-01T09:30 or 2026-05-01T09:30:00+02:00."))
        }
        return parsed
    }
    private static func clip(_ value:String?,_ limit:Int) -> String { String((value ?? "").prefix(limit)) }

    // MARK: Calendar and reminders

    private static func requireEvents() async throws {
        if EKEventStore.authorizationStatus(for:.event) == .fullAccess { return }
        guard try await store.requestFullAccessToEvents() else {
            throw PocketError(String(localized:"Calendar access is off for PocketPi. Turn it on in Settings > Privacy > Calendars."))
        }
    }
    private static func requireReminders() async throws {
        if EKEventStore.authorizationStatus(for:.reminder) == .fullAccess { return }
        guard try await store.requestFullAccessToReminders() else {
            throw PocketError(String(localized:"Reminders access is off for PocketPi. Turn it on in Settings > Privacy > Reminders."))
        }
    }

    private static func calendarEvents(_ args:[String:Any]) async throws -> [String:Any] {
        try await requireEvents()
        let start = date(args["from"]) ?? Date()
        let days = min(62,max(1,args["days"] as? Int ?? 7))
        let end = Calendar.current.date(byAdding:.day,value:days,to:start) ?? start.addingTimeInterval(Double(days) * 86400)
        let found = store.events(matching:store.predicateForEvents(withStart:start,end:end,calendars:nil))
            .sorted { $0.startDate < $1.startDate }.prefix(200)
        return ["from":text(start),"to":text(end),"events":found.map { event in
            ["id":event.eventIdentifier ?? "","title":clip(event.title,300),"start":text(event.startDate),"end":text(event.endDate),
             "allDay":event.isAllDay,"location":clip(event.location,300),"calendar":event.calendar?.title ?? "",
             "notes":clip(event.notes,500)] as [String:Any]
        }]
    }

    private static func createEvent(_ args:[String:Any],check:() throws -> Void) async throws -> [String:Any] {
        try await requireEvents()
        guard let title = (args["title"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !title.isEmpty,
              let start = date(args["start"]) else { throw PocketError(String(localized:"An event needs a title and a start time.")) }
        let event = EKEvent(eventStore:store)
        event.title = title
        event.isAllDay = args["allDay"] as? Bool ?? false
        event.startDate = start
        let defaultEnd = Calendar.current.date(byAdding:event.isAllDay ? .day : .hour,value:1,to:start)
        guard let end = try optionalDate(args["end"],field:"end") ?? defaultEnd, end > start else {
            throw PocketError("The event must end after it starts.")
        }
        event.endDate = end
        event.location = args["location"] as? String
        event.notes = args["notes"] as? String
        guard let calendar = store.defaultCalendarForNewEvents else { throw PocketError(String(localized:"There’s no calendar to add events to.")) }
        event.calendar = calendar
        try check()
        try store.save(event,span:.thisEvent)
        return ["id":event.eventIdentifier ?? "","title":title,"start":text(event.startDate),"end":text(event.endDate),"calendar":calendar.title]
    }

    private static func reminderList(_ name:Any?) throws -> EKCalendar? {
        guard let name else { return nil }
        guard let title = name as? String, !title.isEmpty else { throw PocketError("Specify a reminder list name.") }
        let matches = store.calendars(for:.reminder).filter { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
        guard matches.count == 1 else { throw PocketError("No unique reminder list matches that name.") }
        return matches.first
    }

    private static func reminders(_ args:[String:Any]) async throws -> [String:Any] {
        try await requireReminders()
        let lists = try reminderList(args["list"]).map { [$0] }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting:nil,ending:nil,calendars:lists)
        // The callback runs off the main actor, so it gets its own formatter.
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        format.formatOptions = [.withInternetDateTime]
        let rows:[[String:Any]] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching:predicate) { found in
                let rows = (found ?? []).prefix(200).map { reminder in
                    ["id":reminder.calendarItemIdentifier,"title":String((reminder.title ?? "").prefix(300)),
                     "due":reminder.dueDateComponents.flatMap { Calendar.current.date(from:$0) }.map { format.string(from:$0) } ?? "",
                     "list":reminder.calendar?.title ?? "","notes":String((reminder.notes ?? "").prefix(500)),
                     "priority":reminder.priority] as [String:Any]
                }
                continuation.resume(returning:rows)
            }
        }
        return ["reminders":rows]
    }

    private static func createReminder(_ args:[String:Any],check:() throws -> Void) async throws -> [String:Any] {
        let due = try optionalDate(args["due"],field:"due")
        try await requireReminders()
        guard let title = (args["title"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !title.isEmpty else {
            throw PocketError(String(localized:"A reminder needs a title."))
        }
        let reminder = EKReminder(eventStore:store)
        reminder.title = title
        reminder.notes = args["notes"] as? String
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute],from:due)
            reminder.addAlarm(EKAlarm(absoluteDate:due))
        }
        guard let list = try reminderList(args["list"]) ?? store.defaultCalendarForNewReminders() else {
            throw PocketError(String(localized:"There’s no reminder list to add to."))
        }
        try check()
        reminder.calendar = list
        try store.save(reminder,commit:true)
        return ["id":reminder.calendarItemIdentifier,"title":title,"list":list.title,"due":text(due)]
    }

    private static func completeReminder(_ args:[String:Any],check:() throws -> Void) async throws -> [String:Any] {
        try await requireReminders()
        guard let id = args["id"] as? String, let reminder = store.calendarItem(withIdentifier:id) as? EKReminder else {
            throw PocketError(String(localized:"That reminder wasn’t found. List reminders to get its id."))
        }
        try check()
        reminder.isCompleted = true
        try store.save(reminder,commit:true)
        return ["id":id,"title":reminder.title ?? "","completed":true]
    }

    // MARK: Contacts

    private static func contacts(_ args:[String:Any]) async throws -> [String:Any] {
        guard let query = (args["query"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !query.isEmpty else {
            throw PocketError(String(localized:"Give a name to search contacts for."))
        }
        let contacts = CNContactStore()
        guard try await contacts.requestAccess(for:.contacts) else {
            throw PocketError(String(localized:"Contacts access is off for PocketPi. Turn it on in Settings > Privacy > Contacts."))
        }
        let rows:[[String:Any]] = try await Task.detached(priority:.userInitiated) {
            let keys = [CNContactGivenNameKey,CNContactFamilyNameKey,CNContactOrganizationNameKey,CNContactPhoneNumbersKey,
                        CNContactEmailAddressesKey,CNContactBirthdayKey] as [CNKeyDescriptor]
            return try contacts.unifiedContacts(matching:CNContact.predicateForContacts(matchingName:query),keysToFetch:keys).prefix(25).map { person in
                ["name":[person.givenName,person.familyName].filter { !$0.isEmpty }.joined(separator:" "),
                 "organization":person.organizationName,
                 "phones":person.phoneNumbers.map { $0.value.stringValue },
                 "emails":person.emailAddresses.map { $0.value as String },
                 "birthday":person.birthday.flatMap { components -> String? in
                     guard let month = components.month, let day = components.day else { return nil }
                     return components.year.map { String(format:"%04d-%02d-%02d",$0,month,day) } ?? String(format:"--%02d-%02d",month,day)
                 } ?? ""] as [String:Any]
            }
        }.value
        return ["contacts":rows]
    }

    // MARK: Photos

    private static func photos(_ args:[String:Any]) async throws -> [String:Any] {
        let status = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
        guard status == .authorized || status == .limited else {
            throw PocketError(String(localized:"Photos access is off for PocketPi. Turn it on in Settings > Privacy > Photos."))
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        options.fetchLimit = min(6,max(1,args["count"] as? Int ?? 3))
        if let from = date(args["from"]) { options.predicate = NSPredicate(format:"creationDate >= %@",from as NSDate) }
        let assets = PHAsset.fetchAssets(with:.image,options:options)
        var images:[String] = [], details:[[String:Any]] = []
        for index in 0..<assets.count {
            let asset = assets.object(at:index)
            guard let image = await thumbnail(asset), let jpeg = image.jpegData(compressionQuality:0.7) else { continue }
            images.append(jpeg.base64EncodedString())
            var info:[String:Any] = ["taken":text(asset.creationDate),"width":asset.pixelWidth,"height":asset.pixelHeight,"favorite":asset.isFavorite]
            if let place = asset.location?.coordinate {
                info["latitude"] = (place.latitude * 100).rounded() / 100; info["longitude"] = (place.longitude * 100).rounded() / 100
            }
            details.append(info)
        }
        if images.isEmpty { return ["result":["photos":[] as [Any],"note":"No photos found."] as [String:Any]] }
        return ["images":images,"result":["photos":details]]
    }
    private static func thumbnail(_ asset:PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            var resumed = false
            PHImageManager.default().requestImage(for:asset,targetSize:CGSize(width:1024,height:1024),contentMode:.aspectFit,options:options) { image,info in
                // High-quality requests answer once, but guard against a second, degraded delivery anyway.
                guard !resumed, (info?[PHImageResultIsDegradedKey] as? Bool) != true else { return }
                resumed = true
                continuation.resume(returning:image)
            }
        }
    }

    // MARK: Location

    private static func location(deadline:Date) async throws -> [String:Any] {
        let fix = try await LocationOnce().current(until:deadline)
        var result:[String:Any] = ["latitude":fix.coordinate.latitude,"longitude":fix.coordinate.longitude,
                                   "accuracyMeters":Int(fix.horizontalAccuracy),"time":text(fix.timestamp)]
        if let place = try? await CLGeocoder().reverseGeocodeLocation(fix).first {
            result["place"] = [place.name,place.locality,place.administrativeArea,place.country].compactMap { $0 }.joined(separator:", ")
        }
        return result
    }

    // MARK: Notifications

    /// Schedules for the time in `at`, or after `seconds`; returns the time it will appear.
    private static func notify(_ args:[String:Any],check:() throws -> Void) async throws -> [String:Any] {
        // Checked before asking for permission, so a bad time never shows the iOS prompt.
        let at = try optionalDate(args["at"],field:"at")
        let seconds = args["seconds"] as? Int
        let passed = PocketError(String(localized:"That time has already passed. Give a future time in at, or a number of seconds."))
        if let at {
            guard at > Date() else { throw passed }
        } else if let seconds {
            guard seconds >= 1, seconds <= 2_592_000 else {
                throw PocketError(String(localized:"Give seconds between 1 and 2592000 (30 days)."))
            }
        } else {
            throw PocketError(String(localized:"Say when to notify: a time in at, or a number of seconds."))
        }
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options:[.alert,.sound]) else {
            throw PocketError(String(localized:"Notifications are off for PocketPi. Turn them on in Settings > Notifications."))
        }
        // Built after the permission prompt, which can take a while: a time that passed meanwhile would never fire.
        let trigger:UNNotificationTrigger
        let fires:Date
        if let at {
            guard at > Date() else { throw passed }
            let parts:DateComponents = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second],from:at)
            trigger = UNCalendarNotificationTrigger(dateMatching:parts,repeats:false)
            fires = at
        } else {
            let delay = Double(seconds ?? 1)
            trigger = UNTimeIntervalNotificationTrigger(timeInterval:delay,repeats:false)
            fires = Date().addingTimeInterval(delay)
        }
        let content = UNMutableNotificationContent()
        content.title = (args["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Pi"
        content.body = args["body"] as? String ?? ""
        content.sound = .default
        let id = "pi." + UUID().uuidString
        try check()
        try await center.add(UNNotificationRequest(identifier:id,content:content,trigger:trigger))
        return ["id":id,"scheduled":true,"at":text(fires)]
    }

    // MARK: Shortcuts

    private static var waiting:[String:CheckedContinuation<[String:Any],Error>] = [:]
    /// Runs a Shortcut with x-callback-url, which returns to PocketPi with the Shortcut's text output.
    private static func shortcut(_ args:[String:Any],deadline:Date) async throws -> [String:Any] {
        guard let name = (args["name"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !name.isEmpty else {
            throw PocketError(String(localized:"Give the name of the Shortcut to run."))
        }
        guard UIApplication.shared.applicationState == .active else {
            throw PocketError(String(localized:"Open PocketPi to run a Shortcut; iOS only switches apps from the foreground."))
        }
        let id = UUID().uuidString
        func back(_ extra:String) -> String { "pocketpi://shortcut?id=" + id + extra }
        var link = URLComponents()
        link.scheme = "shortcuts"; link.host = "x-callback-url"; link.path = "/run-shortcut"
        link.queryItems = [URLQueryItem(name:"name",value:name),URLQueryItem(name:"input",value:"text"),
                           URLQueryItem(name:"text",value:args["input"] as? String ?? ""),
                           URLQueryItem(name:"x-success",value:back("")),URLQueryItem(name:"x-cancel",value:back("&cancelled=1")),
                           URLQueryItem(name:"x-error",value:back("&failed=1"))]
        guard let url = link.url else { throw PocketError(String(localized:"That Shortcut name can’t be used in a link.")) }
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            UIApplication.shared.open(url) { opened in
                guard !opened, let pending = waiting.removeValue(forKey:id) else { return }
                pending.resume(throwing:PocketError(String(localized:"The Shortcuts app couldn’t be opened.")))
            }
            let wait = max(5,deadline.timeIntervalSinceNow - 2)
            DispatchQueue.main.asyncAfter(deadline:.now() + wait) {
                waiting.removeValue(forKey:id)?.resume(throwing:PocketError(String(localized:"The Shortcut didn’t return to PocketPi in time.")))
            }
        }
    }
    /// pocketpi://shortcut?id=… from Shortcuts' x-success, x-cancel or x-error.
    static func shortcutReturned(_ url:URL) {
        let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        func value(_ name:String) -> String? { items.first { $0.name == name }?.value }
        guard let id = value("id"), let continuation = waiting.removeValue(forKey:id) else { return }
        if value("cancelled") != nil { continuation.resume(throwing:PocketError(String(localized:"The Shortcut was cancelled."))) }
        else if value("failed") != nil { continuation.resume(throwing:PocketError(value("errorMessage") ?? String(localized:"The Shortcut failed."))) }
        else { continuation.resume(returning:["output":value("result") ?? ""]) }
    }
}

/// One location fix, asking for permission first if needed.
@MainActor private final class LocationOnce: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation,Error>?
    private var keepAlive: LocationOnce?
    func current(until deadline:Date) async throws -> CLLocation {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            keepAlive = self
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: finish(.failure(PocketError(String(localized:"Location access is off for PocketPi. Turn it on in Settings > Privacy > Location Services."))))
            default: manager.requestLocation()
            }
            DispatchQueue.main.asyncAfter(deadline:.now() + max(3,deadline.timeIntervalSinceNow - 2)) { [weak self] in
                self?.finish(.failure(PocketError(String(localized:"The location didn’t arrive in time."))))
            }
        }
    }
    private func finish(_ result:Result<CLLocation,Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with:result)
        manager.delegate = nil
        keepAlive = nil
    }
    nonisolated func locationManager(_ manager:CLLocationManager,didUpdateLocations locations:[CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.finish(.success(last)) }
    }
    nonisolated func locationManager(_ manager:CLLocationManager,didFailWithError error:Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager:CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.continuation != nil else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .denied, .restricted: self.finish(.failure(PocketError(String(localized:"Location access is off for PocketPi. Turn it on in Settings > Privacy > Location Services."))))
            default: break
            }
        }
    }
}
