import SwiftUI
import PencilKit

/// Draw a layout, diagram or idea with Apple Pencil or a finger, then attach it to the message as an image.
struct SketchPad: View {
    let picked: ([NSItemProvider]) -> Void
    /// Called before attaching when the person asks Pi to build the sketch in the Canvas.
    var buildCanvas: (() -> Void)? = nil
    @State private var handle = SketchHandle()
    @State private var empty = true
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var confirmDiscard = false
    var body: some View {
        NavigationStack {
            SketchCanvas(handle:handle) { isEmpty,undo,redo in empty = isEmpty; canUndo = undo; canRedo = redo }
                .ignoresSafeArea(.container,edges:.bottom)
                .navigationTitle("Sketch").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Cancel") { if empty { picked([]) } else { confirmDiscard = true } }
                    }
                    ToolbarItemGroup(placement:.principal) {
                        Button("Undo",systemImage:"arrow.uturn.backward") { handle.undo() }.disabled(!canUndo)
                        Button("Redo",systemImage:"arrow.uturn.forward") { handle.redo() }.disabled(!canRedo)
                    }
                    ToolbarItem(placement:.topBarTrailing) {
                        Menu("More",systemImage:"ellipsis.circle") {
                            if buildCanvas != nil {
                                Button("Attach and Build in Canvas",systemImage:"wand.and.stars") { attach(build:true) }.disabled(empty)
                            }
                            Button("Clear Sketch",systemImage:"trash",role:.destructive) { handle.clear() }.disabled(empty)
                        }
                    }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Attach") { attach(build:false) }.disabled(empty).accessibilityIdentifier("attach-sketch")
                    }
                }
                .confirmationDialog("Discard this sketch?",isPresented:$confirmDiscard,titleVisibility:.visible) {
                    Button("Discard Sketch",role:.destructive) { picked([]) }
                }
        }
        // A stray swipe shouldn't throw a drawing away.
        .interactiveDismissDisabled(!empty)
    }
    private func attach(build:Bool) {
        guard let image = handle.render() else { return }
        let provider = NSItemProvider(object:image)
        provider.suggestedName = "Sketch.png"
        if build { buildCanvas?() }
        picked([provider])
    }
}

@MainActor final class SketchHandle {
    weak var canvas: SketchCanvasView?
    func undo() { canvas?.undoManager?.undo(); refresh() }
    func redo() { canvas?.undoManager?.redo(); refresh() }
    private func refresh() { if let canvas { canvas.delegate?.canvasViewDrawingDidChange?(canvas) } }
    func clear() {
        guard let canvas else { return }
        canvas.drawing = PKDrawing()
        canvas.undoManager?.removeAllActions()
        refresh()
    }
    /// The whole page in light appearance on white, between 512 and 2048 pixels on its long side.
    func render() -> UIImage? {
        guard let canvas, !canvas.drawing.strokes.isEmpty else { return nil }
        let page = canvas.bounds.union(canvas.drawing.bounds)
        let longest = max(page.width,page.height)
        guard longest > 0 else { return nil }
        let scale = min(max(longest * 2,512),2048) / longest
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle:.light).performAsCurrent { ink = canvas.drawing.image(from:page,scale:scale) }
        let size = CGSize(width:(page.width * scale).rounded(),height:(page.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size:size,format:format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin:.zero,size:size))
            ink.draw(in:CGRect(origin:.zero,size:size))
        }
    }
}

private struct SketchCanvas: UIViewRepresentable {
    let handle: SketchHandle
    let changed: (_ empty:Bool,_ canUndo:Bool,_ canRedo:Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(changed:changed) }
    func makeUIView(context: Context) -> SketchCanvasView {
        let canvas = SketchCanvasView()
        // Follows the system's "Only Draw with Apple Pencil" setting; fingers draw otherwise.
        canvas.drawingPolicy = .default
        // Paper stays white with dark ink in both appearances, matching the attached image.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.tool = PKInkingTool(.pen,color:.black,width:4)
        canvas.delegate = context.coordinator
        canvas.accessibilityLabel = String(localized:"Sketch area")
        handle.canvas = canvas
        let picker = context.coordinator.picker
        picker.colorUserInterfaceStyle = .light
        picker.addObserver(canvas)
        picker.setVisible(true,forFirstResponder:canvas)
        DispatchQueue.main.async { canvas.becomeFirstResponder() }
        return canvas
    }
    func updateUIView(_ canvas: SketchCanvasView, context: Context) { context.coordinator.changed = changed }
    static func dismantleUIView(_ canvas: SketchCanvasView, coordinator: Coordinator) {
        coordinator.picker.setVisible(false,forFirstResponder:canvas)
        coordinator.picker.removeObserver(canvas)
        canvas.delegate = nil
    }
    @MainActor final class Coordinator: NSObject, PKCanvasViewDelegate {
        var changed: (Bool,Bool,Bool) -> Void
        let picker = PKToolPicker()
        init(changed: @escaping (Bool,Bool,Bool) -> Void) { self.changed = changed }
        func canvasViewDrawingDidChange(_ canvas: PKCanvasView) {
            report(canvas)
            // Undo groups close at the end of the event, so check again once it settles.
            DispatchQueue.main.async { [weak self, weak canvas] in if let canvas { self?.report(canvas) } }
        }
        private func report(_ canvas: PKCanvasView) {
            changed(canvas.drawing.strokes.isEmpty,canvas.undoManager?.canUndo ?? false,canvas.undoManager?.canRedo ?? false)
        }
    }
}

/// Keeps its own undo history, so Undo never reaches the message being typed behind the sheet.
final class SketchCanvasView: PKCanvasView {
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
}
