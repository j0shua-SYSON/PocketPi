import SwiftUI
import UIKit

/// A scene-owned presenter lets an extension ask for input while another sheet is open.
struct RuntimePresenter:UIViewRepresentable {
    let book:Notebook
    let dialog:Dialog?
    let issue:Notebook.Issue?
    let chatVisible:Bool

    final class Anchor:UIView {
        var attached:(() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { attached?() } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context:Context) -> Anchor { Anchor(frame:.zero) }
    func updateUIView(_ view:Anchor,context:Context) {
        let coordinator = context.coordinator
        view.attached = { [weak view] in
            guard let view else { return }
            DispatchQueue.main.async { coordinator.show(self,in:view) }
        }
        view.attached?()
    }
    static func dismantleUIView(_ view:Anchor,coordinator:Coordinator) {
        view.attached = nil
        coordinator.close()
    }
    @MainActor final class Coordinator {
        private var overlay:UIWindow?
        private weak var previous:UIWindow?
        private var current:String?
        func close() {
            overlay?.isHidden = true
            overlay = nil; current = nil
            if let previous,!previous.isHidden { previous.makeKey() }
            previous = nil
        }
        func show(_ presentation:RuntimePresenter,in anchor:Anchor) {
            guard let host = anchor.window,let scene = host.windowScene else { close(); return }
            let request = presentation.dialog
            let issue = presentation.issue
            if let request,request.isFileApproval,presentation.chatVisible,host.rootViewController?.presentedViewController == nil { close(); return }
            let identity = request.map { "request." + $0.id } ?? issue.map { "issue." + $0.id.uuidString }
            guard current != identity else { return }
            close()
            guard let identity else { return }
            current = identity; previous = host
            let window = UIWindow(windowScene:scene)
            window.windowLevel = .alert
            let root = UIViewController()
            root.view.backgroundColor = .clear
            window.rootViewController = root
            overlay = window; window.makeKeyAndVisible()
            let controller:UIViewController
            let book = presentation.book
            if let request, ["select","editor"].contains(request.method) {
                let form = UIHostingController(rootView:ExtensionForm(request:request,book:book))
                form.modalPresentationStyle = .formSheet
                form.isModalInPresentation = true
                form.preferredContentSize = CGSize(width:500,height:520)
                controller = form
            } else if let request {
                let alert = UIAlertController(title:request.title,message:request.message.isEmpty ? nil : request.message,preferredStyle:.alert)
                if request.method == "input" {
                    alert.addTextField { field in field.placeholder = request.placeholder; field.text = request.prefill; field.returnKeyType = .done }
                }
                let cancel = request.isFileApproval ? String(localized:"Deny") : String(localized:"Cancel")
                alert.addAction(UIAlertAction(title:cancel,style:.cancel) { _ in
                    book.reply(request,request.isFileApproval ? ["confirmed":false] : ["cancelled":true])
                })
                let title = request.method == "input" ? String(localized:"Done") : request.isFileApproval ? String(localized:"Allow") : String(localized:"Continue")
                let action = UIAlertAction(title:title,style:.default) { [weak alert] _ in
                    book.reply(request,request.method == "input" ? ["value":alert?.textFields?.first?.text ?? ""] : ["confirmed":true])
                }
                alert.addAction(action)
                if !request.isFileApproval { alert.preferredAction = action }
                controller = alert
            } else if let issue, let detail = issue.detail {
                let form = UIHostingController(rootView:NavigationStack {
                    Form {
                        Text(verbatim:issue.message)
                        ErrorDetails(detail:detail)
                    }.navigationTitle(issue.title).navigationBarTitleDisplayMode(.inline)
                     .toolbar { ToolbarItem(placement:.confirmationAction) { SheetClose { if book.currentIssue?.id == issue.id { book.problem = nil } } } }
                })
                form.modalPresentationStyle = .formSheet
                form.isModalInPresentation = true
                form.preferredContentSize = CGSize(width:480,height:360)
                controller = form
            } else if let issue {
                let alert = UIAlertController(title:issue.title,message:issue.message,preferredStyle:.alert)
                alert.addAction(UIAlertAction(title:String(localized:"OK"),style:.default) { _ in
                    if book.currentIssue?.id == issue.id { book.problem = nil }
                })
                controller = alert
            } else { close(); return }
            root.present(controller,animated:!UIAccessibility.isReduceMotionEnabled)
        }
    }
}
private struct ExtensionForm:View {
    let request:Dialog
    let book:Notebook
    @State private var answer:String
    @FocusState private var editing:Bool
    init(request:Dialog,book:Notebook) {
        self.request = request; self.book = book; _answer = State(initialValue:request.prefill)
    }
    var body:some View {
        NavigationStack {
            Form {
                if !request.message.isEmpty { Text(verbatim:request.message) }
                if request.method == "select" {
                    ForEach(Array(request.options.enumerated()),id:\.offset) { _,option in
                        Button(option) { book.reply(request,["value":option]) }
                    }
                } else {
                    TextEditor(text:$answer).focused($editing).frame(minHeight:180)
                        .accessibilityLabel(request.placeholder.isEmpty ? request.title : request.placeholder)
                }
            }
            .navigationTitle(request.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") { book.reply(request,["cancelled":true]) }.keyboardShortcut(.cancelAction)
                }
                if request.method == "editor" {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Done") { book.reply(request,["value":answer]) }.keyboardShortcut(.return,modifiers:.command)
                    }
                }
            }.onAppear { editing = request.method == "editor" }
        }
    }
}
