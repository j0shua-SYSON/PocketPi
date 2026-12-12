import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Lightweight syntax colouring by file extension: comments, strings, numbers and keywords.
enum SyntaxPalette {
    struct Language {
        let keywords: Set<String>
        let lineComment: String?
        let blockComment: (String,String)?
        let markup: Bool
    }
    static func language(for url: URL) -> Language? {
        let c = ["if","else","for","while","do","switch","case","default","break","continue","return","goto","struct","enum","union","typedef","const","static","extern","void","int","char","long","short","unsigned","signed","float","double","sizeof","include","define","true","false","NULL"]
        switch url.pathExtension.lowercased() {
        case "swift":
            return Language(keywords:Set(["import","func","let","var","if","else","guard","return","struct","class","enum","protocol","extension","case","switch","default","for","in","while","repeat","break","continue","throw","throws","try","catch","async","await","actor","self","Self","super","init","deinit","nil","true","false","private","fileprivate","internal","public","open","static","final","override","mutating","some","any","where","defer","do","is","as","inout","typealias","associatedtype","weak","unowned","lazy","get","set","willSet","didSet","subscript","operator","nonisolated","isolated","consuming","borrowing","sending"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "js","mjs","cjs","jsx","ts","tsx","mts","cts":
            return Language(keywords:Set(["const","let","var","function","return","if","else","for","while","do","switch","case","default","break","continue","new","delete","typeof","instanceof","in","of","class","extends","super","this","import","export","from","as","async","await","yield","try","catch","finally","throw","null","undefined","true","false","void","static","get","set","interface","type","enum","implements","private","public","protected","readonly","declare","namespace","keyof","satisfies"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "py","pyw":
            return Language(keywords:Set(["def","class","return","if","elif","else","for","while","in","not","and","or","is","import","from","as","with","try","except","finally","raise","pass","break","continue","lambda","yield","global","nonlocal","assert","del","None","True","False","async","await","match","case","self"]),
                            lineComment:"#",blockComment:nil,markup:false)
        case "sh","bash","zsh","command":
            return Language(keywords:Set(["if","then","else","elif","fi","for","while","until","do","done","case","esac","in","function","return","local","export","readonly","set","unset","echo","exit","source","shift","trap"]),
                            lineComment:"#",blockComment:nil,markup:false)
        case "rb":
            return Language(keywords:Set(["def","class","module","end","if","elsif","else","unless","while","until","for","in","do","return","yield","begin","rescue","ensure","raise","self","nil","true","false","require","attr_accessor","then","case","when"]),
                            lineComment:"#",blockComment:nil,markup:false)
        case "go":
            return Language(keywords:Set(["package","import","func","var","const","type","struct","interface","map","chan","go","defer","return","if","else","for","range","switch","case","default","break","continue","select","nil","true","false","fallthrough"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "rs":
            return Language(keywords:Set(["fn","let","mut","const","static","struct","enum","trait","impl","pub","use","mod","crate","self","Self","super","match","if","else","loop","while","for","in","return","break","continue","as","ref","move","async","await","dyn","where","type","unsafe","true","false","Some","None","Ok","Err"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "c","h","m","cc","cpp","cxx","hpp","mm":
            return Language(keywords:Set(c + ["class","public","private","protected","namespace","using","template","typename","virtual","new","delete","this","nullptr","auto","bool","@interface","@implementation","@end"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "java","kt","kts","scala","cs","dart":
            return Language(keywords:Set(["class","interface","enum","object","fun","val","var","public","private","protected","internal","static","final","abstract","override","open","return","if","else","when","for","while","do","switch","case","default","break","continue","new","this","super","null","true","false","import","package","throw","throws","try","catch","finally","void","int","long","boolean","double","float","string","async","await","using","namespace"]),
                            lineComment:"//",blockComment:("/*","*/"),markup:false)
        case "css","scss","less":
            return Language(keywords:Set(["@media","@import","@keyframes","@font-face","@supports","!important"]),lineComment:nil,blockComment:("/*","*/"),markup:false)
        case "json","jsonc","json5":
            return Language(keywords:Set(["true","false","null"]),lineComment:url.pathExtension.lowercased() == "json" ? nil : "//",blockComment:nil,markup:false)
        case "yaml","yml","toml","ini","conf","env":
            return Language(keywords:Set(["true","false","null","yes","no","on","off"]),lineComment:"#",blockComment:nil,markup:false)
        case "html","htm","xml","svg","plist","vue","svelte":
            return Language(keywords:[],lineComment:nil,blockComment:("<!--","-->"),markup:true)
        case "md","markdown":
            return Language(keywords:[],lineComment:nil,blockComment:nil,markup:false)
        default:
            return nil
        }
    }

    /// Colours `storage` in place. Big files are left plain so typing stays fast.
    static func apply(_ language: Language?, to storage: NSTextStorage, font: UIFont) {
        let whole = NSRange(location:0,length:storage.length)
        storage.beginEditing()
        storage.setAttributes([.font:font,.foregroundColor:UIColor.label],range:whole)
        defer { storage.endEditing() }
        guard let language, storage.length <= 200_000 else { return }
        let text = storage.string
        func paint(_ pattern: String, _ color: UIColor, options: NSRegularExpression.Options = []) {
            guard let regex = try? NSRegularExpression(pattern:pattern,options:options) else { return }
            for match in regex.matches(in:text,range:whole) { storage.addAttribute(.foregroundColor,value:color,range:match.range) }
        }
        if language.markup {
            paint(#"</?[A-Za-z][\w:.-]*"#,.systemPink)
            paint(#"\s[\w:-]+(?==)"#,.systemOrange)
        }
        if !language.keywords.isEmpty {
            let words = language.keywords.map { NSRegularExpression.escapedPattern(for:$0) }.sorted { $0.count > $1.count }.joined(separator:"|")
            paint(#"(?<![\w@$.])(?:"# + words + #")(?![\w$])"#,.systemPink)
        }
        paint(#"(?<![\w.])(?:0x[0-9A-Fa-f_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)(?![\w])"#,.systemPurple)
        paint(#""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`(?:[^`\\]|\\.)*`"#,.systemRed)
        if let line = language.lineComment {
            paint("(?<![:\"'])" + NSRegularExpression.escapedPattern(for:line) + ".*$",.secondaryLabel,options:.anchorsMatchLines)
        }
        if let (open,close) = language.blockComment {
            paint(NSRegularExpression.escapedPattern(for:open) + "[\\s\\S]*?" + NSRegularExpression.escapedPattern(for:close),.secondaryLabel)
        }
    }
}

/// A plain-text editor for workspace files with syntax colouring, Find and Replace, and Ask Pi.
struct CodeEditor: View {
    /// Text and source files open here; images, PDFs and other binaries keep using Quick Look.
    static func isText(_ url:URL) -> Bool {
        if SyntaxPalette.language(for:url) != nil { return true }
        if let type = UTType(filenameExtension:url.pathExtension), !url.pathExtension.isEmpty {
            if type.conforms(to:.text) || type.conforms(to:.sourceCode) || type.conforms(to:.json) || type.conforms(to:.xml) { return true }
            if type.conforms(to:.image) || type.conforms(to:.audiovisualContent) || type.conforms(to:.pdf) || type.conforms(to:.archive) { return false }
        }
        // No extension, or one iOS doesn't know (Makefile, Dockerfile, .gitignore, LICENSE): look at the start of it.
        guard let handle = try? FileHandle(forReadingFrom:url) else { return false }
        defer { try? handle.close() }
        let data:Data
        do { data = try handle.read(upToCount:4096) ?? Data() } catch { return false }
        if data.isEmpty { return true }
        if data.contains(0) { return false }
        return String(data:data,encoding:.utf8) != nil || (data.count == 4096 && (1...3).contains { String(data:data.dropLast($0),encoding:.utf8) != nil })
    }
    let url: URL
    /// The path Pi sees (for example /workspace/app/main.py), used when asking Pi about a selection.
    let piPath: String
    var ask: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var text = ""
    @State private var saved = ""
    @State private var loaded = false
    @State private var problem: String?
    @State private var readOnly = false
    @State private var loadID = UUID()
    @State private var conflict = false
    @State private var confirmDiscard = false
    @State private var selection = NSRange(location:0,length:0)
    @State private var handle = CodeEditorHandle()
    private var dirty: Bool { loaded && !text.utf8.elementsEqual(saved.utf8) }

    var body: some View {
        Group {
            if let problem, !loaded {
                ContentUnavailableView("Can’t Open This File",systemImage:"doc.questionmark",description:Text(verbatim:problem))
            } else if !loaded {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                CodeTextView(text:$text,selection:$selection,language:SyntaxPalette.language(for:url),editable:!readOnly,handle:handle)
                    .ignoresSafeArea(.container,edges:.bottom)
                    .safeAreaInset(edge:.bottom,spacing:0) { statusBar }
            }
        }
        .navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) {
                if dirty { Button("Cancel") { confirmDiscard = true } } else { SheetClose { dismiss() } }
            }
            ToolbarItemGroup(placement:.primaryAction) {
                Menu("More",systemImage:"ellipsis.circle") {
                    Button("Find and Replace",systemImage:"magnifyingglass") { handle.find() }.keyboardShortcut("f")
                    if let ask {
                        Button("Ask Pi About This",systemImage:"bubble.left") {
                            // Pi reads the file from disk, so save first.
                            if dirty { save(force:false) }
                            if !dirty { ask(question()) }
                        }
                            .keyboardShortcut("j")
                    }
                    Button("Revert to Saved",systemImage:"arrow.uturn.backward") { text = saved }.disabled(!dirty)
                    ShareLink(item:url)
                }
                Button("Save") { save(force:false) }.keyboardShortcut("s").disabled(!dirty || readOnly).fontWeight(.semibold)
            }
        }
        .task { await load() }
        .onChange(of:scenePhase) { _,phase in if phase == .active && !dirty { Task { await load(ifClean:true) } } }
        .interactiveDismissDisabled(dirty)
        .confirmationDialog("Discard your changes to this file?",isPresented:$confirmDiscard,titleVisibility:.visible) {
            Button("Discard Changes",role:.destructive) { text = saved; dismiss() }
        }
        .alert("This file changed or was removed",isPresented:$conflict) {
            Button("Keep My Version",role:.destructive) { save(force:true) }
            Button("Use the File’s Version") { Task { await load() } }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Keep your version to replace or recreate the file, or reload the version on disk.") }
        .alert("File Unavailable",isPresented:Binding(get:{ loaded && problem != nil },set:{ if !$0 { problem = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:problem ?? "") }
    }

    private var statusBar: some View {
        let (line,column) = position()
        return HStack(spacing:PocketSpacing.small) {
            if readOnly { Label("Read Only",systemImage:"lock").labelStyle(.titleAndIcon) }
            else if dirty { Label("Edited",systemImage:"circle.fill").labelStyle(.titleAndIcon).foregroundStyle(.tint) }
            Spacer(minLength:0)
            Text("Line \(line), Column \(column)").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal,PocketSpacing.page).padding(.vertical,6)
        .background(.bar)
    }

    private func position() -> (Int,Int) {
        let ns = text as NSString
        let location = min(selection.location,ns.length)
        let before = ns.substring(to:location)
        let line = before.reduce(into:1) { count,character in if character == "\n" { count += 1 } }
        let column = location - ((before as NSString).range(of:"\n",options:.backwards).location == NSNotFound ? 0 : (before as NSString).range(of:"\n",options:.backwards).location + 1) + 1
        return (line,column)
    }

    /// The selection (or the whole short file) with its path and line numbers, ready for a message to Pi.
    private func question() -> String {
        let ns = text as NSString
        let range = selection.length > 0 ? selection : NSRange(location:0,length:min(ns.length,4000))
        let snippet = ns.substring(with:range)
        let first = ns.substring(to:range.location).filter { $0 == "\n" }.count + 1
        let last = first + snippet.filter { $0 == "\n" }.count
        let fence = snippet.contains("```") ? "~~~~" : "```"
        let lines = first == last ? "line \(first)" : "lines \(first)–\(last)"
        return "In `\(piPath)`, \(lines):\n\(fence)\(url.pathExtension)\n\(snippet)\n\(fence)\n"
    }

    private func load(ifClean:Bool = false) async {
        guard !ifClean || !dirty else { return }
        let request = UUID()
        loadID = request
        let original = text
        let file = url
        let result = await Task.detached(priority:.userInitiated) { () -> Result<(String,Bool),Error> in
            Result {
                let values = try file.resourceValues(forKeys:[.fileSizeKey,.isWritableKey])
                guard (values.fileSize ?? 0) <= 2_000_000 else { throw PocketError(String(localized:"This file is larger than 2 MB. Open it in another app.")) }
                let data = try Data(contentsOf:file)
                guard let string = String(data:data,encoding:.utf8) else { throw PocketError(String(localized:"This isn’t a UTF-8 text file.")) }
                return (string,values.isWritable ?? true)
            }
        }.value
        guard !Task.isCancelled, loadID == request else { return }
        switch result {
        case .success(let (string,writable)):
            guard text.utf8.elementsEqual(original.utf8) else {
                if !string.utf8.elementsEqual(saved.utf8) { conflict = true }
                return
            }
            text = string; saved = string; readOnly = !writable; problem = nil; loaded = true
        case .failure(let error):
            problem = error.localizedDescription
        }
    }

    private func save(force: Bool) {
        loadID = UUID()
        let baseline = Data(saved.utf8)
        let contents = Data(text.utf8)
        var changed = false
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&coordination) { target in
            // Compare inside the coordinated write. A replacement may have an
            // identical or older timestamp, and a deleted file needs consent too.
            if !force {
                guard let size = try? target.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                      size == baseline.count, (try? Data(contentsOf:target)) == baseline else {
                    changed = true
                    return
                }
            }
            do { try contents.write(to:target,options:.atomic) } catch { failure = error }
        }
        if changed || (!force && !FileManager.default.fileExists(atPath:url.path)) { conflict = true; return }
        if let error = failure ?? coordination.map({ $0 as Error }) { problem = error.localizedDescription; return }
        saved = text
        if Haptics.enabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }
}

@MainActor final class CodeEditorHandle {
    weak var textView: UITextView?
    func find() {
        guard let textView else { return }
        textView.becomeFirstResponder()
        textView.findInteraction?.presentFindNavigator(showingReplace:textView.isEditable)
    }
}

private struct CodeTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    let language: SyntaxPalette.Language?
    let editable: Bool
    let handle: CodeEditorHandle
    private static var font: UIFont {
        UIFontMetrics(forTextStyle:.body).scaledFont(for:.monospacedSystemFont(ofSize:14,weight:.regular))
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.adjustsFontForContentSizeCategory = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.isFindInteractionEnabled = true
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top:12,left:12,bottom:12,right:12)
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "code-editor"
        view.text = text
        SyntaxPalette.apply(language,to:view.textStorage,font:Self.font)
        handle.textView = view
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.owner = self
        view.isEditable = editable
        handle.textView = view
        // Only replace the text when it changed from outside (load, revert), so the caret and undo stay put while typing.
        if !(view.text ?? "").utf8.elementsEqual(text.utf8) {
            view.text = text
            SyntaxPalette.apply(language,to:view.textStorage,font:Self.font)
        }
    }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var owner: CodeTextView
        private var pending: DispatchWorkItem?
        init(_ owner: CodeTextView) { self.owner = owner }
        func textViewDidChange(_ view: UITextView) {
            owner.text = view.text
            // Recolour shortly after typing pauses, keeping the caret where it is.
            pending?.cancel()
            let work = DispatchWorkItem { [weak view, owner] in
                guard let view else { return }
                let caret = view.selectedRange
                SyntaxPalette.apply(owner.language,to:view.textStorage,font:CodeTextView.font)
                view.selectedRange = caret
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.25,execute:work)
        }
        func textViewDidChangeSelection(_ view: UITextView) {
            if owner.selection != view.selectedRange { owner.selection = view.selectedRange }
        }
        // Tab inserts spaces rather than moving focus away from the editor.
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\t" else { return true }
            view.insertText("    ")
            return false
        }
    }
}
