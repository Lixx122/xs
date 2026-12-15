import AppKit
typealias D = CGFloat
var seed: UInt64 = 7652
func random(_ magnitude:D = 1)->D {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return D(seed >> 32)/4294967296 * magnitude
}
func ink(_ code:Int,_ a:D = 1)->CGColor {
    CGColor(red:D(code >> 16)/255,green:D(code>>8 & 255)/255,blue:D(code & 255)/255,alpha:a)
}
let palettes = [
    [0xF3EFE3,0x244644,0xC95132], [0x213A43,0x94A990,0xE9B35B],
    [0xEAD9BA,0x4A402B,0xBA421E], [0x893328,0xE6BF97,0xFFE2B0],
    [0xE8E4D7,0x2A4558,0xBD452F], [0xCB995F,0x4F2E24,0xFFF3CA],
    [0xDDE0CE,0x254E47,0xCC4B35]]
let root = URL(fileURLWithPath:CommandLine.arguments[1])
// The standalone app mark is drawn in Logo.swift.
for i in 0...6 {
    let w:D = i == 0 ? 720 : 360, h:D = i == 0 ? 340 : 525
    let scale:D = 2
    let ctx = CGContext(data:nil,width:Int(round(w*scale)),height:Int(round(h*scale)),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.translateBy(x:0,y:h*scale);ctx.scaleBy(x:scale,y:-scale)
    let p = palettes[i%7], paper = p[0], dark = p[1], sun = p[2]
    func dot(_ x:D,_ y:D,_ r:D,_ c:Int,_ a:D = 1,_ ratio:D = 1) {
        ctx.setFillColor(ink(c,a));ctx.fillEllipse(in:CGRect(x:x-r,y:y-r*ratio,width:r*2,height:r*2*ratio))
    }
    func line(_ x:D,_ y:D,_ u:D,_ v:D,_ weight:D,_ c:Int,_ a:D = 1) {
        ctx.setLineWidth(weight);ctx.setStrokeColor(ink(c,a))
        ctx.move(to:CGPoint(x:x,y:y));ctx.addLine(to:CGPoint(x:u,y:v));ctx.strokePath()
    }
    ctx.setFillColor(ink(paper));ctx.fill(CGRect(x:0,y:0,width:w,height:h))
    let hero = i == 0
    let sx:D = hero ? 504 : i == 1 ? 180 : 107
    let sy:D = hero ? 85 : i == 1 ? 264 : 292
    if i != 2 && i != 3 { dot(sx,sy,hero ? 33 : i == 1 ? 64 : 39,sun) }
    let water:D = hero ? 249 : h+10
    for j in 0..<6 {
        let f = D(j)/5
        let opacity:D = (i==2 || i==3) ? 0.065 : 0.16+f*0.81
        let phase = D(i)*12 + D(j)*34
        var last:D = 0
        for step in 0...Int(w*2) {
            let x = D(step)*0.5
            let ridge = sin(x/59+phase)*0.22 + sin(x/24+phase*3)*0.14
            let rough = cos(x/9.4+phase)*0.054 + cos(x/3.7+phase)*0.032 + sin(x/1.98)*0.009
            last = last*0.88 + random(4)-2
            let focus = hero ? pow(x/w,2)*1.33 : 1
            let high:D = hero ? 188 : 201
            let depth = (hero ? 0.72 : 0.92) - f*0.69 + ridge + rough
            let y = water - high*focus*depth + last + random(3)
            if y>water { continue }
            let bottom = water+(hero ? random(4) : 0)
            line(x,y,x,bottom,0.85,dark,opacity*(0.84+random(0.16)))
            let tilt = sin(x/40+phase)*14
            for _ in 0..<3 {
                let a = random(bottom-y)
                line(x,y+a,x+tilt*0.45,min(bottom,y+a+random(26)),random(1.6),paper,random(0.21))
            }
            if j>=3 {
                for _ in 0..<2 { dot(x,y-random(3),random(2),dark,0.32) }
            }
        }
        if hero {
            for _ in 0..<200 {
                let x = random(w), y = water+random(95)
                line(x,y,x+random(60),y,random(1.2),dark,random(0.19)*x/w)
            }
        }
        if j<5 {
            let blend = CGGradient(colorsSpace:nil,colors:[ink(paper,0),ink(paper,0.86)] as CFArray,locations:[0,1])!
            ctx.drawLinearGradient(blend,start:CGPoint(x:0,y:water-156+f*90),end:CGPoint(x:0,y:water+5),options:[])
        }
    }
    if hero {
        for x in 0..<340 { line(D(x),0,D(x),h,2,paper,1-pow(D(x)/340,4)) }
        // A fishing skiff and its reflection
        for t in 0...90 {
            let b = D(t), y = 287-pow((b-45)/45,4)*8
            line(466+b,y,466+b,y+sin(b*0.0349)*5,1.3,0x222C29)
            line(468+b,296+random(6),471+b,296+random(6),0.7,dark,0.23)
            if t<36 { line(480+b,286,480+b,283-10*sin(b*0.087),1.3,0x454339) }
        }
        line(531,285,533,269,6,dark);dot(533,265,3,dark);dot(533,264,6,dark,1,0.25)
        line(530,274,563,296,1.3,dark)
    }
    if i == 2 || i == 3 || i == 6 {
        func twig(_ x:D,_ y:D,_ angle:D,_ length:D,_ depth:Int) {
            var x = x, y = y, angle = angle
            for n in 1...6 {
                angle += random(0.48)-0.24
                let u = x+cos(angle)*length/6, v = y+sin(angle)*length/6
                line(x,y,u,v,max(0.7,pow(D(depth),2)*0.46),dark,0.88)
                if depth>1 && n%2==0 {
                    twig(u,v,angle+random(1.9)-0.95,length*0.7,depth-1)
                } else if depth==1 && random()<0.4 {
                    let a = u+random(10)-5, b = v+random(12)-6
                    for k in 0...4 {
                        let t = D(k)*1.256
                        dot(a+cos(t)*6,b+sin(t)*6,random(4)+2,i==3 ? sun : p[2],0.72)
                    }
                    dot(a,b,1.8,paper)
                }
                x=u;y=v
            }
        }
        twig(-20,h-30,i==2 ? -1.26 : -0.78,146,5)
        if i==3 { twig(365,h+10,-2,118,4) }
    } else {
        for _ in 0..<9 {
            let x = (hero ? 342 : 28)+random(125), y = (hero ? 68 : 183)+random(66)
            let r=random(6)+2
            line(x-r,y-r*0.28,x,y+2,1.3,dark);line(x,y+2,x+r,y-r*0.68,1.1,dark)
        }
    }
    let pixels = ctx.data!.assumingMemoryBound(to:UInt8.self)
    for at in stride(from:0,to:ctx.bytesPerRow*ctx.height,by:4) {
        let grain = Int(random(23))-11
        for k in 0...2 { pixels[at+k] = UInt8(clamping:Int(pixels[at+k])+grain) }
    }
    let file = "Art/print\(i).png"
    let rep = NSBitmapImageRep(cgImage:ctx.makeImage()!)
    try rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(file))
}
