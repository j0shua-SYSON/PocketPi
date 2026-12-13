import UIKit
import UniformTypeIdentifiers

final class ShareController:UIViewController {
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style:.medium)
    private let done = UIButton(type:.system)
    private var task:Task<Void,Never>?
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = "Adding to PocketPi…"; status.textAlignment = .center; status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle:.body); status.adjustsFontForContentSizeCategory = true
        done.setTitle("Cancel",for:.normal); done.addAction(UIAction { [weak self] _ in
            self?.task?.cancel(); self?.extensionContext?.completeRequest(returningItems:nil)
        },for:.touchUpInside)
        done.titleLabel?.font = .preferredFont(forTextStyle:.headline)
        done.titleLabel?.adjustsFontForContentSizeCategory = true
        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews:[spinner,status])
        stack.axis = .vertical
        stack.spacing = 12
        for item in [scroll,done] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let margins = view.layoutMarginsGuide
        let content = scroll.contentLayoutGuide
        let frame = scroll.frameLayoutGuide
        let fit = content.heightAnchor.constraint(equalTo:frame.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo:margins.topAnchor),
            scroll.leadingAnchor.constraint(equalTo:margins.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:margins.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:done.topAnchor,constant:-8),
            done.leadingAnchor.constraint(equalTo:margins.leadingAnchor),
            done.trailingAnchor.constraint(equalTo:margins.trailingAnchor),
            done.bottomAnchor.constraint(equalTo:margins.bottomAnchor),
            done.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            content.widthAnchor.constraint(equalTo:frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo:frame.heightAnchor),fit,
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo:content.topAnchor,constant:12)
        ])
        spinner.startAnimating()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        task = Task {
            do {
                try await Self.stage(providers)
                self.extensionContext?.completeRequest(returningItems:nil)
            } catch {
                if Task.isCancelled { return }
                spinner.stopAnimating(); status.text = error.localizedDescription; done.setTitle("Done",for:.normal)
                UIAccessibility.post(notification:.layoutChanged,argument:status)
            }
        }
    }
    private static func stage(_ items:[NSItemProvider]) async throws {
        let fm = FileManager.default, inbox = try ShareInbox.directory()
        let id = UUID().uuidString
        let stage = inbox.appendingPathComponent("." + id,isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:stage) }
        var texts = [String](), files = [String]()
        for (index,item) in items.enumerated() {
            try Task.checkCancellation()
            if item.hasItemConformingToTypeIdentifier(UTType.url.identifier) && !item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let url = try await item.loadItem(forTypeIdentifier:UTType.url.identifier,options:nil) as? URL { texts.append(url.absoluteString); continue }
            }
            if item.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), !item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let text = try await item.loadItem(forTypeIdentifier:UTType.plainText.identifier,options:nil) as? String { texts.append(text); continue }
            let identifier = item.registeredTypeIdentifiers.first(where:{ UTType($0)?.conforms(to:.data) == true && UTType($0)?.conforms(to:.url) != true })
            let directory = stage.appendingPathComponent(String(index),isDirectory:true)
            try fm.createDirectory(at:directory,withIntermediateDirectories:false)
            if identifier == nil, item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let url = try await item.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) as? URL, url.isFileURL {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var error:NSError?, result:Result<String,Error>?
                NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { source in
                    result = Result {
                        let info = try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                        guard info.isRegularFile == true, info.isSymbolicLink == false else { throw CocoaError(.fileReadUnsupportedScheme) }
                        try fm.copyItem(at:source,to:directory.appendingPathComponent(source.lastPathComponent))
                        return String(index) + "/" + source.lastPathComponent
                    }
                }
                if let error { throw error }
                guard let result else { throw CocoaError(.fileReadUnknown) }
                files.append(try result.get())
                continue
            }
            guard let identifier else { throw CocoaError(.fileReadUnsupportedScheme) }
            let name:String = try await withCheckedThrowingContinuation { continuation in
                item.loadFileRepresentation(forTypeIdentifier:identifier) { url,error in
                    continuation.resume(with:Result {
                        if let error { throw error }
                        guard let url, try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else { throw CocoaError(.fileReadUnknown) }
                        var name = (item.suggestedName ?? url.lastPathComponent as String) as NSString
                        if name.pathExtension.isEmpty, !url.pathExtension.isEmpty { name = (name as String + "." + url.pathExtension) as NSString }
                        let leaf = name.lastPathComponent
                        guard !["",".","..","/"].contains(leaf), (try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).isRegularFile == true else { throw CocoaError(.fileReadInvalidFileName) }
                        try fm.copyItem(at:url,to:directory.appendingPathComponent(leaf))
                        return String(index) + "/" + leaf
                    })
                }
            }
            files.append(name)
        }
        try Task.checkCancellation()
        guard !texts.isEmpty || !files.isEmpty else { throw CocoaError(.fileReadUnknown) }
        try JSONEncoder().encode(ShareInbox(text:texts,files:files)).write(to:stage.appendingPathComponent("manifest.json"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        try fm.moveItem(at:stage,to:inbox.appendingPathComponent(id,isDirectory:true))
    }
}
