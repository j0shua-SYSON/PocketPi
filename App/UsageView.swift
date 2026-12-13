import SwiftUI
import Charts

/// One model reply's (or compaction's) usage, from Pi's session files.
struct UsageRecord: Sendable {
    let date: Date
    let provider: String
    let model: String
    let project: String
    let input: Int
    let output: Int
    let cache: Int
    let cost: Double
    /// A summary Pi wrote when it compacted a chat or left a branch, rather than a reply.
    var summary: Bool = false
    var priced: Bool = true
    var tokens: Int { input + output + cache }
}

/// Reads usage from Pi's session files: every assistant message records its tokens and estimated cost, and so
/// does each summary Pi writes when it compacts a chat or leaves a branch.
enum UsageLedger {
    /// Parallel attempts keep their chats in a subfolder, so they don't appear in the chat list but still count.
    static let parallelFolder = "parallel"

    static func load(sessions:URL,since cutoff:Date?,sessionID:String? = nil) -> [UsageRecord] {
        let manager = FileManager.default
        let keys:[URLResourceKey] = [.contentModificationDateKey]
        guard var files = try? manager.contentsOfDirectory(at:sessions,includingPropertiesForKeys:keys,options:.skipsHiddenFiles) else { return [] }
        let parallel = sessions.appendingPathComponent(parallelFolder,isDirectory:true)
        if let attempts = try? manager.contentsOfDirectory(at:parallel,includingPropertiesForKeys:keys,options:.skipsHiddenFiles) {
            files.append(contentsOf:attempts)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let plainISO = ISO8601DateFormatter()
        let usageKey = Data("\"usage\"".utf8)
        var records:[UsageRecord] = []
        for file in files where file.pathExtension == "jsonl" {
            if let sessionID, !file.lastPathComponent.hasSuffix("_" + sessionID + ".jsonl") { continue }
            // A file untouched since the cutoff can't hold newer replies.
            if let cutoff, let modified = try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate, modified < cutoff { continue }
            guard let data = try? Data(contentsOf:file,options:.mappedIfSafe) else { continue }
            var project = "/workspace"
            var start = data.startIndex, first = true
            while start < data.endIndex {
                let end = data[start...].firstIndex(of:10) ?? data.endIndex
                let line = start..<end
                start = end == data.endIndex ? end : data.index(after:end)
                if first {
                    first = false
                    if let header = try? JSONSerialization.jsonObject(with:data[line]) as? [String:Any], header["type"] as? String == "session" {
                        if let sessionID, header["id"] as? String != sessionID { break }
                        project = header["cwd"] as? String ?? project
                        continue
                    }
                    if sessionID != nil { break }
                }
                guard !line.isEmpty, data.range(of:usageKey,in:line) != nil,
                      let entry = try? JSONSerialization.jsonObject(with:data[line]) as? [String:Any] else { continue }
                var source = entry
                let type = entry["type"] as? String ?? ""
                let summary = type == "compaction" || type == "branch_summary"
                if type == "message" {
                    guard let message = entry["message"] as? [String:Any], message["role"] as? String == "assistant" else { continue }
                    source = message
                } else if type != "usage" && !summary { continue }
                guard let usage = (source["usage"] ?? entry["usage"]) as? [String:Any] else { continue }
                let stamp = entry["timestamp"] as? String
                let date = stamp.flatMap { iso.date(from:$0) ?? plainISO.date(from:$0) }
                    ?? (source["timestamp"] as? Double).map { Date(timeIntervalSince1970:$0 / 1000) }
                guard let date else { continue }
                if let cutoff, date < cutoff { continue }
                func count(_ key:String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
                let estimate = ((usage["cost"] as? [String:Any])?["total"] as? NSNumber)?.doubleValue
                let cost = estimate ?? 0
                // Summaries don't record which model wrote them, so they're grouped together.
                let fallback = summary ? String(localized:"Summaries") : ""
                let provider = source["provider"] as? String ?? entry["provider"] as? String ?? fallback
                let model = source["model"] as? String ?? entry["model"] as? String ?? fallback
                let cache = count("cacheRead") + count("cacheWrite")
                records.append(UsageRecord(date:date,provider:provider,model:model,project:project,
                                           input:count("input"),output:count("output"),cache:cache,cost:cost,summary:summary,priced:estimate != nil))
            }
        }
        return records
    }
}

/// Settings → Usage: what Pi's replies cost and how many tokens they used.
struct UsageView: View {
    @Bindable var book: Notebook
    enum Period: String, CaseIterable, Identifiable {
        case week, month, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .week: String(localized:"7 Days")
            case .month: String(localized:"30 Days")
            case .all: String(localized:"All Time")
            }
        }
        var days: Int? { switch self { case .week: 7; case .month: 30; case .all: nil } }
    }
    struct Bucket: Identifiable {
        let start: Date
        var cost: Double
        var tokens: Int
        var id: Date { start }
    }
    struct Ranking: Identifiable {
        let name: String
        var cost: Double
        var tokens: Int
        var replies: Int
        var summaries: Int = 0
        var id: String { name }
    }
    @AppStorage("usagePeriod") private var period = Period.month
    @State private var records: [UsageRecord] = []
    @State private var loaded = false
    @State private var selected: Date?

    private var calendar: Calendar { .autoupdatingCurrent }
    private var unit: Calendar.Component { period == .all ? .month : .day }
    private var buckets: [Bucket] {
        var byStart: [Date:Bucket] = [:]
        for record in records {
            let start = calendar.dateInterval(of:unit,for:record.date)?.start ?? record.date
            byStart[start,default:Bucket(start:start,cost:0,tokens:0)].cost += record.cost
            byStart[start,default:Bucket(start:start,cost:0,tokens:0)].tokens += record.tokens
        }
        // Days with no replies still get a bar, so the trend isn't misleading.
        if let days = period.days {
            let today = calendar.startOfDay(for:Date())
            for offset in 0..<days {
                if let day = calendar.date(byAdding:.day,value:-offset,to:today), byStart[day] == nil { byStart[day] = Bucket(start:day,cost:0,tokens:0) }
            }
        }
        return byStart.values.sorted { $0.start < $1.start }
    }
    private func groups(_ key:(UsageRecord) -> String) -> [Ranking] {
        var result: [String:Ranking] = [:]
        for record in records {
            let name = key(record)
            var row = result[name] ?? Ranking(name:name,cost:0,tokens:0,replies:0)
            row.cost += record.cost
            row.tokens += record.tokens
            if record.summary { row.summaries += 1 } else { row.replies += 1 }
            result[name] = row
        }
        return result.values.sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.tokens > $1.tokens }
    }
    private func projectName(_ cwd:String) -> String {
        if cwd == "/workspace" { return String(localized:"PocketPi Files") }
        return book.folders.first { $0.point == cwd }?.name ?? (cwd as NSString).lastPathComponent
    }
    private static func money(_ value:Double) -> String {
        value.formatted(.currency(code:"USD").precision(.fractionLength(value > 0 && value < 1 ? 3 : 2)))
    }
    private static func tokens(_ value:Int) -> String { value.formatted(.number.notation(.compactName)) }
    /// "12 replies · 2 summaries · 40K tokens", leaving out a count that's zero.
    private static func counts(_ row:Ranking) -> String {
        var parts:[String] = []
        if row.replies > 0 || row.summaries == 0 { parts.append(Self.replies(row.replies)) }
        if row.summaries == 1 { parts.append(String(localized:"1 summary")) }
        if row.summaries > 1 { parts.append(String(localized:"\(row.summaries) summaries")) }
        parts.append(String(localized:"\(Self.tokens(row.tokens)) tokens"))
        return parts.joined(separator:" · ")
    }
    private static func replies(_ count:Int) -> String {
        count == 1 ? String(localized:"1 reply") : String(localized:"\(count) replies")
    }
    /// Date styles for the caption, bar labels and axis, by period.
    private var longDate: Date.FormatStyle { period == .all ? Date.FormatStyle.dateTime.month(.wide).year() : Date.FormatStyle.dateTime.weekday(.wide).month().day() }
    private var shortDate: Date.FormatStyle { period == .all ? Date.FormatStyle.dateTime.month(.abbreviated).year() : Date.FormatStyle.dateTime.month().day() }
    private var axisDate: Date.FormatStyle {
        switch period {
        case .all: Date.FormatStyle.dateTime.month(.abbreviated)
        case .week: Date.FormatStyle.dateTime.weekday(.abbreviated)
        case .month: Date.FormatStyle.dateTime.month(.abbreviated).day()
        }
    }

    var body: some View {
        List {
            SpendingLimitSection()
            Section {
                Picker("Period",selection:$period) { ForEach(Period.allCases) { Text(verbatim:$0.title).tag($0) } }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if !loaded {
                LoadingRow("Reading your chats…")
            } else if records.isEmpty {
                ContentUnavailableView("No Usage Yet",systemImage:"chart.bar",description:Text("Replies from Pi appear here with their tokens and estimated cost."))
                    .listRowBackground(Color.clear)
            } else {
                Section { tiles.listRowInsets(EdgeInsets(top:8,leading:8,bottom:8,trailing:8)) }
                Section { chart } header: { Text(period == .all ? "By Month" : "By Day") } footer: {
                    Text("Costs are Pi’s estimates from each model’s published prices. Subscriptions and local models show $0. Usage comes from the chats on this device, including the summaries Pi writes when it compacts a chat.")
                }
                ranked(String(localized:"By Model"),groups { $0.model.isEmpty ? String(localized:"Unknown model") : $0.model })
                ranked(String(localized:"By Project"),groups { projectName($0.project) })
                ranked(String(localized:"By Provider"),groups { $0.provider.isEmpty ? String(localized:"Unknown") : book.providers.name($0.provider) })
            }
        }
        .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
        .task(id:period) { await load() }
        .refreshable { await load() }
    }

    private var tiles: some View {
        let cost = records.reduce(0) { $0 + $1.cost }
        let input = records.reduce(0) { $0 + $1.input }, output = records.reduce(0) { $0 + $1.output }, cache = records.reduce(0) { $0 + $1.cache }
        let replyCount = records.filter { !$0.summary }.count
        return Grid(horizontalSpacing:8,verticalSpacing:8) {
            GridRow {
                tile(String(localized:"Estimated Cost"),Self.money(cost),detail:Self.replies(replyCount))
                tile(String(localized:"Tokens"),Self.tokens(input + output + cache),detail:String(localized:"\(Self.tokens(input)) in · \(Self.tokens(output)) out"))
            }
        }
    }
    private func tile(_ title:String,_ value:String,detail:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(verbatim:title).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim:value).font(.title2.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
            Text(verbatim:detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(PocketSpacing.control)
        .background(PocketFill.inset,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
        .accessibilityElement(children:.combine)
    }

    private var chart: some View {
        let data = buckets
        let focus = selected.flatMap { day in data.first { calendar.isDate($0.start,equalTo:day,toGranularity:unit) } }
        return VStack(alignment:.leading,spacing:8) {
            // The tapped bar's value, or the period's peak, as a caption rather than a floating tooltip.
            Group {
                if let focus {
                    Text(verbatim:focus.start.formatted(longDate) + " · " + Self.money(focus.cost) + " · " + Self.tokens(focus.tokens) + " " + String(localized:"tokens"))
                } else if let peak = data.max(by:{ $0.cost < $1.cost }), peak.cost > 0 {
                    Text(verbatim:String(localized:"Highest: ") + peak.start.formatted(shortDate) + " · " + Self.money(peak.cost))
                } else {
                    Text("Tap a bar for details.")
                }
            }
            .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            Chart(data) { bucket in
                BarMark(x:.value("Date",bucket.start,unit:unit),y:.value("Cost",bucket.cost))
                    .foregroundStyle(Color.accentColor.opacity(focus == nil || focus?.id == bucket.id ? 1 : 0.35))
                    .cornerRadius(3)
                    .accessibilityLabel(bucket.start.formatted(longDate))
                    .accessibilityValue(Self.money(bucket.cost) + ", " + Self.tokens(bucket.tokens) + " " + String(localized:"tokens"))
            }
            .chartXSelection(value:$selected)
            .chartYAxis {
                AxisMarks(position:.leading,values:.automatic(desiredCount:3)) { value in
                    AxisGridLine(stroke:StrokeStyle(lineWidth:0.5)).foregroundStyle(Color(uiColor:.separator))
                    AxisValueLabel { if let amount = value.as(Double.self) { Text(verbatim:Self.money(amount)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values:.automatic(desiredCount:period == .week ? 7 : 5)) { _ in
                    AxisValueLabel(format:axisDate)
                }
            }
            .frame(height:180)
        }
        .padding(.vertical,4)
        .haptic(.selection,trigger:focus?.id)
    }

    @ViewBuilder private func ranked(_ title:String,_ rows:[Ranking]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows.prefix(8)) { row in
                    HStack(alignment:.firstTextBaseline) {
                        VStack(alignment:.leading,spacing:2) {
                            Text(verbatim:row.name).lineLimit(1).truncationMode(.middle)
                            Text(verbatim:Self.counts(row)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:8)
                        Text(verbatim:Self.money(row.cost)).monospacedDigit()
                    }
                    .accessibilityElement(children:.combine)
                }
                if rows.count > 8 {
                    let rest = rows.dropFirst(8)
                    LabeledContent(String(localized:"\(rest.count) more"),value:Self.money(rest.reduce(0) { $0 + $1.cost }))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load() async {
        let sessions = book.rpc.workspace.state.appendingPathComponent("sessions")
        let cutoff = period.days.flatMap { calendar.date(byAdding:.day,value:-($0 - 1),to:calendar.startOfDay(for:Date())) }
        let found = await Task.detached(priority:.userInitiated) { UsageLedger.load(sessions:sessions,since:cutoff) }.value
        records = found
        selected = nil
        loaded = true
        await SpendingGuard.shared.refresh(sessions:sessions)
    }
}
