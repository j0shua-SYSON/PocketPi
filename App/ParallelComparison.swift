import SwiftUI

/// Every comparison uses the same user-approved command on the exact revisions
/// being reviewed. A check's generated files never enter the attempt's diff.
enum ParallelCheck {
    struct Result:Equatable {
        let status:Int32
        let log:String
        let seconds:Int
        var passed:Bool { status == 0 }
        var title:String {
            if passed { return String(localized:"Passed") }
            if status == -1 { return String(localized:"Interrupted") }
            return String(localized:"Exit \(Int(status))")
        }
    }

    // Leave room in Guest.c's 4096-byte argument block for the wrapper, cwd and two hashes.
    static func fits(_ command:String) -> Bool {
        command.utf8.count <= 2600 && Shell.quote(command).utf8.count <= 2600
    }
    static func valid(_ command:String) -> Bool {
        fits(command) && !command.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !command.utf8.contains(0)
    }
    static func script(revision:String,command:String) -> String? {
        guard [40,64].contains(revision.utf8.count),revision.allSatisfy({ $0.isASCII && $0.isHexDigit }),valid(command) else { return nil }
        return """
        check_dir=$(mktemp -d /tmp/pocketpi-check.XXXXXXXX) || exit 125
        if ! git -c core.hooksPath=/dev/null worktree add --quiet --detach "$check_dir" \(Shell.quote(revision)); then
          rmdir "$check_dir" 2>/dev/null
          exit 125
        fi
        cleanup_check() {
          git -c core.hooksPath=/dev/null worktree remove --force "$check_dir" || {
            echo "Could not remove temporary worktree $check_dir" >&2
            exit 125
          }
        }
        trap cleanup_check EXIT
        (cd "$check_dir" && test "$(git rev-parse HEAD)" = \(Shell.quote(revision)) &&
          env -i PATH="$PATH" HOME="$HOME" TERM=dumb LANG=C.UTF-8 CI=1 timeout -k 5 240 sh -c \(Shell.quote(command)))
        exit $?
        """
    }
}

struct ParallelUsage:Equatable,Sendable {
    let cost:Double?
    let tokens:Int
    init(records:[UsageRecord]) {
        let total = records.reduce(0.0) { $0 + $1.cost }
        cost = !records.isEmpty && records.allSatisfy(\.priced) && total.isFinite && total >= 0 ? total : nil
        tokens = records.reduce(0) { sum,reply in
            [reply.input,reply.output,reply.cache].reduce(sum) { count,value in count + min(Int.max-count,max(0,value)) }
        }
    }
    var price:String {
        guard let cost else { return String(localized:"Unpriced") }
        if cost > 0 && cost < 0.0001 { return "<$0.0001" }
        return cost.formatted(.currency(code:"USD").precision(.fractionLength(2...4)))
    }
}

struct ParallelComparison:View {
    let run:ParallelRun
    @Environment(\.dynamicTypeSize) private var typeSize
    private var columns:some View {
        HStack(alignment:.top,spacing:8) {
            ForEach(run.attempts) { attempt in
                VStack(alignment:.leading,spacing:9) {
                    VStack(alignment:.leading,spacing:3) {
                        Text(verbatim:attempt.model.name).font(.subheadline.bold()).lineLimit(2,reservesSpace:true)
                        Text(verbatim:attempt.model.provider).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    result(attempt).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Divider()
                    Text(verbatim:attempt.usage?.price ?? "—").font(.headline).monospacedDigit()
                    if let usage = attempt.usage {
                        Text("\(usage.tokens) tokens").font(.caption).foregroundStyle(.secondary)
                    } else { Text("—").font(.caption) }
                    DiffCounts(added:attempt.added,removed:attempt.removed)
                    Text("\(attempt.files.count) files").font(.caption).foregroundStyle(.secondary)
                    if let start = attempt.started, let end = attempt.finished {
                        Label(Duration.seconds(max(0,Int(end.timeIntervalSince(start)))).formatted(.time(pattern:.minuteSecond)),systemImage:"timer")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .padding(12).frame(minWidth:typeSize.isAccessibilitySize ? 230 : 144,maxWidth:.infinity,alignment:.leading)
                .background(PocketFill.inset,in:RoundedRectangle(cornerRadius:16,style:.continuous))
                .accessibilityElement(children:.combine)
            }
        }
    }

    var body:some View {
        ViewThatFits(in:.horizontal) {
            columns
            ScrollView(.horizontal) {
                columns.frame(width:CGFloat(run.attempts.count) * (typeSize.isAccessibilitySize ? 254 : 174))
            }
        }
        .accessibilityIdentifier("parallel-comparison")
    }
    @ViewBuilder private func result(_ attempt:ParallelRun.Attempt) -> some View {
        if run.checking == attempt.id {
            Label("Checking…",systemImage:"hourglass")
        } else if let check = attempt.check {
            Label(check.title,systemImage:check.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(check.passed ? Color.green : Color.red)
        } else {
            switch attempt.state {
            case .waiting: Text("Waiting")
            case .running: Text("Working…")
            case .failed: Label("Failed",systemImage:"exclamationmark.circle")
            case .done: Text("Unchecked").foregroundStyle(.secondary)
            }
        }
    }
}


/// NUL separators keep tabs, newlines, quotes and non-ASCII names intact. Disabling
/// rename detection gives all models the same set of baseline paths to compare.
struct ParallelChanges {
    var added = 0
    var removed = 0
    var files:[ParallelRun.ChangedFile] = []

    init?(_ output:String) {
        let parts = output.components(separatedBy:"\0")
        var index = 0
        var paths = [String]()
        while index < parts.count && !parts[index].isEmpty {
            let row = parts[index].split(separator:"\t",maxSplits:2,omittingEmptySubsequences:false)
            guard row.count == 3, !row[2].isEmpty else { return nil }
            if row[0] != "-" || row[1] != "-" {
                guard let plus = Int(row[0]), let minus = Int(row[1]),
                      plus >= 0, minus >= 0, plus <= Int.max-added, minus <= Int.max-removed else { return nil }
                added += plus
                removed += minus
            }
            paths.append(String(row[2]))
            index += 1
        }
        index += 1
        for path in paths {
            guard index+1 < parts.count, !parts[index].isEmpty, parts[index+1] == path else { return nil }
            files.append(.init(status:parts[index],path:path))
            index += 2
        }
        guard index == parts.count-1, parts[index].isEmpty else { return nil }
    }
}

/// Show the same file relative to the original commit in every attempt. Each pane
/// scrolls independently because the models may have edited unrelated functions.
struct ParallelFileView:View {
    let book:Notebook
    let run:ParallelRun
    let path:String
    @State private var focus:String?
    @ScaledMetric(relativeTo:.caption) private var minimumWidth:CGFloat = 276

    var body:some View {
        GeometryReader { geometry in
            let visible = run.attempts.filter { focus == nil || $0.id == focus }
            let width = (geometry.size.width - CGFloat(max(0,visible.count-1))) / CGFloat(max(1,visible.count))
            ScrollView(.horizontal) {
                HStack(alignment:.top,spacing:0) {
                    ForEach(visible) { attempt in
                        if attempt.id != visible.first?.id { Divider() }
                        ParallelFilePane(book:book,folder:run.folder,base:run.base,attempt:attempt,path:path)
                            .frame(width:visible.count == 1 ? width : max(width,min(minimumWidth,geometry.size.width)),
                                   height:geometry.size.height,alignment:.top)
                    }
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.primaryAction) {
                Menu {
                    Picker("Show",selection:$focus) {
                        Text("All Attempts").tag(String?.none)
                        ForEach(run.attempts) { attempt in
                            Text(verbatim:attempt.model.name + " · " + attempt.model.provider).tag(Optional(attempt.id))
                        }
                    }
                } label: { Label("Compare Files",systemImage:"rectangle.split.2x1") }
            }
        }
    }
}

private struct ParallelFilePane:View {
    let book:Notebook
    let folder:UUID?
    let base:String
    let attempt:ParallelRun.Attempt
    let path:String
    @State private var rows:[LineDiff.Row] = []
    @State private var message:String?
    @State private var loaded = false

    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:3) {
                Text(verbatim:attempt.model.name).font(.headline)
                Text(verbatim:attempt.model.provider).font(.caption).foregroundStyle(.secondary)
            }.padding(12)
            Divider()
            if let message {
                Text(verbatim:message).font(.callout).foregroundStyle(.secondary).padding()
            } else if loaded {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(rows.prefix(3000)) { DiffRow(row:$0) }
                        if rows.count > 3000 { Text("Showing the first 3,000 lines.").font(.footnote).padding() }
                    }.padding(.vertical,8)
                }
            } else { DelayedProgress("Loading Changes…").padding() }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .task(id:attempt.revision) {
            guard let revision = attempt.revision else {
                message = String(localized:"No saved revision.")
                return
            }
            message = nil
            let command = "git diff --no-renames --no-ext-diff --no-textconv --no-color " + Shell.quote(base) + " " + Shell.quote(revision) + " -- " + Shell.quote(path)
            let result = try? await book.rpc.run(command,in:folder,environment:["GIT_PAGER":"cat","GIT_LITERAL_PATHSPECS":"1"],timeout:60)
            guard !Task.isCancelled else { return }
            guard let result, result.succeeded else { message = String(localized:"Couldn’t load the changes."); return }
            if result.output.isEmpty { message = String(localized:"Unchanged from the starting commit."); return }
            guard result.output.hasPrefix("diff --git ") else { message = String(localized:"This diff is too large to display."); return }
            let parsed = GitRepository.diffRows(result.output)
            if parsed.binary { message = String(localized:"Binary file changed."); return }
            if parsed.rows.isEmpty { message = String(localized:"File changed without line edits."); return }
            rows = parsed.rows
            loaded = true
        }
    }
}
