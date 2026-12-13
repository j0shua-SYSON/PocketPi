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
/// Share one canvas color across the chat, drawer, safe areas and transitions.
enum PocketBackground {
    static let ui = UIColor { (traits:UITraitCollection) -> UIColor in
        traits.userInterfaceStyle == .dark ? .black : .systemBackground
    }
    static let color = Color(uiColor:ui)
    /// A panel one step above the background.
    static let raised = Color(uiColor:.secondarySystemBackground)
}
struct PocketRow:View {
    let title:String
    let detail:String
    var body:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.tight) {
            Text(verbatim:title).font(.body).foregroundStyle(Color.primary)
            if !detail.isEmpty { Text(verbatim:detail).font(.subheadline).foregroundStyle(Color.secondary).adaptiveLines(2) }
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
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
            .transition(.opacity)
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
        // Keep the editor, prompt and trailing buttons out of the Menu’s
        // presentation source. Only the backdrop layer is the large glass shape.
        if #available(iOS 26,*) {
            self.background {
                shape.fill(.clear).glassEffect(.regular,in:shape)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }.containerShape(shape)
        }
        else { self.background { shape.fill(background).shadow(color:.black.opacity(0.09),radius:4,y:2) } }
    }
}

struct IssueLabel:View {
    let text:String
    var warning:Bool = false
    init(_ text:String,warning:Bool = false) { self.text = text; self.warning = warning }
    var body:some View {
        Label { Text(verbatim:text).foregroundStyle(.primary) } icon: {
            StatusIcon(warning ? .warning : .failure)
        }.accessibilityElement(children:.combine)
    }
}

// MARK: - Interface rules
//
// Every screen follows these, so PocketPi feels like one app:
// • Sheets that show something close with `SheetClose` at the top right (`.topBarTrailing`).
// • Sheets that edit or create something put their dismiss at the top left (`.cancellationAction`): "Cancel"
//   while closing would lose something, `SheetClose` once it wouldn't; and their verb (Save, Add, Create, Run,
//   Start) at the top right (`.confirmationAction`), disabled until it can work, replaced by a spinner while
//   it does.
// • Every navigation title is inline.
// • Rows in a List take their height from the List (44 points minimum plus its insets); never add a minimum
//   height or vertical padding inside a row. Controls outside lists keep a 44-point hit target. Pickers and
//   search lists with many short sections use `.listSectionSpacing(.compact)`; a footnote goes in the footer of
//   the section it explains, never in an empty section of its own.
// • Labels, buttons, toggles, pickers, section headers and titles use title case; confirmation and alert
//   titles are sentence-case questions ("Delete this chat?"); footers and messages are full sentences.
// • Swipe actions are buttons with a red tint, not `role: .destructive` (which removes the row before a
//   confirmation is answered): "Delete" with a trash can destroys something, "Remove" with a minus takes it out
//   of a list. Deleting chats, secrets, keys, folders, providers or many things at once asks first.
// • Outcomes use `StatusIcon`/`StatusLabel`, problems `IssueLabel`, line counts `DiffCounts`, empty sections
//   `PlaceholderRow`, loading lists `LoadingRow`, copying `CopyButton`, and spacing, corners and fills the
//   Pocket tokens above. Code, paths and commands are `.body.monospaced()` as a row's title or in a field,
//   `.callout.monospaced()` as a row's value, and `.caption.monospaced()` when secondary; logs, scripts and command
//   output are `.footnote.monospaced()`. Changed files use `ChangedFileLabel`.

/// How something turned out.
enum PocketStatus { case success, warning, failure, running, waiting }

/// The one symbol and colour for each outcome, everywhere.
struct StatusIcon:View {
    let status:PocketStatus
    init(_ status:PocketStatus) { self.status = status }
    var body:some View {
        switch status {
        case .running: ProgressView().controlSize(.small).accessibilityHidden(true)
        case .success: Image(systemName:"checkmark.circle.fill").foregroundStyle(Color(uiColor:.systemGreen)).accessibilityHidden(true)
        case .warning: Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(Color(uiColor:.systemOrange)).accessibilityHidden(true)
        case .failure: Image(systemName:"exclamationmark.circle.fill").foregroundStyle(Color(uiColor:.systemRed)).accessibilityHidden(true)
        case .waiting: Image(systemName:"clock").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

/// An outcome with its text, such as "3 passed" or "Merged".
struct StatusLabel:View {
    let text:String
    let status:PocketStatus
    init(_ text:String,status:PocketStatus) { self.text = text; self.status = status }
    var body:some View {
        Label { Text(verbatim:text).foregroundStyle(.primary) } icon: { StatusIcon(status) }
            .accessibilityElement(children:.combine)
    }
}

/// Lines added and removed, as "+12 −3".
struct DiffCounts:View {
    let added:Int
    let removed:Int
    var body:some View {
        HStack(spacing:PocketSpacing.small) {
            Text(verbatim:"+\(added)").foregroundStyle(Color(uiColor:.systemGreen))
            Text(verbatim:"−\(removed)").foregroundStyle(Color(uiColor:.systemRed))
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(String(localized:"\(added) lines added, \(removed) removed"))
    }
}

/// The one line in an empty section, such as "No reviews yet."
struct PlaceholderRow:View {
    let text:LocalizedStringKey
    init(_ text:LocalizedStringKey) { self.text = text }
    var body:some View { Text(text).foregroundStyle(.secondary) }
}

/// A list that's still loading: a centred spinner with what's happening, after a short delay.
struct LoadingRow:View {
    let title:LocalizedStringKey
    init(_ title:LocalizedStringKey) { self.title = title }
    var body:some View {
        DelayedProgress(title).frame(maxWidth:.infinity).listRowBackground(Color.clear)
    }
}

/// Copies text with the same symbol, checkmark, haptic and VoiceOver confirmation everywhere.
struct CopyButton:View {
    let title:LocalizedStringKey
    let text:String
    var iconOnly = false
    init(_ title:LocalizedStringKey,text:String,iconOnly:Bool = false) { self.title = title; self.text = text; self.iconOnly = iconOnly }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copies = 0
    @State private var showsCheck = false
    var body:some View {
        let button = Button {
            UIPasteboard.general.string = text
            copies += 1
            PocketFeedback.announce(String(localized:"Copied"))
            withAnimation(reduceMotion ? nil : .snappy(duration:0.2)) { showsCheck = true }
        } label: {
            Label(title,systemImage:showsCheck ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
        }
        .haptic(.success,trigger:copies)
        .task(id:copies) {
            guard copies > 0 && showsCheck else { return }
            do { try await Task.sleep(for:.seconds(1.5)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration:0.2)) { showsCheck = false }
        }
        if iconOnly { button.labelStyle(.iconOnly) } else { button }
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

/// Use the current window, including a Stage Manager window or split view.
/// Size class alone does not guarantee space for a second readable column.
enum WorkspaceLayout {
    static func columns(width:CGFloat, height:CGFloat, minimum:CGFloat, largeText:Bool) -> Bool {
        !largeText && width >= minimum && height >= 320
    }
    // Account for the sidebar toggle, Chat, history, reload and the page menu.
    static func browserToolbar(width:CGFloat,largeText:Bool) -> Bool {
        !largeText && (width == 0 || width >= 590)
    }
    static func pickerWidth(window:CGFloat) -> CGFloat {
        min(480,max(280,min(window - 52,max(380,window * 0.39))))
    }
}

extension View {
    /// Keep the presenter stable across resizes. The content adapts to its own bounds.
    @ViewBuilder func workspaceSheet<Panel:View>(isPresented:Binding<Bool>,onDismiss:(()->Void)? = nil,
                                                @ViewBuilder content:@escaping ()->Panel) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(isPresented:isPresented,onDismiss:onDismiss,content:content)
        } else {
            sheet(isPresented:isPresented,onDismiss:onDismiss,content:content)
        }
    }
    @ViewBuilder func workspaceSheet<Item:Identifiable,Panel:View>(item:Binding<Item?>,onDismiss:(()->Void)? = nil,
                                                                 @ViewBuilder content:@escaping (Item)->Panel) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            fullScreenCover(item:item,onDismiss:onDismiss,content:content)
        } else {
            sheet(item:item,onDismiss:onDismiss,content:content)
        }
    }
}
