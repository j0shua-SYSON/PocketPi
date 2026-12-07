import Foundation

extension Notebook {
    /// Goes back to before one of your messages: undoes the file changes Pi recorded after it (newest first, so
    /// files edited several times end up as they were) and continues the chat from there in a new branch, with
    /// the message back in the composer. Files changed after Pi finished are kept and reported.
    func rewind(to line:Line) async {
        guard canStartSession, let entry = line.entryID, let path = sessionPath, let file = sessionFile(path) else { return }
        let turns = fileChanges
        let folders = self.folders
        let sent = await Task.detached(priority:.userInitiated) { SessionTimes.timestamp(of:entry,in:file) }.value
        guard let sent else {
            noticeText = String(localized:"PocketPi couldn’t find when this message was sent, so nothing was changed.")
            noticeIsError = true
            return
        }
        let undo = turns.filter { ($0.recordedAt ?? .distantPast) >= sent }
        let outcome = await Task.detached(priority:.userInitiated) { () -> (restored:Int,kept:Int) in
            var restored = 0, kept = 0
            for turn in undo {
                for change in turn.files.reversed() {
                    do { try FileChangeSet.revert(change,folders:folders); restored += 1 } catch { kept += 1 }
                }
            }
            return (restored,kept)
        }.value
        branch(from:line)
        refreshChanges()
        guard outcome.restored + outcome.kept > 0 else { return }
        if outcome.kept == 0 {
            noticeText = String(localized:"Restored \(outcome.restored) file changes from before this message.")
        } else {
            noticeText = String(localized:"Restored \(outcome.restored) file changes. \(outcome.kept) had changed again since, so their newer contents were kept.")
            noticeIsError = true
        }
    }

    /// How many recorded file changes a rewind to this message would undo (read off the main thread).
    func rewindCount(for line:Line) async -> Int? {
        guard let entry = line.entryID, let path = sessionPath, let file = sessionFile(path) else { return nil }
        guard let sent = await Task.detached(priority:.userInitiated,operation:{ SessionTimes.timestamp(of:entry,in:file) }).value else { return nil }
        return fileChanges.filter { ($0.recordedAt ?? .distantPast) >= sent }.reduce(0) { $0 + $1.files.count }
    }
}

/// When session entries were written, from Pi's session file.
enum SessionTimes {
    static func timestamp(of entry:String,in file:URL) -> Date? {
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe) else { return nil }
        let needle = Data(("\"" + entry + "\"").utf8)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of:10) ?? data.endIndex
            let line = start..<end
            start = end == data.endIndex ? end : data.index(after:end)
            // The id also appears as children's parentId, so check the parsed entry's own id.
            guard data.range(of:needle,in:line) != nil,
                  let object = try? JSONSerialization.jsonObject(with:data[line]) as? [String:Any],
                  object["id"] as? String == entry, let stamp = object["timestamp"] as? String else { continue }
            return iso.date(from:stamp) ?? plain.date(from:stamp)
        }
        return nil
    }
}
