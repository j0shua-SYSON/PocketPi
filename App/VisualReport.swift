import SwiftUI
import WebKit
import PencilKit

/// The page receives no click or drawing events. Only user-reviewed content goes into a draft.
struct ReportDestination {
    let composer:UUID
    let folder:UUID?
    let attach:(UUID,UUID?,String,UIImage?) -> Void
}

struct ReportTarget:Decodable,Equatable {
    let path:String
    let x,y,width,height:Int
    let viewportWidth,viewportHeight:Int
    let horizontalOverflow:Int

    // Run in WebKit's isolated client world. Avoid page text, IDs, URLs, field values
    // and HTML. A structural selector also works for pages with generated class names.
    static let locate = """
    const vp = window.visualViewport;
    const w = vp?.width || innerWidth, h = vp?.height || innerHeight;
    const px = (vp?.offsetLeft || 0) + x * w, py = (vp?.offsetTop || 0) + y * h;
    let node = document.elementFromPoint(px,py);
    if (!node) return null;
    const rect = node.getBoundingClientRect();
    const overflow = Math.max(0,node.scrollWidth-node.clientWidth);
    const path = [];
    for (let i=0; node && i<8; i++,node=node.parentElement) {
      const tag = /^[a-z][a-z0-9-]{0,39}$/.test(node.localName) ? node.localName : '*';
      const siblings = node.parentElement?.children;
      path.unshift(siblings ? tag + ':nth-child(' + (Array.prototype.indexOf.call(siblings,node)+1) + ')' : tag);
      if (tag === 'body') break;
    }
    return JSON.stringify({path:path.join(' > '), x:Math.round(rect.x-(vp?.offsetLeft||0)),
      y:Math.round(rect.y-(vp?.offsetTop||0)), width:Math.round(rect.width),height:Math.round(rect.height),
      viewportWidth:Math.round(w),viewportHeight:Math.round(h),horizontalOverflow:overflow});
    """

    @MainActor static func read(in web:WKWebView,point:CGPoint) async throws -> ReportTarget? {
        let value = try await web.callAsyncJavaScript(locate,arguments:["x":Double(point.x),"y":Double(point.y)],in:nil,contentWorld:.defaultClient)
        guard let json = value as? String else { return nil }
        let target = try JSONDecoder().decode(Self.self,from:Data(json.utf8))
        guard target.viewportWidth > 0, target.viewportHeight > 0 else { return nil }
        return target
    }

    var description:String {
        var lines = [path,"Viewport \(viewportWidth) × \(viewportHeight) CSS px. Element \(width) × \(height) at (\(x), \(y))."]
        if horizontalOverflow > 0 { lines.append("The element overflows by \(horizontalOverflow) CSS px horizontally.") }
        return lines.joined(separator:"\n")
    }

    func box(in size:CGSize) -> CGRect {
        let sx = size.width / CGFloat(max(1,viewportWidth)), sy = size.height / CGFloat(max(1,viewportHeight))
        return CGRect(x:CGFloat(x)*sx,y:CGFloat(y)*sy,width:CGFloat(width)*sx,height:CGFloat(height)*sy)
            .intersection(CGRect(origin:.zero,size:size))
    }
}

struct VisualReport:Identifiable {
    let id = UUID()
    let destination:ReportDestination
    let source:String
    let image:UIImage
    let point:CGPoint
    let target:ReportTarget?
    var details:String {
        let location = "Point \(Int(point.x*100))% from the left, \(Int(point.y*100))% from the top."
        return source + "\n" + location + (target.map { "\n" + $0.description } ?? "")
    }
    func message(note:String) -> String {
        let text = note.trimmingCharacters(in:.whitespacesAndNewlines)
        return (text.isEmpty ? "Investigate the marked area." : text) + "\n\n" + details
    }
}

/// Installed directly over the page bounds, excluding toolbars and the rest of the app.
struct ReportPicker:View {
    @Binding var selecting:Bool
    let destination:ReportDestination
    let source:String
    let web:() -> WKWebView?
    @State private var report:VisualReport?
    @State private var pending:Delivery?
    @State private var error:String?
    @State private var capture:Task<Void,Never>?
    private struct Delivery {
        let destination:ReportDestination
        let message:String
        let image:UIImage?
    }

    var body:some View {
        ZStack {
            if selecting {
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { point in
                            guard geometry.size.width > 0, geometry.size.height > 0 else { return }
                            pick(CGPoint(x:point.x/geometry.size.width,y:point.y/geometry.size.height))
                        }
                        .accessibilityElement().accessibilityLabel("Select the centre of the page")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { pick(CGPoint(x:0.5,y:0.5)) }
                        .accessibilityIdentifier("report-surface")
                }
                VStack {
                    HStack {
                        if capture == nil { Label("Tap the problem",systemImage:"hand.tap").allowsHitTesting(false) }
                        else { ProgressView(); Text("Capturing…") }
                        Button("Cancel",role:.cancel) { cancel() }.frame(minHeight:44)
                    }
                    .font(.subheadline.weight(.medium)).padding(.horizontal,16)
                    .background { Capsule().fill(.regularMaterial).allowsHitTesting(false) }
                    Spacer()
                }.padding(.top,8)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .allowsHitTesting(selecting || report != nil)
        .workspaceSheet(item:$report,onDismiss:deliver) { item in
            ReportEditor(report:item) { message,image in
                pending = Delivery(destination:item.destination,message:message,image:image)
                report = nil
            }
        }
        .alert("Couldn’t Capture Page",isPresented:Binding(get:{ error != nil },set:{ if !$0 { error = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:error ?? "") }
        .onChange(of:destination.composer) { cancel() }
        .onChange(of:destination.folder) { cancel() }
        .onChange(of:selecting) { if !selecting { capture?.cancel(); capture = nil } }
        .onDisappear { if selecting { cancel() } }
    }
    private func cancel() { capture?.cancel(); capture = nil; selecting = false }
    private func deliver() {
        guard let pending else { return }
        self.pending = nil
        let origin = pending.destination
        origin.attach(origin.composer,origin.folder,pending.message,pending.image)
    }
    private func pick(_ point:CGPoint) {
        guard capture == nil else { return }
        guard let page = web(), !page.isLoading, !page.bounds.isEmpty else {
            cancel()
            error = String(localized:"Wait for the page to finish loading and try again.")
            return
        }
        let location = page.url, bounds = page.bounds, offset = page.scrollView.contentOffset
        let origin = destination
        capture = Task { @MainActor in
            do {
                let target = try? await ReportTarget.read(in:page,point:point)
                try Task.checkCancellation()
                let configuration = WKSnapshotConfiguration()
                configuration.rect = bounds
                // Bound memory even on a large external display.
                configuration.snapshotWidth = NSNumber(value:Double(bounds.width * min(1,1800 / max(bounds.width,bounds.height) / page.traitCollection.displayScale)))
                let image = try await page.takeSnapshot(configuration:configuration)
                try Task.checkCancellation()
                guard page === web(), location == page.url, !page.isLoading, bounds == page.bounds, offset == page.scrollView.contentOffset else {
                    throw PocketError(String(localized:"The page moved. Select the problem again."))
                }
                report = VisualReport(destination:origin,source:source,image:image,point:point,target:target)
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            capture = nil
            selecting = false
        }
    }
}

private struct ReportEditor:View {
    let report:VisualReport
    let attach:(String,UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing:Bool
    @State private var note = ""
    @State private var include = true
    @State private var marked = false
    @State private var confirmDiscard = false
    @State private var ink = ReportInk()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var details = false

    private var preview:some View {
        ReportPreview(report:report,ink:ink,marked:$marked)
            .aspectRatio(report.image.size,contentMode:.fit)
            .opacity(include ? 1 : 0.4).allowsHitTesting(include)
            .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:12).stroke(.secondary.opacity(0.35)) }
            .accessibilityLabel("Mark the screenshot with a finger or Apple Pencil")
            .accessibilityIdentifier("report-preview")
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var inspector:some View {
        VStack(spacing:14) {
            HStack {
                Toggle("Include screenshot",isOn:$include).toggleStyle(.switch).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:8)
                Button("Undo",systemImage:"arrow.uturn.backward") { ink.canvas?.undoManager?.undo() }
                    .labelStyle(.iconOnly).frame(width:44,height:44).disabled(!include || !marked)
            }
            DisclosureGroup("Element details",isExpanded:$details) {
                ScrollView { Text(verbatim:report.details).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    .frame(maxHeight:105)
            }.font(.subheadline)
            TextField("What went wrong?",text:$note,axis:.vertical)
                .lineLimit(1...4).focused($typing).accessibilityIdentifier("report-note")
                .padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:16))
            if !typing {
                Text(include ? "Draw on the image. Check for private information before you send the draft." : "Only the note and element details will be added to the draft.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }

    var body:some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = WorkspaceLayout.columns(width:geometry.size.width,height:geometry.size.height,
                                                    minimum:740,largeText:typeSize.isAccessibilitySize)
                let layout = wide ? AnyLayout(HStackLayout(alignment:.top,spacing:24)) : AnyLayout(VStackLayout(spacing:12))
                layout {
                    preview
                    ScrollView { inspector }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollDismissesKeyboard(.interactively)
                        .frame(maxWidth:wide ? 320 : .infinity,
                               maxHeight:wide ? .infinity : min(geometry.size.height * 0.56,details || typeSize.isAccessibilitySize ? 360 : 238))
                }
            }
            .padding(.horizontal).padding(.bottom,12)
            .navigationTitle("Point at a Bug").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") { if marked || !note.isEmpty { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Add to Chat") {
                        attach(report.message(note:note),include ? ink.render(report) : nil)
                    }.accessibilityIdentifier("report-attach")
                }
                ToolbarItemGroup(placement:.keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
            .confirmationDialog("Discard this report?",isPresented:$confirmDiscard) {
                Button("Discard",role:.destructive) { dismiss() }
            }
        }.interactiveDismissDisabled(marked || !note.isEmpty)
    }
}

@MainActor private final class ReportInk {
    weak var canvas:SketchCanvasView?
    func render(_ report:VisualReport) -> UIImage {
        let base = Self.highlighted(report)
        guard let canvas, !canvas.drawing.strokes.isEmpty else { return base }
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        let ink = canvas.drawing.image(from:CGRect(origin:.zero,size:base.size),scale:base.scale)
        return UIGraphicsImageRenderer(size:base.size,format:format).image { _ in
            base.draw(at:.zero)
            ink.draw(in:CGRect(origin:.zero,size:base.size))
        }
    }
    static func highlighted(_ report:VisualReport) -> UIImage {
        let size = report.image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = report.image.scale
        return UIGraphicsImageRenderer(size:size,format:format).image { _ in
            report.image.draw(at:.zero)
            let center = CGPoint(x:report.point.x*size.width,y:report.point.y*size.height)
            let rect = report.target?.box(in:size) ?? .null
            let radius = max(10,min(size.width,size.height)*0.024)
            let ring = UIBezierPath(arcCenter:center,radius:radius,startAngle:0,endAngle:2 * .pi,clockwise:true)
            let width = max(2,radius/5)
            if !rect.isEmpty, rect.width > 4, rect.height > 4 {
                let border = UIBezierPath(roundedRect:rect.insetBy(dx:1,dy:1),cornerRadius:4)
                UIColor.systemOrange.setStroke()
                border.lineWidth = width
                border.stroke()
            }
            UIColor.white.setStroke(); ring.lineWidth = width*2; ring.stroke()
            UIColor.systemRed.setStroke(); ring.lineWidth = width; ring.stroke()
        }
    }
}

private struct ReportPreview:UIViewRepresentable {
    let report:VisualReport
    let ink:ReportInk
    @Binding var marked:Bool
    final class LayerView:UIView {
        let backdrop = UIImageView()
        let canvas = SketchCanvasView()
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = backdrop.image?.size, !bounds.isEmpty else { return }
            let scale = min(bounds.width/size.width,bounds.height/size.height)
            for layer in [backdrop as UIView,canvas as UIView] {
                layer.bounds = CGRect(origin:.zero,size:size)
                layer.center = CGPoint(x:bounds.midX,y:bounds.midY)
                layer.transform = CGAffineTransform(scaleX:scale,y:scale)
            }
        }
    }
    @MainActor final class Delegate:NSObject,PKCanvasViewDelegate {
        var changed:(Bool) -> Void
        init(changed:@escaping (Bool) -> Void) { self.changed = changed }
        func canvasViewDrawingDidChange(_ canvasView:PKCanvasView) {
            changed(!canvasView.drawing.strokes.isEmpty)
        }
    }
    func makeCoordinator() -> Delegate { Delegate { marked = $0 } }
    func makeUIView(context:Context) -> LayerView {
        let view = LayerView()
        view.backdrop.image = ReportInk.highlighted(report)
        let canvas = view.canvas
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.overrideUserInterfaceStyle = .light
        canvas.tool = PKInkingTool(.pen,color:.systemRed,width:max(4,report.image.size.width/120))
        canvas.delegate = context.coordinator
        ink.canvas = canvas
        view.addSubview(view.backdrop)
        view.addSubview(canvas)
        return view
    }
    func updateUIView(_ view:LayerView,context:Context) {}
}
