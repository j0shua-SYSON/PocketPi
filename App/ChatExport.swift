import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// A chat shared as a readable Markdown document instead of Pi's raw session file.
struct ChatExport: Transferable {
    let title: String
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType:UTType(filenameExtension:"md") ?? .plainText) { export in
            SentTransferredFile(try await export.write())
        }
    }

    private func write() async throws -> URL {
        let source = file, heading = title
        return try await Task.detached(priority:.userInitiated) {
            let markdown = Self.markdown(title:heading,lines:try SavedTranscript.lines(source))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Chat Export",isDirectory:true).appendingPathComponent(UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let target = folder.appendingPathComponent(Self.filename(heading) + ".md")
            try Data(markdown.utf8).write(to:target,options:.atomic)
            return target
        }.value
    }

    static func filename(_ title:String) -> String {
        let cleaned = title.components(separatedBy:CharacterSet(charactersIn:"/\\:?%*|\"<>\n\r\t")).joined(separator:" ")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        return ["",".","..","chat.jsonl","readme.md"].contains(cleaned.lowercased()) ? "Chat" : String(cleaned.prefix(80))
    }

    static func markdown(title:String,lines:[Line]) -> String {
        var parts = ["# " + (title.isEmpty ? "Chat" : title)]
        for line in lines {
            switch line.kind {
            case .user:
                var block = "**You**\n\n" + line.text
                if !line.files.isEmpty { block += "\n\n" + line.files.map { "📎 " + $0 }.joined(separator:"\n") }
                if !line.photos.isEmpty { block += "\n\n_" + String(localized:"\(line.photos.count) photo(s) attached") + "_" }
                parts.append(block)
            case .assistant:
                parts.append("**Pi**\n\n" + line.text)
            case .activity:
                let steps = line.steps.map { step in
                    "- " + (step.summary.isEmpty ? step.label : step.label + ": `" + step.summary.replacingOccurrences(of:"`",with:"'") + "`") + (step.failed ? " ⚠️" : "")
                }
                parts.append(steps.joined(separator:"\n"))
            case .summary:
                parts.append("> **" + (line.heading ?? String(localized:"Summary")) + "**\n>\n" + line.text.components(separatedBy:"\n").map { "> " + $0 }.joined(separator:"\n"))
            case .failure:
                parts.append("> ⚠️ " + line.text.components(separatedBy:"\n").joined(separator:"\n> "))
            case .notice:
                parts.append("> " + (line.heading.map { "**" + $0 + "** " } ?? "") + line.text)
            }
        }
        return parts.joined(separator:"\n\n") + "\n"
    }
}
