import SwiftUI

/// Starter projects created in PocketPi Files, each with an AGENTS.md so Pi knows what it's working on.
enum ProjectTemplate: String, CaseIterable, Identifiable {
    case empty, webPage, python, node, notes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .empty: String(localized:"Empty Project")
        case .webPage: String(localized:"Web Page")
        case .python: String(localized:"Python Script")
        case .node: String(localized:"JavaScript (Node)")
        case .notes: String(localized:"Notes")
        }
    }
    var detail: String {
        switch self {
        case .empty: String(localized:"A folder with instructions for Pi.")
        case .webPage: String(localized:"HTML, CSS and JavaScript. Ask Pi to copy it into the Canvas to preview it.")
        case .python: String(localized:"A Python 3 script with a README and a setup script that installs Python.")
        case .node: String(localized:"A Node.js module with package.json and a setup script that installs Node.")
        case .notes: String(localized:"Markdown notes Pi can organize and summarize.")
        }
    }
    var symbol: String {
        switch self {
        case .empty: "folder"
        case .webPage: "globe"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .node: "curlybraces"
        case .notes: "note.text"
        }
    }

    func files(named name: String) -> [String: String] {
        let html = name.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
        let greeting = String(decoding:(try? JSONEncoder().encode("Hello from " + name + "!")) ?? Data(),as:UTF8.self)
        let instructions = "# " + name + "\n\n"
        switch self {
        case .empty:
            return ["AGENTS.md": instructions + "Describe this project here. Pi reads this file whenever it works in this folder.\n"]
        case .webPage:
            return [
                "AGENTS.md": instructions + "A static web page: index.html, style.css and script.js. Keep it dependency-free and working offline. When asked to preview it, copy index.html, style.css and script.js into .pocketpi/canvas/: the Canvas tab shows .pocketpi/canvas/index.html and can only load files from that folder, so keep the links relative.\n",
                "index.html": "<!doctype html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"utf-8\">\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n  <title>\(html)</title>\n  <link rel=\"stylesheet\" href=\"style.css\">\n</head>\n<body>\n  <main>\n    <h1>\(html)</h1>\n    <p>Ask Pi to build something here.</p>\n  </main>\n  <script src=\"script.js\"></script>\n</body>\n</html>\n",
                "style.css": ":root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }\nbody { margin: 0; padding: 2rem; line-height: 1.5; }\n",
                "script.js": "// Your JavaScript goes here.\n"
            ]
        case .python:
            return [
                "AGENTS.md": instructions + "A Python 3 project. Run it with `python3 main.py`. Prefer the standard library; add dependencies to requirements.txt. .pocketpi/setup.sh installs Python in the Linux workstation; add any other tools the project needs there too.\n",
                ".pocketpi/setup.sh": "#!/bin/sh\n# Installs what this project needs in PocketPi's Linux workstation.\nset -e\napk add --no-cache python3 py3-pip\nif [ -f requirements.txt ]; then python3 -m venv .venv && .venv/bin/pip install -r requirements.txt; fi\n",
                "main.py": "def main() -> None:\n    print(\(greeting))\n\n\nif __name__ == \"__main__\":\n    main()\n",
                "README.md": "# \(name)\n\nRun with `python3 main.py`.\n"
            ]
        case .node:
            let package = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into:"") { $0.append($1) }
            return [
                "AGENTS.md": instructions + "A Node.js project using ES modules. Run it with `node index.mjs` (or `bun index.mjs`, which is already installed). Keep dependencies minimal. .pocketpi/setup.sh installs Node.js and the dependencies; add any other tools the project needs there too.\n",
                ".pocketpi/setup.sh": "#!/bin/sh\n# Installs what this project needs in PocketPi's Linux workstation.\nset -e\napk add --no-cache nodejs npm\nif [ -f package.json ]; then npm install; fi\n",
                "index.mjs": "console.log(\(greeting));\n",
                "package.json": "{\n  \"name\": \"\(package.isEmpty ? "project" : package)\",\n  \"version\": \"0.1.0\",\n  \"private\": true,\n  \"type\": \"module\",\n  \"scripts\": { \"start\": \"node index.mjs\" }\n}\n"
            ]
        case .notes:
            return [
                "AGENTS.md": instructions + "A folder of Markdown notes. Keep one topic per file, use clear headings, and update Index.md when notes are added or renamed.\n",
                "Index.md": "# \(name)\n\n- [Welcome](Welcome.md)\n",
                "Welcome.md": "# Welcome\n\nAsk Pi to summarize, organize or expand these notes.\n"
            ]
        }
    }

    /// Creates the project in PocketPi Files and returns its folder; the name gets a number if it's taken.
    func create(named rawName: String, in root: URL) throws -> URL {
        let name = rawName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { throw PocketError(String(localized:"Enter a name for the project.")) }
        guard name.count <= 80 else { throw PocketError(String(localized:"Use a name of 80 characters or fewer.")) }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            throw PocketError(String(localized:"Choose a name without slashes or colons that doesn’t start with a dot."))
        }
        // PocketPi keeps chat attachments in a folder with this name.
        guard name.lowercased() != "attachments" else { throw PocketError(String(localized:"“Attachments” is used by PocketPi. Choose another name.")) }
        let manager = FileManager.default
        var folder = root.appendingPathComponent(name,isDirectory:true)
        var counter = 2
        while manager.fileExists(atPath:folder.path) {
            folder = root.appendingPathComponent(name + " " + String(counter),isDirectory:true); counter += 1
        }
        try manager.createDirectory(at:folder,withIntermediateDirectories:false)
        do {
            for (path,contents) in files(named:folder.lastPathComponent) {
                let file = folder.appendingPathComponent(path)
                try manager.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try Data(contents.utf8).write(to:file,options:.atomic)
            }
        } catch {
            try? manager.removeItem(at:folder)
            throw error
        }
        return folder
    }
}

struct NewProjectView: View {
    let root: URL
    let created: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var template = ProjectTemplate.empty
    @State private var issue: String?
    @State private var working = false
    @FocusState private var naming: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Project Name",text:$name).focused($naming).submitLabel(.done)
                        .textInputAutocapitalization(.words).autocorrectionDisabled().onSubmit(create)
                } footer: { Text("Created in PocketPi Files and opened as the working folder.") }
                Section("Template") {
                    ForEach(ProjectTemplate.allCases) { item in
                        Button { template = item } label: {
                            HStack(spacing:PocketSpacing.control) {
                                Image(systemName:item.symbol).font(.title3).foregroundStyle(.tint).frame(width:28)
                                VStack(alignment:.leading,spacing:2) {
                                    Text(verbatim:item.title).foregroundStyle(Color.primary)
                                    Text(verbatim:item.detail).font(.caption).foregroundStyle(Color.secondary)
                                }
                                Spacer(minLength:0)
                                if template == item { Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                            }.contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(template == item ? .isSelected : [])
                    }
                }
                if let issue { Section { IssueLabel(issue) } }
            }
            .navigationTitle("New Project").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Create",action:create).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || working)
                }
            }
            .onAppear { naming = true }
        }
    }
    private func create() {
        guard !working else { return }
        working = true; issue = nil
        let chosen = template, title = name, base = root
        Task {
            defer { working = false }
            do {
                let folder = try await Task.detached(priority:.userInitiated) { try chosen.create(named:title,in:base) }.value
                created(folder)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
