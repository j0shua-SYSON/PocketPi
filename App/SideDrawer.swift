import SwiftUI
import UIKit

/// A drawer that sits under the content on the leading side. Opening it pushes the content aside, leaving a
/// dimmed strip to tap or drag closed. It follows the finger, and a swipe from the leading edge opens it.
struct SideDrawer<Drawer: View, Content: View>: View {
    @Binding var isOpen: Bool
    /// Whether a swipe from the leading screen edge may open the drawer (off where the edge belongs to the page).
    var edgeSwipe = true
    @ViewBuilder var drawer: () -> Drawer
    @ViewBuilder var content: () -> Content
    @State private var drag: CGFloat = 0
    /// While a finger moves the drawer it follows exactly; the spring only plays on release or a button press.
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    private var spring: Animation {
        reduceMotion ? .easeOut(duration:0.18) : .interpolatingSpring(mass:1,stiffness:260,damping:30)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = Self.drawerWidth(for:proxy.size.width)
            let offset = min(max((isOpen ? width : 0) + drag,0),width)
            let progress = width > 0 ? offset / width : 0
            // Offsets aren't mirrored for right-to-left layouts, so flip them here.
            let sign:CGFloat = direction == .rightToLeft ? -1 : 1
            let insets = proxy.safeAreaInsets
            // Only the drawer's own movement animates, so a chat opening underneath doesn't animate with it.
            let motion:Animation? = dragging ? nil : spring
            ZStack(alignment:.leading) {
                drawer()
                    // The container fills the screen; the drawer keeps clear of the status bar, home indicator and keyboard.
                    .safeAreaPadding(EdgeInsets(top:insets.top,leading:sign > 0 ? insets.leading : 0,bottom:insets.bottom,trailing:sign > 0 ? 0 : insets.trailing))
                    .frame(width:width,height:proxy.size.height)
                    .animation(motion) { view in
                        // A little parallax: the list drifts into place as the content slides away.
                        view.offset(x:reduceMotion ? 0 : sign * (offset - width) * 0.18)
                            .opacity(reduceMotion ? (progress > 0 ? 1 : 0) : 0.4 + 0.6 * progress)
                    }
                    .accessibilityHidden(!isOpen)
                    .accessibilityAction(.escape) { setOpen(false) }
                content()
                    .frame(width:proxy.size.width,height:proxy.size.height)
                    .accessibilityHidden(isOpen)
                    .overlay {
                        // The visible strip of content: dimmed, and tapping or dragging it closes the drawer.
                        Color.black
                            .animation(motion) { $0.opacity(0.32 * progress) }
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .allowsHitTesting(isOpen)
                            .onTapGesture { setOpen(false) }
                            .gesture(closeDrag(width:width,sign:sign))
                            .accessibilityHidden(true)
                    }
                    .animation(motion) { view in
                        view.clipShape(RoundedRectangle(cornerRadius:progress > 0 ? 18 * min(1,progress * 3) : 0,style:.continuous))
                            // No blur at all while closed, so scrolling and streaming output pay nothing for it.
                            .shadow(color:.black.opacity(0.28 * progress),radius:progress > 0 ? 18 : 0,x:progress > 0 ? -4 : 0)
                            .offset(x:sign * offset)
                    }
                    .modifier(EdgeOpenGesture(enabled:edgeSwipe && !isOpen,width:width,changed:{ translation in
                        dragging = true
                        drag = max(0,sign * translation)
                    },ended:{ translation,velocity in
                        finish(open:sign * (translation + velocity * 0.15) > width * 0.4)
                    }))
            }
        }
        // Tab and navigation containers inside lay out their own bars, safe areas and keyboard.
        .ignoresSafeArea()
        .sensoryFeedback(.impact(weight:.light,intensity:0.6),trigger:isOpen)
    }

    /// About 85% of a phone's width, capped so the strip of content stays generous on larger screens.
    static func drawerWidth(for total:CGFloat) -> CGFloat { min(total * 0.85,380) }

    private func closeDrag(width:CGFloat,sign:CGFloat) -> some Gesture {
        DragGesture(minimumDistance:8,coordinateSpace:.global)
            .onChanged { value in
                dragging = true
                drag = min(0,sign * value.translation.width)
            }
            .onEnded { value in
                let moved = sign * value.translation.width, predicted = sign * value.predictedEndTranslation.width
                finish(open:!(moved < -width * 0.3 || predicted < -width * 0.5))
            }
    }

    private func finish(open:Bool) {
        dragging = false
        isOpen = open
        drag = 0
    }

    private func setOpen(_ open:Bool) {
        dragging = false
        isOpen = open; drag = 0
    }
}

/// A swipe from the leading screen edge. UIKit's edge recognizer doesn't take taps or scrolling away from the
/// content; on iOS 17 a narrow invisible strip stands in for it.
private struct EdgeOpenGesture: ViewModifier {
    let enabled: Bool
    let width: CGFloat
    let changed: (CGFloat) -> Void
    let ended: (_ translation:CGFloat,_ velocity:CGFloat) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(EdgePan(enabled:enabled,changed:changed,ended:ended))
        } else {
            content.overlay(alignment:.leading) {
                if enabled {
                    Color.clear.frame(width:14).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:6,coordinateSpace:.global)
                            .onChanged { changed($0.translation.width) }
                            .onEnded { ended($0.translation.width,($0.predictedEndTranslation.width - $0.translation.width) * 4) })
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

@available(iOS 18, *)
private struct EdgePan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat) -> Void
    let ended: (CGFloat,CGFloat) -> Void
    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = UIView.userInterfaceLayoutDirection(for:.unspecified) == .rightToLeft ? .right : .left
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in:recognizer.view).x
        switch recognizer.state {
        case .began, .changed: changed(translation)
        case .ended: ended(translation,recognizer.velocity(in:recognizer.view).x)
        case .cancelled, .failed: ended(0,0)
        default: break
        }
    }
}
