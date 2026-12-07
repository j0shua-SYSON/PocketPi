import SwiftUI

/// What this build was signed with, read from its own code signature and provisioning profile. Re-signing tools
/// can change the App ID or drop the App Group, which stops Files from handing PocketPi files, breaks sharing into
/// it, and can affect the Keychain. This is the on-device version of Scripts/check_signing.py.
struct SigningReport: Sendable {
    var bundleID = ""
    var signedAppID: String?
    var signedTeam: String?
    var signedGroups: [String] = []
    var readSignature = false
    var profileName: String?
    var profileAppID: String?
    var profileGroups: [String] = []
    var profileTeam: String?
    var expires: Date?
    var distribution: String?
    var problems: [String] = []

    /// Plain text to paste into a bug report.
    var summary: String {
        var lines = ["Bundle ID: " + bundleID,
                     "Signed App ID: " + (signedAppID ?? "unknown"),
                     "Signed Team: " + (signedTeam ?? "unknown"),
                     "Signed App Groups: " + (signedGroups.isEmpty ? "none" : signedGroups.joined(separator:", ")),
                     "Profile: " + (profileName ?? "none"),
                     "Profile App ID: " + (profileAppID ?? "none"),
                     "Profile App Groups: " + (profileGroups.isEmpty ? "none" : profileGroups.joined(separator:", ")),
                     "Distribution: " + (distribution ?? "unknown")]
        if let expires { lines.append("Expires: " + expires.formatted(date:.abbreviated,time:.omitted)) }
        lines.append(problems.isEmpty ? "No problems found." : "Problems:\n- " + problems.joined(separator:"\n- "))
        return lines.joined(separator:"\n")
    }
}

enum SigningCheck {
    static func run() -> SigningReport {
        var report = SigningReport()
        report.bundleID = Bundle.main.bundleIdentifier ?? ""
        if let signed = entitlements() {
            report.readSignature = true
            report.signedAppID = signed["application-identifier"] as? String
            report.signedTeam = signed["com.apple.developer.team-identifier"] as? String
            report.signedGroups = signed["com.apple.security.application-groups"] as? [String] ?? []
        }
        if let profile = provisioningProfile() {
            let allowed = profile["Entitlements"] as? [String:Any] ?? [:]
            report.profileName = profile["Name"] as? String
            report.profileAppID = allowed["application-identifier"] as? String
            report.profileGroups = allowed["com.apple.security.application-groups"] as? [String] ?? []
            report.profileTeam = (profile["TeamIdentifier"] as? [String])?.first
            report.expires = profile["ExpirationDate"] as? Date
            if profile["ProvisionsAllDevices"] as? Bool == true { report.distribution = String(localized:"In-house (enterprise)") }
            else if profile["ProvisionedDevices"] != nil {
                report.distribution = allowed["get-task-allow"] as? Bool == true ? String(localized:"Development") : String(localized:"Ad hoc")
            }
        }
        report.problems = problems(report)
        return report
    }

    static func problems(_ report:SigningReport) -> [String] {
        var found:[String] = []
        if let appID = report.signedAppID {
            if appID.contains("*") {
                found.append(String(localized:"The app is signed with the wildcard App ID \(appID). Files, sharing and the Keychain need one that names this app, such as TEAMID.\(report.bundleID). Re-sign with an explicit App ID."))
            } else if !appID.hasSuffix("." + report.bundleID) {
                found.append(String(localized:"The signed App ID, \(appID), doesn’t match the bundle ID, \(report.bundleID). Files may refuse to hand PocketPi files. Re-sign so they match."))
            }
            if let pattern = report.profileAppID, !allows(pattern,appID) {
                found.append(String(localized:"The profile allows \(pattern), but the app is signed as \(appID)."))
            }
        } else if report.readSignature {
            found.append(String(localized:"The signature has no App ID. Files, sharing and the Keychain need one."))
        }
        if let team = report.signedTeam, let profileTeam = report.profileTeam, team != profileTeam {
            found.append(String(localized:"The signed team, \(team), differs from the profile’s team, \(profileTeam)."))
        }
        if report.readSignature && !report.signedGroups.contains(ShareInbox.group) {
            found.append(String(localized:"The signature doesn’t include the App Group \(ShareInbox.group), so items shared to PocketPi from other apps won’t arrive. The share extension needs the same group."))
        }
        if let expires = report.expires, expires < Date() {
            found.append(String(localized:"The provisioning profile expired on \(expires.formatted(date:.abbreviated,time:.omitted))."))
        }
        return found
    }

    /// Whether a profile's App ID pattern, such as TEAM.* or TEAM.com.example.*, allows an App ID.
    static func allows(_ pattern:String,_ identifier:String) -> Bool {
        guard pattern.hasSuffix("*") else { return pattern == identifier }
        let prefix = String(pattern.dropLast())
        return identifier.hasPrefix(prefix) && identifier.count > prefix.count && !identifier.contains("*")
    }

    /// The entitlements in this app's code signature: the XML blob (magic 0xfade7171) near the end of the executable.
    static func entitlements() -> [String:Any]? {
        guard let url = Bundle.main.executableURL, let data = try? Data(contentsOf:url,options:.alwaysMapped) else { return nil }
        let magic = Data([0xfa,0xde,0x71,0x71])
        var end = data.endIndex
        for _ in 0..<8 {
            guard let found = data.range(of:magic,options:.backwards,in:data.startIndex..<end) else { return nil }
            end = found.lowerBound
            let start = found.lowerBound
            guard start + 8 <= data.endIndex else { continue }
            let length = data[(start + 4)..<(start + 8)].reduce(0) { ($0 << 8) | Int($1) }
            guard length > 8, start + length <= data.endIndex else { continue }
            let xml = data.subdata(in:(start + 8)..<(start + length))
            if let plist = (try? PropertyListSerialization.propertyList(from:xml,format:nil)) as? [String:Any] { return plist }
        }
        return nil
    }

    /// The provisioning profile embedded by the signing tool, if any (App Store builds have none).
    static func provisioningProfile() -> [String:Any]? {
        guard let url = Bundle.main.url(forResource:"embedded",withExtension:"mobileprovision"),
              let data = try? Data(contentsOf:url),
              let start = data.range(of:Data("<?xml".utf8)),
              let end = data.range(of:Data("</plist>".utf8),options:.backwards),
              start.lowerBound < end.upperBound else { return nil }
        return (try? PropertyListSerialization.propertyList(from:data.subdata(in:start.lowerBound..<end.upperBound),format:nil)) as? [String:Any]
    }
}

/// Settings → About PocketPi → Signing Check.
struct SigningCheckView: View {
    @State private var report: SigningReport?

    var body: some View {
        List {
            if let report {
                Section {
                    if report.problems.isEmpty {
                        StatusLabel(String(localized:"No signing problems found."),status:.success)
                    }
                    ForEach(report.problems,id:\.self) { IssueLabel($0,warning:true) }
                } footer: {
                    Text("If Files won’t hand PocketPi a file or folder, these are the usual reasons. Re-sign with an App ID that names this app and includes the App Group, or use Paste a Copied File and Copy a Folder from Files instead.")
                }
                Section("This Build") {
                    row("Bundle ID",report.bundleID)
                    row("Signed App ID",report.signedAppID ?? String(localized:"Unknown"))
                    row("Signed Team",report.signedTeam ?? String(localized:"Unknown"))
                    row("App Groups",report.signedGroups.isEmpty ? String(localized:"None") : report.signedGroups.joined(separator:"\n"))
                }
                Section("Provisioning Profile") {
                    row("Name",report.profileName ?? String(localized:"None"))
                    row("App ID",report.profileAppID ?? String(localized:"None"))
                    row("Distribution",report.distribution ?? String(localized:"Unknown"))
                    if let expires = report.expires { row("Expires",expires.formatted(date:.abbreviated,time:.omitted)) }
                }
                Section {
                    CopyButton("Copy Details",text:report.summary)
                }
            } else {
                LoadingRow("Reading the signature…")
            }
        }
        .navigationTitle("Signing Check").navigationBarTitleDisplayMode(.inline)
        .task {
            report = await Task.detached(priority:.userInitiated) { SigningCheck.run() }.value
        }
    }

    private func row(_ title:LocalizedStringKey,_ value:String) -> some View {
        LabeledContent(title) {
            Text(verbatim:value).font(.callout.monospaced()).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
