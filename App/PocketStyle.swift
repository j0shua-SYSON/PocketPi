import SwiftUI
import Accessibility

enum PocketSpacing {
    static let tight:CGFloat = 4, small:CGFloat = 8, control:CGFloat = 12, section:CGFloat = 16, page:CGFloat = 20
}
enum PocketCorner {
    static let thumbnail:CGFloat = 8, control:CGFloat = 12, panel:CGFloat = 24
}
enum PocketFill {
    static let inset = Color(uiColor:.tertiarySystemFill), selected = Color(uiColor:.secondarySystemFill)
}
struct PocketRow:View {
    let title:String
    let detail:String
    var body:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.tight) {
            Text(verbatim:title).font(.body).foregroundStyle(Color.primary)
            if !detail.isEmpty { Text(verbatim:detail).font(.subheadline).foregroundStyle(Color.secondary).adaptiveLines(2) }
        }.frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
    }
}
private struct AdaptiveLines:ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    let limit:Int
    func body(content:Content) -> some View { content.lineLimit(size.isAccessibilitySize ? nil : limit) }
}
extension View {
    func pocketIconTarget() -> some View {
        dynamicTypeSize(...DynamicTypeSize.accessibility1).frame(minWidth:44,minHeight:44).contentShape(Rectangle()).accessibilityShowsLargeContentViewer()
    }
    func adaptiveLines(_ limit:Int) -> some View { modifier(AdaptiveLines(limit:limit)) }
}
struct SheetClose:View {
    let action:() -> Void
    var body:some View {
        Group {
            if #available(iOS 26,*) { Button(role:.close,action:action) }
            else { Button("Done",action:action) }
        }.accessibilityIdentifier("close-sheet").keyboardShortcut(.cancelAction)
    }
}
struct NoticeLayout<Content:View>:View {
    @Environment(\.dynamicTypeSize) private var size
    @ViewBuilder let content:() -> Content
    var body:some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:PocketSpacing.small)) : AnyLayout(HStackLayout(spacing:PocketSpacing.small))
        layout { content() }
    }
}
extension Animation {
    static func pocketLayout(_ reduceMotion:Bool) -> Animation { reduceMotion ? .easeOut(duration:0.12) : .snappy(duration:0.22) }
}

struct PocketPress:ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.pocketLayout(reduceMotion),value:configuration.isPressed)
            .hoverEffect(.highlight)
    }
}

extension View {
    /// A full-width strip pinned under the navigation bar: offline, restarting, approvals, notices and failures.
    func noticeBanner(vertical:CGFloat = 10) -> some View {
        frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,PocketSpacing.section).padding(.vertical,vertical)
            .background(.bar)
            .overlay(alignment:.bottom) { Divider() }
            .transition(.move(edge:.top).combined(with:.opacity))
    }
    /// A small round control that floats over content, such as "Jump to latest".
    @ViewBuilder func pocketFloatingCircle() -> some View {
        if #available(iOS 26,*) { glassEffect(.regular,in:Circle()) }
        else {
            background(.regularMaterial,in:Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
                .shadow(color:.black.opacity(0.12),radius:6,y:2)
        }
    }
    @ViewBuilder func pocketSurface(background:Color) -> some View {
        let shape = RoundedRectangle(cornerRadius:PocketCorner.panel,style:.continuous)
        if #available(iOS 26,*) { glassEffect(.regular,in:shape).containerShape(shape) }
        else { self.background { shape.fill(background).shadow(color:.black.opacity(0.09),radius:4,y:2) } }
    }
}

struct IssueLabel:View {
    let text:String
    var warning:Bool = false
    init(_ text:String,warning:Bool = false) { self.text = text; self.warning = warning }
    var body:some View {
        Label { Text(verbatim:text).foregroundStyle(.primary) } icon: {
            Image(systemName:warning ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill").foregroundStyle(warning ? Color(uiColor:.systemOrange) : Color(uiColor:.systemRed))
        }.accessibilityElement(children:.combine)
    }
}

enum PocketFeedback {
    @MainActor static func announce(_ text:String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        var announcement = AttributedString(text)
        announcement.accessibilitySpeechAnnouncementPriority = .low
        AccessibilityNotification.Announcement(announcement).post()
    }
}

struct DelayedProgress:View {
    private let label:Text
    var inline:Bool = false
    @State private var visible = false
    init(_ title:LocalizedStringKey,inline:Bool = false) { label = Text(title); self.inline = inline }
    init(verbatim:String,inline:Bool = false) { label = Text(verbatim:verbatim); self.inline = inline }
    var body:some View {
        ZStack {
            // Inline progress keeps its label on screen and delays only the spinner, so a pending row never
            // shows a lone button, and a banner around it never appears empty.
            if inline {
                HStack(spacing:PocketSpacing.small) {
                    ProgressView().controlSize(.small).opacity(visible ? 1 : 0)
                    label
                }.accessibilityElement(children:.combine)
            } else if visible { ProgressView { label }.multilineTextAlignment(.center).frame(maxWidth:.infinity).transition(.opacity) }
        }.task {
            do { try await Task.sleep(for:.milliseconds(300)); withAnimation(.easeOut(duration:0.12)) { visible = true } } catch {}
        }
    }
}

struct DelayedCaption:View {
    let text:String
    @State private var visible = false
    init(_ text:String) { self.text = text }
    var body:some View {
        Group { if visible { Text(text).contentTransition(.opacity) } }
            .task {
                do { try await Task.sleep(for:.seconds(1)); withAnimation(.easeOut(duration:0.12)) { visible = true } } catch {}
            }
    }
}

/// Keep UIKit's presentation delegate in the chain so SwiftUI continues to receive dismissals.
private struct DismissAttemptObserver:UIViewControllerRepresentable {
    let blocked:Bool
    let attempt:() -> Void

    final class Observer:UIViewController,UIAdaptivePresentationControllerDelegate {
        weak var presentation:UIPresentationController?
        weak var previous:UIAdaptivePresentationControllerDelegate?
        var attempt:(() -> Void)?
        override func didMove(toParent parent:UIViewController?) { super.didMove(toParent:parent); install() }
        override func viewDidAppear(_ animated:Bool) { super.viewDidAppear(animated); install() }
        func install() {
            guard attempt != nil, viewIfLoaded?.window != nil else { detach(); return }
            var node:UIViewController? = self
            while let current = node {
                if current.presentingViewController != nil, let target = current.presentationController {
                    if target.delegate !== self {
                        detach()
                        previous = target.delegate
                        presentation = target
                        target.delegate = self
                    }
                    return
                }
                node = current.parent
            }
        }
        func detach() {
            if let presentation, presentation.delegate === self { presentation.delegate = previous }
            presentation = nil; previous = nil
        }
        func presentationControllerShouldDismiss(_ presentationController:UIPresentationController) -> Bool {
            attempt == nil && (previous?.presentationControllerShouldDismiss?(presentationController) ?? true)
        }
        func presentationControllerDidAttemptToDismiss(_ presentationController:UIPresentationController) {
            if let attempt { attempt() } else { previous?.presentationControllerDidAttemptToDismiss?(presentationController) }
        }
        override func responds(to selector:Selector!) -> Bool { super.responds(to:selector) || previous?.responds(to:selector) == true }
        override func forwardingTarget(for selector:Selector!) -> Any? {
            if let previous, previous.responds(to:selector) { return previous }
            return super.forwardingTarget(for:selector)
        }
    }
    func makeUIViewController(context:Context) -> Observer { Observer() }
    func updateUIViewController(_ controller:Observer,context:Context) {
        controller.attempt = blocked ? attempt : nil
        DispatchQueue.main.async { controller.install() }
    }
    static func dismantleUIViewController(_ controller:Observer,coordinator:()) { controller.detach() }
}
extension View {
    func onSheetDismissAttempt(while blocked:Bool,perform:@escaping () -> Void) -> some View {
        background { DismissAttemptObserver(blocked:blocked,attempt:perform).frame(width:0,height:0).accessibilityHidden(true) }
    }
}

struct ErrorDetails:View {
    let detail:String
    var body:some View {
        DisclosureGroup("Show Details") {
            VStack(alignment:.leading) {
                Text(verbatim:detail).font(.callout.monospaced()).textSelection(.enabled)
                CopyAction(title:String(localized:"Copy Details")) { UIPasteboard.general.string = detail }
            }
        }
    }
}
