import SwiftUI
import ImageIO
import CryptoKit

private final class Thumbnails {
    static let shared:NSCache<NSData,UIImage> = {
        let cache = NSCache<NSData,UIImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    static func load(_ data:Data) -> UIImage? {
        let key = Data(SHA256.hash(data:data)) as NSData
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
    var body:some View {
        Button { preview = true } label: {
            if let image {
                Image(uiImage:image).resizable().scaledToFit()
                    .frame(maxWidth:small ? 52 : 200,maxHeight:small ? 52 : 180)
                    .clipShape(RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
                    .accessibilityIgnoresInvertColors()
            } else { Image(systemName:"photo").frame(width:52,height:52) }
        }.buttonStyle(.plain).accessibilityLabel("Preview attached photo")
         .task(id:data) { image = await Task.detached(priority:.utility) { Thumbnails.load(data) }.value }
         .sheet(isPresented:$preview) {
             NavigationStack {
                 ScrollView([.horizontal,.vertical]) {
                     if let original = UIImage(data:data) { Image(uiImage:original).resizable().scaledToFit().containerRelativeFrame(.horizontal).accessibilityIgnoresInvertColors() }
                 }.navigationTitle("Photo").navigationBarTitleDisplayMode(.inline)
                  .toolbar { SheetClose { preview = false } }
             }
         }
    }
}
