import SwiftUI
import ImageIO

extension Color {
    static let accentInk = Color(red:0.105,green:0.445,blue:0.952)
    init(hex:Int) { self.init(red:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255) }
}
private enum ShelfImages {
    static let cache:NSCache<NSURL,CGImage> = {
        let cache=NSCache<NSURL,CGImage>()
        cache.totalCostLimit=36*1024*1024
        return cache
    }()
    static func image(_ url:URL)->CGImage? {
        if let image=cache.object(forKey:url as NSURL) { return image }
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:1024]
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { return nil }
        cache.setObject(image,forKey:url as NSURL,cost:image.height*image.bytesPerRow)
        return image
    }
}
private struct CoverInk {
    let top:Int,bottom:Int,ink:Int
    static let all:[CoverInk]=[
        CoverInk(top:0xF2D9B2,bottom:0xDFB27C,ink:0x5C3A19),
        CoverInk(top:0xD65A3C,bottom:0xA53323,ink:0xFFF1D0),
        CoverInk(top:0xBFD6E4,bottom:0x8DB0C5,ink:0x1D3A4A),
        CoverInk(top:0x33766F,bottom:0x1B4A47,ink:0xF3E8C6),
        CoverInk(top:0x8070B6,bottom:0x5A4C8E,ink:0xF5EFFD),
        CoverInk(top:0x5B7FA8,bottom:0x2C4A6B,ink:0xEAF3FD),
        CoverInk(top:0xB9A06A,bottom:0x8A7344,ink:0xFDF6E0),
        CoverInk(top:0xE0A8A2,bottom:0xBD6F66,ink:0xFFF4EF),
        CoverInk(top:0x9AA8A0,bottom:0x5F7268,ink:0xF2F7F3)
    ]
    static func tone(_ title:String,_ author:String)->CoverInk {
        var h:UInt32=2166136261
        for byte in (title+"|"+author).utf8 { h=(h^UInt32(byte))&*16777619 }
        return all[Int(h%9)]
    }
    static func short(_ title:String)->String {
        var t=title
        if let r=t.range(of:"^[a-z0-9][a-z0-9._-]*\\.[a-z]{2,}[@\\s:：·_-]*",options:.regularExpression) { t.removeSubrange(r) }
        t=t.replacingOccurrences(of:"[《》「」【】\\[\\]<>]",with:"",options:.regularExpression)
        t=t.replacingOccurrences(of:"[：:，,。.！!？?、·\\s]",with:"",options:.regularExpression)
        t=t.replacingOccurrences(of:"^[·:：、,，.。-]+",with:"",options:.regularExpression)
        let chars=Array(t)
        return chars.isEmpty ? "未命名":String(chars.prefix(5))
    }
    static func full(_ title:String)->String {
        var t=title
        if let r=t.range(of:"^[a-z0-9][a-z0-9._-]*\\.[a-z]{2,}[@\\s:：·_-]*",options:.regularExpression) { t.removeSubrange(r) }
        t=t.replacingOccurrences(of:"([：:，,。.！!？?、])\\s+",with:"$1",options:.regularExpression)
        t=t.replacingOccurrences(of:"^\\s+|\\s+$",with:"",options:.regularExpression)
        return t.isEmpty ? title:t
    }
}

struct Cover: View {
    @Environment(\.colorScheme) private var scheme
    let book: Book
    var ratio:CGFloat=0.694
    private var image:CGImage? {
        book.coverFile.flatMap { ShelfImages.image(Disk.folder.appendingPathComponent($0)) }
    }
    var body: some View {
        Color.clear.aspectRatio(ratio,contentMode:.fit)
            .overlay {
                GeometryReader { g in
                    if let image { photo(image,size:g.size) } else { placeholder(size:g.size) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:image == nil ? 6:3))
            .overlay {
                if image == nil {
                    RoundedRectangle(cornerRadius:6).stroke(scheme == .dark ? Color.white.opacity(0.08):Color(hex:0xE6E8EB),lineWidth:1)
                } else {
                    RoundedRectangle(cornerRadius:3).stroke(.black.opacity(0.06),lineWidth:0.5)
                }
            }
            .shadow(color:.black.opacity(image == nil ? 0.07:0.13),radius:image == nil ? 2:3,y:2)
            .accessibilityHidden(true)
    }
    private func photo(_ image:CGImage,size:CGSize)->some View {
        let w=size.width
        let tone=CoverInk.tone(book.title,book.author)
        return ZStack {
            LinearGradient(colors:[Color(hex:tone.top),Color(hex:tone.bottom)],startPoint:.topLeading,endPoint:.bottomTrailing)
            Image(decorative:image,scale:1).resizable().scaledToFill()
                .frame(width:w,height:size.height).clipped()
            LinearGradient(stops:[.init(color:.black.opacity(0.16),location:0),.init(color:.clear,location:0.04),.init(color:.white.opacity(0.2),location:0.06),.init(color:.black.opacity(0.04),location:0.10),.init(color:.clear,location:0.16)],startPoint:.leading,endPoint:.trailing)
        }
    }
    // 无封面本地书：浅灰文字占位封面（左上书名、底部 - TXT -），列表/图墙/详情统一
    private func placeholder(size:CGSize)->some View {
        let w=size.width
        let dark=scheme == .dark
        return ZStack(alignment:.topLeading) {
            LinearGradient(colors:dark ? [Color(hex:0x242C33),Color(hex:0x1D242A)]:[Color(hex:0xF8F9FA),Color(hex:0xF1F2F4)],startPoint:.top,endPoint:.bottom)
            Text(CoverInk.full(book.title))
                .font(.system(size:max(w*0.132,8.4),weight:.medium))
                .lineSpacing(max(w*0.033,2.4))
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .foregroundStyle(Color(hex:dark ? 0x9AA4AE:0x6F7175))
                .frame(width:w*0.82,alignment:.leading)
                .padding(.leading,w*0.10).padding(.top,w*0.085)
            Text("- TXT -")
                .font(.system(size:max(w*0.104,6.4),weight:.medium))
                .tracking(max(w*0.008,0.4))
                .foregroundStyle(Color(hex:dark ? 0x64707C:0xA5A7AB))
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
                .padding(.bottom,w*0.085)
        }.frame(width:w,height:size.height)
    }
}

// Quantize by hue, so white margins and black lettering do not muddy the tint.
enum CoverColor {
    static func pigment(_ url:URL)->Int? {
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:64]
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { return nil }
        let side=36
        guard let context=CGContext(data:nil,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue),
              let data=context.data?.assumingMemoryBound(to:UInt8.self) else { return nil }
        context.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
        var bins=Array(repeating:SIMD4<Double>.zero,count:24)
        for i in stride(from:0,to:side*side*4,by:4) where data[i+3]>185 {
            let r=Double(data[i]),g=Double(data[i+1]),b=Double(data[i+2])
            let high=max(r,g,b),low=min(r,g,b),chroma=high-low
            guard high>36, chroma>15 else { continue }
            let hue = high==r ? (g-b)/chroma : high==g ? 2+(b-r)/chroma : 4+(r-g)/chroma
            let bucket=Int((hue*4+24).rounded())%24
            bins[bucket] += SIMD4(r,g,b,1)*chroma
        }
        let swatches=bins.indices.map { bins[($0+23)%24]*0.45+bins[$0]+bins[($0+1)%24]*0.45 }
        guard let best=swatches.max(by:{$0.w<$1.w}),best.w>240 else { return nil }
        let rgb=best/best.w
        let high=max(rgb.x,rgb.y,rgb.z),low=min(rgb.x,rgb.y,rgb.z)
        func channel(_ value:Double)->Int { Int(90+130*(value-low)/max(35,high-low)) }
        return channel(rgb.x)*65536+channel(rgb.y)*256+channel(rgb.z)
    }
}
extension Book {
    var hue:Color {
        Color(hex:[0x6787BE,0x267597,0xCE9146,0xC36151,0x7A9ABC,0xD98E49,0x509E9C,0xE45B41,0xEA7CA2,0x537AD4][min(9,max(0,art))])
    }
}
private struct ShelfGlyph:View {
    @Environment(\.colorScheme) private var mode
    let symbol:String
    init(_ symbol:String) { self.symbol=symbol }
    var body:some View {
        Image(systemName:symbol).renderingMode(.template).symbolRenderingMode(.monochrome)
            .foregroundStyle(Color(hex:mode == .dark ? 0xeff5fa:0x203340))
    }
}

struct BookRail:View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduce
    let books:[Book]
    @Binding var selection:Int
    @State private var displacement:CGFloat = 0
    var width:CGFloat=144
    var reveal:()->Void={}
    private var step:CGFloat { width*0.96+16 }
    func resolved(_ n:Int)->Int { (n % books.count + books.count) % books.count }
    func tile(_ n:Int, in size:CGSize)->some View {
        let delta = CGFloat(n-selection) + displacement/step
        let distance:CGFloat = min(1,abs(delta))
        let position=CGPoint(x:size.width*0.5+step*delta,y:size.height*0.5+distance*6)
        let zoom:CGFloat=1-distance*0.2
        let card=Cover(book:books[resolved(n)])
            .frame(width:width,height:width*1.44)
            .shadow(color:Color.black.opacity(0.17),radius:13,x:0,y:11)
            .scaleEffect(zoom)
        #if os(iOS)
        let angle:Double=reduce ? 0 : -Double(max(-1,min(delta,1)))*24
        let rotated=card.rotation3DEffect(.degrees(angle),axis:(x:0,y:1,z:0),perspective:0.44)
        #else
        let rotated=card
        #endif
        return rotated.opacity(1-Double(distance)*0.31)
            .position(position).zIndex(3-Double(abs(delta)))
    }
    var body:some View {
        let center = resolved(selection)
        let book = books[center]
        let awards=BookHonor.list(book,in:library.state.awards)
        VStack(spacing:0) {
            GeometryReader { proxy in
                ZStack {
                    ForEach((selection-2)..<(selection+3),id:\.self) { n in
                        if books.count>1 || n==selection { tile(n,in:proxy.size) }
                    }
                }.frame(width:proxy.size.width,height:proxy.size.height)
                .contentShape(Rectangle())
                .overlay {
                    HStack(spacing:0) {
                        ForEach(-1...1,id:\.self) { side in
                            Button {
                                if side==0 || books.count==1 { library.open(book) }
                                else { settle(selection+side) }
                            } label:{
                                Color.clear.frame(width:side==0 ? min(proxy.size.width,width*1.1):nil)
                                    .frame(maxWidth:side==0 ? min(proxy.size.width,width*1.1):.infinity,maxHeight:.infinity).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .highPriorityGesture(DragGesture(minimumDistance:9).onChanged { gesture in
                    let dx = gesture.translation.width
                    if gesture.translation.height < -38 && -gesture.translation.height>abs(dx)*1.12 { reveal();return }
                    if abs(dx)>abs(gesture.translation.height) {
                        let end = books.count==1
                        displacement = min(step*1.1,max(-step*1.1,dx*(end ? 0.22 : 1)))
                    }
                }.onEnded { gesture in
                    let dx = gesture.predictedEndTranslation.width
                    let change = abs(dx)>41 && abs(displacement)>6 && abs(dx)>abs(gesture.predictedEndTranslation.height)
                    settle(selection + (change ? (dx<0 ? 1:-1):0))
                })
            }.frame(height:width*1.44+60)
            .accessibilityElement(children:.ignore).accessibilityLabel("选书，\(book.title)")
            .accessibilityAdjustableAction { direction in settle(selection + (direction == .increment ? 1:-1)) }
            let fraction = min(1,max(0,book.progress ?? 0))
            HStack(spacing:9) {
                Text(book.title).font(.system(size:25,weight:.semibold,design:.serif))
                    .lineLimit(1).minimumScaleFactor(0.8)
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.15),lineWidth:2)
                    if fraction>0 {
                        Circle().trim(from:0,to:CGFloat(fraction))
                            .stroke(Color.primary.opacity(0.78),style:StrokeStyle(lineWidth:2,lineCap:.round))
                            .rotationEffect(.degrees(-90))
                    }
                }.frame(width:16,height:16).accessibilityElement()
                    .accessibilityLabel("阅读进度").accessibilityValue("\(Int(fraction*100))%")
            }.padding(.horizontal,26).contentTransition(.opacity)
            if !awards.isEmpty {
                Button { library.details=book } label:{ ShelfHonor(awards:awards) }
                    .buttonStyle(.plain).padding(.top,10)
            }
            HStack(spacing:10) {
            Button { library.open(book) } label:{
                HStack(spacing:7) {
                    ShelfGlyph("book.fill").font(.system(size:15))
                    Text(book.progress == nil ? "开始阅读":"继续阅读").font(.system(size:15,weight:.semibold))
                }.frame(width:142,height:45).foregroundStyle(Color(hex:scheme == .dark ? 0xEFF5FA:0x203340)).contentShape(Capsule())
            }.buttonStyle(.plain).crystal(Capsule(),press:true)
            Button { library.details=book } label:{
                ShelfGlyph("ellipsis").frame(width:45,height:45).contentShape(Circle())
            }.buttonStyle(.plain).crystal(Circle(),press:true).accessibilityLabel("书籍详情、更换封面")
            }.glassGroup().padding(.top,awards.isEmpty ? 24:19)
            HStack(spacing:5) {
                if books.count>9 { Text("\(center+1) / \(books.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                else { ForEach(books.indices,id:\.self) { i in
                    Capsule().fill(Color.primary.opacity(i==center ? 0.68:0.17)).frame(width:i==center ? 15:4,height:4)
                } }
            }.padding(.top,16)
        }.sensoryFeedback(.selection,trigger:center)
    }
    func settle(_ n:Int) {
        withAnimation(reduce ? nil:.spring(duration:0.31,bounce:0.04)) {
            displacement=0
            selection = books.count>1 ? n:0
        }
    }
}

enum AppAppearance:String,CaseIterable {
    case system,day,night
    var title:String { switch self { case .system:"跟随系统";case .day:"日间";case .night:"夜间" } }
    var scheme:ColorScheme? { switch self { case .system:nil;case .day:.light;case .night:.dark } }
}
private struct ShelfTop:PreferenceKey {
    static var defaultValue:CGFloat=0
    static func reduce(value:inout CGFloat,nextValue:()->CGFloat) { value=nextValue() }
}
struct Shelf: View {
    @AppStorage("app.appearance") private var mode=AppAppearance.system
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    @State private var remove: Book?
    @State private var order = 0
    @State private var managing = false
    @State private var settingsOpen = false
    @AppStorage("shelf.wall") private var wallMode = false
    @State private var menuBook: Book?
    @State private var renameTarget: Book?
    @State private var renameText = ""
    @State private var wallLongPressed = false
    let find: ()->Void
    let add: ()->Void
    let folder: ()->Void
    let onStats: ()->Void

    private var pageBG:Color { scheme == .dark ? Color(hex:0x0f151c) : Color(hex:0xf4f6f9) }
    private var wallBG:Color { scheme == .dark ? Color(hex:0x0f151c) : Color.white }
    private var cardBG:Color { scheme == .dark ? Color(hex:0x1b232b) : Color.white }
    private var trackBG:Color { scheme == .dark ? Color.white.opacity(0.12) : Color(hex:0xE9EDF2) }
    private var controlBG:Color { scheme == .dark ? Color(hex:0x1f2a33) : Color.white }
    private var segBG:Color { scheme == .dark ? Color(hex:0x1b2730) : Color(hex:0xE5E9EF) }
    private var segOnBG:Color { scheme == .dark ? Color(hex:0x2b3a46) : Color.white }
    private var todayMinutes:Int {
        let total=library.history.days.filter { Calendar.current.isDateInToday($0.day) }.reduce(0) { $0+$1.seconds }
        return Int(total/60)
    }
    private var orderTitle:String { order == 1 ? "书名":"最近阅读" }
    private var orderArrow:String { order == 1 ? "↑":"↓" }
    private var sorted: [Book] {
        let books = library.state.books
        switch order {
        case 1: return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case 2: return books
        default: return books.sorted { $0.lastOpened > $1.lastOpened }
        }
    }
    private func relative(_ date:Date)->String {
        let d=Date().timeIntervalSince(date)
        if d<60 { return "刚刚" }
        if d<3600 { return "\(Int(d/60))分钟前" }
        if d<86400 { return "\(Int(d/3600))小时前" }
        if d<86400*30 { return "\(Int(d/86400))天前" }
        return ""
    }
    private func progressValue(_ b:Book)->Double { max(0,min(1,b.progress ?? 0)) }
    private func percentText(_ b:Book)->String {
        let p=progressValue(b)
        return p<=0 ? "未读":"\(Int((p*100).rounded()))%"
    }
    private func wallStatus(_ b:Book)->String {
        let p=progressValue(b)
        if p>=0.999 { return "已读完" }
        return p>0 ? "已读 \(Int((p*100).rounded()))%":"未读"
    }
    private func subtitle(_ b:Book)->String {
        let author = b.author.isEmpty ? "未知作者":b.author
        let status:String
        if (b.progress ?? 0) >= 0.999 { status="已读完" }
        else if let count=b.chapterCount { status="\(max(0,count-b.chapter))章未读" }
        else if let p=b.progress, p > 0 { status="已读 \(Int(p*100))%" }
        else { status="未读" }
        return author+" · "+status
    }
    private func detail(_ b:Book)->String {
        if let title=b.lastChapterTitle, !title.isEmpty {
            let when = b.lastOpened > Date.distantPast ? relative(b.lastOpened):""
            // 只显示上次读到的章节名，不再重复「第 N 章」序号
            return title+(when.isEmpty ? "":" · \(when)")
        }
        if let p=b.progress, p > 0 { return p >= 0.999 ? "已读完":"已读 \(Int(p*100))%" }
        return "尚未开始阅读"
    }
    private func circleButton<Label:View>(@ViewBuilder _ label:()->Label)->some View {
        label()
            .font(.system(size:20,weight:.medium))
            .foregroundStyle(Color.primary.opacity(0.86))
            .frame(width:38,height:38)
            .background(Circle().fill(controlBG))
            .shadow(color:.black.opacity(scheme == .dark ? 0.35:0.08),radius:4,y:2)
    }
    private var header:some View {
        HStack(spacing:10) {
            Text("书架").font(.system(size:28,weight:.bold)).tracking(-0.2)
            Text("今日阅读 \(todayMinutes) 分钟").font(.system(size:14)).foregroundStyle(.secondary).lineLimit(1).padding(.top,6)
            Spacer(minLength:6)
            HStack(spacing:8) {
                Button(action:find) {
                    circleButton { Image(systemName:"magnifyingglass") }
                }.buttonStyle(.plain).accessibilityLabel("搜索书架")
                Menu {
                    Button("导入本地书籍",systemImage:"doc.badge.plus",action:add)
                    Button("导入文件夹",systemImage:"folder.badge.plus",action:folder)
                } label: { circleButton { Image(systemName:"plus") } }
                .accessibilityLabel("导入书籍")
                #if os(macOS)
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                #endif
                Button { settingsOpen=true } label: {
                    circleButton { Image(systemName:"ellipsis").font(.system(size:20,weight:.bold)) }
                }.buttonStyle(.plain).accessibilityLabel("书架设置")
            }.buttonStyle(.plain)
        }.padding(.leading,20).padding(.trailing,16).padding(.top,8).padding(.bottom,12)
    }
    private var tabs:some View {
        HStack(spacing:10) {
            HStack(spacing:3) {
                Text("书架").font(.system(size:13.5,weight:.semibold))
                    .padding(.horizontal,17).padding(.vertical,6)
                    .background(segOnBG,in:RoundedRectangle(cornerRadius:9))
                    .shadow(color:.black.opacity(scheme == .dark ? 0:0.08),radius:1.5,y:1)
                Button(action:onStats) {
                    Text("统计").font(.system(size:13.5,weight:.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal,17).padding(.vertical,6)
                }.buttonStyle(.plain)
            }.padding(3).background(segBG,in:RoundedRectangle(cornerRadius:12))
            Spacer(minLength:6)
            HStack(spacing:9) {
                Menu {
                    Picker("排序",selection:$order) {
                        Text("最近阅读").tag(0); Text("书名").tag(1); Text("加入顺序").tag(2)
                    }
                } label: {
                    HStack(spacing:3) {
                        Text(orderTitle).font(.system(size:13))
                        Text(orderArrow).font(.system(size:11,weight:.semibold))
                    }
                }
                #if os(macOS)
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                #endif
                .fixedSize()
                Rectangle().fill(Color.primary.opacity(0.14)).frame(width:1,height:12)
                Button(managing ? "完成":"管理") { managing.toggle() }.font(.system(size:13)).buttonStyle(.plain)
            }.foregroundStyle(.secondary)
        }.padding(.horizontal,20).padding(.bottom,13)
    }
    private func displayTitle(_ b:Book)->String {
        var t=b.title
        if let r=t.range(of:"^[a-z0-9][a-z0-9._-]*\\.[a-z]{2,}[@\\s:：·_-]*",options:.regularExpression) { t.removeSubrange(r) }
        t=t.replacingOccurrences(of:"([：:，,。.！!？?、])\\s+",with:"$1",options:.regularExpression)
        t=t.replacingOccurrences(of:"^\\s+|\\s+$",with:"",options:.regularExpression)
        return t.isEmpty ? b.title:t
    }
    private func card(_ b:Book)->some View {
        let p=progressValue(b)
        return ZStack(alignment:.topTrailing) {
            Button { library.open(b) } label: {
                HStack(alignment:.center,spacing:12) {
                    Cover(book:b,ratio:0.75).frame(width:54)
                    VStack(alignment:.leading,spacing:0) {
                        Text(displayTitle(b)).font(.system(size:16.5,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.86)
                            .padding(.trailing,managing ? 36:20)
                        Text(subtitle(b)).font(.system(size:12.5)).foregroundStyle(.secondary).lineLimit(1).padding(.top,2)
                        HStack(spacing:8) {
                            GeometryReader { g in
                                ZStack(alignment:.leading) {
                                    Capsule().fill(trackBG)
                                    if p>0 { Capsule().fill(Color.accentInk).frame(width:max(3,g.size.width*p)) }
                                }
                            }.frame(height:3.5)
                            Text(percentText(b)).font(.system(size:11)).foregroundStyle(.secondary).monospacedDigit().frame(width:38,alignment:.trailing)
                        }.padding(.top,8)
                        Text(detail(b)).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1).padding(.top,6)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                .padding(.vertical,11).padding(.horizontal,12)
                .background(cardBG,in:RoundedRectangle(cornerRadius:18))
                .shadow(color:.black.opacity(scheme == .dark ? 0.28:0.06),radius:5,y:2)
                .contentShape(RoundedRectangle(cornerRadius:18))
            }.buttonStyle(.plain)
            if managing {
                Button("移出") { remove=b }
                    .font(.system(size:13)).foregroundStyle(.red).buttonStyle(.plain)
                    .padding(.top,15).padding(.trailing,12)
            } else {
                Menu {
                    Button("阅读",systemImage:"book") { library.open(b) }
                    Button("更换封面",systemImage:"photo") { library.details = b }
                    Button("移出书架",systemImage:"trash",role:.destructive) { remove = b }
                } label: {
                    Image(systemName:"ellipsis").font(.system(size:15,weight:.bold))
                        .foregroundStyle(.secondary).frame(width:24,height:24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("管理书籍")
                .padding(.top,11).padding(.trailing,8)
            }
        }
    }
    private let wallColumns:[GridItem]=Array(repeating:GridItem(.flexible(),spacing:18),count:3)
    private var wallHeader:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Text("书架").font(.system(size:29,weight:.bold)).tracking(-0.2)
                Spacer(minLength:6)
                HStack(spacing:4) {
                    Button(action:find) {
                        Image(systemName:"magnifyingglass").font(.system(size:20,weight:.medium))
                            .frame(width:40,height:40).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("搜索书架")
                    Menu {
                        Button("导入本地书籍",systemImage:"doc.badge.plus",action:add)
                        Button("导入文件夹",systemImage:"folder.badge.plus",action:folder)
                    } label: {
                        Image(systemName:"plus").font(.system(size:20,weight:.medium))
                            .frame(width:40,height:40).contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    #endif
                    .accessibilityLabel("导入书籍")
                    Button { settingsOpen=true } label: {
                        Image(systemName:"ellipsis").font(.system(size:20,weight:.bold))
                            .frame(width:40,height:40).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("书架设置")
                }.foregroundStyle(.primary).padding(.trailing,-9)
            }.padding(.horizontal,24).padding(.top,4).padding(.bottom,14)
            HStack(spacing:10) {
                Button(action:onStats) {
                    HStack(spacing:5) {
                        Text("今日阅读 \(todayMinutes) 分钟")
                        Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).opacity(0.62)
                    }.font(.system(size:13,weight:.medium)).foregroundStyle(.primary)
                    .padding(.horizontal,14).padding(.vertical,8)
                    .background(scheme == .dark ? Color(hex:0x1F2A33):Color(hex:0xF3F4F6),in:Capsule())
                }.buttonStyle(.plain)
                Spacer(minLength:6)
                HStack(spacing:9) {
                    Button("统计",action:onStats).buttonStyle(.plain)
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width:1,height:11)
                    Menu {
                        Picker("排序",selection:$order) {
                            Text("最近阅读").tag(0); Text("书名").tag(1); Text("加入顺序").tag(2)
                        }
                    } label: {
                        HStack(spacing:3) {
                            Text(orderTitle).font(.system(size:13))
                            Text(orderArrow).font(.system(size:11,weight:.semibold))
                        }
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    #endif
                    .fixedSize()
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width:1,height:11)
                    Button(managing ? "完成":"管理") { managing.toggle() }.buttonStyle(.plain)
                }.font(.system(size:13.5)).foregroundStyle(.primary)
            }.padding(.horizontal,24).padding(.bottom,14)
        }
    }
    private func wallCard(_ b:Book)->some View {
        let picked=menuBook?.id==b.id
        return ZStack(alignment:.topTrailing) {
            Button {
                if wallLongPressed { wallLongPressed=false;return }
                library.open(b)
            } label: {
                VStack(alignment:.leading,spacing:0) {
                    Cover(book:b,ratio:0.75).frame(maxWidth:.infinity)
                        .overlay(alignment:.bottomTrailing) {
                            if picked {
                                Image(systemName:"checkmark").font(.system(size:13,weight:.bold)).foregroundStyle(.white)
                                    .frame(width:24,height:24).background(Color(hex:0x20262d),in:Circle())
                                    .overlay(Circle().stroke(.white,lineWidth:1.5))
                                    .padding(.trailing,6).padding(.bottom,6)
                            }
                        }
                        .brightness(picked ? -0.25:0)
                    Text(displayTitle(b)).font(.system(size:15.5,weight:.semibold)).lineLimit(2)
                        .multilineTextAlignment(.leading).foregroundStyle(.primary).padding(.top,10)
                    Text(wallStatus(b)).font(.system(size:12.5)).foregroundStyle(.secondary).lineLimit(1).padding(.top,4)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration:0.48,maximumDistance:9).onEnded { _ in
                if wallLongPressed { return }
                wallLongPressed=true
                menuBook=b
                DispatchQueue.main.asyncAfter(deadline:.now()+2) { wallLongPressed=false }
            })
            if managing {
                Button { remove=b } label: {
                    Image(systemName:"minus").font(.system(size:13,weight:.bold)).foregroundStyle(.white)
                        .frame(width:26,height:26).background(Color.black.opacity(0.55),in:Circle())
                }.buttonStyle(.plain).accessibilityLabel("移出书架").padding(.top,6).padding(.trailing,6)
            }
        }
    }
    var body: some View {
        VStack(spacing:0) {
            if wallMode {
                wallHeader
                if library.state.books.isEmpty {
                    ImportShelf(file:add,folder:folder)
                } else {
                    ScrollView {
                        LazyVGrid(columns:wallColumns,spacing:26) {
                            ForEach(sorted) { b in wallCard(b) }
                        }.padding(.horizontal,24).padding(.top,4).padding(.bottom,30)
                    }.scrollIndicators(.hidden)
                    .confirmationDialog("",isPresented:Binding(get:{ menuBook != nil },set:{ if !$0 { menuBook=nil } }),titleVisibility:.hidden,presenting:menuBook) { b in
                        Button("重命名",systemImage:"pencil") {
                            menuBook=nil
                            renameText=displayTitle(b)
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { renameTarget=b }
                        }
                        Button("删除",systemImage:"trash",role:.destructive) {
                            menuBook=nil
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { remove=b }
                        }
                        Button("书籍详情",systemImage:"book") {
                            menuBook=nil
                            DispatchQueue.main.asyncAfter(deadline:.now()+0.3) { library.details=b }
                        }
                        Button("取消",role:.cancel) { menuBook=nil }
                    } message: { b in
                        Text(displayTitle(b))
                    }
                }
            } else {
                header
                tabs
                if library.state.books.isEmpty {
                    ImportShelf(file:add,folder:folder)
                } else {
                    ScrollView {
                        LazyVStack(spacing:10) {
                            ForEach(sorted) { b in card(b) }
                        }.padding(.horizontal,16).padding(.top,2).padding(.bottom,30)
                    }.scrollIndicators(.hidden)
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .background((wallMode ? wallBG:pageBG).ignoresSafeArea())
        .sheet(isPresented:$settingsOpen) {
            ShelfSettingsSheet(wall:$wallMode,mode:$mode,order:$order)
                #if os(iOS)
                .presentationDetents([.height(480)])
                .presentationDragIndicator(.visible)
                #endif
        }
        .confirmationDialog("移出《\(remove?.title ?? "")》？",isPresented:Binding(get:{remove != nil},set:{if !$0 {remove=nil}}),titleVisibility:.visible,presenting:remove) { book in
            Button("移出书架",role:.destructive) { library.remove(book) }
        }
        .alert("重命名书籍",isPresented:Binding(get:{ renameTarget != nil },set:{ if !$0 { renameTarget=nil } })) {
            TextField("输入新的书名",text:$renameText)
            Button("取消",role:.cancel) { renameTarget=nil }
            Button("保存") {
                let value=renameText.trimmingCharacters(in:.whitespacesAndNewlines)
                if let book=renameTarget, !value.isEmpty { library.rename(book,to:value) }
                renameTarget=nil
            }
        } message: {
            Text("修改书架显示名称，不影响文件内容。")
        }
    }
}

private struct ShelfSettingsSheet:View {
    @Binding var wall:Bool
    @Binding var mode:AppAppearance
    @Binding var order:Int
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var showCovers=false
    @State private var showClean=false
    private var missingCount:Int { library.state.books.filter { $0.coverFile == nil }.count }
    private var keywordCount:Int { TitleClean.keywords.count }
    private var appearance:Binding<AppAppearance> {
        Binding(get:{ mode },set:{ choice in
            UserDefaults.standard.removeObject(forKey:"reader.night")
            mode=choice
        })
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text("书架设置").font(.system(size:21,weight:.bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName:"xmark").font(.system(size:14,weight:.semibold)).foregroundStyle(.secondary)
                        .frame(width:32,height:32).background(Color.primary.opacity(0.07),in:Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }.padding(.top,24).padding(.bottom,6)
            Toggle(isOn:$wall) {
                Label("图墙模式",systemImage:"square.grid.2x2").font(.system(size:15,weight:.medium))
            }.tint(Color.accentInk).padding(.vertical,14)
            Divider()
            HStack {
                Label("外观",systemImage:"circle.lefthalf.filled").font(.system(size:15,weight:.medium))
                Spacer()
                Picker("外观",selection:appearance) {
                    ForEach(AppAppearance.allCases,id:\.self) { Text($0.title).tag($0) }
                }.labelsHidden()
            }.padding(.vertical,8)
            Divider()
            HStack {
                Label("排序",systemImage:"arrow.up.arrow.down").font(.system(size:15,weight:.medium))
                Spacer()
                Picker("排序",selection:$order) {
                    Text("最近阅读").tag(0); Text("书名").tag(1); Text("加入顺序").tag(2)
                }.labelsHidden()
            }.padding(.vertical,8)
            Divider()
            Button { showCovers=true } label:{
                HStack {
                    Label("封面补全",systemImage:"photo.on.rectangle.angled").font(.system(size:15,weight:.medium))
                    Spacer()
                    Text(WeReadKey.load() == nil ? "未设置 Key" : (missingCount > 0 ? "缺 \(missingCount) 本":"已全部有封面")).font(.system(size:13)).foregroundStyle(.secondary)
                    Image(systemName:"chevron.right").font(.system(size:12,weight:.semibold)).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.vertical,13)
            Divider()
            Button { showClean=true } label:{
                HStack {
                    Label("书名清理",systemImage:"scissors").font(.system(size:15,weight:.medium))
                    Spacer()
                    Text(keywordCount > 0 ? "已设 \(keywordCount) 个词":"未设置").font(.system(size:13)).foregroundStyle(.secondary)
                    Image(systemName:"chevron.right").font(.system(size:12,weight:.semibold)).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.vertical,13)
            Text("开启后书架以三列封面墙展示；关闭恢复列表。")
                .font(.system(size:12)).foregroundStyle(.secondary).padding(.top,10)
            Spacer(minLength:0)
        }.padding(.horizontal,20).padding(.bottom,10)
        .sheet(isPresented:$showCovers) { CoverFixSheet() }
        .sheet(isPresented:$showClean) { TitleCleanSheet() }
    }
}

struct ImportShelf:View {
    let file:()->Void
    let folder:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @State private var open=false
    @State private var picking=false
    private let formats=["EPUB","PDF","TXT","DOC"]
    private let inks=[0x147b69,0xd75249,0x8056b3,0x306cce]
    var body:some View {
        ViewThatFits(in:.vertical) {
            stack(scale:1)
            stack(scale:0.68)
            buttons
        }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.horizontal,20)
        .onAppear { open=true }
    }
    private func stack(scale:CGFloat)->some View {
        VStack(spacing:0) {
            ZStack {
                ForEach(0..<4,id:\.self) { i in
                    let spread=(open && !picking) || reduce
                    let color=Color(hex:inks[i])
                    VStack(alignment:.leading,spacing:9) {
                        Text(formats[i]).font(.system(size:12,weight:.heavy,design:.rounded)).tracking(0.4)
                        Image(systemName:["book.closed","doc.richtext","text.alignleft","doc.text"][i])
                            .font(.system(size:21,weight:.medium)).padding(.vertical,4)
                        ForEach(0..<3,id:\.self) { line in
                            Capsule().fill(color.opacity(0.32)).frame(width:line==2 ? 34:54,height:3)
                        }
                    }.foregroundStyle(color).padding(13)
                    .frame(width:94,height:128,alignment:.topLeading)
                    .background(LinearGradient(colors:[.white,color.opacity(0.18)],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .background(Color.white).clipShape(RoundedRectangle(cornerRadius:16))
                    .overlay(RoundedRectangle(cornerRadius:16).stroke(.white.opacity(0.95),lineWidth:1.3))
                    .shadow(color:color.opacity(0.18),radius:11,x:-3,y:8)
                    .rotationEffect(.degrees(spread ? Double(i)*13-19.5:0))
                    .offset(x:spread ? (CGFloat(i)-1.5)*56:0,y:spread ? (i==0 || i==3 ? 8:-6):8)
                    .animation(reduce ? nil:.spring(response:picking ? 0.26:0.56,dampingFraction:0.78).delay(picking ? 0:0.04*Double(i)),value:spread)
                }
            }.frame(width:300,height:184).scaleEffect(scale).frame(height:184*scale)
                .background(RadialGradient(colors:[Color.blue.opacity(scheme == .dark ? 0.18:0.09),.clear],center:.center,startRadius:0,endRadius:158))
                .accessibilityHidden(true)
            Text("从第一本书开始").font(.system(size:23,weight:.semibold,design:.serif)).padding(.top,13)
            Text("选一本书，或一次导入整个文件夹").font(.subheadline).foregroundStyle(.secondary).padding(.top,8)
            buttons.padding(.top,25)
        }.padding(.bottom,18)
    }
    private var buttons:some View {
        VStack(spacing:12) {
            Button { pick(file) } label:{
                Label("导入本地书籍",systemImage:"plus").font(.headline)
                    .frame(maxWidth:.infinity).frame(height:52).foregroundStyle(.white)
                    .background(LinearGradient(colors:[Color(hex:0x539bff),Color(hex:0x245bdf)],startPoint:.topLeading,endPoint:.bottomTrailing),in:Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.45))).shadow(color:.blue.opacity(0.2),radius:10,y:5)
            }
            Button { pick(folder) } label:{
                Label("导入文件夹",systemImage:"folder.badge.plus").font(.system(size:16,weight:.medium))
                    .frame(maxWidth:.infinity).frame(height:50).crystal(Capsule(),press:true)
            }
        }.buttonStyle(.plain).frame(maxWidth:265).disabled(picking)
    }
    private func pick(_ action:@escaping ()->Void) {
        if reduce {action();return}
        picking=true
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(210))
            action()
            try? await Task.sleep(for:.milliseconds(370))
            picking=false
        }
    }
}

struct ImportStatus:View {
    let message:String
    var body:some View {
        ZStack {
            Color.black.opacity(0.13).ignoresSafeArea()
            VStack(spacing:15) {
                ProgressView()
                Text(message).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).monospacedDigit().lineLimit(3)
            }.padding(25).frame(maxWidth:270).crystal(RoundedRectangle(cornerRadius:27))
        }
    }
}
