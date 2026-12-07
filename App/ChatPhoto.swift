import SwiftUI
import ImageIO

private final class Thumbnails {
    static let shared:NSCache<NSString,UIImage> = {
        let cache = NSCache<NSString,UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    /// A cheap in-memory key (size plus the first and last bytes). Hashing whole photos on every view update
    /// was too slow to do synchronously, and the cache only lives for this process.
    static func key(_ data:Data) -> NSString {
        var hasher = Hasher()
        hasher.combine(data.count); hasher.combine(data.prefix(64)); hasher.combine(data.suffix(64))
        return String(hasher.finalize()) as NSString
    }
    static func cached(_ data:Data) -> UIImage? { shared.object(forKey:key(data)) }
    static func load(_ data:Data) -> UIImage? {
        let key = key(data)
        if let image = shared.object(forKey:key) { return image }
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:480] as CFDictionary) else { return nil }
        let image = UIImage(cgImage:cg)
        shared.setObject(image,forKey:key,cost:cg.bytesPerRow * cg.height)
        return image
    }
}

struct ChatPhoto:View {
    nonisolated static func thumbnail(at url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Thumbnails.load(data)
    }
    let data:Data
    var small = false
    @State private var image:UIImage?
    @State private var preview = false
    init(data:Data,small:Bool = false) {
        self.data = data; self.small = small
        // A thumbnail decoded earlier shows immediately, so rows don't change height as they scroll back in.
        _image = State(initialValue:Thumbnails.cached(data))
    }
    private var bounds:CGSize { small ? CGSize(width:52,height:52) : CGSize(width:200,height:180) }
    /// The photo's own shape, scaled to fit the bubble, so corners round the picture and not a matte around it.
    private func fitted(_ size:CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return bounds }
        if small { return bounds }
        let scale = min(bounds.width/size.width,bounds.height/size.height,1)
        return CGSize(width:max(44,size.width*scale),height:max(44,size.height*scale))
    }
    var body:some View {
        Button { preview = true } label: {
            if let image {
                let size = fitted(image.size)
                Image(uiImage:image).resizable().scaledToFill()
                    .frame(width:size.width,height:size.height)
                    .clipShape(RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
                    .accessibilityIgnoresInvertColors()
            } else {
                RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous).fill(PocketFill.inset)
                    .frame(width:small ? 52 : 160,height:small ? 52 : 120)
                    .overlay { Image(systemName:"photo").foregroundStyle(.secondary) }
            }
        }.buttonStyle(.plain).accessibilityLabel("Preview photo")
         .task(id:data) { if image == nil { image = await Task.detached(priority:.utility) { Thumbnails.load(data) }.value } }
         .sheet(isPresented:$preview) { PhotoPreview(data:data) { preview = false } }
    }
}

/// Decodes the full photo once, off the main thread, rather than on every render of the sheet.
private struct PhotoPreview:View {
    let data:Data
    let close:() -> Void
    @State private var original:UIImage?
    var body:some View {
        NavigationStack {
            ScrollView([.horizontal,.vertical]) {
                if let original { Image(uiImage:original).resizable().scaledToFit().containerRelativeFrame(.horizontal).accessibilityIgnoresInvertColors() }
            }
            .overlay { if original == nil { ProgressView() } }
            .navigationTitle("Photo").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let original { ToolbarItem(placement:.topBarLeading) { ShareLink(item:Image(uiImage:original),preview:SharePreview("Photo",image:Image(uiImage:original))) } }
                ToolbarItem(placement:.confirmationAction) { SheetClose(action:close) }
            }
            .task { original = await Task.detached(priority:.userInitiated) { UIImage(data:data) }.value }
        }
    }
}
