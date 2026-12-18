import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ReadingSession:View {
    @Environment(Library.self) private var library
    let initial:Book
    var night:Bool?=nil
    var body:some View {
        let active=library.current ?? initial
        Reader(book:active,night:night).id(active.dataID)
    }
}

private struct CrossTurn: Equatable {
    let to:Int
    let toPage:Int
    let direction:Int
}
// 平滑翻页的进度/方向单独放在可观察对象里：拖动时只让覆盖页的叶子视图刷新，
// 不会每帧把整个 Reader.body（菜单、目录、正文等）重新求值，避免滑动掉帧/卡顿。
@Observable final class PageTurnState {
    var dir = 0
    var u = 0.0
}
// 阅读页左缘右滑退出的整页位移（0…1）：单独放可观察对象里，拖动时只刷新位移修饰器，不重算整个阅读页
@Observable final class EdgeExitState {
    var x: CGFloat = 0
}
// 固定底层之上的整页舞台：按 EdgeExitState.x 右移并带左缘阴影
private struct EdgeSlideModifier: ViewModifier {
    let swipe: EdgeExitState
    let width: CGFloat
    func body(content: Content) -> some View {
        content
            .offset(x: swipe.x*max(1,width))
            .overlay(alignment:.leading) {
                if swipe.x > 0.001 {
                    LinearGradient(colors:[Color.black.opacity(0.18*Double(min(1,swipe.x))),Color.black.opacity(0)],startPoint:.leading,endPoint:.trailing)
                        .frame(width:14)
                        .offset(x:-14)
                        .allowsHitTesting(false)
                }
            }
    }
}
// 页面几何（对齐安卓 applyHeadFoot + 整屏翻页舞台）：
// 每一页都是一张铺满整屏的纸，页眉／正文／页脚按各自位置摆在纸面里，翻页时整张纸一起移动。
struct PageMetrics {
    var screen:CGSize = .zero
    var headTop:CGFloat = 0        // 小标题到屏幕顶边的距离
    var footBottom:CGFloat = 0     // 信息栏到屏幕底边的距离
    var folioHeight:CGFloat = 0    // 信息栏条带高度（= 下边距）
    var textX:CGFloat = 0
    var textTop:CGFloat = 0
    var textWidth:CGFloat = 0
    var textHeight:CGFloat = 0
}
struct Reader:View {
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let book: Book
    @State private var chapters:[Chapter] = []
    @State private var marks:[PageMark]
    @State private var index:Int
    @State private var anchor:Int
    @Environment(\.scenePhase) private var scenePhase
    @State private var leaves=[Int:PreparedLeaf]()
    @State private var failed=Set<Int>()
    @State private var layoutKey:PageLayout?
    @State private var request=0
    @State private var page=0
    private var pages:Typesetter? {leaves[index]?.layout}
    private var fixedImage:CGImage? {leaves[index]?.image}
    private var fixed:Bool {book.fixed == true}
    private var ready:Bool {leaves[index] != nil}
    #if os(iOS)
    @State private var scrollHandle=ScrollHandle()
    private var rolling:Bool {turnStyle == .vertical}
    private var curling:Bool {turnStyle == .curl && !reduceMotion}
    #else
    private var rolling:Bool {false}
    private var curling:Bool {false}
    #endif
    @State private var lift:CGFloat = 0
    @State private var retry = 0
    @State private var error:String?
    @State private var controls = false
    @State private var panel:Panel?
    @State private var drag:CGFloat = 0
    // 左右覆盖翻页进行中：阻止重复触发翻页
    @State private var coverBusy = false
    // 跨章整页覆盖：旧章当前页原地不动 + 新章首页(或上一章末页)整页盖入
    @State private var cross:CrossTurn?
    @State private var crossOffset:CGFloat = 0
    // 平滑翻页（整页覆盖平移，对齐安卓 startCover / paintSlide / settleSlide）：
    // turn.dir = 当前覆盖方向（0 静止，+1 向后翻/页面向左移，-1 向前翻/上一页从左侧盖入）；
    // turn.u = 已平移页数（0…|ahead|，始终非负；方向由 turn.dir 决定，不再用正负号混算）；
    // ahead = 自动翻页的目标页数（带符号；0 表示当前不是自动翻页，可能在拖动或回弹）。
    // turn.u 由 SwiftUI 状态动画逐帧驱动；拖动时由手指直接改写。
    @State private var turn=PageTurnState()
    @State private var ahead = 0
    @State private var aheadFrom = 0.0     // 仅用于连点续接时估算当前动画进度（页）
    @State private var aheadSpan = 0.0
    @State private var aheadAt = Date.distantPast
    @State private var aheadToken = 0      // 让过期的落地回调失效
    // 连点时当前动画窗口外的点击先排队（不丢点击）：等当前页落地后按队列顺序接着翻，
    // 预挂页仍保持当前页 ±2，不会因为连点临时创建大量整页纹理导致掉帧。
    @State private var pendingTurns:[Int] = []
    // 上一次轻点时间：用于识别连点节奏，连点时缩短单页动画时长（快速跟手、不留长尾巴）
    @State private var lastTapAt = Date.distantPast
    // 从菜单里切换章节后，短时间内锁住菜单：切换瞬间的误触不会把菜单关掉，可以连续切章。
    @State private var menuLockUntil = Date.distantPast
    private var menuLocked:Bool { Date() < menuLockUntil }
    // 阅读菜单右上角「…」：先弹出「全文搜索」小卡片，点选项后再整页滑入搜索页
    @State private var moreOpen=false
    @State private var searching=false
    private static let slideMax = 4
    @State private var paperSize:CGSize = .zero
    @State private var style:Typography
    @State private var wallpaper = PageWallpaper()
    @State private var previousPaper = Paper.white
    @State private var hint = ""
    // 「底部上滑 / 左边缘右滑可退出阅读」一次性提示（每次启动应用提示一次）
    @State private var exitToast = false
    // 横向拖动翻页：是否正按住拖动、沿翻页方向的反向累计位移、上一次手指横坐标；底部上滑退出进度
    @State private var swipeDragging = false
    @State private var swipeRev: CGFloat = 0
    @State private var swipeLastX: CGFloat = 0
    @State private var exitDrag = false
    @State private var exitPull: CGFloat = 0
    // 阅读页左缘右滑退出：整页跟手右移进度（0…1）、速度采样与松手动画序号
    @State private var edgeSwipe=EdgeExitState()
    @State private var edgeExitDrag = false
    @State private var edgeExitAnimating = false
    @State private var edgeExitSeq = 0
    @State private var edgeExitVel: CGFloat = 0
    @State private var edgeExitLastX: CGFloat = 0
    @State private var edgeExitLastAt = Date()
    // 正文向下拖动添加/移除书签（对齐安卓 axis='pull'）：下拉进度与是否正在下拉；目录/书签整页开关
    @State private var pullDrag = false
    @State private var pullMark: CGFloat = 0
    @State private var contentsOpen = false
    private static var exitHintShown = false
    @AppStorage("reader.pinNavigation") private var pinned=false
    @AppStorage("reader.hideStatus") private var hideStatus=false
    @AppStorage("reader.hideFolio") private var hideFolio=false
    @AppStorage("reader.volume") private var volume=false
    @AppStorage("reader.bothNext") private var bothNext=false
    @AppStorage("reader.turnStyle") private var turnStyle=TurnStyle.smooth
    // 平滑翻页整页过渡时长（毫秒），默认 300（对齐起点视频的整页匀速平移）；在「翻页」设置中调节。
    @AppStorage("reader.slideMs") private var slideMs=330.0
    private var turnDuration:Double { min(2,max(0.12,slideMs/1000)) }
    @AppStorage("readHint") private var hasRead = false
    private enum Panel:String,Identifiable {
        case settings, details
        var id:String { rawValue }
    }
    init(book:Book,showingMenu:Bool=false,night:Bool?=nil) {
        // 旧存档里默认的 440ms/200ms 一次性迁移为 300ms（对齐起点视频的整页平移节奏）
        if !UserDefaults.standard.bool(forKey:"reader.qdSlide200") {
            UserDefaults.standard.set(true,forKey:"reader.qdSlide200")
            if UserDefaults.standard.object(forKey:"reader.slideMs")==nil || UserDefaults.standard.double(forKey:"reader.slideMs")==440 {
                UserDefaults.standard.set(200.0,forKey:"reader.slideMs")
            }
        }
        if !UserDefaults.standard.bool(forKey:"reader.qdSlide300") {
            UserDefaults.standard.set(true,forKey:"reader.qdSlide300")
            if UserDefaults.standard.double(forKey:"reader.slideMs")==200 {
                UserDefaults.standard.set(300.0,forKey:"reader.slideMs")
            }
        }
        // 对齐起点实测：整段翻页约 330ms（30fps 下 10 帧），把 300 一次性迁到 330
        if !UserDefaults.standard.bool(forKey:"reader.qdSlide330") {
            UserDefaults.standard.set(true,forKey:"reader.qdSlide330")
            if UserDefaults.standard.double(forKey:"reader.slideMs")==300 {
                UserDefaults.standard.set(330.0,forKey:"reader.slideMs")
            }
        }
        _controls = State(initialValue:showingMenu)
        _marks=State(initialValue:book.marks ?? [])
        self.book = book
        _index = State(initialValue:book.chapter)
        _anchor = State(initialValue:book.offset)
        var saved=Typography.load()
        let last=Paper(rawValue:UserDefaults.standard.integer(forKey:"reader.dayPaper")) ?? .white
        let day=saved.paper == .night ? last:saved.paper
        _previousPaper=State(initialValue:day)
        // An explicit reader choice survives dismissal, relaunch and book changes.
        if let dark = UserDefaults.standard.object(forKey:"reader.night") as? Bool ?? night {
            saved.paper=dark ? .night:day
        }
        _style = State(initialValue:saved)
    }
    private var title:String { chapters.indices.contains(index) ? chapters[index].title : book.title }
    private var readFraction:Double {
        let n = pages?.ranges.count ?? 1
        return (Double(index) + Double(page+1)/Double(max(1,n))) / Double(max(1,chapters.count))
    }
    private var readPercentText:String { percentText(readFraction) }
    private func percentText(_ fraction:Double)->String {
        String(format:"%.2f%%",min(1,max(0,fraction))*100)
    }
    var body:some View {
        ZStack {
            // 固定纸面底层：左缘右滑退出时正文整页向右滑走，底层留在原地
            ReadingBackground(style:style,wallpaper:wallpaper).ignoresSafeArea()
                .task { await wallpaper.restore() }
            ZStack {
            // 仿真翻页时 paperView 仍保持挂载（负责排版与相邻章预取任务），仅隐藏，由整页卷页层覆盖显示
            paperView.opacity(curling && ready ? 0:1).allowsHitTesting(!(curling && ready))
            #if os(iOS)
            if curling && ready {
                // 仿真翻页：整页(纸张底色+页眉+正文+页码条)一起卷
                TurningPaper(leaves:leaves,position:.init(chapter:index,page:page),completed:{ destination in
                    guard leaves[destination.chapter] != nil else{return}
                    index=destination.chapter;page=destination.page
                    anchor=pages?.ranges[page].location ?? 0
                    hasRead=true;record()
                },tap:{ x in
                    hasRead=true
                    if (0.3...0.7).contains(x) {toggle()}else{turn(bothNext || x>0.5 ? 1:-1)}
                },up:{controls=true},page:{ pos in AnyView(curlSheet(pos)) })
                .ignoresSafeArea()
            }
            #endif
            // Never mount the full-page gesture surface behind interactive controls.
            if ready && !rolling && !curling && !controls && panel == nil && error == nil {
                touchView.transition(.identity)
            }
            // 页眉左上角返回箭头（14px 图标外扩 9px 不可见点击区，与安卓一致）
            if ready && !rolling && !controls && panel == nil && !searching && error == nil && !pinned && lift == 0 {
                GeometryReader { geo in
                    let m=metrics(geo.size)
                    Button(action:exitReader) { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .frame(width:32,height:32)
                        .position(x:m.textX+7,y:m.headTop+15)
                        .accessibilityLabel("返回书架")
                }.ignoresSafeArea().zIndex(1)
            }
            // 提示条：出现/消失都带动画（淡入淡出 + 轻微上移）
            ZStack {
                if !hasRead && !controls && ready {
                    note(turnStyle == .vertical ? "上下滚动，轻点中央打开菜单":"左右滑动翻页，轻点中央打开菜单")
                        .task { try? await Task.sleep(for:.seconds(3)); if !Task.isCancelled { hasRead = true } }
                }
                if !hint.isEmpty {
                    note(hint).id(hint).task { try? await Task.sleep(for:.seconds(1.3)); if !Task.isCancelled { hint = "" } }
                }
                if exitToast {
                    note("底部上滑或左边缘右滑可退出阅读")
                }
            }.animation(.linear(duration:0.36), value:hasRead)
                .animation(.linear(duration:0.36), value:hint)
                .animation(.linear(duration:0.36), value:exitToast)
                .zIndex(4)
            if pinned && !controls && ready && lift==0 {
                VStack { navigation;Spacer() }.zIndex(1)
            }
            menuLayer.zIndex(2)
            // 底部上滑退出阅读：跟手出现的白色胶囊提示（描边，滑过阈值变蓝）
            if exitPull > 0 {
                GeometryReader { geo in
                    VStack(spacing:0) {
                        Spacer(minLength:0)
                        exitHint
                            .padding(.bottom,18+safeInsets.bottom)
                            .offset(y:64*(1-exitPull))
                    }.frame(width:geo.size.width,height:geo.size.height)
                }.ignoresSafeArea().zIndex(2).allowsHitTesting(false)
            }
            // 正文向下拖动添加/移除书签：顶部跟手出现的白色胶囊提示（对齐安卓 #pullMark）
            if pullMark > 0 {
                GeometryReader { geo in
                    VStack(spacing:0) {
                        pullHint
                            .padding(.top,safeInsets.top+4)
                            .offset(y:-64+76*pullMark)
                        Spacer(minLength:0)
                    }.frame(width:geo.size.width,height:geo.size.height)
                }.ignoresSafeArea().zIndex(2).allowsHitTesting(false)
            }
            // 书签红标：贴在屏幕最顶边，纯红小缎带（按截图比例 26×44，距右边 46）
            ribbonLayer.zIndex(3)
            // 右上角「…」弹出的「全文搜索」小卡片（对齐安卓 .morePop：212px 白卡片 + 小尖角）
            if moreOpen && controls && !searching {
                morePopup.transition(.opacity.combined(with:.offset(y:-10))).zIndex(5)
            }
            // 全文搜索页：整页从右侧滑入（安卓 0.4s linear 进、0.36s linear 出）
            if searching {
                ReaderSearch(chapters:chapters,fixed:fixed,night:style.paper == .night,close:{
                    withAnimation(.linear(duration:0.36)) { searching=false }
                },choose:{ chapter,offset in
                    jump(chapter,offset:offset)
                    withAnimation(.linear(duration:0.36)) { searching=false; controls=false }
                })
                    .zIndex(6)
                    .transition(.move(edge:.trailing))
            }
            // 目录 / 书签页：整页从右侧滑入（安卓 tocSheet：0.4s linear 进、0.36s linear 出）
            if contentsOpen {
                ReaderContents(book:book,chapters:chapters,current:index,marks:marks,safeTop:safeInsets.top,safeBottom:safeInsets.bottom,close:{
                    withAnimation(.linear(duration:0.36)) { contentsOpen=false }
                },choose:{ n,offset in
                    jump(n,offset:offset)
                    withAnimation(.linear(duration:0.36)) { contentsOpen=false }
                    controls=false
                },remove:removeMark)
                    .zIndex(8)
                    .transition(.move(edge:.trailing))
            }
            }
            .modifier(EdgeSlideModifier(swipe:edgeSwipe,width:paperSize.width))
        }.coordinateSpace(name:"readerStage")
        .foregroundStyle(style.ink).buttonStyle(.plain).tint(.accentInk)
        #if os(iOS)
        // 状态栏：开启「隐藏系统状态栏」时只在正文静读隐藏，呼出菜单/目录/设置/搜索时显示
        .statusBarHidden(hideStatus && !controls && panel == nil && !searching && !contentsOpen)
        // 进入阅读界面时隐藏底部 Home 手势指示条（离开阅读页自动恢复）
        .persistentSystemOverlays(.hidden)
        .modifier(VolumePaging(enabled:volume && scenePhase == .active && !controls && panel==nil && ready && error==nil,turn:turn))
        #endif
        .modifier(ReadingMeter(book:book,visible:ready && !controls && panel == nil && !contentsOpen && error == nil,event:index*100000+page))
        .preferredColorScheme(style.paper == .night ? .dark:.light)
        .onChange(of:scenePhase) { _,phase in if phase != .active { syncScroll();library.flushPosition() } }
        // 章节切换排版完成后，菜单锁再留 0.25 秒就放开：既能挡住切换瞬间的误触，
        // 又不会让菜单长时间点不动。
        .onChange(of:ready) { _,value in
            if value {
                menuLockUntil = Date().addingTimeInterval(0.25)
                auditMarks()
                drainPendingTurns()
            }
        }
        .onDisappear { library.flushPosition() }
        // 首次打开书籍（每次启动应用一次）：排版就绪后延迟约 0.85 秒提示「底部上滑或左边缘右滑可退出阅读」
        .task(id:ready) {
            guard ready, !Self.exitHintShown else { return }
            try? await Task.sleep(for:.milliseconds(850))
            guard !Task.isCancelled, ready, !Self.exitHintShown else { return }
            Self.exitHintShown = true
            guard !controls, panel == nil, !searching, error == nil else { return }
            hasRead = true
            exitToast = true
            try? await Task.sleep(for:.seconds(2.5))
            if !Task.isCancelled { exitToast = false }
        }
        .onChange(of:style) { old,value in
            if (old.paper == .night) != (value.paper == .night) {
                UserDefaults.standard.set(value.paper == .night,forKey:"reader.night")
            }
            let day=value.paper == .night ? old.paper:value.paper
            if day != .night { UserDefaults.standard.set(day.rawValue,forKey:"reader.dayPaper") }
            value.save()
        }
        .accessibilityAction(named:"菜单") { toggle() }
        .accessibilityAction(named:"下一页") { turn(1) }
        .accessibilityAction(named:"上一页") { turn(-1) }
        #if os(macOS)
        .background {
            HStack {
                Button("上一页") { turn(-1) }.keyboardShortcut(.leftArrow,modifiers:[])
                Button("下一页") { turn(1) }.keyboardShortcut(.rightArrow,modifiers:[])
                Button("返回") { exitReader() }.keyboardShortcut(.cancelAction)
            }.opacity(0)
        }
        #endif
        .sheet(item:$panel) { panel in
            switch panel {
            case .details:
                BookDetails(original:book)
            case .settings:
                ReadingOptions(wallpaper:wallpaper,style:$style)
                    .presentationDetents([.height(528),.large]).presentationDragIndicator(.visible)
                    #if os(macOS)
                    .frame(width:375,height:540)
                    #endif
            }
        }
    }
    // 窗口安全区：纸面铺满整屏后几何代理不再给安全区，直接取当前窗口
    private var safeInsets:(top:CGFloat,bottom:CGFloat) {
        #if os(iOS)
        let scene=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window=scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        let inset=window?.safeAreaInsets ?? .zero
        return (inset.top,inset.bottom)
        #else
        return (0,0)
        #endif
    }
    // 页眉（小标题）与页脚（信息栏）到屏幕边缘的距离；未设置时跟随系统安全区。
    // 正文区域跟着一起移动（对齐安卓 applyHeadFoot）。
    private func metrics(_ size:CGSize)->PageMetrics {
        let safe=safeInsets
        // 默认页眉/页脚贴齐安全区边缘（参考图一：页眉文字顶对齐安全区上沿，页脚落在安全区下沿附近）
        let head=style.headPos.map{CGFloat($0)} ?? max(0,safe.top-9)
        let foot=style.footPos.map{CGFloat($0)} ?? max(0,safe.bottom-6)
        let folio=hideFolio ? 0:CGFloat(style.marginBottom)
        // 常驻书名操作栏时顶部固定让出导航栏；否则是「小标题位置 + 标题条 30 + 上边距」
        let top=pinned ? safe.top+max(68,CGFloat(style.marginTop)) : head+30+CGFloat(style.marginTop)
        let bottom=foot+folio
        let margin=fixed ? 0:CGFloat(style.margin)
        let width=max(1,min(size.width-2*margin,720))
        var m=PageMetrics()
        m.screen=size
        m.headTop=head
        m.footBottom=foot
        m.folioHeight=folio
        m.textX=(size.width-width)/2
        m.textTop=top
        m.textWidth=width
        m.textHeight=max(1,size.height-top-bottom)
        return m
    }
    // 一整张纸：纸张底色铺满整屏，页眉／正文／页脚摆在纸面里。
    // 翻页时整张纸一起移动，页眉页脚跟着纸走，不会两页叠在一起。
    @ViewBuilder private func pageSheet(_ layout:Typesetter,_ number:Int,_ m:PageMetrics,chapter:Int?=nil,chrome:Bool=false)->some View {
        // 每张纸自带完整底色（含图片背景）：平滑翻页时多页会叠放在一起做整页覆盖，
        // 若纸张透明（以前图片背景时靠整屏背景透出），下面那页的文字会透上来重影；
        // 这样也正好对齐安卓 coverFace 每层自带底色/背景图。
        let sheet=ReadingBackground(style:style,wallpaper:wallpaper)
        let at=chapter ?? index
        ZStack(alignment:.topLeading) {
            sheet
            PrintedPage(layout:layout,page:number).equatable()
                .frame(width:m.textWidth,height:m.textHeight)
                .offset(x:m.textX,y:m.textTop)
            if !pinned && (chrome || (!controls && panel==nil && ready)) {
                runningHeader(at)
                    .frame(width:m.textWidth,height:30,alignment:.leading)
                    .offset(x:m.textX,y:m.headTop)
            }
            if !hideFolio && (!controls || chrome) {
                folioBar(layout,number,at)
                    .frame(width:m.textWidth,height:m.folioHeight)
                    .offset(x:m.textX,y:m.screen.height-m.footBottom-m.folioHeight)
            }
        }
        .frame(width:m.screen.width,height:m.screen.height)
    }
    // 页眉：跟随每一页一起移动（对齐起点：翻页时页眉跟着纸走，不是钉在屏幕顶上）
    // 左侧 14px 返回箭头（点击区由上方透明按钮负责）+ 11.5px 当前章节名，左缘 24px 与标题/正文对齐
    @ViewBuilder private func runningHeader(_ chapterIndex:Int)->some View {
        let name=chapters.indices.contains(chapterIndex) ? chapters[chapterIndex].title:book.title
        HStack(spacing:5) {
            HeadChevron()
                .stroke(style.ink.opacity(0.5*0.85),style:StrokeStyle(lineWidth:1.225,lineCap:.round,lineJoin:.round))
                .frame(width:14,height:14)
            Text(name).font(.system(size:11.5)).tracking(0.115).lineLimit(1).truncationMode(.tail)
            Spacer(minLength:0)
        }.foregroundStyle(style.ink.opacity(0.5))
            .frame(maxWidth:.infinity,alignment:.leading)
            .frame(height:30).allowsHitTesting(false)
    }
    // 底部上滑退出的跟手提示胶囊（白底 + 1px 描边 #b9c3cf；夜间深色胶囊 + 浅色描边；滑过阈值变蓝）
    private var exitHint:some View {
        let hot=exitPull>=1
        let night=style.paper == .night
        let blue=Color(hex:night ? 0x89bbff:0x2368cc)
        let ink=Color(hex:night ? 0xe2ebe9:0x172231)
        return HStack(spacing:6) {
            ExitArrow()
                .stroke(blue,style:StrokeStyle(lineWidth:18*1.9/24,lineCap:.round,lineJoin:.round))
                .frame(width:18,height:18)
            Text(hot ? "松手返回书架":"继续上滑退出阅读")
                .font(.system(size:13,weight:.medium))
                .foregroundStyle(hot ? blue:ink)
                .lineLimit(1)
        }
        .padding(.horizontal,16).padding(.vertical,9)
        .background(Capsule().fill(night ? Color(hex:0x24262a):Color.white))
        .overlay(Capsule().strokeBorder(night ? Color.white.opacity(0.22):Color(hex:0xb9c3cf),lineWidth:1))
        .shadow(color:.black.opacity(night ? 0.4:0.15),radius:10,y:6)
    }
    // 正文向下拖动添加/移除书签的跟手提示（对齐安卓 #pullMark：白底胶囊 + 红色书签图标，到阈值文字变红）
    private var pullHint:some View {
        let marked=pageMark != nil
        let hot=pullMark >= 1
        let night=style.paper == .night
        let red=Color(hex:0xd9533f)
        let fg=night ? Color(hex:0xe2ebe9):Color(hex:0x172231)
        let text=marked ? (hot ? "松手移除书签":"向下拖动移除书签"):(hot ? "松手添加书签":"向下拖动添加书签")
        return HStack(spacing:6) {
            Image(systemName:"bookmark").font(.system(size:16,weight:.medium)).foregroundStyle(red)
            Text(text).font(.system(size:13,weight:.medium)).foregroundStyle(hot ? red:fg).lineLimit(1)
        }
        .padding(.horizontal,16).padding(.vertical,9)
        .background(night ? Color(hex:0x1b252b):Color.white,in:Capsule())
        .shadow(color:Color(hex:0x12233c).opacity(night ? 0.35:0.15),radius:10,y:6)
    }
    // 页脚：左侧 页码/总页数 + 全书百分比（有书签时红 ◆），右侧时间 + 实时电量；同样跟着纸走
    @ViewBuilder private func folioContent(_ number:Int,_ total:Int,_ pct:String,_ marked:Bool)->some View {
        HStack(spacing:0) {
            HStack(spacing:14) {
                if marked {
                    Text("◆").font(.system(size:8.5)).foregroundStyle(Color(hex:0xd9533f)).padding(.trailing,-7)
                }
                Text("\(number)/\(total)")
                Text(pct)
            }
            Spacer(minLength:0)
            HStack(spacing:8) {
                Text(Date(),style:.time)
                #if os(iOS)
                ReaderBattery(night:style.paper == .night)
                #endif
            }
        }.font(.system(size:12).monospacedDigit()).tracking(0.12)
            .foregroundStyle(style.ink.opacity(0.36))
    }
    @ViewBuilder private func folioBar(_ layout:Typesetter,_ number:Int,_ chapterIndex:Int)->some View {
        let count=max(1,layout.ranges.count)
        let frac=(Double(chapterIndex)+Double(number+1)/Double(count))/Double(max(1,chapters.count))
        let marked=chapterIndex == index && number == page && pageMark != nil
        folioContent(number+1,count,percentText(frac),marked)
    }
    private var paperView:some View {
            GeometryReader { screen in
                let m=metrics(screen.size)
                let key = PageLayout(size:CGSize(width:m.textWidth,height:m.textHeight),style:style,index:index,version:retry,scroll:rolling)
                ZStack {
                    if let error {
                        VStack(spacing:14) {
                            Text(error).multilineTextAlignment(.center)
                            Button("重试") { retry += 1 }
                            Button("退出阅读") { exitReader() }
                        }
                    } else if rolling && ready && layoutKey?.scroll==true {
                        #if os(iOS)
                        ContinuousPaper(leaves:leaves,chapter:index,anchor:anchor,request:request,handle:scrollHandle,
                            moved:{ n,p,o in
                                guard leaves[n] != nil else{return}
                                index=n;page=p;anchor=o;record()
                            },retry:{jump($0)},failed:failed,tapped:{ x in
                                hasRead=true
                                if (0.3...0.7).contains(x){toggle()}else{turn(bothNext || x>0.5 ? 1:-1)}
                            })
                            .frame(width:m.textWidth,height:m.textHeight)
                            .offset(x:m.textX,y:m.textTop)
                        #endif
                    } else if let fixedImage {
                        Image(decorative:fixedImage,scale:1).resizable().scaledToFit()
                            .frame(width:m.textWidth,height:m.textHeight)
                            .offset(x:m.textX,y:m.textTop)
                        if !hideFolio && !controls {
                            folioContent(index+1,chapters.count,readPercentText,pageMark != nil)
                                .frame(width:m.textWidth,height:m.folioHeight)
                                .offset(x:m.textX,y:m.screen.height-m.footBottom-m.folioHeight)
                        }
                    } else if let pages, pages.ranges.indices.contains(page) {
                        sliding(pages,m)
                        if let cross, let next=leaves[cross.to]?.layout, next.ranges.indices.contains(cross.toPage) {
                            let cp=Double(min(1,max(0,-crossOffset*CGFloat(cross.direction)/max(1,m.screen.width))))
                            let crossNight=style.paper == .night
                            ZStack {
                                // 覆盖：向后翻时当前页移走、下一章首页在下面不动；
                                // 向前翻时上一章末页从左滑入盖住当前页
                                pageSheet(pages,page,m)
                                    .modifier(CrossEdgeShade(progress:cp,dir:cross.direction>0 ? 1:0,night:crossNight))
                                    .offset(x:cross.direction>0 ? crossOffset:0)
                                pageSheet(next,cross.toPage,m,chapter:cross.to)
                                    .modifier(CrossEdgeShade(progress:cp,dir:cross.direction<0 ? -1:0,night:crossNight))
                                    .zIndex(1)
                                    .offset(x:cross.direction>0 ? 0:CGFloat(cross.direction)*m.screen.width+crossOffset)
                            }.zIndex(5)
                        }
                    } else { ProgressView() }
                }.frame(width:screen.size.width,height:screen.size.height).clipped()
                .onAppear { paperSize=screen.size }
                .onChange(of:screen.size) { _,size in paperSize=size }
                .task(id:key) { await load(key) }
            }.ignoresSafeArea()
    }
    private func sliding(_ layout:Typesetter,_ m:PageMetrics)->some View {
        let vertical=turnStyle == .vertical
        // 整屏纸张：页与页首尾相接，翻动过程中不会露出缝隙。
        let stride=vertical ? m.screen.height+12 : m.screen.width
        // 渲染窗口：平滑覆盖模式静止就预挂当前页±2（连点前两页不新建 Canvas/纹理，避免点击卡顿），
        // 连点超过两页再按 ahead 扩展；单次点击不再多插入一页。
        let lo:Int,hi:Int
        if smoothTurn {
            lo=max(0,min(page-2,page+min(0,ahead),layout.ranges.count-1))
            hi=min(layout.ranges.count,max(page+3,page+max(0,ahead)+1))
        } else {
            lo=max(0,min(page-1,page+min(0,ahead),layout.ranges.count-1))
            hi=min(layout.ranges.count,max(page+2,page+max(0,ahead)+1))
        }
        return ForEach(lo..<hi,id:\.self) { number in
            if smoothTurn {
                CoverPage(turn:turn,number:number,page:page,stride:stride,night:style.paper == .night) {
                    pageSheet(layout,number,m).drawingGroup(opaque:true)
                }
                .zIndex(coverZ(number))
                .accessibilityHidden(number != page)
            } else {
                pageSheet(layout,number,m)
                    .offset(x:vertical ? 0:CGFloat(number-page)*stride+drag,
                            y:vertical ? CGFloat(number-page)*stride+drag:0)
                    .accessibilityHidden(number != page)
            }
        }
    }
    private var smoothTurn:Bool { turnStyle == .smooth && !reduceMotion }
    // 层级（平滑模式始终生效）：前面的页在越上层（向前翻时上一页从左侧盖入），
    // 当前页居中，后面的页在越下层（向后翻时当前页移走、下面那页原地露出）。
    private func coverZ(_ number:Int)->Double {
        guard smoothTurn else { return 0 }
        if number < page { return Double(page-number) }
        if number == page { return 0 }
        return -Double(number-page)
    }
    @ViewBuilder private var touchView:some View {
            if error == nil {
                GeometryReader { g in
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { p in
                            hasRead = true
                            if (0.28...0.72).contains(p.x/max(1,g.size.width)) { toggle() }
                            else {
                                turn(bothNext || p.x > g.size.width/2 ? 1:-1)
                            }
                        }
                        // 手势坐标挂在固定外层舞台：整页右移时 translation 仍按手指真实位移计算，不抖动
                        .gesture(DragGesture(minimumDistance:10,coordinateSpace:.named("readerStage")).onChanged { v in
                            let d = v.translation
                            // 阅读页左边缘向右滑退出：整页跟手右移（优先于翻页/纵向手势）
                            if edgeExitDrag {
                                let w=max(1,paperSize.width)
                                let now=Date()
                                let dt=now.timeIntervalSince(edgeExitLastAt)
                                if dt > 0.001 {
                                    let sample=(v.location.x-edgeExitLastX)/CGFloat(dt)
                                    edgeExitVel = edgeExitVel*0.5 + sample*0.5
                                }
                                edgeExitLastX=v.location.x
                                edgeExitLastAt=now
                                edgeSwipe.x=min(1,max(0,d.width/w))
                                return
                            }
                            if coverBusy { return }
                            let vertical=turnStyle == .vertical
                            if !vertical,!edgeExitAnimating,!exitDrag,!pullDrag,!swipeDragging,edgeSwipe.x == 0,
                               !controls,panel == nil,!searching,!contentsOpen,
                               v.startLocation.x <= 26,d.width > 0,abs(d.width) > abs(d.height)*1.15,
                               turn.dir == 0,ahead == 0 {
                                edgeExitDrag=true
                                edgeExitSeq += 1
                                edgeExitLastX=v.startLocation.x
                                edgeExitLastAt=Date()
                                edgeExitVel=0
                                lift=0
                                edgeSwipe.x=min(1,max(0,d.width/max(1,paperSize.width)))
                                return
                            }
                            if vertical {
                                guard abs(d.height) >= abs(d.width) else { return }
                                let distance=d.height
                                let blocked=(page==0 && distance>0) || (page+1==pages?.ranges.count && distance<0)
                                if cross != nil { cross=nil;crossOffset=0 }
                                if turn.dir != 0 || ahead != 0 { resetCoverImmediate() }
                                if !reduceMotion {
                                    drag = distance*(blocked ? 0.17:1)
                                }
                                lift=0
                                return
                            }
                            // 底部上滑退出阅读：起点在屏幕下半区（55% 以下）、纵向明显占优
                            if exitDrag {
                                exitPull=min(1,max(0,-d.height/92))
                                return
                            }
                            // 正文向下拖动添加/移除书签：起点在屏高 32% 以下、向下且纵向占优（对齐安卓 axis='pull'）
                            if pullDrag {
                                pullMark=min(1,max(0,d.height/92))
                                return
                            }
                            // 横向拖动翻页进行中：继续跟手；同时记录沿翻页方向的反向累计位移
                            // （左滑变右滑 / 右滑变左滑累计超过 10px，松手就不翻页）
                            if swipeDragging {
                                let curX=v.location.x
                                let step=(swipeLastX-curX)*CGFloat(turn.dir)
                                if step<0 { swipeRev += -step }
                                swipeLastX=curX
                                updateSwipe(d.width)
                                return
                            }
                            if d.height < 0 && abs(d.height) > abs(d.width)*1.3 && v.startLocation.y > g.size.height*0.55 {
                                exitDrag=true
                                exitPull=min(1,max(0,-d.height/92))
                                lift=0
                                return
                            }
                            if abs(d.width) >= abs(d.height) {
                                lift=0
                                if smoothTurn && paperSize.width > 0 {
                                    // 正在翻页/回弹动画中：本次横向拖动不打断（等动画播完）；轻点仍可连点续翻
                                    guard turn.dir == 0, ahead == 0 else { return }
                                    let dir=d.width<0 ? 1:-1
                                    swipeDragging=true
                                    swipeRev=0
                                    swipeLastX=v.location.x
                                    turn.dir=dir
                                    turn.u=0
                                    updateSwipe(d.width)
                                }
                                return
                            }
                            if d.height > 0 && abs(d.height) > abs(d.width)*1.3 && v.startLocation.y > g.size.height*0.32 {
                                pullDrag=true
                                pullMark=min(1,max(0,d.height/92))
                                lift=0
                                return
                            }
                            // 其余纵向拖动：不再跟手淡入菜单（安卓松手后才整条滑入）
                            lift=0
                        }.onEnded { v in
                            // 左缘右滑退出：松手后按拖动比例/速度滑出或回弹
                            if edgeExitDrag {
                                hasRead=true
                                endEdgeExit()
                                return
                            }
                            let actual=v.translation
                            hasRead=true
                            // 上滑退出：松手时上滑不超过约 78px 则回弹取消
                            if exitDrag {
                                exitDrag=false
                                exitPull=0
                                if actual.height <= -78 { exitReader() }
                                return
                            }
                            // 下拉书签：滑到约 78px 松手才切换书签，否则回弹取消
                            if pullDrag {
                                pullDrag=false
                                pullMark=0
                                if actual.height >= 78 {
                                    if let mark=pageMark { removeMark(mark);hint="已移除书签" }
                                    else { toggleMark();hint="已添加书签" }
                                }
                                return
                            }
                            let smooth=smoothTurn
                            // 平滑翻页：松手即按拖动方向翻页；中途反向累计>10px 或净位移反向/归零则回弹
                            if smooth && swipeDragging {
                                swipeDragging=false
                                let dir=turn.dir
                                let net = -actual.width*CGFloat(dir)
                                let reversed = net <= 0 || swipeRev > 10
                                swipeRev=0
                                if let c=cross, !coverBusy {
                                    let w=max(1,paperSize.width)
                                    let commit = !reversed
                                    let target:CGFloat = commit ? -CGFloat(c.direction)*w:0
                                    // 已经拖到目标位置（或反向时本来就在起点）：无需动画，直接收尾
                                    if abs(target-crossOffset) < 0.5 {
                                        cross=nil;crossOffset=0;turn.dir=0;turn.u=0;ahead=0;aheadFrom=0;aheadSpan=0;lift=0
                                        if commit { jump(c.to,last:c.direction<0) }
                                        return
                                    }
                                    let remain=min(1,abs(target-crossOffset)/w)
                                    let ms=settleSpan(Double(remain))
                                    aheadToken+=1
                                    let token=aheadToken
                                    withAnimation(.linear(duration:ms), completionCriteria:.removed) { crossOffset=target } completion: {
                                        DispatchQueue.main.async {
                                            guard token == aheadToken, let done=cross else { return }
                                            cross=nil;crossOffset=0;turn.dir=0;turn.u=0;ahead=0;aheadFrom=0;aheadSpan=0;lift=0
                                            if commit { jump(done.to,last:done.direction<0) }
                                        }
                                    }
                                    return
                                }
                                if reversed {
                                    settleCoverBack()
                                    return
                                }
                                if coverSwipe(dir) { lift=0; return }
                                // 书首/书末（或章界当时还没预热）：先复位覆盖状态，再交给 turn 处理跨章或提示
                                if !(pages?.ranges.indices.contains(page+dir) ?? false) && chapters.indices.contains(index+dir) {
                                    resetCoverImmediate()
                                    turn(dir)
                                    return
                                }
                                settleCoverBack()
                                hint = dir>0 ? "全书完":"已是第一页"
                                return
                            }
                            let d=v.predictedEndTranslation
                            if turnStyle == .vertical {
                                if abs(d.height)>abs(d.width) && abs(d.height)>58 { turn(d.height<0 ? 1:-1) }
                            } else if abs(d.height)>abs(d.width) {
                                // 对齐安卓：非退出手势里的上滑（>52px）打开菜单
                                if actual.height < -52 { withAnimation(.linear(duration:0.34)) { controls=true } }
                            } else if abs(d.width)>44 {
                                // 进行中的整页平移不被打断（上面的 smooth 分支已处理完正常拖动）
                                if smooth && turn.dir != 0 { return }
                                turn(d.width<0 ? 1:-1)
                            }
                            let backMs = reduceMotion || turnStyle == .instant ? 0.0 : min(0.9,turnDuration)
                            withAnimation(reduceMotion || turnStyle == .instant ? nil:.linear(duration:backMs)) { drag=0;lift=0 }
                        })
                        .accessibilityHidden(true)
                }
            }
    }
    // 平滑模式横向拖动（对齐安卓 paintSlide）：页面跟手位移 = 手指沿翻页方向的位移 / 屏宽。
    // 章节边界相邻章已排好时直接拖出相邻章整页；未排好保持原位；书首/书末小幅橡皮筋。
    private func updateSwipe(_ distance:CGFloat) {
        guard smoothTurn, paperSize.width>0, turn.dir != 0 else { return }
        let w=paperSize.width
        let dir=turn.dir
        let blocked=(page==0 && dir<0) || (page+1==(pages?.ranges.count ?? 0) && dir>0)
        if blocked, let next=crossReady(dir) {
            if cross == nil {
                aheadToken+=1;ahead=0;aheadFrom=0;aheadSpan=0
            }
            cross=next
            // 只在翻页方向内推进：中途反向回到起点即停住，不把新页反向拖过头
            let progress=min(1,max(0,-distance*CGFloat(dir)/w))
            crossOffset = -CGFloat(dir)*progress*w
            turn.u=0
            return
        }
        if cross != nil { cross=nil;crossOffset=0 }
        let neighbor=blocked && chapters.indices.contains(index+dir)
        if blocked && neighbor {
            // 相邻章还在排版：先保持原位，排好后下一次拖动回调会直接接上（位移连续）
            turn.u=0
            return
        }
        // 不设橡皮筋阻力：整页跟随手指；书首/书末只允许很小的位移
        let raw = -distance*CGFloat(dir)/w
        turn.u = Double(min(1,max(0, blocked ? raw*0.17:raw)))
    }
    // 阅读页左缘右滑退出松手：慢速拖动超过约 1/5 屏宽或快速轻扫就滑出关闭，否则柔和回弹
    private func endEdgeExit() {
        edgeExitDrag=false
        let p=min(1,max(0,edgeSwipe.x))
        let vel=edgeExitVel
        edgeExitVel=0
        edgeExitSeq += 1
        let token=edgeExitSeq
        edgeExitAnimating=true
        let commit = p > 0.2 || (vel > 460 && p > 0.06)
        if commit {
            let dur=max(0.08,0.24*Double(max(0,1-p)))
            withAnimation(.linear(duration:dur),completionCriteria:.removed) {
                edgeSwipe.x=1
            } completion: {
                DispatchQueue.main.async {
                    guard token == edgeExitSeq else { return }
                    edgeExitAnimating=false
                    exitReader()
                }
            }
        } else {
            withAnimation(.timingCurve(0.3,0,0.2,1,duration:0.22),completionCriteria:.removed) {
                edgeSwipe.x=0
            } completion: {
                DispatchQueue.main.async {
                    guard token == edgeExitSeq else { return }
                    edgeSwipe.x=0
                    edgeExitAnimating=false
                }
            }
        }
    }
    private var navigation:some View {
        HStack(spacing:8) {
            Button(action:exitReader) {
                Image(systemName:"chevron.left").frame(width:48,height:48).crystal(Circle(),press:true)
                    .frame(width:54,height:54).contentShape(Rectangle())
            }.accessibilityLabel("退出阅读").accessibilityIdentifier("reader.exit")
            // 标题胶囊紧跟返回键，给右侧新增的「…」按钮留出位置，长标题自动截断
            Button { record();panel = .details } label:{
                HStack(spacing:6) {
                    Text(book.title).font(.system(size:15,weight:.medium)).lineLimit(1).truncationMode(.tail).frame(maxWidth:112,alignment:.leading)
                    Image(systemName:"chevron.down").font(.caption2.bold()).opacity(0.65)
                }.padding(.horizontal,14).frame(height:44).crystal(Capsule(),press:true).contentShape(Capsule())
            }.accessibilityLabel(book.title+"，书籍详情").accessibilityIdentifier("reader.details")
            Spacer(minLength:0)
            HStack(spacing:2) {
                bookmarkButton
                Button {
                    withAnimation(.linear(duration:0.22)) { moreOpen.toggle() }
                } label:{
                    Image(systemName:"ellipsis").font(.system(size:19,weight:.semibold))
                        .frame(width:48,height:48).crystal(Circle(),press:true)
                        .frame(width:54,height:54).contentShape(Rectangle())
                }.accessibilityLabel("更多").accessibilityIdentifier("reader.more").disabled(!ready)
            }
        }.font(.system(size:19)).foregroundStyle(style.ink).padding(.horizontal,18).padding(.top,6).glassGroup()
    }
    // 「…」弹出的小卡片：只有一项「全文搜索」，点这一项才进入搜索页
    private var morePopup:some View {
        ZStack(alignment:.topTrailing) {
            Button {
                moreOpen=false
                withAnimation(.linear(duration:0.4)) { searching=true }
            } label:{
                HStack(spacing:11) {
                    ZStack {
                        Circle().fill(menuSoftBG).frame(width:34,height:34)
                        Image(systemName:"magnifyingglass").font(.system(size:16,weight:.semibold)).foregroundStyle(menuNavFG)
                    }
                    VStack(alignment:.leading,spacing:2) {
                        Text("全文搜索").font(.system(size:14.5,weight:.semibold)).foregroundStyle(menuNavFG)
                        Text("搜索全书内容").font(.system(size:11.5)).foregroundStyle(menuSubFG)
                    }
                    Spacer(minLength:0)
                }.padding(.horizontal,12).padding(.vertical,10)
                    .contentShape(RoundedRectangle(cornerRadius:11,style:.continuous))
            }.buttonStyle(.plain)
                .frame(width:212)
                .background(alignment:.topTrailing) {
                    RoundedRectangle(cornerRadius:3,style:.continuous).fill(menuPanelBG)
                        .frame(width:12,height:12).rotationEffect(.degrees(45)).offset(x:-19,y:-6)
                }
                .background(menuPanelBG,in:RoundedRectangle(cornerRadius:16,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(menuHairLine,lineWidth:1))
                .shadow(color:Color(hex:0x101e32).opacity(0.2),radius:17,y:12)
                .shadow(color:Color(hex:0x101e32).opacity(0.1),radius:2,y:1)
                .padding(.top,54).padding(.trailing,10)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
    }
    // 红标：纯红色（#d23e3c）燕尾小缎带，从屏幕顶部滑下／向上收回
    private var ribbonShown:Bool {
        ready && !controls && lift==0 && panel == nil && !searching && !contentsOpen && !pinned && error == nil && pageMark != nil
    }
    private var ribbonLayer:some View {
        // 红标隐藏时不能只靠 offset(-46)：全屏弹出/收起的转场中，整页尚未盖满屏幕时，
        // 隐藏态红标会画到页面上方、浮在书架上，看起来像“没书签也乱标”。同时用 opacity 彻底隐藏。
        GeometryReader { _ in
            RibbonShape()
                .fill(Color(hex:0xd23e3c))
                .frame(width:26,height:44)
                .shadow(color:Color(hex:0x96241a).opacity(0.2),radius:1.5,y:2)
                .frame(maxWidth:.infinity,alignment:.trailing)
                .padding(.trailing,46)
                .offset(y:ribbonShown ? 0:-46)
                .opacity(ribbonShown ? 1:0)
                .animation(ribbonShown ? .timingCurve(0.22,1.18,0.36,1,duration:0.44):.linear(duration:0.28),value:ribbonShown)
        }.ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    // 阅读菜单配色（对齐安卓 #menu / .menuPanel）：菜单无遮罩，顶栏透明到纸色渐变，底部白色面板
    private var menuNavFG:Color { style.paper == .night ? Color(hex:0xe2ebe9):Color(hex:0x172231) }
    private var menuSubFG:Color { style.paper == .night ? Color(hex:0xa4b4be):Color(hex:0x768291) }
    private var menuPanelBG:Color { style.paper == .night ? Color(hex:0x1b252b):Color.white }
    private var menuSoftBG:Color { style.paper == .night ? Color(hex:0x2a383f):Color(hex:0xedf1f6) }
    private var menuHairLine:Color { style.paper == .night ? Color.white.opacity(0.12):Color(hex:0x8390a5).opacity(0.16) }
    private var menuThumb:Color { style.paper == .night ? Color(hex:0xe9efee):Color.white }
    // 顶栏：只有左上返回 + 右上书签/更多（同安卓 #menu .navbar，无书名胶囊、无玻璃底）
    private var menuNavBar:some View {
        HStack(spacing:6) {
            Button(action:exitReader) {
                Image(systemName:"chevron.left").font(.system(size:21,weight:.medium))
                    .frame(width:40,height:40).contentShape(Rectangle())
            }.buttonStyle(MenuPressStyle())
                .accessibilityLabel("退出阅读").accessibilityIdentifier("reader.exit")
            Spacer(minLength:0)
            HStack(spacing:2) {
                Button(action:toggleMark) {
                    ZStack {
                        if pageMark != nil {
                            Image(systemName:"bookmark.fill").foregroundStyle(Color(hex:0xd9533f))
                                .transition(.asymmetric(insertion:.offset(y:-14).combined(with:.scale(scale:0.6)).combined(with:.opacity),removal:.opacity))
                        } else {
                            Image(systemName:"bookmark").transition(.opacity)
                        }
                    }.font(.system(size:20))
                        .frame(width:40,height:40).contentShape(Rectangle())
                }.buttonStyle(MenuPressStyle())
                    .animation(.spring(response:0.42,dampingFraction:0.62),value:pageMark != nil)
                    .accessibilityLabel(pageMark != nil ? "移除书签":"添加书签")
                    .accessibilityIdentifier("reader.bookmark")
                    .disabled(!ready)
                Button {
                    withAnimation(.linear(duration:0.22)) { moreOpen.toggle() }
                } label:{
                    Image(systemName:"ellipsis").font(.system(size:19,weight:.bold))
                        .frame(width:40,height:40).contentShape(Rectangle())
                }.buttonStyle(MenuPressStyle())
                    .accessibilityLabel("更多").accessibilityIdentifier("reader.more").disabled(!ready)
            }
        }
        .foregroundStyle(menuNavFG)
        .padding(.horizontal,12)
        .padding(.top,safeInsets.top+8)
        .padding(.bottom,8)
        .frame(maxWidth:.infinity)
        .background(alignment:.top) {
            LinearGradient(stops:[
                .init(color:style.background,location:0),
                .init(color:style.background,location:0.58),
                .init(color:style.background.opacity(0),location:1)
            ],startPoint:.top,endPoint:.bottom)
        }
    }
    // 底部面板：第一行 目录/设置/夜间 三枚胶囊；第二行 ‹上一章 + 滑条 + 下一章›（同安卓 .menuPanel）
    private var menuPanel:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                menuPill("目录","list.bullet") { moreOpen=false; withAnimation(.linear(duration:0.4)) { contentsOpen=true } }
                    .accessibilityIdentifier("reader.toc")
                menuPill("设置","textformat") { moreOpen=false; controls=false;panel = .settings }
                menuPill(style.paper == .night ? "日间":"夜间",style.paper == .night ? "sun.max":"moon") { moreOpen=false; night() }
            }
            HStack(spacing:10) {
                menuSeekButton(fixed ? "上一页":"上一章",chevron:.leading) { moreOpen=false; switchChapter(-1) }
                    .disabled(index==0).opacity(index==0 ? 0.4:1)
                if fixed {
                    AndroidSeekBar(value:Binding(get:{ Double(index) },set:{ jump(Int($0.rounded())) }),
                                   range:0...Double(max(1,chapters.count-1)),enabled:chapters.count>=2,
                                   track:menuSoftBG,thumb:menuThumb,label:"页码")
                } else {
                    AndroidSeekBar(value:Binding(get:{ Double(page) },set:{ setPage(Int($0.rounded())) }),
                                   range:0...Double(max(1,(pages?.ranges.count ?? 1)-1)),enabled:(pages?.ranges.count ?? 1)>=2,
                                   track:menuSoftBG,thumb:menuThumb,label:"本章页码")
                }
                menuSeekButton(fixed ? "下一页":"下一章",chevron:.trailing) { moreOpen=false; switchChapter(1) }
                    .disabled(index+1>=chapters.count).opacity(index+1>=chapters.count ? 0.4:1)
            }.padding(.top,16).padding(.horizontal,2).padding(.bottom,2)
        }
        .padding(.top,14).padding(.horizontal,16)
        .padding(.bottom,safeInsets.bottom+10)
        .frame(maxWidth:.infinity)
        .background(menuPanelBG,in:UnevenRoundedRectangle(topLeadingRadius:22,topTrailingRadius:22,style:.continuous))
        .shadow(color:Color(hex:0x0e1c2a).opacity(0.08),radius:15,y:-8)
    }
    private func menuPill(_ title:String,_ symbol:String,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack(spacing:6) {
                Image(systemName:symbol).font(.system(size:16,weight:.medium))
                Text(title).font(.system(size:13,weight:.medium)).lineLimit(1)
            }.foregroundStyle(menuNavFG)
                .frame(maxWidth:.infinity).frame(height:46)
                .background(menuSoftBG,in:Capsule()).contentShape(Capsule())
        }.buttonStyle(MenuPressStyle())
    }
    private enum SeekChevron { case leading,trailing }
    private func menuSeekButton(_ title:String,chevron:SeekChevron,_ action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack(spacing:2) {
                if chevron == .leading { Text("‹").font(.system(size:18,weight:.semibold)).opacity(0.8).padding(.bottom,1) }
                Text(title).font(.system(size:13)).lineLimit(1)
                if chevron == .trailing { Text("›").font(.system(size:18,weight:.semibold)).opacity(0.8).padding(.bottom,1) }
            }.foregroundStyle(menuSubFG)
                .padding(.vertical,8).padding(.horizontal,2).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    // 菜单进出：顶栏从上方滑入、底部面板从下方滑入，0.34s 线性；
    // 空白处点击先收「更多」卡片再关菜单；上滑拉出（lift）保留跟手预览。
    @ViewBuilder private var menuLayer:some View {
        ZStack(alignment:.top) {
            if controls || !ready {
                if controls && ready && error == nil {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture {
                            if moreOpen { withAnimation(.linear(duration:0.18)) { moreOpen=false }; return }
                            if !menuLocked { toggle() }
                        }
                        .gesture(DragGesture(minimumDistance:24).onEnded { value in
                            guard !menuLocked else { return }
                            let delta=value.translation
                            guard abs(delta.height)>abs(delta.width) else { return }
                            if delta.height < -45 { controls=false;panel = .settings }
                            else if delta.height > 45 { toggle() }
                        }).accessibilityHidden(true)
                }
                menuNavBar.transition(.move(edge:.top)).zIndex(2)
            } else if lift > 0 {
                menuNavBar.opacity(Double(lift)).offset(y:-(1-lift)*72).allowsHitTesting(false).zIndex(2)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .overlay(alignment:.bottom) {
            if controls || !ready {
                if !chapters.isEmpty { menuPanel.transition(.move(edge:.bottom)) }
            } else if lift > 0 {
                if !chapters.isEmpty {
                    menuPanel.opacity(Double(lift)).offset(y:(1-lift)*190).allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(panel == nil && (controls || !ready))
        .animation(.linear(duration:0.34), value:controls)
        .animation(.linear(duration:0.34), value:lift)
    }
    func note(_ text:String)->some View {
        // 菜单打开时底部面板约占 safeBottom+122pt：提示条上移到面板上方，避免被面板遮住
        let bottom:CGFloat = controls ? 134+safeInsets.bottom:106
        return VStack { Spacer(); Text(text).font(.system(size:13)).foregroundStyle(.white).padding(.horizontal,19).padding(.vertical,11).background(Color(hex:0x132234).opacity(0.91),in:Capsule()).padding(.bottom,bottom) }
            .allowsHitTesting(false)
            .transition(.opacity.combined(with:.move(edge:.bottom)))
    }
    // 从菜单里切换章节：菜单保持打开，可以接着再点，连续切换章节。
    // 切换时排版会重建（ready 短暂变 false、面板高度跟着章节名变化），
    // 这一瞬间落在空白处的点击/拖动不再关闭菜单。
    private func switchChapter(_ delta:Int) {
        controls = true
        menuLockUntil = Date().addingTimeInterval(1.5)
        jump(index+delta)
    }
    private var pageMark:PageMark? {
        if fixed { return marks.first { $0.chapter==index } }
        guard let pages,pages.ranges.indices.contains(page) else { return nil }
        // 严格校验书签落点属于当前页的字符区间：旧/损坏书签的 offset 越界时 page(for:) 会兜底到
        // 第一页或最后一页，导致没书签的页面误亮红标；这里不再用兜底映射。
        let r=pages.ranges[page]
        let lo=r.location
        let hi=r.location+r.length
        let len=pages.content.length
        return marks.first { mark in
            mark.position(in:chapters,book:book)==index &&
                mark.offset>=0 && mark.offset<len &&
                mark.offset>=lo && mark.offset<hi
        }
    }
    // 章节排版就绪后清理该章 offset 已越界的失效书签（例如旧版本/章节内容变化留下的坏书签），
    // 避免它们一直让首/末页显示书签红标。
    private func auditMarks() {
        guard let pages else { return }
        let len=pages.content.length
        let bad=marks.filter { mark in
            mark.position(in:chapters,book:book)==index && (mark.offset<0 || mark.offset>=len)
        }
        guard !bad.isEmpty else { return }
        let ids=Set(bad.map(\.id))
        withAnimation(.easeOut(duration:0.18)) { marks.removeAll { ids.contains($0.id) } }
        persistMarks()
    }
    private var bookmarkButton:some View {
        let saved=pageMark != nil
        return Button(action:toggleMark) {
            ZStack {
                if saved {
                    Image(systemName:"bookmark.fill").foregroundStyle(ribbonColor)
                        .transition(reduceMotion ? .opacity:.offset(y:-20).combined(with:.opacity).combined(with:.scale(scale:0.72)))
                } else {
                    Image(systemName:"bookmark").transition(.opacity)
                }
            }.foregroundStyle(style.ink).frame(width:48,height:48).crystal(Circle())
                .frame(width:54,height:54).contentShape(Rectangle())
        }.accessibilityLabel(saved ? "移除此页书签":"添加书签")
            .accessibilityIdentifier("reader.bookmark").disabled(!ready)
            .sensoryFeedback(.selection,trigger:saved)
    }
    private func persistMarks() {
        if let i=library.state.books.firstIndex(where:{$0.id==book.id}) {
            library.state.books[i].marks=marks
        } else if library.current?.dataID==book.dataID { library.current?.marks=marks }
    }
    private func removeMark(_ mark:PageMark) {
        withAnimation(.easeOut(duration:0.18)) { marks.removeAll{$0.id==mark.id} }
        persistMarks()
    }
    private func toggleMark() {
        syncScroll()
        if let mark=pageMark { removeMark(mark);hint="已移除书签";return }
        if fixed {
            marks.insert(PageMark(chapter:index,title:title,offset:0,page:index+1,quote:title,edition:book.dataID),at:0)
            persistMarks();hint="已添加书签";return
        }
        guard let pages,pages.ranges.indices.contains(page) else { return }
        let r=pages.ranges[page]
        let start=min(pages.content.length,max(pages.start,rolling ? anchor:r.location))
        let length=max(0,r.location+r.length-start)
        let quote=(pages.content.string as NSString).substring(with:NSRange(location:start,length:length)).clean
        let mark=PageMark(chapter:index,title:title,offset:rolling ? anchor:r.location,page:page+1,quote:String(quote.prefix(88)),edition:book.dataID)
        withAnimation(reduceMotion ? .easeOut(duration:0.15):.spring(response:0.38,dampingFraction:0.61)) {
            marks.insert(mark,at:0)
        }
        persistMarks()
        hint="已添加书签"
    }
    func exitReader() {
        guard library.current?.id==book.id else { return }
        syncScroll();record();library.flushPosition()
        library.current=nil
    }
    func night() {
        if style.paper == .night { style.paper = previousPaper }
        else { previousPaper = style.paper; style.paper = .night }
    }
    func toggle() { syncScroll(); if controls { moreOpen=false }; withAnimation(.linear(duration:0.34)) { controls.toggle() } }
    func jump(_ dest:Int,last:Bool = false,offset:Int=0,keepPending:Bool=false) {
        guard chapters.indices.contains(dest) else { return }
        if !keepPending { pendingTurns.removeAll() }
        cross=nil;crossOffset=0;drag=0;coverBusy=false
        aheadToken+=1;ahead=0;turn.dir=0;turn.u=0;aheadFrom=0;aheadSpan=0;swipeDragging=false;swipeRev=0
        anchor=last ? Int.max:offset
        index=dest;error=nil;request+=1
        page=pages?.page(for:anchor) ?? 0
        if let pages,anchor>=pages.content.length {anchor=pages.ranges[page].location}
        if ready {record()}else{failed.remove(dest);retry+=1}
    }
    private func syncScroll(){
        #if os(iOS)
        if rolling {scrollHandle.view?.commit()}
        #endif
    }
    // 当前这段自动翻页「已经滑到第几页」的估计值：只用于同向连点续接时估算剩余距离（保持匀速）；
    // 画面位移本身由 turn.u 的 SwiftUI 状态动画逐帧驱动（见 CoverPageMotion）。
    private func presentedAhead()->Double {
        guard aheadSpan > 0.001 else { return Double(abs(ahead)) }
        let k=min(1,max(0,Date().timeIntervalSince(aheadAt)/aheadSpan))
        return aheadFrom+(Double(abs(ahead))-aheadFrom)*k
    }
    // 对齐安卓 settleSlide：ms = clamp(slideMs * 剩余页数, 80, max(300, slideMs*3))
    private func settleSpan(_ remainPages:Double)->Double {
        let slide=max(80,min(3000,slideMs))
        let remain=max(0,min(Double(Self.slideMax),remainPages))
        let ms=min(max(300,slide*3),max(80,slide*remain))
        return ms/1000
    }
    // 平滑翻页（对齐安卓 startCover / paintSlide / settleSlide）：整页覆盖平移，线性匀速。
    // 向后翻：当前页在最上层带右缘淡阴影向左滑出，下一页原地露出；
    // 向前翻：上一页从左侧滑入盖住当前页（带右缘淡阴影）。返回 true 表示已接管本次翻页。
    private func coverSwipe(_ delta:Int)->Bool {
        guard smoothTurn, paperSize.width>0, let pages else { return false }
        let dir=delta
        // 1) 拖动手势松手：turn.u 就是手指当前进度，方向锁定在 turn.dir，从当前进度线性补完到 1
        if turn.dir == dir, ahead == 0, turn.u > 0.0001 {
            guard pages.ranges.indices.contains(page+dir) else { return false }
            return startCoverCommit(dir,p0:min(1,turn.u))
        }
        // 2) 已有自动翻页（连点）：同向续接；反向则先把当前翻页落地，再从新页起翻
        if ahead != 0 {
            let curDir = ahead > 0 ? 1:-1
            if curDir == dir {
                guard abs(ahead) < Self.slideMax, pages.ranges.indices.contains(page+ahead+dir) else { return true }
                let next=ahead+dir
                let cur=min(Double(abs(ahead)),max(0,presentedAhead()))
                let span=settleSpan(Double(abs(next))-cur)
                aheadFrom=cur;aheadAt=Date();aheadSpan=span;ahead=next
                aheadToken+=1
                let token=aheadToken
                // 不重置 turn.u：SwiftUI 从当前呈现进度直接续接到新目标，保持整页匀速
                withAnimation(.linear(duration:span), completionCriteria:.removed) {
                    turn.u=Double(abs(next))
                } completion: {
                    DispatchQueue.main.async { finishCover(token) }
                }
                return true
            }
            // 反向点击：先无动画落地到目标页，再从新页起翻（对齐安卓 finishSlide 后重新 startCover）
            finishCoverNow()
        } else if turn.dir != 0 || turn.u != 0 {
            // 理论上只在回弹动画中：直接复位，避免覆盖层残留
            resetCoverImmediate()
        }
        guard pages.ranges.indices.contains(page+dir) else { return false }
        return startCoverCommit(dir,p0:0)
    }
    // 提交一次整页平移：从 p0（0=点击翻页，>0=松手时的拖动进度）线性滑到 1 页。
    // 用 SwiftUI 的动画完成回调落地，不再用 asyncAfter 猜时长（早一帧会看到末尾闪跳）。
    private func startCoverCommit(_ dir:Int,p0:Double,duration:Double?=nil)->Bool {
        // 已经拖到整页：没有剩余位移可动画，直接落地（值不变时 SwiftUI 不会触发完成回调）
        if 1-p0 <= 0.001 {
            ahead=dir;turn.dir=dir;turn.u=1
            aheadToken+=1
            finishCover(aheadToken)
            return true
        }
        let span=duration ?? settleSpan(1-p0)
        ahead=dir
        aheadFrom=p0
        aheadAt=Date()
        aheadSpan=span
        turn.dir=dir
        turn.u=p0
        aheadToken+=1
        let token=aheadToken
        withAnimation(.linear(duration:span), completionCriteria:.removed) {
            turn.u=1
        } completion: {
            DispatchQueue.main.async { finishCover(token) }
        }
        return true
    }
    // 松手反向/书首书末：从当前进度线性回弹到 0；期间保持 turn.dir 直到动画结束，
    // 否则 coverActive 立刻变 false 会瞬间弹回原位（之前「乱跳」的原因之一）。
    private func settleCoverBack() {
        let u=max(0,min(1,turn.u))
        if u <= 0.001 {
            resetCoverImmediate()
            return
        }
        let span=settleSpan(u)
        ahead=0
        aheadFrom=0
        aheadSpan=0
        aheadToken+=1
        let token=aheadToken
        withAnimation(.linear(duration:span), completionCriteria:.removed) {
            turn.u=0
        } completion: {
            DispatchQueue.main.async {
                guard token == aheadToken else { return }
                var t=Transaction(); t.disablesAnimations=true
                withTransaction(t) {
                    turn.u=0;turn.dir=0;ahead=0;aheadFrom=0;aheadSpan=0;lift=0
                }
                self.drainPendingTurns()
            }
        }
    }
    // 动画完成落地：无动画切到目标页，视觉位置不变（移动页已在 -w 外或被新页完全盖住）
    private func finishCover(_ token:Int) {
        guard token == aheadToken else { return }
        if ahead != 0, let pages, pages.ranges.indices.contains(page+ahead) {
            let dest=page+ahead
            var t=Transaction(); t.disablesAnimations=true
            withTransaction(t) {
                ahead=0;turn.dir=0;turn.u=0;aheadFrom=0;aheadSpan=0
                setPage(dest)
            }
            drainPendingTurns()
        } else {
            resetCoverImmediate()
            drainPendingTurns()
        }
    }
    // 反向点击时立即结束当前翻页（无动画到达目标页）
    private func finishCoverNow() {
        aheadToken+=1
        guard ahead != 0, let pages, pages.ranges.indices.contains(page+ahead) else {
            resetCoverImmediate()
            return
        }
        let dest=page+ahead
        var t=Transaction(); t.disablesAnimations=true
        withTransaction(t) {
            ahead=0;turn.dir=0;turn.u=0;aheadFrom=0;aheadSpan=0
            setPage(dest)
        }
    }
    // 立即清掉覆盖平移的全部状态（不做动画）
    private func resetCoverImmediate() {
        aheadToken+=1
        var t=Transaction(); t.disablesAnimations=true
        withTransaction(t) {
            ahead=0;turn.dir=0;turn.u=0;aheadFrom=0;aheadSpan=0;lift=0
        }
    }
    // 相邻章是否已经排好版：排好了就能在拖动时直接把它那一页拖出来（和实体书一样，下面那页一直在）。
    private func crossReady(_ delta:Int)->CrossTurn? {
        let target=index+delta
        guard chapters.indices.contains(target), let next=leaves[target]?.layout, !next.ranges.isEmpty else { return nil }
        let toPage=delta<0 ? next.ranges.count-1:0
        return CrossTurn(to:target,toPage:toPage,direction:delta)
    }
    // 连点续接（仅限预挂的当前页 ±2，不新建整页视图）：从当前进度快速滑到下一目标。
    // duration 由连点节奏给（约 150ms），手指还在点时就翻完，不在松手后继续排队翻页。
    private func joinCover(_ delta:Int,duration:Double) {
        guard let pages, ahead != 0 else { return }
        let next=ahead+delta
        guard abs(next) <= 2, pages.ranges.indices.contains(page+next) else { return }
        let cur=min(Double(abs(ahead)),max(0,presentedAhead()))
        let span=max(0.08,duration)
        aheadFrom=cur;aheadAt=Date();aheadSpan=span;ahead=next
        aheadToken+=1
        let token=aheadToken
        withAnimation(.linear(duration:span), completionCriteria:.removed) {
            turn.u=Double(abs(next))
        } completion: {
            DispatchQueue.main.async { finishCover(token) }
        }
    }
    private func queuePendingTurn(_ delta:Int) {
        if pendingTurns.count < 12 { pendingTurns.append(delta) }
    }
    private func startFromSettled(_ delta:Int,duration:Double) {
        guard let pages else { return }
        if pages.ranges.indices.contains(page+delta) {
            _ = startCoverCommit(delta,p0:0,duration:duration)
        } else if chapters.indices.contains(index+delta) {
            startChapterCover(delta)
        } else {
            hint = delta>0 ? "全书完":"已是第一页"
        }
    }
    // 点按翻页入口（即时跟手、不堆积尾巴）：
    // - 普通单点：默认时长整页滑出；
    // - 连点（距上次点击不到一次动画时长+余量）：单页动画压缩到约 140-150ms；
    // - 预挂 ±2 用完 / 要跨章：立即落地当前目标并同步响应本次点击，不再排队等松手后慢慢翻。
    private func smoothTurnRequest(_ delta:Int) {
        let now=Date()
        let rapid=now.timeIntervalSince(lastTapAt) < max(0.32,turnDuration+0.03)
        lastTapAt=now
        if coverBusy || cross != nil {
            queuePendingTurn(delta); return
        }
        if ahead != 0 {
            let curDir = ahead > 0 ? 1:-1
            if curDir == delta {
                if abs(ahead) < 2, let pages, pages.ranges.indices.contains(page+ahead+delta) {
                    joinCover(delta,duration:rapid ? 0.15:0.16)
                } else {
                    finishCoverNow()
                    startFromSettled(delta,duration:rapid ? 0.14:0.18)
                }
            } else {
                // 反向点击：先落地当前目标，再从新页反向翻
                pendingTurns.removeAll()
                finishCoverNow()
                startFromSettled(delta,duration:rapid ? 0.14:0.18)
            }
            return
        }
        // 回弹动画中点击：直接停止回弹并立即响应
        if turn.dir != 0 { resetCoverImmediate() }
        startFromSettled(delta,duration:rapid ? 0.14:turnDuration)
    }
    // 平滑模式跨章整页覆盖；连点时缩短跨章时长，完成后继续处理少量排队点击
    private func startChapterCover(_ delta:Int) {
        guard let next=crossReady(delta), paperSize.width>0 else {
            resetCoverImmediate()
            jump(index+delta,last:delta<0)
            DispatchQueue.main.async { self.drainPendingTurns() }
            return
        }
        let width=paperSize.width
        let rapid=Date().timeIntervalSince(lastTapAt) < 0.4
        let duration=rapid ? min(turnDuration,0.18):turnDuration
        resetCoverImmediate()
        coverBusy=true
        cross=next
        crossOffset=0
        DispatchQueue.main.async {
            withAnimation(.linear(duration:duration), completionCriteria:.removed) {
                crossOffset = -CGFloat(delta)*width
            } completion: {
                DispatchQueue.main.async {
                    coverBusy=false
                    guard let done=cross, done.to==next.to else { return }
                    cross=nil;crossOffset=0
                    jump(next.to,last:delta<0,keepPending:true)
                    DispatchQueue.main.async { self.drainPendingTurns() }
                }
            }
        }
    }
    // 跨章/回弹期间暂存的少量点击：落地后快速接续（100-140ms/页），不拖长尾巴
    private func drainPendingTurns() {
        guard smoothTurn, !pendingTurns.isEmpty, cross == nil, !coverBusy, turn.dir == 0, ahead == 0 else { return }
        guard ready, error == nil, pages != nil else { return }
        let delta=pendingTurns.removeFirst()
        let span:Double=pendingTurns.count >= 2 ? 0.10:0.14
        DispatchQueue.main.async {
            guard self.smoothTurn, self.cross == nil, !self.coverBusy, self.turn.dir == 0, self.ahead == 0,
                  self.ready, self.error == nil, let pg=self.pages else {
                if self.smoothTurn { self.pendingTurns.insert(delta,at:0) }
                return
            }
            if pg.ranges.indices.contains(self.page+delta) {
                _ = self.startCoverCommit(delta,p0:0,duration:span)
            } else if self.chapters.indices.contains(self.index+delta) {
                self.startChapterCover(delta)
            } else {
                self.pendingTurns.removeAll()
                self.hint = delta>0 ? "全书完":"已是第一页"
            }
        }
    }
    func turn(_ delta:Int) {
        if cross != nil {
            if smoothTurn { queuePendingTurn(delta) }
            return
        }
        #if os(iOS)
        if rolling {scrollHandle.view?.advance(delta,animated:!reduceMotion);return}
        #endif
        if fixed { jump(index+delta);return }
        guard let pages else { return }
        let vertical=turnStyle == .vertical
        // 平滑模式：轻点一律走「不丢点击」的入口（覆盖平移 + 排队续翻）
        if smoothTurn && !vertical {
            smoothTurnRequest(delta)
            return
        }
        if pages.ranges.indices.contains(page+delta) {
            withAnimation(reduceMotion || turnStyle == .instant || turnStyle == .curl ? nil:.linear(duration:turnDuration)) { drag=0;setPage(page+delta) }
        } else if chapters.indices.contains(index+delta) {
            let target=index+delta
            withAnimation(reduceMotion || turnStyle == .instant ? nil:.linear(duration:turnDuration)) { drag=0 }
            jump(target,last:delta<0)
        } else { drag=0; hint = delta>0 ? "全书完":"已是第一页" }
    }
    func setPage(_ dest:Int) {
        guard let pages, pages.ranges.indices.contains(dest) else { return }
        if ahead != 0 || turn.dir != 0 {
            aheadToken+=1; ahead=0; turn.dir=0; turn.u=0; aheadFrom=0; aheadSpan=0; drag=0
        }
        page = dest
        anchor = pages.ranges[page].location
        if rolling {request+=1}
        record()
    }
    func record() {
        let title = chapters.indices.contains(index) ? chapters[index].title : nil
        if fixed, fixedImage != nil, !chapters.isEmpty {
            library.record(book,chapter:index,offset:0,progress:Double(index+1)/Double(chapters.count),chapterTitle:title,chapterCount:chapters.count)
            return
        }
        guard let pages, !chapters.isEmpty else { return }
        let within = page+1 == pages.ranges.count ? 1:Double(page)/Double(pages.ranges.count)
        library.record(book,chapter:index,offset:anchor,progress:(Double(index)+within)/Double(chapters.count),chapterTitle:title,chapterCount:chapters.count)
    }
    // The worker is the only owner until it hands the completed layout to the main actor.
    private struct PreparedText: @unchecked Sendable { let value:Typesetter }
    private func prepare(_ n:Int,_ key:PageLayout) async throws -> PreparedLeaf {
        let target=book,item=chapters[n]
        if fixed {
            let rendering=Task.detached { try LocalFile.render(target,item,n) }
            let image=try await rendering.value
            try Task.checkCancellation()
            return PreparedLeaf(layout:nil,image:image)
        }
        let text=try await Task.detached {try LocalFile.body(target,item)}.value
        try Task.checkCancellation()
        // Resolve the user font registry on the UI thread before creating immutable frames.
        let faces=Typesetter.families(key.style.font)
        let task=Task.detached(priority:n==key.index ? .userInitiated:.utility) {
            PreparedText(value:Typesetter(title:item.title,body:text,bounds:key.size,style:key.style,faces:faces,scroll:key.scroll))
        }
        let layout=await withTaskCancellationHandler(operation:{await task.value.value},onCancel:{task.cancel()})
        try Task.checkCancellation()
        guard !layout.ranges.isEmpty else {throw Issue("无法排版这一章")}
        return PreparedLeaf(layout:layout,image:nil)
    }
    private func load(_ key:PageLayout) async {
        guard key.size.width>60,key.size.height>55 else {return}
        let pos=key.index
        error=nil
        do {
            if chapters.isEmpty {
                let result=try await Disk.load(book)
                try Task.checkCancellation()
                chapters=result
            }
            guard chapters.indices.contains(pos) else {throw Issue("原章节已不存在，请选择目录")}
            let rebuild=layoutKey?.size != key.size || layoutKey?.style != key.style || layoutKey?.scroll != key.scroll
            if rebuild || leaves[pos]==nil {
                if rebuild && ready {try await Task.sleep(for:.milliseconds(55))}
                let value=try await prepare(pos,key)
                try Task.checkCancellation()
                guard index==pos else{return}
                leaves.removeAll();failed=[]
                leaves[pos]=value
                request+=1
                page=value.layout?.page(for:anchor) ?? 0
                if let layout=value.layout,anchor>=layout.content.length {anchor=layout.ranges[page].location}
                record()
            }
            layoutKey=key
            let radius=key.scroll && !fixed ? 2:1
            if leaves.keys.contains(where:{abs($0-pos)>radius}) {leaves=leaves.filter {abs($0.key-pos)<=radius}}
            if !failed.isEmpty {failed=[]}
            // Avoid starting unnecessary reads while scrubbing the directory.
            if !key.scroll {try await Task.sleep(for:.milliseconds(80))}
            for delta in 1...radius {
                for n in [pos+delta,pos-delta] where chapters.indices.contains(n) && leaves[n]==nil {
                    if delta>1 && leaves[(pos+n)/2]==nil {continue}
                    try Task.checkCancellation()
                    do {
                        let value=try await prepare(n,key)
                        try Task.checkCancellation()
                        guard index==pos else{return}
                        leaves[n]=value
                    } catch {
                        if key.scroll && !Task.isCancelled {failed.insert(n)}
                    }
                }
            }
        }catch{if !Task.isCancelled && index==pos {self.error=error.localizedDescription}}
    }

}

extension Typography {
    static func load()->Typography {
        let defaults=UserDefaults.standard
        let migrated=defaults.bool(forKey:"reader.qidianLayout")
        let layoutV1=defaults.bool(forKey:"reader.refLayoutV1")
        let layoutV2=defaults.bool(forKey:"reader.refLayoutV2")
        var result:Typography
        if let data=defaults.data(forKey:"type"),let saved=try? JSONDecoder().decode(Self.self,from:data) {
            result=saved
            // Older settings derived paragraph spacing from the line spacing.
            if result.paragraphGap==nil { result.paragraphGap=result.spacing+4 }
            if result.fontSchema == nil {
                result.font=max(0,result.font-1)
                result.fontSchema=2
            }
            // 一次性的起点式紧凑排版迁移：只收紧字体相关参数，边距、字体、主题保持用户原有设置。
            if !migrated {
                result.size=18;result.spacing=5;result.paragraphGap=0;result.kern=0;result.weight=0
                defaults.set(true,forKey:"reader.qidianLayout")
            }
        } else {
            result=Self()
            if !migrated { defaults.set(true,forKey:"reader.qidianLayout") }
        }
        // 参考图一改版：一次性把默认排版对齐 字号20 / 行距4（行高30px）/ 段距14 / 字重2 / 字距0 / 上边距26
        if !layoutV1 {
            defaults.set(true,forKey:"reader.refLayoutV1")
            result.size=20;result.spacing=4;result.paragraphGap=14;result.kern=0;result.weight=2;result.marginTop=26
        }
        // 参考图一改版（行距/段距/边距/字重）：一次性对齐 字号20 / 行距8 / 段距11 / 字重0 / 字距0 / 边距20 / 上边距14
        if !layoutV2 {
            defaults.set(true,forKey:"reader.refLayoutV2")
            result.size=20;result.weight=0;result.spacing=8;result.paragraphGap=11;result.kern=0;result.margin=20;result.marginTop=14;result.marginBottom=28
        }
        if !migrated || !layoutV1 || !layoutV2 { result.save() }
        return result
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self),forKey:"type") }
}

private let ribbonColor=Color(hex:0xd85548)

// 书签红标：贴屏幕上边的纯红燕尾小缎带（底部 V 形缺口，顶点在高度 81% 处）
private struct RibbonShape:Shape {
    func path(in rect:CGRect)->Path {
        var p=Path()
        p.move(to:CGPoint(x:rect.minX,y:rect.minY))
        p.addLine(to:CGPoint(x:rect.maxX,y:rect.minY))
        p.addLine(to:CGPoint(x:rect.maxX,y:rect.maxY))
        p.addLine(to:CGPoint(x:rect.midX,y:rect.minY+rect.height*0.81))
        p.addLine(to:CGPoint(x:rect.minX,y:rect.maxY))
        p.closeSubpath()
        return p
    }
}

// 页眉返回箭头：14px 图标，按 24 网格绘制（M15 5 L8 12 L15 19），线宽对齐安卓 2.1/24
private struct HeadChevron:Shape {
    func path(in rect:CGRect)->Path {
        func p(_ x:CGFloat,_ y:CGFloat)->CGPoint { CGPoint(x:rect.minX+rect.width*x/24,y:rect.minY+rect.height*y/24) }
        var path=Path()
        path.move(to:p(15,5))
        path.addLine(to:p(8,12))
        path.addLine(to:p(15,19))
        return path
    }
}
// 目录右侧定位条的上下箭头（参考图：16×42 灰胶囊，细线圆头）
private struct RailChevron:Shape {
    let up:Bool
    func path(in rect:CGRect)->Path {
        var p=Path()
        p.move(to:CGPoint(x:rect.minX,y:up ? rect.maxY:rect.minY))
        p.addLine(to:CGPoint(x:rect.midX,y:up ? rect.minY:rect.maxY))
        p.addLine(to:CGPoint(x:rect.maxX,y:up ? rect.maxY:rect.minY))
        return p
    }
}
// 上滑退出提示里的向上箭头：24 网格（M12 19 V5 M6 11 L12 5 L18 11）

private struct ExitArrow:Shape {
    func path(in rect:CGRect)->Path {
        func p(_ x:CGFloat,_ y:CGFloat)->CGPoint { CGPoint(x:rect.minX+rect.width*x/24,y:rect.minY+rect.height*y/24) }
        var path=Path()
        path.move(to:p(12,19));path.addLine(to:p(12,5))
        path.move(to:p(6,11));path.addLine(to:p(12,5));path.addLine(to:p(18,11))
        return path
    }
}
// 单张纸（平滑覆盖翻页用）：只有这一层读取 turn.u / turn.dir。
// 拖动时 turn.u 逐帧变化只刷新 CoverPage 与其下方的 Animatable 修饰器，不会让整个 Reader.body 重算；
// 静态纸面先 drawingGroup 成纹理，移动时只平移同位图，滑动更跟手、少掉帧。
private struct CoverPage<Content:View>:View {
    let turn:PageTurnState
    let number:Int
    let page:Int
    let stride:CGFloat
    let night:Bool
    let content:Content
    init(turn:PageTurnState,number:Int,page:Int,stride:CGFloat,night:Bool,@ViewBuilder content:()->Content) {
        self.turn=turn;self.number=number;self.page=page;self.stride=stride;self.night=night;self.content=content()
    }
    var body:some View {
        content
            .modifier(CoverPageMotion(u:max(0,turn.u),dir:turn.dir,number:number,page:page,stride:stride,night:night))
    }
}
// 平滑翻页：整页覆盖平移 + 移动页右缘阴影（对齐安卓 startCover / paintSlide / settleSlide）。
// 关键：所有页的位移与阴影都由同一个可动画进度 u（已平移页数，0…|ahead|）在 body 里逐帧计算。
// SwiftUI 的 Animatable 修饰器会把 u 逐帧插值后重算各层，避免每层各自插值导致连续翻页时层与层错位/乱跳；
// 静止时（dir=0）也保持叠放布局（当前页在 0、后面的页叠在下面 0、前面的页在左侧 -整屏），
// 这样第一次点击/拖动的起始帧就与安卓一致（下一页原地露出，而不是从右侧跟滑）。
private struct CoverPageMotion:ViewModifier,Animatable {
    var u:Double
    var dir:Int
    var number:Int
    var page:Int
    var stride:CGFloat
    var night:Bool
    var animatableData:Double {
        get { u }
        set { u=newValue }
    }
    private func progress(_ k:Int)->Double { min(1,max(0,u-Double(k))) }
    private var offsetX:CGFloat {
        if dir > 0 {
            return -stride*CGFloat(progress(number-page))
        }
        if dir < 0 {
            if number >= page { return 0 }
            return -stride*CGFloat(1-progress(page-1-number))
        }
        // 静止：当前页与后面各页叠在 0；前面的页停在左侧等待向前翻时滑入
        return number < page ? -stride:0
    }
    private var shadeShown:Bool {
        guard dir != 0 else { return false }
        if dir > 0 {
            guard number >= page else { return false }
            return progress(number-page) < 0.999
        }
        guard number < page else { return false }
        return progress(page-1-number) > 0.001
    }
    func body(content:Content)->some View {
        content
            .overlay(alignment:.trailing) {
                if shadeShown { EdgeShadeLine(night:night) }
            }
            .offset(x:offsetX)
    }
}
// 跨章覆盖翻页的阴影：progress 是沿翻页方向的进度 0…1；dir>0 页向左移出，dir<0 页从左侧滑入
private struct CrossEdgeShade:ViewModifier,Animatable {
    var progress:Double
    var dir:Int
    var night:Bool
    var animatableData:Double {
        get { progress }
        set { progress=newValue }
    }
    private var shown:Bool {
        if dir > 0 { return progress < 0.999 }
        if dir < 0 { return progress > 0.001 }
        return false
    }
    func body(content:Content)->some View {
        content.overlay(alignment:.trailing) {
            if shown { EdgeShadeLine(night:night) }
        }
    }
}
// 上面那一页在右缘之外投下的淡阴影：16pt 宽，由 16% 黑（夜间 38%）线性淡出
private struct EdgeShadeLine:View {
    let night:Bool
    var body:some View {
        LinearGradient(colors:[Color.black.opacity(night ? 0.38:0.16),Color.black.opacity(0)],
                       startPoint:.leading,endPoint:.trailing)
            .frame(width:16)
            .offset(x:16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
private struct MenuPressStyle:ButtonStyle {
    func makeBody(configuration:Configuration)->some View {
        configuration.label.opacity(configuration.isPressed ? 0.72:1)
    }
}
// 安卓风格页码滑条：20px 圆角轨道 + 26px 圆形滑块（白色，夜间浅灰），按整页步进
private struct AndroidSeekBar:View {
    @Binding var value:Double
    let range:ClosedRange<Double>
    let enabled:Bool
    let track:Color
    let thumb:Color
    let label:String
    var body:some View {
        GeometryReader { g in
            let total=max(0.001,range.upperBound-range.lowerBound)
            let frac=min(1,max(0,(value-range.lowerBound)/total))
            let usable=max(1,g.size.width-26)
            ZStack(alignment:.leading) {
                Capsule().fill(track).frame(width:g.size.width,height:20)
                Circle().fill(thumb).frame(width:26,height:26)
                    .overlay(Circle().stroke(Color.black.opacity(0.06),lineWidth:1))
                    .shadow(color:.black.opacity(0.17),radius:2,y:1)
                    .offset(x:usable*CGFloat(frac))
            }
            .frame(width:g.size.width,height:30,alignment:.leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { v in
                guard enabled else { return }
                let f=min(CGFloat(1),max(CGFloat(0),(v.location.x-13)/usable))
                value=(range.lowerBound+Double(f)*total).rounded()
            })
        }
        .frame(maxWidth:.infinity).frame(height:30)
        .opacity(enabled ? 1:0.4)
        .allowsHitTesting(enabled)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: value=min(range.upperBound,(value+1).rounded())
            case .decrement: value=max(range.lowerBound,(value-1).rounded())
            default: break
            }
        }
    }
}
// 全文搜索页：从右侧整页滑入，逐章搜索并列出命中片段，点结果跳到对应章节与位置
private struct ReaderSearchHit:Identifiable {
    let id=UUID()
    let chapter:Int
    let offset:Int
    let title:String
    let before:String
    let hit:String
    let after:String
}
struct ReaderSearch:View {
    let chapters:[Chapter]
    let fixed:Bool
    let night:Bool
    let close:()->Void
    let choose:(Int,Int)->Void
    @State private var query=""
    @State private var found=[ReaderSearchHit]()
    @State private var state="输入关键词，搜索全书内容"
    @State private var searchTask:Task<Void,Never>?
    @FocusState private var focused:Bool
    private var page:Color { night ? Color(hex:0x1b252b):Color.white }
    private var ink:Color { night ? Color(hex:0xe2ebe9):Color(hex:0x172231) }
    private var sub:Color { night ? Color(hex:0xa4b4be):Color(hex:0x768291) }
    private var soft:Color { night ? Color(hex:0x2a383f):Color(hex:0xedf1f6) }
    private var hair:Color { ink.opacity(0.14) }
    private var red:Color { night ? Color(hex:0xd9533f):Color(hex:0xd9533f) }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Button { focused=false; close() } label:{
                    Image(systemName:"chevron.left").font(.system(size:20,weight:.medium))
                        .frame(width:38,height:38).contentShape(Rectangle())
                }.accessibilityLabel("返回")
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").font(.system(size:16,weight:.medium)).foregroundStyle(sub)
                    TextField("搜索全书内容",text:$query)
                        .textFieldStyle(.plain).font(.system(size:15)).foregroundStyle(ink)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { run() }
                    if !query.isEmpty {
                        Button { clear() } label:{
                            Image(systemName:"xmark.circle.fill").font(.system(size:16)).foregroundStyle(sub)
                        }.accessibilityLabel("清空")
                    }
                }.padding(.horizontal,14).frame(height:44).background(soft,in:Capsule())
                Button("清除") { clear() }.font(.system(size:13)).foregroundStyle(sub).padding(.vertical,8).padding(.horizontal,4)
            }.padding(.horizontal,16).padding(.top,10).padding(.bottom,12)
            Text(state).font(.system(size:13)).foregroundStyle(sub)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,18).padding(.vertical,12)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(found) { item in
                        Button {
                            focused=false
                            choose(item.chapter,item.offset)
                        } label:{
                            VStack(alignment:.leading,spacing:6) {
                                Text(item.title).font(.system(size:14,weight:.semibold)).foregroundStyle(ink).lineLimit(1)
                                (Text(item.before)+Text(item.hit).bold().foregroundColor(red)+Text(item.after))
                                    .font(.system(size:14)).lineSpacing(4)
                                    .foregroundColor(sub)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth:.infinity,alignment:.leading)
                            }
                            .padding(.vertical,14).frame(maxWidth:.infinity,alignment:.leading)
                            .overlay(alignment:.bottom){ Rectangle().fill(hair).frame(height:1) }
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal,16).padding(.bottom,24)
            }
        }
        .foregroundStyle(ink)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .background(page.ignoresSafeArea())
        .task {
            if fixed { state="图文书籍暂不支持全文搜索" }
            // 等整页从右侧滑入结束再聚焦弹键盘，避免键盘顶起页面与滑入动画同时进行而卡顿
            try? await Task.sleep(for:.milliseconds(480))
            if !Task.isCancelled { focused=true }
        }
        .onChange(of:query) { _,_ in schedule() }
        .onDisappear { searchTask?.cancel() }
    }
    private func clear() {
        query=""
        found=[]
        state=fixed ? "图文书籍暂不支持全文搜索":"输入关键词，搜索全书内容"
        focused=true
    }
    private func schedule() {
        searchTask?.cancel()
        searchTask=Task {
            try? await Task.sleep(for:.milliseconds(260))
            guard !Task.isCancelled else { return }
            run()
        }
    }
    private func run() {
        if fixed { found=[]; state="图文书籍暂不支持全文搜索"; return }
        let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
        if q.isEmpty { found=[]; state="输入关键词，搜索全书内容"; return }
        var out=[ReaderSearchHit]()
        for n in chapters.indices {
            out.append(contentsOf:matches(in:n,chapter:chapters[n],needle:q))
        }
        found=out
        state=out.isEmpty ? "没有找到「\(q)」":"共找到 \(out.count) 处"
    }
    // 和 Typesetter 同一套正文归一化（逐行去空白、去空行，用单个换行拼接），跳转偏移才和正文排版一致
    private func normalized(_ text:String)->String {
        text.split(whereSeparator:{ $0 == "\n" || $0 == "\r" })
            .map { String($0).clean }
            .filter { !$0.isEmpty }
            .joined(separator:"\n")
    }
    private func matches(in n:Int,chapter:Chapter,needle:String)->[ReaderSearchHit] {
        let body=normalized(chapter.text)
        guard !body.isEmpty else { return [] }
        let ns=body as NSString
        // 去掉换行后的平铺文本，以及每个 UTF-16 位置回正文的映射，用于点结果后跳到正确页
        var units=[UInt16]()
        var map=[Int]()
        units.reserveCapacity(ns.length)
        map.reserveCapacity(ns.length)
        for k in 0..<ns.length {
            let u=ns.character(at:k)
            if u == 10 { continue }
            units.append(u); map.append(k)
        }
        let flat=(String(decoding:units,as:UTF16.self) as NSString)
        let need=(needle as NSString).length
        guard need>0,flat.length>=need,units.count==map.count,!map.isEmpty else { return [] }
        let start=(chapter.title as NSString).length+1
        var out=[ReaderSearchHit]()
        var from=0
        while out.count<3,from<=flat.length-need {
            let r=flat.range(of:needle,options:[.caseInsensitive],range:NSRange(location:from,length:flat.length-from))
            if r.location==NSNotFound || r.length==0 { break }
            let startFlat=r.location,endFlat=r.location+r.length
            let b0=max(0,startFlat-22),a1=min(flat.length,endFlat+36)
            let before=(b0>0 ? "…":"")+flat.substring(with:NSRange(location:b0,length:startFlat-b0))
            let after=flat.substring(with:NSRange(location:endFlat,length:a1-endFlat))+(a1<flat.length ? "…":"")
            let location=map[min(startFlat,map.count-1)]
            out.append(ReaderSearchHit(chapter:n,offset:start+location,title:chapter.title,before:before,hit:flat.substring(with:r),after:after))
            from=r.location+max(1,r.length)
        }
        return out
    }
}

#if os(iOS)
private struct ReaderBattery:View {
    var night=false
    @State private var level:Float = -1
    @State private var wasMonitoring=false
    private func refresh() { level=UIDevice.current.batteryLevel }
    private var percent:Int {
        guard level >= 0 else { return 0 }
        return min(100,max(0,Int((level*100).rounded())))
    }
    var body:some View {
        let p=percent
        // 对齐安卓 .batt：22×11 描边电池 + 右侧 2×4 触点，内部按电量百分比填充；≤20% 变红（#d9533f）
        let tint=Color(hex:p <= 20 ? 0xd9533f:(night ? 0x7f8a94:0x9a9a9a))
        Canvas { ctx,_ in
            ctx.stroke(Path(roundedRect:CGRect(x:0.6,y:0.6,width:21.2,height:9.8),cornerRadius:2.4),with:.color(tint),lineWidth:1.2)
            ctx.fill(Path(roundedRect:CGRect(x:23,y:3.5,width:2,height:4),cornerRadius:1),with:.color(tint))
            let fillW=17.2*CGFloat(p)/100
            if fillW>0 {
                ctx.fill(Path(roundedRect:CGRect(x:2.4,y:2.4,width:fillW,height:6.2),cornerRadius:1),with:.color(tint))
            }
        }.frame(width:25,height:11)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("电量 \(p)%")
        .onAppear {
            wasMonitoring=UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled=true
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for:UIDevice.batteryLevelDidChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onDisappear { if !wasMonitoring { UIDevice.current.isBatteryMonitoringEnabled=false } }
    }
}
#endif

// 目录每一章可见行在滚动视口里的位置：用于把右侧定位条和「当前屏幕中间的实际章节」对齐
// （章节标题可能换行，不能用滚动百分比近似章节序号）。
private struct TOCRowFramesKey:PreferenceKey {
    static var defaultValue:[Int:CGRect]=[:]
    static func reduce(value:inout [Int:CGRect],nextValue:()->[Int:CGRect]) {
        value.merge(nextValue(),uniquingKeysWith:{ $1 })
    }
}
struct ReaderContents:View {
    let book:Book
    let chapters:[Chapter]
    let current:Int
    let marks:[PageMark]
    let safeTop:CGFloat
    let safeBottom:CGFloat
    let close:()->Void
    let choose:(Int,Int)->Void
    let remove:(PageMark)->Void
    @State private var bookmarks=false
    @State private var bottomTick=0
    @State private var railActive=false
    @State private var railTarget:Int?
    @State private var railDragFrac:CGFloat?=nil
    @State private var scrollChapter:Int?=nil
    @State private var tocCentered=false
    // 目录/书签跟手切换（对齐安卓 toc touchmove / tocDragEnd）：
    // pane=0 目录、pane=1 书签；书签页始终叠在目录上方并位于屏幕右侧 W*(1-pane)。
    @State private var pane:Double=0
    @State private var paneAnimating=false
    @State private var bookmarkResetTick=0
    // 目录页从左边缘向右滑退出目录（整页跟手右移，松手滑出或回弹）
    @State private var exitDrag:Double=0
    @State private var exitAnimating=false
    // dragMode: 0 未定 / 1 目录→书签 / 2 书签→目录 / 3 边缘退出 / 4 忽略 / 5 纵向
    @State private var dragMode=0
    @State private var paneFrom:Double=0
    @State private var dragLastX:CGFloat=0
    @State private var dragLastAt=Date()
    @State private var dragVX:CGFloat=0
    @State private var dragSeq=0
    @Environment(\.colorScheme) private var scheme
    private var night:Bool { scheme == .dark }
    private var page:Color { night ? Color(hex:0x1b252b):Color.white }
    private var fg:Color { night ? Color(hex:0xe2ebe9):Color(hex:0x172231) }
    private var sub:Color { night ? Color(hex:0xa4b4be):Color(hex:0x768291) }
    private var soft:Color { night ? Color(hex:0x2a383f):Color(hex:0xedf1f6) }
    private var hair:Color { night ? Color.white.opacity(0.12):Color(hex:0x8390a5).opacity(0.16) }
    private let red=Color(hex:0xd9533f)
    var body:some View {
        GeometryReader { geo in
            let W=geo.size.width
            VStack(spacing:0) {
                header
                ZStack(alignment:.topLeading) {
                    directoryPane(width:W)
                        .allowsHitTesting(!bookmarks && pane < 0.001)
                        .accessibilityHidden(bookmarks)
                    bookmarksPane
                        .offset(x: W*(1-CGFloat(pane)))
                        .allowsHitTesting(bookmarks && pane > 0.999)
                        .accessibilityHidden(!bookmarks)
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .clipped()
                .padding(.bottom,safeBottom+28)
                .contentShape(Rectangle())
                .simultaneousGesture(contentGesture(width:W))
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.top)
            .background(page)
            .offset(x: W*CGFloat(exitDrag))
        }
        .foregroundStyle(fg)
        .ignoresSafeArea()
        .coordinateSpace(name:"tocStage")
    }
    // 顶栏（对齐安卓 .tocBar）：左返回 38px 圆形图标，中间「目录 / 书签」17px 半粗 + 红下划线，右「去底部」
    private var header:some View {
        HStack(spacing:10) {
            Button(action:close) {
                Image(systemName:"chevron.left").font(.system(size:21,weight:.medium))
                    .frame(width:38,height:38).contentShape(Rectangle())
            }.buttonStyle(MenuPressStyle()).accessibilityLabel("返回")
            HStack(spacing:26) {
                tabButton(false,"目录")
                tabButton(true,"书签")
            }.frame(maxWidth:.infinity)
            Button {
                bottomTick += 1
            } label:{
                VStack(spacing:1) {
                    Image(systemName:"arrow.down").font(.system(size:15,weight:.medium))
                    Text("去底部").font(.system(size:11))
                }.foregroundStyle(sub).padding(.vertical,4).padding(.horizontal,2).contentShape(Rectangle())
            }.buttonStyle(MenuPressStyle())
        }
        .padding(.leading,20).padding(.trailing,46)
        .padding(.top,safeTop+10).padding(.bottom,4)
        .background(page)
    }
    private func tabButton(_ saved:Bool,_ title:String)->some View {
        let on=bookmarks==saved
        return Button {
            switchPane(to:saved)
        } label:{
            Text(title).font(.system(size:17,weight:.semibold))
                .foregroundStyle(on ? fg:sub)
                .padding(.vertical,9).padding(.horizontal,2)
                .overlay(alignment:.bottom) {
                    Capsule().fill(red).frame(width:16,height:3)
                        .opacity(on ? 1:0)
                        .scaleEffect(x:on ? 1:0.35,y:1,anchor:.center)
                        .offset(y:-2)
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .animation(.timingCurve(0.3,0,0.2,1,duration:0.28),value:on)
            .accessibilityAddTraits(on ? .isSelected:[])
    }
    // 点页签切换（对齐安卓 toc(saved, instant=false)）：目录→书签新页从右盖入，书签→目录当前页向右滑出，
    // 都是 0.52s cubic-bezier(.42,0,.58,1)，目标页标签下划线立即切换，内容原地滑动不再整页重进。
    private func switchPane(to saved:Bool) {
        guard bookmarks != saved, dragMode == 0, !paneAnimating, !exitAnimating, exitDrag == 0 else { return }
        railActive=false
        let target=saved ? 1.0:0.0
        bookmarks=saved
        dragSeq += 1
        let token=dragSeq
        paneAnimating=true
        if abs(pane-target) < 0.0005 {
            pane=target
            paneAnimating=false
            return
        }
        withAnimation(.timingCurve(0.42,0,0.58,1,duration:0.52), completionCriteria:.removed) {
            pane=target
        } completion: {
            DispatchQueue.main.async {
                guard token == dragSeq else { return }
                pane=target
                paneAnimating=false
            }
        }
    }
    // 列表区横向跟手手势：覆盖式切页签 + 目录页左边缘右滑退出目录（对齐安卓 toc 拖动阈值/动画）
    // 手势坐标使用固定外层 tocStage：目录整页跟手右移时 translation 仍按手指真实位移计算，
    // 不再因为子视图连同坐标空间一起移动而左右抖动/来回跳。
    private func contentGesture(width W:CGFloat)->some Gesture {
        DragGesture(minimumDistance:9,coordinateSpace:.named("tocStage"))
            .onChanged { v in contentDragChanged(v,width:W) }
            .onEnded { v in contentDragEnded(v,width:W) }
    }
    private func contentDragChanged(_ v:DragGesture.Value,width W:CGFloat) {
        let dx=v.translation.width
        let dy=v.translation.height
        if dragMode == 0 {
            if abs(dx) < 9 && abs(dy) < 9 { return }
            guard abs(dx) > abs(dy)*1.25 else { dragMode=5; return } // 纵向交给列表滚动
            if paneAnimating || exitAnimating { dragMode=4; return }
            if bookmarks {
                guard dx > 0 else { dragMode=4; return }
                dragMode=2
                paneFrom=pane
            } else if dx < 0 {
                guard v.startLocation.x <= W-38 else { dragMode=4; return } // 右侧定位条不抢手势
                dragMode=1
                paneFrom=pane
                bookmarkResetTick += 1
            } else if v.startLocation.x <= 26 && pane == 0 {
                dragMode=3
            } else {
                dragMode=4
                return
            }
            dragLastX=v.startLocation.x
            dragLastAt=Date()
            dragVX=0
        }
        guard dragMode == 1 || dragMode == 2 || dragMode == 3 else { return }
        let now=Date()
        let dt=now.timeIntervalSince(dragLastAt)
        if dt > 0.001 {
            let sample=(v.location.x-dragLastX)/CGFloat(dt)
            dragVX = dragVX*0.5 + sample*0.5
        }
        dragLastX=v.location.x
        dragLastAt=now
        let Wd=max(1,W)
        switch dragMode {
        case 1:
            pane=min(1,max(0,paneFrom+Double(-dx/Wd)))
        case 2:
            pane=min(1,max(0,paneFrom-Double(dx/Wd)))
        default:
            exitDrag=Double(min(1,max(0,dx/Wd)))
        }
    }
    private func contentDragEnded(_ v:DragGesture.Value,width W:CGFloat) {
        let mode=dragMode
        dragMode=0
        guard mode == 1 || mode == 2 || mode == 3 else { dragVX=0; return }
        let dist=abs(v.translation.width)
        let vel=dragVX
        dragVX=0
        dragSeq += 1
        let token=dragSeq
        if mode == 3 {
            let p=min(1,max(0,exitDrag))
            // 慢速从左侧右滑退出：拖过约 1/5 屏宽就滑出关闭，避免在 1/3 附近临界弹回造成跳动
            let commit = p > 0.18 || (vel > 300 && dist > 20)
            exitAnimating=true
            if commit {
                // 整页向右滑出：按剩余距离匀速滑完再关闭目录
                let dur=max(0.1,0.3*(1-p))
                withAnimation(.linear(duration:dur), completionCriteria:.removed) {
                    exitDrag=1
                } completion: {
                    DispatchQueue.main.async {
                        guard token == dragSeq else { return }
                        exitAnimating=false
                        close()
                    }
                }
            } else {
                withAnimation(.timingCurve(0.32,0,0.2,1,duration:0.24), completionCriteria:.removed) {
                    exitDrag=0
                } completion: {
                    DispatchQueue.main.async {
                        guard token == dragSeq else { return }
                        exitDrag=0
                        exitAnimating=false
                    }
                }
            }
            return
        }
        let p=min(1,max(0,mode == 1 ? pane:1-pane))
        let commit = p > 0.34 || (mode == 1 ? (vel < -420 && dist > 26):(vel > 420 && dist > 26))
        let toBookmarks = commit ? (mode == 1):bookmarks
        let target:Double = toBookmarks ? 1:0
        paneAnimating=true
        if commit {
            // 安卓 tocDragEnd：提交时长 240ms*(1-p)，最低 110ms，曲线 cubic-bezier(.32,0,.2,1)
            let dur=min(0.3,max(0.11,0.24*(1-p)))
            withAnimation(.timingCurve(0.32,0,0.2,1,duration:dur), completionCriteria:.removed) {
                pane=target
            } completion: {
                DispatchQueue.main.async {
                    guard token == dragSeq else { return }
                    pane=target
                    bookmarks=toBookmarks
                    paneAnimating=false
                }
            }
        } else {
            let rest=bookmarks ? 1.0:0.0
            withAnimation(.timingCurve(0.3,0,0.2,1,duration:0.2), completionCriteria:.removed) {
                pane=rest
            } completion: {
                DispatchQueue.main.async {
                    guard token == dragSeq else { return }
                    pane=rest
                    paneAnimating=false
                }
            }
        }
    }
    // 目录页（对齐安卓 tocItems(false)）：书名作者块随内容滚动；章节名 17px 半粗，当前章红色，含书签加「· 已书签」
    private func directoryPane(width:CGFloat)->some View {
        GeometryReader { outer in
            let viewport=outer.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        VStack(alignment:.leading,spacing:8) {
                            Text(book.title).font(.system(size:21,weight:.bold)).lineLimit(1).foregroundStyle(fg)
                            if !book.author.isEmpty {
                                Text(book.author).font(.system(size:13)).foregroundStyle(sub).lineLimit(1)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,12).padding(.bottom,10)
                        let flagged=Set(marks.compactMap{$0.position(in:chapters,book:book)})
                        ForEach(chapters.indices,id:\.self) { n in
                            Button { choose(n,0) } label:{
                                VStack(alignment:.leading,spacing:6) {
                                    (Text(chapters[n].title).font(.system(size:17,weight:.semibold)).foregroundColor(n==current ? red:fg)
                                        + Text(flagged.contains(n) ? "  · 已书签":"").font(.system(size:11)).foregroundColor(sub))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth:.infinity,alignment:.leading)
                                    let words=wordCount(chapters[n])
                                    if words>0 { Text("\(words) 字").font(.system(size:12)).foregroundStyle(sub) }
                                }.padding(.vertical,15).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(MenuPressStyle())
                            .background {
                                GeometryReader { rg in
                                    Color.clear.preference(key:TOCRowFramesKey.self,
                                                           value:[n:rg.frame(in:.named("tocScroll"))])
                                }
                            }
                            .id(n)
                        }
                    }
                    .padding(.leading,20).padding(.trailing,46)
                }
                .scrollIndicators(.hidden)
                .scrollDisabled(dragMode == 1 || dragMode == 2 || dragMode == 3)
                .coordinateSpace(name:"tocScroll")
                .onPreferenceChange(TOCRowFramesKey.self) { frames in
                    guard tocCentered, !railActive, viewport>0, !frames.isEmpty else { return }
                    let mid=viewport/2
                    var best:Int?=nil
                    var bestDist=CGFloat.greatestFiniteMagnitude
                    for (k,r) in frames {
                        if r.minY <= mid && mid <= r.maxY { best=k; bestDist=0; break }
                        let dist=abs(r.midY-mid)
                        if dist<bestDist { bestDist=dist; best=k }
                    }
                    if let best, bestDist<viewport, scrollChapter != best { scrollChapter=best }
                }
                .overlay(alignment:.trailing) {
                    if chapters.count>1 && !bookmarks { rail(proxy:proxy,viewport:viewport) }
                }
                .task {
                    try? await Task.sleep(for:.milliseconds(60))
                    if !Task.isCancelled {
                        proxy.scrollTo(current,anchor:.center)
                        scrollChapter=current
                        tocCentered=true
                    }
                }
                .onChange(of:bottomTick) { _,_ in
                    if let last=chapters.indices.last {
                        withAnimation(.easeInOut(duration:0.3)) { proxy.scrollTo(last,anchor:.bottom) }
                    }
                }
            }
        }
        .background(page)
    }
    private func wordCount(_ c:Chapter)->Int {
        c.text.unicodeScalars.reduce(0) { $0 + (CharacterSet.whitespacesAndNewlines.contains($1) ? 0:1) }
    }
    // 书签页（对齐安卓 tocItems(true)）：标题 16px 半粗 + 两行衬线摘录 + 标记时页码，右侧红色实心书签删除
    private var bookmarksPane:some View {
        ScrollViewReader { proxy in
            ScrollView {
                if marks.isEmpty {
                    VStack(spacing:16) {
                        Image(systemName:"book").font(.system(size:30,weight:.light)).foregroundStyle(sub)
                        Text("轻点阅读菜单右上角的书签，留住这一页").font(.system(size:14)).foregroundStyle(sub)
                    }.frame(maxWidth:.infinity).padding(.vertical,38)
                } else {
                    LazyVStack(spacing:0) {
                        ForEach(marks.indices,id:\.self) { i in
                            let mark=marks[i]
                            let target=mark.position(in:chapters,book:book)
                            HStack(alignment:.center,spacing:10) {
                                Button {
                                    if let target { choose(target,mark.offset) }
                                } label:{
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(mark.title).font(.system(size:16,weight:.semibold)).foregroundStyle(fg).lineLimit(1)
                                        Text(mark.quote).font(.system(size:13,design:.serif)).foregroundStyle(sub).lineLimit(2)
                                            .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                                        Text(target==nil ? "当前版本未找到此章":"标记时 · 第 \(mark.page) 页")
                                            .font(.system(size:13)).foregroundStyle(sub)
                                    }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                }.buttonStyle(MenuPressStyle()).disabled(target==nil)
                                Button { remove(mark) } label:{
                                    Image(systemName:"bookmark.fill").font(.system(size:19)).foregroundStyle(red)
                                        .frame(width:44,height:48).contentShape(Rectangle())
                                }.buttonStyle(MenuPressStyle()).accessibilityLabel("移除此书签")
                            }
                            .padding(.vertical,14).frame(minHeight:55)
                            .overlay(alignment:.bottom){ Rectangle().fill(hair).frame(height:1) }
                            .id(i)
                        }
                    }
                    .padding(.leading,20).padding(.trailing,46).padding(.bottom,8)
                }
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(dragMode == 1 || dragMode == 2 || dragMode == 3)
            .onChange(of:bookmarks) { _,_ in
                guard bookmarks,!marks.isEmpty else { return }
                DispatchQueue.main.async { proxy.scrollTo(0,anchor:.top) }
            }
            .onChange(of:bookmarkResetTick) { _,_ in
                guard !marks.isEmpty else { return }
                DispatchQueue.main.async { proxy.scrollTo(0,anchor:.top) }
            }
            .onChange(of:bottomTick) { _,_ in
                guard bookmarks,!marks.isEmpty else { return }
                withAnimation(.easeInOut(duration:0.3)) { proxy.scrollTo(marks.count-1,anchor:.bottom) }
            }
        }
        .background(page)
    }
    // 右侧章节快速定位条（参考图：16×42 圆角灰胶囊 + 上下箭头，距右 6，拖动时左侧显示章节名气泡）。
    // 位置按「屏幕中间实际可见的章节」映射（scrollChapter，由每章行 frame 偏好实时计算），
    // 列表上下滑动时同步移动；拖动定位条时跟手并滚动到对应章节，松手后回落到实际可见章节。
    private var railFill:Color { night ? Color(hex:0x2a333a):Color(hex:0xebebeb) }
    private var railHair:Color { night ? Color.white.opacity(0.1):Color(hex:0xd8d8d8) }
    private var railInk:Color { night ? Color(hex:0x94a1ad):Color(hex:0xa6a6a6) }
    private func rail(proxy:ScrollViewProxy,viewport:CGFloat)->some View {
        let n=chapters.count
        let thumbW:CGFloat=16
        let thumbH:CGFloat=42
        let inset:CGFloat=7
        let travel=max(1,viewport-2*inset-thumbH)
        let fallback=Double(min(n-1,max(0,current)))/Double(max(1,n-1))
        let baseFrac:CGFloat = scrollChapter.map { CGFloat(Double(min(n-1,max(0,$0)))/Double(max(1,n-1))) } ?? CGFloat(fallback)
        let frac=min(1,max(0,railDragFrac ?? baseFrac))
        let centerY=inset+thumbH/2+frac*travel
        let shownIndex:Int = railDragFrac != nil ? min(n-1,max(0,railTarget ?? current)) : min(n-1,max(0,scrollChapter ?? current))
        return ZStack(alignment:.topTrailing) {
            Color.clear.frame(width:30,height:viewport)
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance:0,coordinateSpace:.local).onChanged { v in
                    railActive=true
                    let f=min(1,max(0,(v.location.y-inset-thumbH/2)/travel))
                    railDragFrac=f
                    let k=min(n-1,max(0,Int((f*CGFloat(n-1)).rounded())))
                    if railTarget != k {
                        railTarget=k
                        proxy.scrollTo(k,anchor:.center)
                    }
                }.onEnded { _ in
                    if let t=railTarget { scrollChapter=t }
                    railActive=false
                    railTarget=nil
                    railDragFrac=nil
                })
            VStack(spacing:9.5) {
                RailChevron(up:true)
                    .stroke(railInk,style:StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
                    .frame(width:9.5,height:5)
                RailChevron(up:false)
                    .stroke(railInk,style:StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
                    .frame(width:9.5,height:5)
            }
            .frame(width:thumbW,height:thumbH)
            .background(railFill,in:RoundedRectangle(cornerRadius:8,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:8,style:.continuous).stroke(railHair,lineWidth:1))
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
            .padding(.trailing,6)
            .offset(y:centerY-thumbH/2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if railActive {
                Text(chapters[shownIndex].title).font(.system(size:12,weight:.medium)).foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal,11).padding(.vertical,7)
                    .background(Color(hex:0x132234).opacity(0.91),in:RoundedRectangle(cornerRadius:9,style:.continuous))
                    .frame(maxWidth:230,alignment:.trailing)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
                    .padding(.trailing,36)
                    .offset(y:centerY-15)
                    .allowsHitTesting(false)
            }
        }
        .frame(width:30,height:viewport)
    }
}
#if os(iOS)
import AVFAudio

// Scope audio observation to unobstructed reading, leaving other audio playing.
private struct VolumePaging:ViewModifier {
    let enabled:Bool
    let turn:(Int)->Void
    @State private var token:NSKeyValueObservation?
    func body(content:Content)->some View {
        content.onChange(of:enabled,initial:true) { _,active in
            if active { start() } else { stop() }
        }.onDisappear { stop() }
    }
    private func start() {
        guard token==nil else { return }
        let session=AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient,mode:.default)
            try session.setActive(true)
            token=session.observe(\.outputVolume,options:[.old,.new]) { _,event in
                guard let before=event.oldValue,let after=event.newValue,before != after else { return }
                DispatchQueue.main.async {
                    guard token != nil, UIApplication.shared.applicationState == .active else { return }
                    turn(after<before ? 1:-1)
                }
            }
        } catch { try? session.setActive(false) }
    }
    private func stop() {
        guard let token else { return }
        token.invalidate()
        self.token=nil
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
    }
}

extension Reader {
    // 仿真翻页的整页视图：整屏纸张底色 + 顶部章节名 + 正文 + 底部页码条（与覆盖翻页同一套几何）
    @ViewBuilder fileprivate func curlSheet(_ pos:TurningPaper.Position)->some View {
        GeometryReader { screen in
            let m=metrics(screen.size)
            if let layout=leaves[pos.chapter]?.layout, layout.ranges.indices.contains(pos.page) {
                pageSheet(layout,pos.page,m,chapter:pos.chapter,chrome:true)
            } else {
                style.background
            }
        }.ignoresSafeArea()
    }
}
// UIKit controls the curl under the finger. Only completed turns change progress.
private struct TurningPaper:UIViewControllerRepresentable {
    struct Position:Equatable {
        let chapter:Int,page:Int
    }
    let leaves:[Int:PreparedLeaf]
    let position:Position
    let completed:(Position)->Void
    let tap:(CGFloat)->Void
    let up:()->Void
    // 整页卷页：为每个位置生成包含页眉/正文/页码条的完整页面
    let page:(Position)->AnyView
    func adjacent(_ pos:Position,_ delta:Int)->Position? {
        if let layout=leaves[pos.chapter]?.layout,layout.ranges.indices.contains(pos.page+delta) {
            return Position(chapter:pos.chapter,page:pos.page+delta)
        }
        let other=pos.chapter+delta
        guard let leaf=leaves[other] else {return nil}
        let count=leaf.layout?.ranges.count ?? 1
        return Position(chapter:other,page:delta>0 ? 0:count-1)
    }
    private final class Leaf:UIHostingController<AnyView> {
        let position:Position
        init(_ pos:Position,_ content:AnyView) {
            position=pos
            super.init(rootView:content)
            safeAreaRegions=[]
            view.backgroundColor = .clear
        }
        @MainActor required dynamic init?(coder:NSCoder){fatalError("Unavailable")}
    }
    @MainActor final class Coordinator:NSObject,UIPageViewControllerDataSource,UIPageViewControllerDelegate {
        var model:TurningPaper
        var animating=false
        var interactive=false
        var pending:TurningPaper?
        init(_ value:TurningPaper){model=value}
        func controller(_ pos:Position)->UIViewController? {
            guard let leaf=model.leaves[pos.chapter] else{return nil}
            if let image=leaf.image {
                return Leaf(pos,AnyView(Image(decorative:image,scale:1).resizable().scaledToFit()))
            }
            guard let layout=leaf.layout,layout.ranges.indices.contains(pos.page) else{return nil}
            return Leaf(pos,model.page(pos))
        }
        func neighbor(_ vc:UIViewController,_ delta:Int)->UIViewController? {
            guard let p=(vc as? Leaf)?.position,let next=model.adjacent(p,delta) else{return nil}
            return controller(next)
        }
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerBefore vc:UIViewController)->UIViewController? {neighbor(vc,-1)}
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerAfter vc:UIViewController)->UIViewController? {neighbor(vc,1)}
        func pageViewController(_ vc:UIPageViewController,willTransitionTo pendingViewControllers:[UIViewController]) {
            interactive=true
        }
        func pageViewController(_ vc:UIPageViewController,didFinishAnimating finished:Bool,previousViewControllers:[UIViewController],transitionCompleted completed:Bool) {
            interactive=false
            if completed,let pos=(vc.viewControllers?.first as? Leaf)?.position {
                model.completed(pos)
            }
        }
        @objc func tapped(_ recognizer:UITapGestureRecognizer) {
            guard !interactive,!animating,let view=recognizer.view else{return}
            model.tap(recognizer.location(in:view).x/max(1,view.bounds.width))
        }
        @objc func upward(){if !interactive && !animating {model.up()}}
        func show(_ item:TurningPaper,on vc:UIPageViewController) {
            if animating {pending=item;return}
            let old=(vc.viewControllers?.first as? Leaf)?.position
            let changed=model.leaves[item.position.chapter]?.layout?.engine !== item.leaves[item.position.chapter]?.layout?.engine
            model=item
            guard !interactive,old != item.position || changed,let target=controller(item.position) else{return}
            let forward=old.map{item.position.chapter != $0.chapter ? item.position.chapter>$0.chapter:item.position.page>$0.page} ?? true
            let animate=old.map{item.adjacent($0,forward ? 1:-1)==item.position} ?? false
            animating=animate
            vc.setViewControllers([target],direction:forward ? .forward:.reverse,animated:animate) { [weak self,weak vc] _ in
                guard let self,let vc else{return}
                self.animating=false
                if let next=self.pending {self.pending=nil;self.show(next,on:vc)}
            }
        }
    }
    func makeCoordinator()->Coordinator {Coordinator(self)}
    func makeUIViewController(context:Context)->UIPageViewController {
        let vc=UIPageViewController(transitionStyle:.pageCurl,navigationOrientation:.horizontal)
        vc.view.backgroundColor = .clear
        vc.dataSource=context.coordinator;vc.delegate=context.coordinator
        for gesture in vc.gestureRecognizers where gesture is UITapGestureRecognizer {gesture.isEnabled=false}
        vc.view.addGestureRecognizer(UITapGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.tapped(_:))))
        let up=UISwipeGestureRecognizer(target:context.coordinator,action:#selector(Coordinator.upward))
        up.direction = .up;vc.view.addGestureRecognizer(up)
        vc.view.layer.speed=0.78
        context.coordinator.show(self,on:vc)
        return vc
    }
    func updateUIViewController(_ vc:UIPageViewController,context:Context){context.coordinator.show(self,on:vc)}
}
#endif


private struct PreparedLeaf {
    let layout:Typesetter?
    let image:CGImage?
}
#if os(iOS)
// Explicit jumps and volume keys are separate from native scroll notifications.
@MainActor private final class ScrollHandle {
    weak var view:ContinuousPaper.Surface?
}

private struct ContinuousPaper:UIViewRepresentable {
    let leaves:[Int:PreparedLeaf]
    let chapter:Int
    let anchor:Int
    let request:Int
    let handle:ScrollHandle
    let moved:(Int,Int,Int)->Void
    let retry:(Int)->Void
    let failed:Set<Int>
    let tapped:(CGFloat)->Void

    func makeUIView(context:Context)->Surface {
        let surface=Surface()
        surface.delegate=surface
        surface.showsVerticalScrollIndicator=false
        surface.contentInsetAdjustmentBehavior = .never
        surface.alwaysBounceVertical=true
        surface.addGestureRecognizer(UITapGestureRecognizer(target:surface,action:#selector(Surface.tap(_:))))
        handle.view=surface
        return surface
    }
    func updateUIView(_ view:Surface,context:Context){view.update(self)}

    final class Tile:UIView {
        var layout:Typesetter?
        var number=0
        override func draw(_ rect:CGRect) {
            guard let layout,let cg=UIGraphicsGetCurrentContext() else {return}
            layout.draw(number,in:cg,size:layout.rect.boundingBox.size)
        }
    }

    final class Surface:UIScrollView,UIScrollViewDelegate {
        struct Key:Hashable {let chapter:Int,number:Int}
        struct Row {
            var key:Key {Key(chapter:chapter,number:number)}
            let chapter:Int,number:Int,frame:CGRect
        }
        private var rows=[Row]()
        private var visible=[Key:UIView]()
        private var model:ContinuousPaper?
        private var builtSize=CGSize.zero
        private var changing=false
        private var lastRow = -1
        @objc func tap(_ gesture:UITapGestureRecognizer){
            let point=gesture.location(in:self)
            if let row=rows.first(where:{$0.frame.contains(point)}),model?.failed.contains(row.chapter)==true {
                model?.retry(row.chapter);return
            }
            model?.tapped(point.x/max(1,bounds.width))
        }
        func advance(_ d:Int,animated:Bool) {
            let target=contentOffset.y+CGFloat(d)*max(1,bounds.height-45)
            setContentOffset(CGPoint(x:0,y:max(0,min(target,contentSize.height-bounds.height))),animated:animated)
        }
        override func layoutSubviews(){
            super.layoutSubviews()
            if builtSize != bounds.size,let model { update(model) }
            displayTiles()
        }
        func update(_ next:ContinuousPaper){
            guard !changing else {return}
            let prior=model
            model=next
            guard bounds.width>0,bounds.height>0 else {return}
            let oldRow=rows.first { $0.frame.maxY>max(0,contentOffset.y) }
            let rel=contentOffset.y-(oldRow?.frame.minY ?? 0)
            let jump=prior?.request != next.request || builtSize != bounds.size ||
                prior?.leaves[next.chapter]?.layout?.engine !== next.leaves[next.chapter]?.layout?.engine
            let keys=next.leaves.keys.sorted()
            if !jump,prior?.leaves.keys.sorted()==keys,prior?.failed==next.failed {return}
            changing=true
            defer {changing=false}
            if jump || prior?.failed != next.failed {
                visible.values.forEach{$0.removeFromSuperview()}
                visible.removeAll()
            }
            rows.removeAll(keepingCapacity:true)
            builtSize=bounds.size;lastRow = -1
            var y:CGFloat=0,target:CGFloat=0
            for k in Set(keys).union(next.failed).sorted() {
                let leaf=next.leaves[k]
                let layout=leaf?.layout
                let count=layout?.ranges.count ?? 1
                let targetPage=jump && k==next.chapter ? (layout?.page(for:next.anchor) ?? 0):-1
                for n in 0..<count {
                    let h:CGFloat
                    if let layout { h=layout.heights[n] }
                    else if let image=leaf?.image { h=ceil(bounds.width*CGFloat(image.height)/CGFloat(image.width))+6 }
                    else {h=86}
                    let box=CGRect(x:0,y:y,width:bounds.width,height:h)
                    rows.append(Row(chapter:k,number:n,frame:box))
                    if !jump,let oldRow,oldRow.chapter==k,oldRow.number==n {target=y+rel}
                    if n==targetPage {
                        target=y
                        if let layout,next.anchor>layout.ranges[n].location {
                            let frame=layout.frame(n)
                            let lines=CTFrameGetLines(frame) as! [CTLine]
                            if let line=lines.lastIndex(where:{ CTLineGetStringRange($0).location<=next.anchor }){
                                target+=top(frame,lines[line],line,layout)
                            }
                        }
                    }
                    y+=h
                }
            }
            // A short chapter must remain reachable at the top until its neighbor arrives.
            let tail=rows.last?.frame.minY ?? 0
            contentSize=CGSize(width:bounds.width,height:max(y,tail+bounds.height))
            let newY=max(0,min(target,contentSize.height-bounds.height))
            if jump || abs(newY-contentOffset.y)>0.5 {
                contentOffset=CGPoint(x:0,y:newY)
            }
            displayTiles()
        }
        private func top(_ frame:CTFrame,_ line:CTLine,_ i:Int,_ layout:Typesetter)->CGFloat {
            var p=CGPoint.zero,ascent:CGFloat=0
            CTFrameGetLineOrigins(frame,CFRange(location:i,length:1),&p)
            CTLineGetTypographicBounds(line,&ascent,nil,nil)
            return max(0,layout.rect.boundingBox.height-p.y-ascent)
        }
        private func displayTiles(){
            guard let model,!rows.isEmpty else{return}
            let window=bounds.insetBy(dx:0,dy:-bounds.height*0.65)
            var unused=Set(visible.keys)
            for row in rows {
                if row.frame.minY>window.maxY {break}
                guard row.frame.intersects(window) else {continue}
                let key=row.key
                unused.remove(key)
                if let tile=visible[key] {
                    if tile.frame != row.frame {tile.frame=row.frame}
                    continue
                }
                let v:UIView
                if let layout=model.leaves[row.chapter]?.layout {
                    let tile=Tile(frame:row.frame);tile.layout=layout;tile.number=row.number;tile.backgroundColor = .clear
                    tile.isOpaque=false;tile.isAccessibilityElement=true
                    let range=layout.ranges[row.number]
                    tile.accessibilityLabel=(layout.content.string as NSString).substring(with:NSRange(location:range.location,length:range.length))
                    v=tile
                }else if let img=model.leaves[row.chapter]?.image {
                    let image=UIImageView(image:UIImage(cgImage:img));image.contentMode = .scaleAspectFit
                    image.frame=row.frame;v=image
                }else{
                    let label=UILabel(frame:row.frame);label.textAlignment = .center;label.text="载入失败，轻点重试";v=label
                }
                addSubview(v);visible[key]=v
            }
            for key in unused {visible.removeValue(forKey:key)?.removeFromSuperview()}
        }
        func commit(_ precise:Bool=true){
            guard !changing,let model,
                  let i=rows.firstIndex(where:{$0.frame.maxY>max(0,contentOffset.y)}) else {return}
            let row=rows[i]
            guard model.leaves[row.chapter] != nil,precise || i != lastRow else{return}
            lastRow=i
            var offset=0
            if let layout=model.leaves[row.chapter]?.layout {
                offset=layout.ranges[row.number].location
                if precise && contentOffset.y-row.frame.minY>1 {
                    let frame=layout.frame(row.number)
                    let lines=CTFrameGetLines(frame) as! [CTLine]
                    let y=contentOffset.y-row.frame.minY
                    if let n=lines.indices.last(where:{top(frame,lines[$0],$0,layout)<=y+1}){
                        offset=CTLineGetStringRange(lines[n]).location
                    }
                }
            }
            model.moved(row.chapter,row.number,offset)
        }
        func scrollViewDidScroll(_ scrollView:UIScrollView){commit(false)}
        func scrollViewDidEndDecelerating(_ scrollView:UIScrollView){commit()}
        func scrollViewDidEndScrollingAnimation(_ scrollView:UIScrollView){commit()}
        func scrollViewDidEndDragging(_ scrollView:UIScrollView,willDecelerate decelerate:Bool){if !decelerate {commit()}}
    }
}
#endif
