import AppKit

// Render the app mark at the single universal AppIcon size.
let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmap = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,
                       space:colorSpace,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
let gradient = CGGradient(colorsSpace:colorSpace,colors:[
    CGColor(srgbRed:0.12,green:0.13,blue:0.32,alpha:1),
    CGColor(srgbRed:0.26,green:0.22,blue:0.62,alpha:1)] as CFArray,locations:[0,1])!
bitmap.drawLinearGradient(gradient,start:CGPoint(x:0,y:0),end:CGPoint(x:1024,y:1024),options:[])
bitmap.setStrokeColor(CGColor(gray:1,alpha:1))
bitmap.setLineCap(.round)
bitmap.setLineJoin(.round)
bitmap.setLineWidth(74)
bitmap.move(to:CGPoint(x:258,y:652))
bitmap.addLine(to:CGPoint(x:754,y:652))
bitmap.move(to:CGPoint(x:418,y:650))
bitmap.addQuadCurve(to:CGPoint(x:342,y:350),control:CGPoint(x:419,y:436))
bitmap.move(to:CGPoint(x:622,y:649))
bitmap.addLine(to:CGPoint(x:609,y:421))
bitmap.addQuadCurve(to:CGPoint(x:715,y:359),control:CGPoint(x:603,y:320))
bitmap.strokePath()
let image = NSBitmapImageRep(cgImage:bitmap.makeImage()!)
try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
