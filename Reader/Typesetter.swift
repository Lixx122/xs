import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import CoreText
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

enum ReadingFonts {
    struct Face:Codable {
        let name:String
        let postscript:String
        var file:String?=nil
    }
    static let standard=[
        Face(name:"系统字体",postscript:"PingFangSC-Regular"),
        Face(name:"苹方中黑",postscript:"PingFangSC-Medium"),
    ]
    static var directory:URL {
        #if os(macOS)
        if let root=ProcessInfo.processInfo.environment["FOLIO_FONTS"] { return URL(fileURLWithPath:root) }
        #endif
        return URL.documentsDirectory.appendingPathComponent("ReaderFonts",isDirectory:true)
    }
    private static var indexURL: URL { directory.appendingPathComponent("faces.json") }
    private static var custom:[Face] = (try? JSONDecoder().decode([Face].self,from:Data(contentsOf:indexURL))) ?? []
    static var faces:[Face] { standard+custom }
    static func importFile(_ url:URL) throws -> Int {
        let access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext=url.pathExtension.lowercased()
        guard ["ttf","otf","ttc","otc"].contains(ext) else { throw Issue("请选择 TTF、OTF 或字体合集文件") }
        let bytes=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard bytes>0 && bytes<=100_000_000 else { throw Issue("字体为空或超过 100 MB") }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let file=UUID().uuidString+"."+ext
        let dest=directory.appendingPathComponent(file)
        try FileManager.default.copyItem(at:url,to:dest)
        var committed=false
        defer { if !committed { try? FileManager.default.removeItem(at:dest) } }
        guard let descriptors=CTFontManagerCreateFontDescriptorsFromURL(dest as CFURL) as? [CTFontDescriptor],!descriptors.isEmpty else {
            throw Issue("无法识别字形，请检查字体文件")
        }
        let entries=descriptors.compactMap { desc -> Face? in
            guard let ps=CTFontDescriptorCopyAttribute(desc,kCTFontNameAttribute) as? String else { return nil }
            let font=CTFontCreateWithFontDescriptor(desc,18,nil)
            return Face(name:CTFontCopyDisplayName(font) as String,postscript:ps,file:file)
        }
        let known=available
        var names=Set(known.map{faces[$0].postscript})
        let extra=entries.filter{names.insert($0.postscript).inserted}
        if extra.isEmpty,let duplicate=known.first(where:{ i in entries.contains(where:{$0.postscript==faces[i].postscript}) }) { return duplicate }
        guard !extra.isEmpty, CTFontManagerRegisterFontsForURL(dest as CFURL,.process,nil) else { throw Issue("系统无法注册此字体，可能已安装或文件不兼容") }
        do {
            let first=faces.count
            let updated=custom+extra
            try JSONEncoder().encode(updated).write(to:indexURL,options:.atomic)
            custom=updated
            committed=true
            return first
        } catch { CTFontManagerUnregisterFontsForURL(dest as CFURL,.process,nil);throw error }
    }
    private static let registered:Set<Int> = Set(faces.indices.filter { n in
        let face=faces[n]
        guard let name=face.file else { return true }
        let url=directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath:url.path) {
            CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
        }
        return (CTFontCopyPostScriptName(CTFontCreateWithName(face.postscript as CFString,18,nil)) as String)==face.postscript
    })
    static var available:[Int] { faces.indices.filter { registered.contains($0) || $0>=standard.count && isRegistered(faces[$0]) } }
    private static func isRegistered(_ face:Face) -> Bool {
        (CTFontCopyPostScriptName(CTFontCreateWithName(face.postscript as CFString,18,nil)) as String)==face.postscript
    }
    static func selected(_ i:Int)->Face { faces[faces.indices.contains(i) && (registered.contains(i) || isRegistered(faces[i])) ? i:0] }
}

enum Paper: Int, CaseIterable, Codable {
    case white, oat, fog, leaf, night
    var title:String { ["明亮","书纸","雾灰","浅青","夜间"][rawValue] }
    var hexValue:Int { [0xefefef,0xf6f1e6,0xe8e9eb,0xe0ece6,0x191b1e][rawValue] }
    var background:Color { Color(hex:hexValue) }
    var ink:Color { Color(hex:self == .night ? 0xb8bcc2 : 0x262626) }
}
#if canImport(UIKit)
extension Color {
    // SwiftUI Color → 0xRRGGBB（自定义底色取色器用）
    var hexValue:Int? {
        var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
        guard UIColor(self).getRed(&r,green:&g,blue:&b,alpha:&a) else { return nil }
        return (Int((r*255).rounded())<<16)|(Int((g*255).rounded())<<8)|Int((b*255).rounded())
    }
}
#endif
struct Typography: Equatable, Codable {
    var font = 0
    var fontSchema:Int? = 2
    var weight:Double? = 2
    // 起点式紧凑排版：字号略小、行距与段距收紧，避免段落之间出现大片空白。
    var size:Double = 20
    var kern:Double = 0
    var spacing:Double = 4
    var paragraphGap:Double? = 14
    var margin:Double = 24
    var marginTop:Double = 26
    var marginBottom:Double = 28
    var paper = Paper.white
    // 自定义纸底色（0xRRGGBB）；nil 表示用预设纸张
    var customBackground:Int? = nil
    // 小标题（页眉）到屏幕顶边的距离、信息栏（页脚）到屏幕底边的距离；nil 表示跟随系统安全区
    var headPos:Double? = nil
    var footPos:Double? = nil

    enum CodingKeys: String, CodingKey {
        case font, fontSchema, weight, size, kern, spacing, paragraphGap, margin, marginTop, marginBottom, paper, customBackground, headPos, footPos
    }
}
extension Typography {
    // 旧版本存档缺少新增边距字段，使用 decodeIfPresent 保持兼容。
    init(from decoder:Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        font = try c.decodeIfPresent(Int.self,forKey:.font) ?? 0
        fontSchema = try c.decodeIfPresent(Int.self,forKey:.fontSchema)
        weight = try c.decodeIfPresent(Double.self,forKey:.weight)
        size = try c.decodeIfPresent(Double.self,forKey:.size) ?? 20
        kern = try c.decodeIfPresent(Double.self,forKey:.kern) ?? 0
        spacing = try c.decodeIfPresent(Double.self,forKey:.spacing) ?? 4
        paragraphGap = try c.decodeIfPresent(Double.self,forKey:.paragraphGap)
        margin = try c.decodeIfPresent(Double.self,forKey:.margin) ?? 24
        marginTop = try c.decodeIfPresent(Double.self,forKey:.marginTop) ?? 26
        marginBottom = try c.decodeIfPresent(Double.self,forKey:.marginBottom) ?? 28
        paper = try c.decodeIfPresent(Paper.self,forKey:.paper) ?? .white
        customBackground = try c.decodeIfPresent(Int.self,forKey:.customBackground)
        headPos = try c.decodeIfPresent(Double.self,forKey:.headPos)
        footPos = try c.decodeIfPresent(Double.self,forKey:.footPos)
    }
}
extension Typography {
    // 纸底色：自定义底色优先，否则用预设纸张
    var background:Color {
        if let hex=customBackground { return Color(hex:hex) }
        return paper.background
    }
    // 文字色：自定义底色偏暗时自动换成浅色字，保证看得清
    var ink:Color {
        guard let hex=customBackground else { return paper.ink }
        let r=Double((hex>>16)&255), g=Double((hex>>8)&255), b=Double(hex&255)
        return (0.299*r+0.587*g+0.114*b)/255 < 0.5 ? Paper.night.ink : Paper.white.ink
    }
}
struct PageLayout: Equatable {
    let size:CGSize
    let style:Typography
    let index:Int
    let version:Int
    let scroll:Bool
}
struct Typesetter {
    let engine: CTFramesetter
    let rect:CGPath
    let opening:CGPath
    let rule:CGColor
    let ruleGap:CGFloat
    let content:NSAttributedString
    let start:Int
    var ranges = [CFRange]()
    // Cache a small viewport, never all frames of a long chapter.
    private let frames = NSCache<NSNumber,FrameBox>()
    private final class FrameBox {
        let value:CTFrame
        init(_ frame:CTFrame){value=frame}
    }
    var heights=[CGFloat]()
    static func families(_ font:Int)->[String] {
        let script=ReadingFonts.available.first { ReadingFonts.faces[$0].name.contains("楷") }
        return [ReadingFonts.selected(font).postscript,ReadingFonts.selected(script ?? 0).postscript]
    }

    init(title:String,body:String,bounds:CGSize,style:Typography,faces:[String]?=nil,scroll:Bool=false) {
        frames.countLimit=5
        let heading = NSMutableParagraphStyle()
        // Only the opening frame reserves headroom. Keep the original string offsets for bookmarks.
        let compact=bounds.height<420
        // 起点式章节首页：标题左对齐、粗体，紧接正文，不再居中并留大段空白/分隔线。
        heading.alignment = .left
        heading.paragraphSpacing = compact ? 12:16
        ruleGap=0
        heading.lineSpacing = 2
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .justified
        paragraph.lineSpacing = style.spacing
        paragraph.paragraphSpacing = style.paragraphGap ?? (style.spacing + 4)
        paragraph.firstLineHeadIndent = (style.size + style.kern)*2
        let names=faces ?? Self.families(style.font),family=names[0]
        let color = style.ink.cgColor ?? CGColor(gray:0.16,alpha:1)
        rule=color.copy(alpha:0.68) ?? color
        let titleSize=min(compact ? 22.0:30.0,max(22,style.size+8))
        let titleBase=CTFontCreateWithName(family as CFString,titleSize,nil)
        let titleFont=CTFontCreateCopyWithSymbolicTraits(titleBase,titleSize,nil,.traitBold,.traitBold) ?? titleBase
        let data = NSMutableAttributedString(string:title+"\n",attributes:[
            .font:titleFont,.kern:0.3,
            .paragraphStyle:heading,.foregroundColor:color])
        start = data.length
        let lines = body.split(separator:"\n").map { String($0).clean }.filter { !$0.isEmpty }
        data.append(NSAttributedString(string:lines.joined(separator:"\n"),attributes:[
            .font:CTFontCreateWithName(family as CFString,style.size,nil),.kern:style.kern,
            .strokeWidth:-min(5,max(0,style.weight ?? 0))*0.56,
            .paragraphStyle:paragraph,.foregroundColor:color]))
        content = data
        let framesetter = CTFramesetterCreateWithAttributedString(data)
        engine = framesetter
        let path = CGPath(rect:CGRect(origin:.zero,size:bounds),transform:nil)
        rect = path
        // 首页不再预留大块顶部空白，和普通页使用同一版心。
        let first=path
        opening=first
        var offset = 0
        while offset<data.length {
            let frame = CTFramesetterCreateFrame(framesetter,CFRange(location:offset,length:0),offset==0 ? first:path,nil)
            let r = CTFrameGetVisibleStringRange(frame)
            guard r.length>0 else { break }
            if Task.isCancelled { break }
            if ranges.count<2 {frames.setObject(FrameBox(frame),forKey:NSNumber(value:ranges.count))}
            ranges.append(r);offset+=r.length
            if scroll {
                // Remove unused space at text tile boundaries, preserving paragraph leading.
                let lines=CTFrameGetLines(frame) as! [CTLine]
                var point=CGPoint.zero,descent:CGFloat=0
                if let last=lines.last {
                    CTFrameGetLineOrigins(frame,CFRange(location:lines.count-1,length:1),&point)
                    CTLineGetTypographicBounds(last,nil,&descent,nil)
                }
                let paragraphEnd=data.mutableString.character(at:offset-1)==10
                let gap=offset==data.length ? 26:style.spacing+(paragraphEnd ? paragraph.paragraphSpacing:0)
                heights.append(ceil(bounds.height-point.y+descent+gap))
            }
        }
    }
    func page(for offset:Int)->Int {
        ranges.lastIndex { $0.location <= offset } ?? 0
    }
    func frame(_ page:Int)->CTFrame {
        let key=NSNumber(value:page)
        if let hit=frames.object(forKey:key) {return hit.value}
        let value=CTFramesetterCreateFrame(engine,CFRange(location:ranges[page].location,length:0),page==0 ? opening:rect,nil)
        frames.setObject(FrameBox(value),forKey:key)
        return value
    }
}
extension Typesetter {
    func draw(_ page:Int,in cg:CGContext,size:CGSize) {
        cg.saveGState()
        defer {cg.restoreGState()}
        cg.textMatrix = .identity
        cg.translateBy(x:0,y:size.height)
        cg.scaleBy(x:1,y:-1)
        let frame=self.frame(page)
        CTFrameDraw(frame,cg)
    }
}
struct PrintedPage: View, Equatable {
    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.page==rhs.page && lhs.layout.engine === rhs.layout.engine
    }
    let layout:Typesetter
    let page:Int
    var body:some View {
        Canvas { ctx,size in
            ctx.withCGContext { cg in
                layout.draw(page,in:cg,size:size)
            }
        }.accessibilityElement(children:.ignore)
        .accessibilityLabel((layout.content.string as NSString).substring(with:NSRange(location:layout.ranges[page].location,length:layout.ranges[page].length)))
    }
}

enum WallpaperFile {
    static var url:URL { Disk.folder.appendingPathComponent("reading-background.jpg") }

    static func load() async -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src,0,nil)
    }

    static func read(_ url:URL) async throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if (try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0) > 40_000_000 {
            throw Issue("图片超过 40 MB，请选择较小的图片")
        }
        let bytes=try Data(contentsOf:url)
        return try imageData(bytes)
    }

    static func imageData(_ bytes:Data) throws -> Data {
        guard bytes.count<=40_000_000 else { throw Issue("文件超过 40 MB") }
        let first=bytes.prefix(128).first { ![9,10,13,32,239,187,191].contains($0) }
        guard first==123 || first==91 || first==34 else { return bytes }
        func extract(_ item:Any,_ depth:Int)->Data? {
            guard depth<6 else { return nil }
            if var text=item as? String {
                if text.hasPrefix("data:image/"),let comma=text.firstIndex(of:",") { text=String(text[text.index(after:comma)...]) }
                guard let data=Data(base64Encoded:text,options:.ignoreUnknownCharacters),
                      CGImageSourceCreateWithData(data as CFData,nil) != nil else { return nil }
                return data
            }
            if let object=item as? [String:Any] {
                for key in ["image","background","wallpaper","base64","data","imageBase64","backgroundImage","images"] {
                    if let value=object[key],let result=extract(value,depth+1) { return result }
                }
            } else if let array=item as? [Any] {
                for value in array.prefix(32) { if let data=extract(value,depth+1) { return data } }
            }
            return nil
        }
        guard let json=try? JSONSerialization.jsonObject(with:bytes,options:.fragmentsAllowed),
              let data=extract(json,0) else { throw Issue("JSON 需包含 Base64 图片或图片数据地址") }
        return data
    }
    static func install(_ data:Data) async throws -> CGImage {
        guard data.count <= 40_000_000 else { throw Issue("图片超过 40 MB，请选择较小的图片") }
        let options:[CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:2560,
            kCGImageSourceShouldCacheImmediately:true
        ]
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else {
            throw Issue("无法读取图片，请换一张 JPEG、PNG 或 HEIC 图片")
        }
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil) else {
            throw Issue("无法准备背景图片")
        }
        CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:0.91] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let encoded = CGImageSourceCreateWithData(bytes,nil),
              let decoded = CGImageSourceCreateImageAtIndex(encoded,0,nil) else { throw Issue("无法保存背景图片") }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at:Disk.folder,withIntermediateDirectories:true)
        try (bytes as Data).write(to:url,options:.atomic)
        return decoded
    }
}

@MainActor @Observable final class PageWallpaper {
    private(set) var image:CGImage?
    private(set) var working = false
    private let defaults:UserDefaults
    var strength:Double {
        didSet { defaults.set(strength,forKey:"wallpaperStrength") }
    }
    var enabled:Bool {
        didSet { defaults.set(enabled,forKey:"wallpaperEnabled") }
    }
    init(defaults:UserDefaults = .standard) {
        self.defaults = defaults
        strength = defaults.object(forKey:"wallpaperStrength") as? Double ?? 0.22
        enabled = defaults.bool(forKey:"wallpaperEnabled")
    }
    func restore() async {
        guard image==nil else { return }
        let stored = await WallpaperFile.load()
        if !working && image==nil { image = stored }
    }
    func install(_ data:Data) async throws {
        guard !working else { return }
        working = true
        defer { working=false }
        image = try await WallpaperFile.install(data)
        enabled=true
    }
    func reset() {
        enabled=false
        strength=0.22
    }
}

struct ReadingBackground:View {
    let style:Typography
    let wallpaper:PageWallpaper
    var body:some View {
        style.background.overlay {
            if wallpaper.enabled, let image = wallpaper.image {
                GeometryReader { proxy in
                    Image(decorative:image,scale:1).resizable().scaledToFill()
                        .frame(width:proxy.size.width,height:proxy.size.height)
                        .clipped()
                        .opacity(wallpaper.strength * (style.paper == .night ? 0.65:1))
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct BackgroundControls:View {
    let style:Typography
    @Bindable var wallpaper:PageWallpaper
    @State private var photo:PhotosPickerItem?
    @State private var files = false
    @State private var problem:String?
    @State private var reading = false
    var body:some View {
        VStack(spacing:12) {
            HStack {
                Text("图片背景").font(.subheadline.weight(.medium))
                Spacer()
                if reading { ProgressView().controlSize(.small) }
                PhotosPicker(selection:$photo,matching:.images) {
                    Label("相册",systemImage:"photo").padding(.horizontal,13).frame(height:42)
                }.crystal(Capsule(),press:true)
                Button { files=true } label:{
                    Label("文件",systemImage:"folder").padding(.horizontal,13).frame(height:42)
                }.crystal(Capsule(),press:true)
            }.buttonStyle(.plain).disabled(reading)
            if wallpaper.image != nil {
                HStack {
                    Text(wallpaper.enabled ? "淡一点":"使用已选图片").font(.footnote).foregroundStyle(.secondary)
                    if wallpaper.enabled {
                        Slider(value:$wallpaper.strength,in:0.05...0.60,step:0.01).accessibilityLabel("背景图片浓度")
                        Text(wallpaper.strength,format:.percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
                    } else { Spacer() }
                    Button(wallpaper.enabled ? "纯色":"启用") { wallpaper.enabled.toggle() }.font(.subheadline)
                }
                ReadingBackground(style:style,wallpaper:wallpaper)
                    .frame(height:68)
                    .overlay { Text("浮生若梦，为欢几何？").font(.custom(ReadingFonts.selected(style.font).postscript,size:18)).foregroundStyle(style.ink) }
                    .clipShape(RoundedRectangle(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).stroke(.secondary.opacity(0.18),lineWidth:0.5))
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented:$files,allowedContentTypes:[.image,.json,.data]) { result in
            switch result {
            case .success(let url): Task { await apply { try await WallpaperFile.read(url) } }
            case .failure(let error): problem=error.localizedDescription
            }
        }
        .onChange(of:photo) { _,item in
            guard let item else { return }
            Task {
                await apply {
                    guard let data = try await item.loadTransferable(type:Data.self) else { throw Issue("未能读取照片") }
                    return data
                }
                photo=nil
            }
        }
        .interactiveDismissDisabled(reading)
    }
    func apply(_ data:() async throws -> Data) async {
        guard !reading else { return }
        reading=true
        problem=nil
        defer { reading=false }
        do { try await wallpaper.install(data()) }
        catch { problem=error.localizedDescription }
    }
}

enum TurnStyle:String,CaseIterable {
    case instant,smooth,curl,vertical
    var title:String { switch self {
        case .instant:"无动画"
        case .smooth:"平滑"
        case .curl:"仿真"
        case .vertical:"上下滚动"
    } }
    var glyph:Path {
        Path { p in
            switch self {
            case .instant:
                p.addRoundedRect(in:CGRect(x:4.5,y:2,width:15,height:20),cornerSize:CGSize(width:2,height:2))
                p.move(to:CGPoint(x:9,y:18));p.addLine(to:CGPoint(x:15,y:18))
            case .smooth:
                p.addRoundedRect(in:CGRect(x:7,y:4,width:14,height:18),cornerSize:CGSize(width:2,height:2))
                p.move(to:CGPoint(x:3,y:17));p.addLine(to:CGPoint(x:3,y:4))
                p.addQuadCurve(to:CGPoint(x:5,y:2),control:CGPoint(x:3,y:2))
                p.addLine(to:CGPoint(x:16,y:2))
            case .curl:
                p.move(to:CGPoint(x:12,y:22));p.addLine(to:CGPoint(x:6,y:22))
                p.addQuadCurve(to:CGPoint(x:4,y:20),control:CGPoint(x:4,y:22))
                p.addLine(to:CGPoint(x:4,y:4))
                p.addQuadCurve(to:CGPoint(x:6,y:2),control:CGPoint(x:4,y:2))
                p.addLine(to:CGPoint(x:18,y:2))
                p.addQuadCurve(to:CGPoint(x:20,y:4),control:CGPoint(x:20,y:2))
                p.addLine(to:CGPoint(x:20,y:14))
                p.addQuadCurve(to:CGPoint(x:12,y:22),control:CGPoint(x:18,y:19))
                p.addQuadCurve(to:CGPoint(x:20,y:14),control:CGPoint(x:14,y:13))
            case .vertical:
                p.move(to:CGPoint(x:12,y:2));p.addLine(to:CGPoint(x:12,y:22))
                for y:CGFloat in [2,22] {
                    p.move(to:CGPoint(x:7,y:y==2 ? 7:17));p.addLine(to:CGPoint(x:12,y:y));p.addLine(to:CGPoint(x:17,y:y==2 ? 7:17))
                }
            }
        }
    }
}
struct OptionGlass:ViewModifier {
    let selected:Bool
    func body(content:Content)->some View {
        content.crystal(Capsule(),press:true)
            .overlay { Capsule().strokeBorder(Color.primary.opacity(selected ? 0.55:0.03),lineWidth:selected ? 1.1:0.6).allowsHitTesting(false) }
            .shadow(color:.black.opacity(selected ? 0.09:0.025),radius:6,y:3)
    }
}
struct ReadingOptions:View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @AppStorage("reader.pinNavigation") private var pinned=false
    @AppStorage("reader.hideStatus") private var hideStatus=false
    @AppStorage("reader.hideFolio") private var hideFolio=false
    @AppStorage("reader.volume") private var volume=false
    @AppStorage("reader.bothNext") private var bothNext=false
    @AppStorage("reader.turnStyle") private var turnStyle=TurnStyle.smooth
    @AppStorage("reader.slideMs") private var slideMs=330.0
    @Bindable var wallpaper:PageWallpaper
    @State private var chooseFont=false
    @State private var pickFont=false
    @State private var fontProblem:String?
    @State private var importing=false
    @State private var section=0
    @State private var resetting=false
    @Binding var style:Typography
    private var accent:Color { Color.primary }
    var body:some View {
        VStack(spacing:16) {
            HStack {
                Text("阅读设置").font(.system(size:21,weight:.bold))
                Spacer()
                Button { resetting=true } label:{
                    Label("恢复默认",systemImage:"arrow.counterclockwise").font(.system(size:13,weight:.medium))
                        .padding(.horizontal,13).frame(height:38).contentShape(Capsule())
                }.buttonStyle(.plain).crystal(Capsule(),press:true)
                Button { dismiss() } label:{
                    Image(systemName:"checkmark").font(.system(size:16,weight:.semibold)).frame(width:44,height:44)
                }.buttonStyle(.plain).crystal(Circle(),press:true).accessibilityLabel("完成")
            }
            HStack(spacing:9) {
                ForEach(0..<3,id:\.self) { i in
                    Button { section=i } label:{
                        HStack(spacing:6) {
                            Image(systemName:["textformat.size","book.pages","sun.max"][i]).font(.system(size:15))
                            Text(["排版","翻页","显示"][i]).font(.system(size:15,weight:.semibold))
                        }.frame(maxWidth:.infinity,minHeight:44).contentShape(Capsule())
                            .foregroundStyle(Color.primary.opacity(section==i ? 1:0.62))
                            .modifier(OptionGlass(selected:section==i))
                    }.buttonStyle(.plain).accessibilityAddTraits(section==i ? .isSelected:[])
                }
            }.glassGroup(distance:5)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    switch section {
                    case 1: turning
                    case 2: display
                    default: typography
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4).padding(.horizontal,2)
            }.scrollIndicators(.hidden)
        }.padding(.horizontal,20).padding(.top,18).tint(accent)
        .background((scheme == .dark ? Color(hex:0x121214):Color.white).ignoresSafeArea())
        .confirmationDialog("恢复默认阅读设置？",isPresented:$resetting,titleVisibility:.visible) {
            Button("恢复默认",role:.destructive) {
                style=Typography();pinned=false;hideStatus=false;hideFolio=false;bothNext=false;volume=false;turnStyle = .smooth;slideMs=330;wallpaper.reset()
            }
        }
    }
    private var turning:some View {
        Group {
            HStack(spacing:8) {
                ForEach(TurnStyle.allCases,id:\.self) { item in
                    Button { turnStyle=item } label:{
                        VStack(spacing:9) {
                            item.glyph.stroke(style:StrokeStyle(lineWidth:1.15,lineCap:.round,lineJoin:.round))
                                .frame(width:24,height:24).accessibilityHidden(true)
                            Text(item.title).font(.system(size:14,weight:turnStyle==item ? .medium:.regular))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Capsule().fill(turnStyle==item ? accent:Color.clear).frame(width:18,height:2)
                        }.frame(maxWidth:.infinity,minHeight:79).contentShape(Rectangle())
                            .foregroundStyle(turnStyle==item ? accent:Color.primary.opacity(0.68))
                    }.buttonStyle(.plain).accessibilityAddTraits(turnStyle==item ? .isSelected:[])
                }
            }
            Text(turnStyle == .vertical ? "上下连续滚动，松手后自然减速。轻点中间打开菜单。" : "左滑下一页，右滑上一页。轻点中间打开菜单。")
                .font(.footnote).foregroundStyle(.secondary)
            if turnStyle == .smooth {
                Text("翻页速度").font(.headline).padding(.top,2)
                row("翻页时长",$slideMs,160...900,20)
                Text("数值越小翻得越快，默认 300 毫秒（整页一起匀速翻动）。").font(.footnote).foregroundStyle(.secondary)
            }
            HStack { Text("轻点左右两侧均翻到下一页");Spacer();Toggle("轻点左右两侧均翻到下一页",isOn:$bothNext).labelsHidden() }.frame(minHeight:48)
            Divider()
            HStack { Text("音量键翻页");Spacer();Toggle("音量键翻页",isOn:$volume).labelsHidden() }.frame(minHeight:48)
            Text("音量减翻到下一页，音量加返回上一页。iPhone 会同时调整音量，达到上下限后同向按键无效。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.font(.system(size:16)).toggleStyle(.switch)
    }
    private var currentPaper:Paper? { wallpaper.enabled ? nil : style.paper }
    private func swatch(_ paper:Paper)->some View {
        let selected=currentPaper==paper
        return Button {
            style.paper=paper
            wallpaper.enabled=false
        } label:{
            Capsule().fill(paper.background).frame(width:68,height:44)
                .overlay { Capsule().strokeBorder(selected ? accent:Color.secondary.opacity(0.24),lineWidth:selected ? 1.7:0.7) }
                .overlay {
                    if selected { Image(systemName:"checkmark").font(.system(size:15,weight:.semibold)).foregroundStyle(paper.ink) }
                }.contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityLabel(paper.title).accessibilityAddTraits(selected ? .isSelected:[]).id(paper)
    }
    private var paperStrip:some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing:10) {
                    ForEach(Paper.allCases,id:\.self) { paper in
                        swatch(paper)
                    }
                }
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize,axes:.horizontal)
            .onChange(of:currentPaper,initial:true) { _,id in
                if let id { proxy.scrollTo(id) }
            }
        }.frame(height:46)
    }
    private var display:some View {
        Group {
            HStack { Text("隐藏系统状态栏");Spacer();Toggle("隐藏系统状态栏",isOn:$hideStatus).labelsHidden() }.frame(minHeight:46)
            HStack { Text("隐藏底部页码条");Spacer();Toggle("隐藏底部页码条",isOn:$hideFolio).labelsHidden() }.frame(minHeight:46)
            HStack { Text("常驻书名操作栏");Spacer();Toggle("常驻书名操作栏",isOn:$pinned).labelsHidden() }.frame(minHeight:46)
            Divider()
            Text("阅读背景").font(.headline)
            paperStrip
            BackgroundControls(style:style,wallpaper:wallpaper)
            #if os(iOS)
            HStack {
                Text("自定义底色")
                Spacer()
                ColorPicker("自定义底色", selection:Binding(
                    get:{ Color(hex:style.customBackground ?? style.paper.hexValue) },
                    set:{ picked in style.customBackground=picked.hexValue }), supportsOpacity:false)
                    .labelsHidden()
            }.frame(minHeight:46)
            if style.customBackground != nil {
                Button("恢复预设底色") { style.customBackground=nil }.font(.subheadline)
            }
            Text("选一种颜色做阅读页底色；文字颜色会按深浅自动调整。上面 5 种纸张与图片背景仍然可用。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            #endif
        }.toggleStyle(.switch)
    }
    private var typography:some View {
        Group {
            Button { chooseFont=true } label:{
                HStack {
                    Text("正文字体").font(.system(size:15))
                    Spacer()
                    let face=ReadingFonts.selected(style.font)
                    Text(face.name).font(.custom(face.postscript,size:18)).lineLimit(1)
                    Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.padding(.horizontal,17).frame(height:54).crystal(Capsule(),press:true)
            }.buttonStyle(.plain)
            .sheet(isPresented:$chooseFont) {
                VStack(spacing:0) {
                    HStack {
                        Text("正文字体").font(.headline);Spacer()
                        Button { pickFont=true } label:{ Label("导入",systemImage:"plus") }.disabled(importing)
                        Button("完成") { chooseFont=false }.padding(.leading,10)
                    }.padding(20)
                    if importing { ProgressView("导入字体…") }
                    if let fontProblem { Text(fontProblem).font(.caption).foregroundStyle(.red).padding(.horizontal) }
                    ScrollView {
                        VStack(spacing:4) {
                            ForEach(ReadingFonts.available,id:\.self) { i in
                                let face=ReadingFonts.faces[i]
                                Button { style.font=i;chooseFont=false } label:{
                                    HStack {
                                        VStack(alignment:.leading,spacing:6) {
                                            Text(face.name).font(.caption).foregroundStyle(.secondary)
                                            Text("行到水穷处，坐看云起时。").font(.custom(face.postscript,size:19)).lineLimit(1).minimumScaleFactor(0.72)
                                        }
                                        Spacer()
                                        if style.font==i { Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.primary) }
                                    }.padding(.horizontal,14).frame(height:72)
                                        .background(style.font==i ? Color.primary.opacity(0.08):.clear,in:RoundedRectangle(cornerRadius:15)).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }.padding(.horizontal,12)
                    }
                }.fileImporter(isPresented:$pickFont,allowedContentTypes:[.font]+["otf","ttf","ttc","otc"].compactMap { UTType(filenameExtension:$0) }) { result in
                    guard case .success(let url)=result else { return }
                    importing=true; fontProblem=nil
                    Task { @MainActor in
                        defer { importing=false }
                        do {
                            style.font=try ReadingFonts.importFile(url)
                            chooseFont=false
                        } catch { fontProblem=error.localizedDescription }
                    }
                }.presentationDetents([.height(535),.large]).presentationDragIndicator(.visible)
                #if os(macOS)
                .frame(width:385,height:550)
                #endif
            }
            VStack(spacing:4) {
                row("字号",$style.size,14...32,1)
                row("字重",Binding(get:{ style.weight ?? 2 },set:{ style.weight=$0 }),0...5,1)
                row("行距",$style.spacing,2...18,1)
                row("段距",Binding(get:{ style.paragraphGap ?? 14 },set:{ style.paragraphGap=$0 }),0...36,1)
                row("字距",$style.kern,0...4,0.5)
                row("边距",$style.margin,14...42,2)
                row("上边距",$style.marginTop,0...80,2)
                row("下边距",$style.marginBottom,0...120,2)
            }
            // 与安卓「页眉页脚位置」一致：0 表示贴着屏幕最顶／最底边，不调时跟随系统安全区
            Text("页眉页脚位置").font(.headline).padding(.top,2)
            VStack(spacing:4) {
                row("小标题位置",headPosBinding,0...max(80,Self.safeTop+60),1,62)
                row("信息栏位置",footPosBinding,0...max(80,Self.safeBottom+60),1,62)
            }
            Text("0 表示贴着手机屏幕最顶／最底边；不调时跟随系统安全区。调整后正文区域会跟着一起移动。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
    // 设置页里拿不到阅读页的几何信息，直接取当前窗口的安全区
    private static var safeTop:Double {
        #if os(iOS)
        let scene=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window=scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        return Double(window?.safeAreaInsets.top ?? 0)
        #else
        return 0
        #endif
    }
    private static var safeBottom:Double {
        #if os(iOS)
        let scene=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window=scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        return Double(window?.safeAreaInsets.bottom ?? 0)
        #else
        return 0
        #endif
    }
    private var headPosBinding:Binding<Double> {
        Binding(get:{ style.headPos ?? Self.safeTop },set:{ style.headPos=$0 })
    }
    private var footPosBinding:Binding<Double> {
        Binding(get:{ style.footPos ?? Self.safeBottom },set:{ style.footPos=$0 })
    }
    func row(_ title:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,_ step:Double,_ titleWidth:CGFloat=44)->some View {
        HStack(spacing:5) {
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:15,weight:.medium)).lineLimit(1).minimumScaleFactor(0.6)
                Text(value.wrappedValue.formatted()).font(.system(size:13).monospacedDigit()).foregroundStyle(accent)
            }.frame(width:titleWidth,alignment:.leading)
            stepButton(title,"minus",value,range,-step)
            GeometryReader { g in
                let travel=max(1,g.size.width-24)
                let fraction=(value.wrappedValue-range.lowerBound)/(range.upperBound-range.lowerBound)
                ZStack(alignment:.leading) {
                    Capsule().fill(.secondary.opacity(0.16)).frame(height:5)
                    Capsule().fill(accent).frame(width:12+travel*fraction,height:5)
                    Circle().fill(.white).frame(width:24,height:24)
                        .shadow(color:.black.opacity(0.18),radius:4,y:2)
                        .overlay(Circle().stroke(accent.opacity(0.15),lineWidth:0.7)).offset(x:travel*fraction)
                }.frame(height:44).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { event in
                    let f=max(0,min(1,(event.location.x-12)/travel))
                    let next=range.lowerBound+(Double(f)*(range.upperBound-range.lowerBound)/step).rounded()*step
                    if value.wrappedValue != next { value.wrappedValue=next }
                })
            }.frame(height:44).accessibilityElement().accessibilityLabel(title)
                .accessibilityValue(value.wrappedValue.formatted())
                .accessibilityAdjustableAction { direction in
                    value.wrappedValue=min(range.upperBound,max(range.lowerBound,value.wrappedValue+(direction == .increment ? step:-step)))
                }
            stepButton(title,"plus",value,range,step)
        }.frame(minHeight:60)
    }
    func stepButton(_ title:String,_ symbol:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,_ delta:Double)->some View {
        let next=min(range.upperBound,max(range.lowerBound,value.wrappedValue+delta))
        return Button { value.wrappedValue=next } label:{
            Image(systemName:symbol).font(.system(size:14,weight:.medium)).frame(width:33,height:33)
                .crystal(Circle(),press:true).frame(width:44,height:44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(next==value.wrappedValue).accessibilityLabel((delta>0 ? "增大":"减小")+title)
    }
}
