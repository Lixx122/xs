import AppKit

// Jianshan. The mountain ridge and the gutter of the book share a silhouette.
let output=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
func render(_ pixels:Int,_ filename:String) throws {
    let ctx=CGContext(data:nil,width:pixels,height:pixels,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.translateBy(x:0,y:CGFloat(pixels))
    let unit=CGFloat(pixels)/1024
    ctx.scaleBy(x:unit,y:-unit)
    func color(_ hex:Int) -> CGColor {
        CGColor(red:CGFloat(hex>>16)/255,green:CGFloat(hex>>8 & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
    }
    func m(_ x:CGFloat,_ y:CGFloat) { ctx.move(to:CGPoint(x:x,y:y)) }
    func l(_ x:CGFloat,_ y:CGFloat) { ctx.addLine(to:CGPoint(x:x,y:y)) }
    func c(_ a:CGFloat,_ b:CGFloat,_ d:CGFloat,_ e:CGFloat,_ x:CGFloat,_ y:CGFloat) {
        ctx.addCurve(to:CGPoint(x:x,y:y),control1:CGPoint(x:a,y:b),control2:CGPoint(x:d,y:e))
    }
    func fill(_ hex:Int) { ctx.closePath();ctx.setFillColor(color(hex));ctx.fillPath() }
    ctx.setFillColor(color(0xffffff))
    ctx.fill(CGRect(x:0,y:0,width:1024,height:1024))
    ctx.setFillColor(color(0xe04b35))
    ctx.fillEllipse(in:CGRect(x:273,y:233,width:130,height:130))
    m(149,669)
    c(266,630,342,531,411,437)
    c(422,422,435,425,445,439)
    c(465,468,489,500,510,515)
    c(579,433,620,330,657,246)
    c(664,229,681,228,688,248)
    c(744,415,786,538,879,651)
    c(887,661,882,667,872,666)
    c(756,644,660,536,626,440)
    c(516,620,378,701,149,687)
    c(131,686,130,677,149,669)
    fill(0x101311)
    let rep=NSBitmapImageRep(cgImage:ctx.makeImage()!)
    try rep.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(filename),options:.atomic)
}
try render(1024,"Icon.png")
try render(180,"AppIcon60x60@3x.png")
try render(120,"AppIcon60x60@2x.png")
try render(60,"Small.png")

