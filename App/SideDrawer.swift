import SwiftUI
import UIKit

/// iPhone's chat list: a drawer under the chat. The chat is a card that slides aside, leaving a 48-point strip to tap
/// or swipe closed. UIKit runs the motion, so a drag never re-renders SwiftUI, and releases and button presses
/// animate on the render server, where a chat opening underneath can't make the spring stutter.
struct SideDrawer<Drawer:View,Content:View>: UIViewControllerRepresentable {
    @Binding var isOpen:Bool
    /// Whether a sideways swipe over the content may open the drawer (off on pages that own horizontal swipes).
    var swipeEnabled:Bool
    /// Child hosting controllers don't inherit this view's environment, so what the hosted views read is passed on.
    let book:Notebook
    let scenePhase:ScenePhase
    let drawer:Drawer
    let content:Content

    init(isOpen:Binding<Bool>,swipeEnabled:Bool,book:Notebook,scenePhase:ScenePhase,
         @ViewBuilder drawer:() -> Drawer,@ViewBuilder content:() -> Content) {
        self._isOpen = isOpen
        self.swipeEnabled = swipeEnabled
        self.book = book
        self.scenePhase = scenePhase
        self.drawer = drawer()
        self.content = content()
    }

    func makeUIViewController(context:Context) -> DrawerController {
        DrawerController(drawer:hosted(drawer),content:hosted(content),open:isOpen)
    }

    func updateUIViewController(_ controller:DrawerController,context:Context) {
        let binding:Binding<Bool> = $isOpen
        controller.report = { (open:Bool) in binding.wrappedValue = open }
        var drawerRoot:DrawerRoot = hosted(drawer)
        drawerRoot.insets = controller.drawerInsets
        controller.drawerHost.rootView = drawerRoot
        controller.contentHost.rootView = hosted(content)
        controller.swipeEnabled = swipeEnabled
        controller.request(open:isOpen)
    }

    private func hosted<V:View>(_ view:V) -> DrawerRoot {
        DrawerRoot(content:AnyView(view),book:book,scenePhase:scenePhase)
    }
}

/// The root of each side's hosting controller, carrying the environment its views read.
struct DrawerRoot:View {
    let content:AnyView
    let book:Notebook
    let scenePhase:ScenePhase
    /// The drawer's safe area, measured on the container (see `DrawerInsets`); nil for the chat side.
    var insets:DrawerInsets? = nil
    var body:some View {
        Group {
            if let insets { DrawerInsetContent(content:content,insets:insets) } else { content }
        }
        .environment(book)
        .environment(\.scenePhase,scenePhase)
    }
}

/// The drawer is scaled while it opens, and UIKit measures a view's safe area through its transform: measured at 95%
/// it comes out about 20 points short at the top, and opening only changes the transform, so that short value stayed.
/// The drawer's hosting controller therefore ignores UIKit's container safe area, and the container, which never
/// moves or scales, passes in the insets.
@MainActor @Observable final class DrawerInsets {
    var value = EdgeInsets()
}

private struct DrawerInsetContent:View {
    let content:AnyView
    let insets:DrawerInsets
    var body:some View { content.safeAreaPadding(insets.value) }
}

/// Holds the drawer and the chat card. One progress value, 0 (closed) to 1 (open), drives every visual: the card's
/// slide, its dimming and hairline, and the drawer's scale and fade. SwiftUI's binding is written only when a gesture
/// lets go; changes SwiftUI makes during a drag wait for the finger to lift.
@MainActor final class DrawerController:UIViewController,UIGestureRecognizerDelegate {
    let drawerHost:UIHostingController<DrawerRoot>
    let contentHost:UIHostingController<DrawerRoot>
    /// The drawer's safe area, measured on this controller's unscaled view.
    let drawerInsets:DrawerInsets
    /// Writes SwiftUI's binding.
    var report:((Bool) -> Void)?
    var swipeEnabled = true { didSet { if swipeEnabled != oldValue { updatePan() } } }

    private static let cornerRadius:CGFloat = 39
    private static let samplesPerSecond:Double = 120

    private let drawerWrap = UIView()
    /// Fades the drawer in by uncovering it, which costs nothing, where fading the drawer itself would composite it offscreen.
    private let veil = UIView()
    private let card = UIView()
    private let dim = UIView()
    private let edge = DrawerEdge()
    private let strip = DrawerStrip()
    private let pan = UIPanGestureRecognizer()
    private let feedback = UIImpactFeedbackGenerator(style:.heavy)

    private var progress:CGFloat
    /// Where the drawer is going, or resting.
    private var target:Bool
    /// What SwiftUI's binding holds, so echoes of our own writes and unrelated updates are ignored.
    private var reported:Bool
    private var restingOpen:Bool
    /// A change SwiftUI made mid-drag; it decides where the drawer goes once the finger lifts.
    private var deferred:Bool?
    private var pendingMove:Bool?
    private var dragging = false
    private var dragOrigin:CGFloat = 0
    private var spring:DrawerSpring?
    private var fading = false
    /// Bumped whenever motion starts or stops, so the completion of an interrupted animation is ignored.
    private var generation = 0
    private var touchedView:UIView?
    private var laidOut = CGSize.zero
    /// Face ID iPhones have rounded screens: the card keeps one radius, invisible while closed. Elsewhere it grows with progress.
    private var fixedCorners = true

    init(drawer:DrawerRoot,content:DrawerRoot,open:Bool) {
        let insets = DrawerInsets()
        drawerInsets = insets
        var root = drawer
        root.insets = insets
        drawerHost = UIHostingController(rootView:root)
        contentHost = UIHostingController(rootView:content)
        progress = open ? 1 : 0
        target = open
        reported = open
        restingOpen = open
        super.init(nibName:nil,bundle:nil)
    }

    required init?(coder:NSCoder) { return nil }

    private var container:DrawerContainerView { view as! DrawerContainerView }
    private var rtl:Bool { view.effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private var sign:CGFloat { rtl ? -1 : 1 }
    private var travel:CGFloat { Self.drawerWidth(for:view.bounds.width) }

    /// How far the chat slides, which is also the drawer's width: it leaves a 48-point strip of chat, and stops at 420
    /// points so a landscape phone or Slide Over keeps a sensible list and most of the chat in view.
    static func drawerWidth(for width:CGFloat) -> CGFloat { max(0,min(width - 48,420)) }

    // MARK: Views

    override func loadView() {
        let container = DrawerContainerView()
        container.escape = { [weak self] in self?.closeByUser() ?? false }
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PocketBackground.ui
        view.clipsToBounds = true
        addChild(drawerHost)
        addChild(contentHost)
        drawerHost.view.backgroundColor = PocketBackground.ui
        // Keyboard avoidance stays with UIKit; the rest of the drawer's safe area comes from `drawerInsets`.
        drawerHost.safeAreaRegions = .keyboard
        contentHost.view.backgroundColor = PocketBackground.ui
        drawerWrap.addSubview(drawerHost.view)
        card.addSubview(contentHost.view)
        for cover in [veil,dim] {
            cover.backgroundColor = PocketBackground.ui
            cover.isUserInteractionEnabled = false
        }
        card.addSubview(dim)
        card.addSubview(edge)
        card.layer.cornerCurve = .continuous
        view.addSubview(drawerWrap)
        view.addSubview(veil)
        view.addSubview(card)
        view.addSubview(strip)
        drawerHost.didMove(toParent:self)
        contentHost.didMove(toParent:self)
        strip.addTarget(self,action:#selector(stripTapped),for:.touchUpInside)
        pan.addTarget(self,action:#selector(panned(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        let traits:[UITrait] = [UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self,UITraitDisplayScale.self]
        _ = registerForTraitChanges(traits,action:#selector(traitsChanged))
        styleEdge()
        apply(progress)
        rest(announce:false)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateDrawerInsets()
    }

    /// The drawer touches the top, bottom and leading edges of the screen, never the trailing one.
    private func updateDrawerInsets() {
        let safe:UIEdgeInsets = view.safeAreaInsets
        let value = EdgeInsets(top:safe.top,leading:rtl ? safe.right : safe.left,bottom:safe.bottom,trailing:0)
        if drawerInsets.value != value { drawerInsets.value = value }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateDrawerInsets()
        let size = view.bounds.size
        let corners = traitCollection.userInterfaceIdiom == .phone && (view.window?.safeAreaInsets.bottom ?? 0) > 0
        guard size != laidOut || corners != fixedCorners else { return }
        laidOut = size
        fixedCorners = corners
        cancelDrag()
        stopMotion()
        layoutViews()
        apply(target ? 1 : 0)
        rest(announce:false)
    }

    override func viewWillTransition(to size:CGSize,with coordinator:UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to:size,with:coordinator)
        cancelDrag()
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        cancelDrag()
    }

    private func layoutViews() {
        let bounds = view.bounds
        let width = travel
        let drawerFrame = CGRect(x:rtl ? bounds.width - width : 0,y:0,width:width,height:bounds.height)
        // The moving views are positioned by bounds and centre: their layers carry transforms. Those are cleared
        // while the views are placed, so the safe areas the two sides lay out with come from the resting geometry;
        // the caller applies the progress again straight after, in the same transaction.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer.transform = CATransform3DIdentity
        drawerWrap.layer.transform = CATransform3DIdentity
        CATransaction.commit()
        place(drawerWrap,drawerFrame)
        drawerHost.view.frame = drawerWrap.bounds
        veil.frame = drawerFrame
        place(card,bounds)
        contentHost.view.frame = card.bounds
        dim.frame = card.bounds
        let band = ceil(Self.cornerRadius * 1.6) + 2
        edge.frame = CGRect(x:rtl ? bounds.width - band : 0,y:0,width:band,height:bounds.height)
        strip.frame = CGRect(x:rtl ? 0 : width,y:0,width:max(0,bounds.width - width),height:bounds.height)
        let corner = radius(at:progress)
        card.layer.cornerRadius = corner
        edge.shape.path = edgePath(radius:corner)
    }

    private func place(_ moving:UIView,_ frame:CGRect) {
        moving.bounds = CGRect(origin:.zero,size:frame.size)
        moving.center = CGPoint(x:frame.midX,y:frame.midY)
    }

    @objc private func traitsChanged() { styleEdge() }

    private func styleEdge() {
        edge.shape.lineWidth = 2 / max(1,traitCollection.displayScale)
        edge.shape.strokeColor = UIColor.separator.resolvedColor(with:traitCollection).cgColor
        edge.shape.path = edgePath(radius:radius(at:progress))
    }

    /// The hairline along the card's rounded leading edge, in the edge view's coordinates.
    private func edgePath(radius:CGFloat) -> CGPath {
        let inset = edge.shape.lineWidth / 2
        let rect = card.bounds.insetBy(dx:inset,dy:inset).offsetBy(dx:-edge.frame.minX,dy:0)
        return UIBezierPath(roundedRect:rect,cornerRadius:max(0,radius - inset)).cgPath
    }

    private func radius(at value:CGFloat) -> CGFloat { fixedCorners ? Self.cornerRadius : Self.cornerRadius * value }

    // MARK: Appearance at a progress

    private struct Appearance {
        var card:CATransform3D
        var drawer:CATransform3D
        var dim:Float
        var veil:Float
        var edge:Float
        var radius:CGFloat
    }

    private func appearance(at value:CGFloat) -> Appearance {
        // The card slides; the drawer settles from 95% scale. Reduce Motion keeps the drawer still.
        let scale:CGFloat = UIAccessibility.isReduceMotionEnabled ? 1 : 0.95 + 0.05 * value
        let covered:CGFloat = 1 - value
        return Appearance(card:CATransform3DMakeTranslation(sign * value * travel,0,0),
                          drawer:CATransform3DMakeScale(scale,scale,1),
                          dim:Float(0.65 * value),
                          veil:Float(covered * covered),
                          edge:Float(value),
                          radius:radius(at:value))
    }

    private func apply(_ value:CGFloat) {
        progress = value
        let look = appearance(at:value)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer.transform = look.card
        drawerWrap.layer.transform = look.drawer
        dim.layer.opacity = look.dim
        veil.layer.opacity = look.veil
        edge.layer.opacity = look.edge
        if !fixedCorners {
            card.layer.cornerRadius = look.radius
            edge.shape.path = edgePath(radius:look.radius)
        }
        CATransaction.commit()
    }

    // MARK: States

    /// What a moving drawer needs: the list drawn, the chat clipped to its card, and taps held until it settles.
    private func beginMotion() {
        drawerWrap.isHidden = false
        card.layer.masksToBounds = true
        card.isUserInteractionEnabled = false
        strip.isHidden = true
        container.absorbsTouches = true
        updatePan()
    }

    /// Settled: closed shows only the chat; open makes the drawer the screen, with the strip as one big Close button.
    private func rest(announce:Bool) {
        let open = target
        container.absorbsTouches = false
        drawerWrap.isHidden = !open
        strip.isHidden = !open
        card.isUserInteractionEnabled = !open
        card.layer.masksToBounds = open
        contentHost.view.accessibilityElementsHidden = open
        let elements:[Any]? = open ? [drawerWrap,strip] : nil
        view.accessibilityElements = elements
        updatePan()
        let changed = open != restingOpen
        restingOpen = open
        if changed {
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        }
        if announce && changed && UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification:.screenChanged,argument:open ? drawerHost.view : nil)
        }
    }

    private func updatePan() {
        pan.isEnabled = swipeEnabled || target || spring != nil || fading || dragging
    }

    // MARK: Requests

    /// SwiftUI's binding changed (a button, choosing a chat, a share arriving, another tab).
    func request(open:Bool) {
        guard open != reported else { return }
        reported = open
        if dragging { deferred = open; return }
        pendingMove = open
        // Start once SwiftUI has finished this update, so the change it carries (a newly chosen chat) is in place first.
        DispatchQueue.main.async { [weak self] in self?.performPendingMove() }
    }

    private func performPendingMove() {
        guard let open = pendingMove else { return }
        pendingMove = nil
        if dragging { deferred = open; return }
        guard isViewLoaded else { target = open; progress = open ? 1 : 0; restingOpen = open; return }
        guard view.window != nil, travel > 0 else {
            stopMotion()
            target = open
            apply(open ? 1 : 0)
            rest(announce:false)
            return
        }
        let goal:CGFloat = open ? 1 : 0
        if open == target && spring == nil && !fading && progress == goal { return }
        // Put away the keyboard on the side being covered; the other side may be raising its own.
        if open { contentHost.view.endEditing(true) } else { drawerHost.view.endEditing(true) }
        contentHost.view.layoutIfNeeded()
        drawerHost.view.layoutIfNeeded()
        let speed = stopMotion()
        settle(open:open,velocity:speed,byGesture:false)
    }

    /// The strip, Escape, or VoiceOver's escape gesture.
    @discardableResult func closeByUser() -> Bool {
        guard target else { return false }
        pendingMove = nil
        drawerHost.view.endEditing(true)
        let speed = stopMotion()
        settle(open:false,velocity:speed,byGesture:false)
        if reported { reported = false; report?(false) }
        return true
    }

    @objc private func stripTapped() { closeByUser() }
    @objc private func escapePressed() { closeByUser() }

    /// The side on screen decides the status bar and home indicator (the Canvas hides them in full screen).
    private var shownSide:UIViewController { restingOpen ? drawerHost : contentHost }
    override var childForStatusBarStyle:UIViewController? { shownSide }
    override var childForStatusBarHidden:UIViewController? { shownSide }
    override var childForHomeIndicatorAutoHidden:UIViewController? { shownSide }
    override var childForScreenEdgesDeferringSystemGestures:UIViewController? { shownSide }

    override var keyCommands:[UIKeyCommand]? {
        guard target else { return super.keyCommands }
        let close = UIKeyCommand(input:UIKeyCommand.inputEscape,modifierFlags:[],action:#selector(escapePressed))
        close.wantsPriorityOverSystemBehavior = true
        return [close]
    }

    // MARK: Motion

    private func settle(open:Bool,velocity:CGFloat,byGesture:Bool) {
        generation += 1
        let token = generation
        // Felt the moment the drawer commits to opening or closing, whether from a swipe, a button or choosing a
        // chat; a swipe let go without a change stays silent.
        if open != restingOpen && view.window != nil && Haptics.enabled {
            feedback.impactOccurred(intensity:open ? 1.0 : 0.9)
        }
        target = open
        beginMotion()
        let goal:CGFloat = open ? 1 : 0
        guard view.window != nil, travel > 0 else {
            apply(goal)
            finish(token)
            return
        }
        if UIAccessibility.isReduceMotionEnabled && !byGesture {
            crossFade(to:goal,token:token)
            return
        }
        var motion = DrawerSpring(from:progress,to:goal,velocity:velocity,byGesture:byGesture)
        let count:Int = max(2,Int((motion.duration * Self.samplesPerSecond).rounded(.up)) + 1)
        var times:[NSNumber] = []
        var cards:[Any] = []
        var drawers:[Any] = []
        var dims:[Any] = []
        var veils:[Any] = []
        var edges:[Any] = []
        var radii:[Any] = []
        var paths:[Any] = []
        for index in 0..<count {
            let fraction:Double = Double(index) / Double(count - 1)
            let look = appearance(at:motion.progress(at:fraction * motion.duration))
            times.append(NSNumber(value:fraction))
            cards.append(NSValue(caTransform3D:look.card))
            drawers.append(NSValue(caTransform3D:look.drawer))
            dims.append(NSNumber(value:look.dim))
            veils.append(NSNumber(value:look.veil))
            edges.append(NSNumber(value:look.edge))
            if !fixedCorners {
                radii.append(NSNumber(value:Double(look.radius)))
                paths.append(edgePath(radius:look.radius))
            }
        }
        motion.start = CACurrentMediaTime()
        spring = motion
        let duration = motion.duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish(token) }
        }
        // The layers hold the end state; the keyframes, sampled from the spring, play on the render server.
        apply(goal)
        add(card.layer,"transform",cards,times,duration)
        add(drawerWrap.layer,"transform",drawers,times,duration)
        add(dim.layer,"opacity",dims,times,duration)
        add(veil.layer,"opacity",veils,times,duration)
        add(edge.layer,"opacity",edges,times,duration)
        if !fixedCorners {
            add(card.layer,"cornerRadius",radii,times,duration)
            add(edge.layer,"path",paths,times,duration)
        }
        CATransaction.commit()
    }

    private func add(_ layer:CALayer,_ keyPath:String,_ values:[Any],_ times:[NSNumber],_ duration:CFTimeInterval) {
        let animation = CAKeyframeAnimation(keyPath:keyPath)
        animation.values = values
        animation.keyTimes = times
        animation.duration = duration
        animation.calculationMode = .linear
        animation.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120)
        layer.add(animation,forKey:"drawer." + keyPath)
    }

    /// Reduce Motion: buttons and choosing a chat cross-fade instead of sliding.
    private func crossFade(to goal:CGFloat,token:Int) {
        fading = true
        UIView.transition(with:view,duration:0.25,options:[.transitionCrossDissolve,.curveEaseInOut],animations:{ [weak self] in
            MainActor.assumeIsolated { self?.apply(goal) }
        },completion:{ [weak self] (_:Bool) in
            MainActor.assumeIsolated { self?.finish(token) }
        })
    }

    private func finish(_ token:Int) {
        guard token == generation else { return }
        spring = nil
        fading = false
        rest(announce:true)
    }

    /// Stops any motion where it is on screen and returns the speed it had, in progress per second.
    @discardableResult private func stopMotion() -> CGFloat {
        generation += 1
        var speed:CGFloat = 0
        if let motion = spring {
            let elapsed = CACurrentMediaTime() - motion.start
            var current = motion.progress(at:elapsed)
            // What's on screen, unless the animation hasn't reached the screen yet.
            if elapsed > 0.02, travel > 0, let shown = card.layer.presentation() {
                current = min(1,max(0,abs(shown.transform.m41) / travel))
            }
            speed = motion.velocity(at:elapsed)
            spring = nil
            removeMotion()
            apply(current)
        }
        if fading {
            fading = false
            view.layer.removeAllAnimations()
        }
        return speed
    }

    private func removeMotion() {
        let layers:[CALayer] = [card.layer,drawerWrap.layer,dim.layer,veil.layer,edge.layer]
        for layer in layers {
            for keyPath in ["transform","opacity","cornerRadius","path"] { layer.removeAnimation(forKey:"drawer." + keyPath) }
        }
    }

    // MARK: Dragging

    @objc private func panned(_ recognizer:UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            beginDrag(recognizer)
        case .changed:
            guard dragging, travel > 0 else { return }
            let moved = recognizer.translation(in:view).x * sign / travel
            apply(min(1,max(0,dragOrigin + moved)))
        case .ended:
            guard dragging else { return }
            let speed = recognizer.velocity(in:view).x * sign
            endDrag(open:landsOpen(speed:speed),speed:speed)
        case .cancelled,.failed:
            guard dragging else { return }
            endDrag(open:progress >= 0.5,speed:0)
        default:
            break
        }
    }

    private func beginDrag(_ recognizer:UIPanGestureRecognizer) {
        // Grabbing a moving drawer continues from where it is on screen.
        stopMotion()
        dragging = true
        dragOrigin = progress
        // Follow the finger from here, without first jumping by the distance it took to recognize the drag.
        recognizer.setTranslation(.zero,in:view)
        view.endEditing(true)
        beginMotion()
        if Haptics.enabled { feedback.prepare() }
    }

    /// A flick goes its way; otherwise where the drawer would coast to decides.
    private func landsOpen(speed:CGFloat) -> Bool {
        if abs(speed) >= 650 { return speed > 0 }
        return progress + speed * 0.2 / max(travel,1) >= 0.5
    }

    private func endDrag(open:Bool,speed:CGFloat) {
        dragging = false
        let goal = deferred ?? open
        deferred = nil
        settle(open:goal,velocity:speed / max(travel,1),byGesture:true)
        if goal != reported { reported = goal; report?(goal) }
    }

    /// A drag that can't finish normally (rotation, the view leaving the screen) settles where it's nearest.
    private func cancelDrag() {
        guard dragging else { return }
        dragging = false
        pan.isEnabled = false
        updatePan()
        let goal = deferred ?? (progress >= 0.5)
        deferred = nil
        stopMotion()
        target = goal
        apply(goal ? 1 : 0)
        rest(announce:false)
        guard goal != reported else { return }
        reported = goal
        // This can run inside SwiftUI's layout pass, which must not change state; write the binding just after it.
        DispatchQueue.main.async { [weak self] in self?.report?(goal) }
    }

    // MARK: Gesture rules

    static func inOpeningEdge(x:CGFloat,width:CGFloat,rtl:Bool) -> Bool {
        let distance = rtl ? width - x : x
        return (0...24).contains(distance)
    }

    func gestureRecognizer(_ recognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        guard recognizer === pan else { return true }
        guard let touched = touch.view else { return false }
        // An off-axis drag through output must never slide the whole chat.
        // Keep full-width closing and the ability to catch the moving drawer.
        if !target && spring == nil && !fading {
            guard swipeEnabled, Self.inOpeningEdge(x:touch.location(in:view).x,width:view.bounds.width,rtl:rtl) else { return false }
        }
        // Text being edited or selected keeps its own drags (caret, selection handles).
        if editingText(at:touched) { return false }
        // A list still moving from the last flick keeps the next touch, so fast repeated scrolling never waits for
        // the drawer to decide, or turns into a drawer swipe.
        if scrollerMoving(at:touched) { return false }
        touchedView = touched
        return true
    }

    func gestureRecognizerShouldBegin(_ recognizer:UIGestureRecognizer) -> Bool {
        guard recognizer === pan else { return true }
        guard travel > 0 else { return false }
        var motion = pan.velocity(in:view)
        if motion == .zero { motion = pan.translation(in:view) }
        // Mostly sideways only; anything steeper is a scroll. Over a list that scrolls vertically it must be flatter
        // still, so a fast flick that starts with a sideways arc of the thumb stays a scroll.
        var steepest:CGFloat = 1.2
        if let touched = touchedView, overVerticalScroller(touched) { steepest = 1.6 }
        guard abs(motion.x) > steepest * abs(motion.y) else { return false }
        let opening = motion.x * sign > 0
        let settled = spring == nil && !fading
        // At rest, closed opens and open closes; a moving drawer can be caught either way.
        if settled && opening == target { return false }
        if settled && !target && !swipeEnabled { return false }
        guard let touched = touchedView else { return true }
        if scrollerTakes(touched) { return false }
        if settled && !target && canGoBack(from:touched) { return false }
        return true
    }

    /// Scroll views wait for the drawer's pan to fail, which it does on the first steep movement, so vertical scrolling
    /// starts at once and a horizontal scroller at its leading end hands the swipe to the drawer.
    func gestureRecognizer(_ recognizer:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        guard recognizer === pan, let scroller = other.view as? UIScrollView, other === scroller.panGestureRecognizer else { return false }
        return scroller.isDescendant(of:view)
    }

    private func scrollerMoving(at touched:UIView) -> Bool {
        var node:UIView? = touched
        while let current = node, current !== view {
            if let scroller = current as? UIScrollView, scroller.isDecelerating || scroller.isDragging { return true }
            node = current.superview
        }
        return false
    }

    private func overVerticalScroller(_ touched:UIView) -> Bool {
        var node:UIView? = touched
        while let current = node, current !== view {
            if let scroller = current as? UIScrollView, scroller.isScrollEnabled {
                let inset:UIEdgeInsets = scroller.adjustedContentInset
                if scroller.contentSize.height + inset.top + inset.bottom > scroller.bounds.height + 1 { return true }
            }
            node = current.superview
        }
        return false
    }

    private func editingText(at touched:UIView) -> Bool {
        var node:UIView? = touched
        while let current = node, current !== view {
            if let text = current as? UITextView { return text.isFirstResponder || (text.isSelectable && text.selectedRange.length > 0) }
            if let field = current as? UITextField { return field.isFirstResponder }
            node = current.superview
        }
        return false
    }

    /// A horizontal scroller under the finger (attachments, suggestions) keeps the swipe while it can still scroll that way.
    private func scrollerTakes(_ touched:UIView) -> Bool {
        var node:UIView? = touched
        while let current = node, current !== view {
            if let scroller = current as? UIScrollView, scroller.isScrollEnabled {
                let inset = scroller.adjustedContentInset
                let lowest = -inset.left
                let highest = scroller.contentSize.width + inset.right - scroller.bounds.width
                if highest > lowest + 1 {
                    // Measured in the scroller's own space, which may be flipped for right-to-left layouts.
                    var finger = pan.velocity(in:scroller).x
                    if finger == 0 { finger = pan.translation(in:scroller).x }
                    let offset = scroller.contentOffset.x
                    if finger > 0 && offset > lowest + 0.5 { return true }
                    if finger < 0 && offset < highest - 0.5 { return true }
                }
            }
            node = current.superview
        }
        return false
    }

    /// A pushed page swipes back instead of opening the drawer.
    private func canGoBack(from touched:UIView) -> Bool {
        var responder:UIResponder? = touched
        while let current = responder, current !== self {
            if let navigation = current as? UINavigationController, navigation.viewControllers.count > 1 { return true }
            responder = current.next
        }
        return false
    }
}

/// A critically damped spring on the drawer's progress: no overshoot, a response of about 0.27 s (ω = 23 rad/s),
/// settled in about a third of a second. Closing is the exact reverse of opening.
private struct DrawerSpring {
    static let omega:Double = 23
    let to:CGFloat
    let offset:Double
    let speed:Double
    let duration:Double
    let byGesture:Bool
    var start:CFTimeInterval = 0

    init(from:CGFloat,to:CGFloat,velocity:CGFloat,byGesture:Bool) {
        let offset = Double(from - to)
        var speed = Double(velocity)
        // Thrown at its target faster than ω × distance, a critically damped spring passes it; cap the throw instead.
        if offset == 0 { speed = 0 } else if speed / offset < -DrawerSpring.omega { speed = -DrawerSpring.omega * offset }
        self.to = to
        self.offset = offset
        self.speed = speed
        self.byGesture = byGesture
        self.duration = DrawerSpring.settleTime(offset:offset,speed:speed)
    }

    static func position(offset:Double,speed:Double,at time:Double) -> Double {
        (offset + (speed + omega * offset) * time) * exp(-omega * time)
    }

    static func velocity(offset:Double,speed:Double,at time:Double) -> Double {
        (speed - omega * (speed + omega * offset) * time) * exp(-omega * time)
    }

    static func settleTime(offset:Double,speed:Double) -> Double {
        var time = 0.0
        while time < 1 {
            time += 1.0 / 240
            let away = abs(position(offset:offset,speed:speed,at:time))
            let moving = abs(velocity(offset:offset,speed:speed,at:time))
            if away < 0.001 && moving < 0.01 { break }
        }
        return time
    }

    func progress(at time:Double) -> CGFloat {
        guard time < duration else { return to }
        let value = to + CGFloat(DrawerSpring.position(offset:offset,speed:speed,at:max(0,time)))
        return min(1,max(0,value))
    }

    func velocity(at time:Double) -> CGFloat {
        guard time >= 0, time < duration else { return 0 }
        return CGFloat(DrawerSpring.velocity(offset:offset,speed:speed,at:time))
    }
}

/// Holds taps while the drawer moves, so they don't land on what's sliding past; a drag can still catch it.
private final class DrawerContainerView:UIView {
    var absorbsTouches = false
    var escape:(() -> Bool)?
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point,with:event) else { return nil }
        return absorbsTouches ? self : hit
    }
    override func accessibilityPerformEscape() -> Bool { escape?() ?? false }
}

/// The strip of chat beside the open drawer: one big Close button.
private final class DrawerStrip:UIControl {
    override init(frame:CGRect) {
        super.init(frame:frame)
        isAccessibilityElement = true
        accessibilityLabel = String(localized:"Close Chats")
        accessibilityHint = String(localized:"Shows the chat")
        accessibilityTraits = .button
        accessibilityIdentifier = "close-chats"
    }
    required init?(coder:NSCoder) { return nil }
    override func accessibilityActivate() -> Bool {
        sendActions(for:.touchUpInside)
        return true
    }
}

/// The hairline along the card's rounded leading edge, clipped to the band where it shows.
private final class DrawerEdge:UIView {
    override class var layerClass:AnyClass { CAShapeLayer.self }
    var shape:CAShapeLayer { layer as! CAShapeLayer }
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        layer.masksToBounds = true
        shape.fillColor = nil
    }
    required init?(coder:NSCoder) { return nil }
}
