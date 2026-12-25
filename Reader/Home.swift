import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import PhotosUI
#if os(iOS)
import UIKit
#endif

enum SectionTab:Int,CaseIterable {
    case shelf,stats
    var title:String { ["书架","统计"][rawValue] }
    var symbol:String { ["books.vertical","chart.bar"][rawValue] }
}
extension View {
    @ViewBuilder func crystal<S:Shape>(_ shape:S, press:Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *) {
            self.glassEffect(.regular.interactive(press),in:shape)
                .background(.background.opacity(0.34),in:shape)
                .overlay { shape.stroke(Color.primary.opacity(0.08),lineWidth:0.65).allowsHitTesting(false) }
        } else {
            self.background(.ultraThinMaterial,in:shape)
                .overlay(shape.stroke(.white.opacity(0.36),lineWidth:0.7))
                .shadow(color:.black.opacity(0.09),radius:9,y:4)
        }
        #else
        self.background(.ultraThinMaterial,in:shape)
            .overlay(shape.stroke(.white.opacity(0.36),lineWidth:0.7))
            .shadow(color:.black.opacity(0.09),radius:9,y:4)
        #endif
    }
    @ViewBuilder func glassGroup(distance:CGFloat = 8) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing:distance) { self }
        } else { self }
        #else
        self
        #endif
    }
    @ViewBuilder func lens(_ id:String,in space:Namespace.ID)->some View {
        #if compiler(>=6.2)
        if #available(iOS 26,macOS 26,*) { self.glassEffectID(id,in:space) }
        else { self }
        #else
        self
        #endif
    }
}

// 导入本地书籍允许的类型。
// 必须带 .item 兜底：iOS 18 的文件选择器对抽象的 public.data 匹配不稳，
// 扩展名不明或没有扩展名的文件会被判成不可选——文件照常显示，但点了没反应、选择器也不关。
private let bookImportTypes:[UTType] = {
    var types:[UTType] = [.item,.data,.epub,.pdf,.plainText,.text,.rtf,.zip]
    for ext in LocalFile.bookExtensions.sorted() {
        if let type=UTType(filenameExtension:ext), !types.contains(type) { types.append(type) }
    }
    return types
}()

#if os(iOS)
// 书籍/文件夹导入直接呼叫 UIKit 文件选择器：SwiftUI 的 .fileImporter 在部分真机上
// 会出现「文件能显示但点了没反应、选择器也不关」，改成 in-process 的
// UIDocumentPickerViewController 由本类持有 delegate；文件用 asCopy 直接拷入应用
// 沙盒，顺带绕开 iOS 26 读取选择器文件时的安全作用域权限问题。
@MainActor
private final class DocumentPicker:NSObject,UIDocumentPickerDelegate {
    static let shared=DocumentPicker()
    private var completion:(@MainActor (URL?)->Void)?
    private weak var active:UIDocumentPickerViewController?
    func present(types:[UTType],folder:Bool,completion:@escaping @MainActor (URL?)->Void) {
        guard self.completion == nil else { return }
        let scenes=UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene=scenes.first(where:{ $0.activationState == .foregroundActive }) ?? scenes.first
        guard let scene,let window=scene.windows.first(where:{ $0.isKeyWindow }) ?? scene.windows.first,
              let root=window.rootViewController,
              let top=root.topMostPresented() else { return }
        self.completion=completion
        let controller=UIDocumentPickerViewController(forOpeningContentTypes:types,asCopy:!folder)
        controller.delegate=self
        controller.allowsMultipleSelection=false
        controller.modalPresentationStyle = .formSheet
        active=controller
        top.present(controller,animated:true)
        // 菜单收起瞬间若呈现被打断，1 秒后复位，避免之后再点「导入」都没反应。
        Task { @MainActor [weak self,weak controller] in
            try? await Task.sleep(for:.seconds(1))
            guard let self,let controller,self.active === controller,self.completion != nil else { return }
            if controller.presentingViewController == nil {
                self.completion=nil;self.active=nil
            }
        }
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        let done=completion
        completion=nil
        done?(urls.first)
        if controller.presentingViewController != nil { controller.dismiss(animated:true) }
    }
    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) {
        let done=completion
        completion=nil
        done?(nil)
    }
}
private extension UIViewController {
    // 从最上层已弹出的控制器继续呈现，避免弹层还没消失时 present 失败。
    func topMostPresented()->UIViewController? {
        var top:UIViewController=self
        while let next=top.presentedViewController,!next.isBeingDismissed { top=next }
        return top
    }
}
#endif

struct Home:View {
    @Environment(Library.self) var library
    private enum Destination:Hashable { case find }
    @State private var path:[Destination]=[]
    @State private var tab = SectionTab.shelf
    @AppStorage("app.appearance") private var mode=AppAppearance.system
    @Environment(\.colorScheme) private var scheme
    @State private var pendingRead:Book?
    // macOS 仍用 SwiftUI 的 fileImporter；iOS 走 UIKit 选择器（见 DocumentPicker）。
    @State private var importing=false
    @State private var importFolder=false
    var body:some View {
        @Bindable var library = library
        NavigationStack(path:$path) {
            Group {
                switch tab {
                case .shelf:
                    Shelf(find:{path.append(.find)},add:{ pickImport(folder:false) },folder:{ pickImport(folder:true) },onStats:{ withAnimation(.linear(duration:0.36)) { tab = .stats } })
                case .stats: ReadingStats(onBack:{ withAnimation(.linear(duration:0.36)) { tab = .shelf } })
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).transition(.opacity)
            #if os(iOS)
            .toolbar(.hidden,for:.navigationBar)
            #endif
            .navigationDestination(for:Destination.self) { destination in
                LocalSearch().navigationTitle("搜索书架")
                #if os(iOS)
                .toolbar(.visible,for:.navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            }
        }
        .tint(.accentInk)
        // 启动后后台把还没尝试过的缺封面书自动匹配一轮（没设 Key 时静默跳过）
        .task { _ = await library.autoFillCovers() }
        // 从系统「分享 → 阅读 / 其他应用打开」或文件 App 打开书籍时接收文件 URL 并导入书架
        .onOpenURL { url in openIncoming(url) }
        .overlay { if library.busy { ImportStatus(message:library.importStatus).transition(.opacity) } }
        .animation(.linear(duration:0.32), value:library.busy)
        .preferredColorScheme(mode.scheme)
        .sheet(item:$library.details,onDismiss:{
            if let pendingRead { library.open(pendingRead);self.pendingRead=nil }
        }) { book in BookDetails(original:book,onRead:{pendingRead=$0}) }
        #if os(macOS)
        .fileImporter(isPresented:$importing,allowedContentTypes:importFolder ? [.folder]:bookImportTypes) { result in
            let folder=importFolder
            switch result {
            case .success(let url): startImport(url,folder:folder)
            case .failure(let error):
                let ns=error as NSError
                if ns.domain != NSCocoaErrorDomain || ns.code != NSUserCancelledError { library.message = error.localizedDescription }
            }
        }
        #endif
        .alert("阅读",isPresented:Binding(get:{ library.message != nil },set:{if !$0 { library.message=nil }})) {
            Button("好") { library.message = nil }
        } message:{ Text(library.message ?? "") }
        #if os(iOS)
        .fullScreenCover(item:$library.current) { book in ReadingSession(initial:book,night:(mode.scheme ?? scheme) == .dark) }
        #else
        .sheet(item:$library.current) { book in ReadingSession(initial:book,night:(mode.scheme ?? scheme) == .dark).frame(width:393,height:760) }
        #endif
    }
    @MainActor private func pickImport(folder:Bool) {
        #if os(iOS)
        DocumentPicker.shared.present(types:folder ? [.folder]:bookImportTypes,folder:folder) { url in
            guard let url else { return }
            startImport(url,folder:folder)
        }
        #else
        importFolder=folder;importing=true
        #endif
    }
    // 外部应用通过文档类型（CFBundleDocumentTypes）把文件交给阅读：立即开始安全作用域访问，
    // 再复用书架导入流程（导入成功会自动打开书籍；文件夹则走文件夹导入）。
    @MainActor private func openIncoming(_ url:URL) {
        let scoped=url.startAccessingSecurityScopedResource()
        Task { @MainActor in
            let dir=(try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) ?? false
            if dir { await library.importFolder(url) } else { await library.importBook(url) }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }
    @MainActor private func startImport(_ url:URL,folder:Bool) {
        // 等文件选择器收起再开始导入，否则导入失败的提示会被正在消失的弹层吞掉。
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(320))
            if folder { await library.importFolder(url) } else { await library.importBook(url) }
        }
    }
}
private struct LocalSearch:View {
    @Environment(Library.self) var library
    @State private var query=""
    var body:some View {
        let matches=library.state.books.filter { query.clean.isEmpty || ($0.title+" "+$0.author).localizedCaseInsensitiveContains(query.clean) }
        List(matches) { book in
            Button { library.open(book) } label:{
                HStack(spacing:16) {
                    Cover(book:book).frame(width:52)
                    VStack(alignment:.leading,spacing:5) {
                        Text(book.title).font(.headline)
                        Text(book.author).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
            }.buttonStyle(.plain)
        }.searchable(text:$query,prompt:"书名或作者")
        .overlay { if matches.isEmpty { ContentUnavailableView("未找到本地书籍",systemImage:"books.vertical") } }
    }
}

private struct BookPage<Art:View,Content:View,Actions:View>:View {
    let title:String
    let author:String
    var busy=false
    @ViewBuilder let art:(CGFloat)->Art
    @ViewBuilder let content:()->Content
    @ViewBuilder let actions:()->Actions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var night:Bool { scheme == .dark }
    private var base:Color { night ? Color(hex:0x121214):.white }
    var body:some View {
        GeometryReader { g in
            let width=min(184,max(120,min(g.size.width*0.415,g.size.height*0.218)))
            ZStack(alignment:.topTrailing) {
                base.ignoresSafeArea()
                VStack(spacing:0) {
                    ScrollView {
                        VStack(spacing:0) {
                            art(width)
                                .shadow(color:.black.opacity(night ? 0.46:0.23),radius:15,x:0,y:12)
                                .padding(.top,52).padding(.bottom,27)
                                .frame(maxWidth:.infinity)
                            Text(title).font(.system(size:27,design:.serif))
                                .fontWeight(.semibold).multilineTextAlignment(.center).padding(.horizontal,24)
                                .accessibilityAddTraits(.isHeader)
                            if !author.isEmpty {
                                Text(author).font(.system(size:15)).tracking(1.2).foregroundStyle(Color(hex:night ? 0xC0C0C3:0x606063))
                                    .multilineTextAlignment(.center).padding(.horizontal,22).padding(.top,7)
                            }
                            VStack(alignment:.leading,spacing:17) { content() }
                                .frame(maxWidth:590,alignment:.leading).padding(.horizontal,25).padding(.vertical,26)
                        }.frame(maxWidth:.infinity)
                    }.scrollIndicators(.hidden)
                    HStack(spacing:13) { actions() }.glassGroup()
                        .padding(.horizontal,22).padding(.vertical,13)
                        .background(LinearGradient(colors:[base.opacity(0),base.opacity(0.96),base],startPoint:.top,endPoint:.bottom)
                            .padding(.top,-24).ignoresSafeArea(edges:.bottom).allowsHitTesting(false))
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                Button { dismiss() } label:{
                    Image(systemName:"xmark").font(.system(size:16,weight:.medium))
                        .frame(width:44,height:44).contentShape(Circle())
                }.buttonStyle(.plain)
                    .crystal(Circle(),press:true)
                    .padding(.top,12).padding(.trailing,17)
                    .accessibilityLabel("关闭详情").disabled(busy)
            }
        }.foregroundStyle(Color.primary)
        .tint(Color.primary)
        #if os(macOS)
        .frame(width:393,height:760)
        #endif
    }
}

private struct BookAction:View {
    let title:String
    let icon:String
    var primary=false
    let action:()->Void
    private var label:some View {
        Label(title,systemImage:icon).font(.system(size:16,weight:.semibold))
            .frame(maxWidth:.infinity,minHeight:52).contentShape(Capsule())
    }
    var body:some View {
        Button(action:action) {
            label.foregroundStyle(Color.primary.opacity(primary ? 1:0.75))
                .modifier(OptionGlass(selected:primary))
        }.buttonStyle(.plain)
    }
}

struct ReadingStats:View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Library.self) private var library
    var onBack:()->Void = {}
    @State private var week = 0
    @State private var selected:Date?
    @State private var all = false
    private var calendar:Calendar {
        var cal = Calendar.current
        cal.firstWeekday = 2
        return cal
    }
    private var days:[Date] {
        let start = calendar.dateInterval(of:.weekOfYear,for:Date())!.start
        return (0..<7).map { calendar.date(byAdding:.day,value:week*7+$0,to:start)! }
    }
    private var rows:[ReadingDay] { library.history.days }
    private func seconds(_ records:[ReadingDay])->Double { records.reduce(0){$0+$1.seconds} }
    private func duration(_ value:Double)->String {
        let n = Int(value)
        if n<60 { return "\(n)秒" }
        if n<3600 { return "\(n/60)分钟" }
        return "\(n/3600)小时\(n%3600/60)分"
    }
    private func dateText(_ date:Date)->String {
        "\(calendar.component(.month,from:date))/\(calendar.component(.day,from:date))"
    }
    private func shift(_ amount:Int) {
        withAnimation(.snappy) { week=min(0,week+amount); selected=nil; all=false }
    }
    var body:some View {
        let visibleDays=Set(days)
        let weekRows = rows.filter { visibleDays.contains(calendar.startOfDay(for:$0.day)) }
        let scope = all ? rows : weekRows.filter { selected==nil || calendar.startOfDay(for:$0.day) == selected }
        let grouped = Dictionary(grouping:scope,by:\.bookID).values.sorted { seconds($0)>seconds($1) }
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                Button(action:onBack) {
                    HStack(spacing:3) {
                        Image(systemName:"chevron.left").font(.system(size:13,weight:.semibold))
                        Text("书架").font(.system(size:13,weight:.medium))
                    }
                    .foregroundStyle(Color.primary.opacity(0.86))
                    .padding(.horizontal,12).padding(.vertical,8)
                    .background((scheme == .dark ? Color.white.opacity(0.09):Color.black.opacity(0.05)),in:Capsule())
                }.buttonStyle(.plain).accessibilityLabel("返回书架")
                Text("阅读统计").font(.system(size:30,weight:.bold))
                VStack(alignment:.leading,spacing:9) {
                    Text("今天已读").font(.subheadline).foregroundStyle(.secondary)
                    Text(duration(seconds(rows.filter { calendar.isDateInToday($0.day) })))
                        .font(.system(size:38,weight:.semibold,design:.rounded)).minimumScaleFactor(0.7).lineLimit(1)
                    HStack {
                        metric("累计时长",duration(seconds(rows)))
                        metric("阅读天数","\(Set(rows.map(\.day)).count) 天")
                        metric("读过的书","\(Set(rows.map(\.bookID)).count) 本")
                    }.padding(.top,10)
                }
                VStack(spacing:14) {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName:"chevron.left").frame(width:32,height:38) }.accessibilityLabel("上一周")
                        Spacer()
                        Button { shift(-week) } label:{
                            Text("\(dateText(days[0])) – \(dateText(days[6]))   ·   \(duration(seconds(weekRows)))").font(.subheadline.weight(.medium))
                        }
                        Spacer()
                        Button { shift(1) } label: { Image(systemName:"chevron.right").frame(width:32,height:38) }.disabled(week==0).accessibilityLabel("下一周")
                    }
                    bars
                }.buttonStyle(.plain).padding(16).crystal(RoundedRectangle(cornerRadius:26))
                    .simultaneousGesture(DragGesture(minimumDistance:25).onEnded { g in
                        if abs(g.translation.width)>abs(g.translation.height) { shift(g.translation.width<0 ? 1:-1) }
                    })
                ReadingHeatmap(rows:rows,selected:selected) { day in
                    let start=calendar.dateInterval(of:.weekOfYear,for:Date())!.start
                    let monday=calendar.dateInterval(of:.weekOfYear,for:day)!.start
                    week=(calendar.dateComponents([.day],from:start,to:monday).day ?? 0)/7
                    all=false;selected=selected==day ? nil:day
                }
                HStack {
                    Text(all ? "全部阅读" : selected.map { dateText($0)+" 阅读" } ?? (week==0 ? "本周阅读":"当周阅读")).font(.title3.bold())
                    Spacer()
                    Button(all ? "按周查看":"查看全部") { all.toggle();selected=nil }.buttonStyle(.plain).foregroundStyle(Color.primary)
                }
                if grouped.isEmpty {
                    Text(rows.isEmpty ? "打开一本书，阅读时长会自动记录在这里。":"这段时间没有阅读记录。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(grouped,id:\.first?.id) { group in
                    if let item = group.first {
                        Button {
                            if let book = library.state.books.first(where:{$0.id==item.bookID}) { library.open(book) }
                        } label:{
                            HStack(spacing:14) {
                                Cover(book:Book(title:item.title,author:item.author,art:item.art)).frame(width:46)
                                VStack(alignment:.leading,spacing:6) {
                                    Text(item.title).font(.headline).lineLimit(1)
                                    Text("阅读 \(group.count) 天").foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer()
                                Text(duration(seconds(group))).font(.subheadline.monospacedDigit())
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Text("仅统计前台正文阅读。打开菜单或离开应用时暂停，3 分钟无操作后暂停，翻页继续计时。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(22).padding(.bottom,30)
        }.background((scheme == .dark ? Color(hex:0x121214):Color.white).ignoresSafeArea())
    }
    func metric(_ label:String,_ value:String)->some View {
        VStack(alignment:.leading,spacing:7) {
            Text(value).font(.system(size:17,weight:.semibold)).minimumScaleFactor(0.65).lineLimit(1)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var bars:some View {
        let values = days.map { date in seconds(rows.filter { calendar.isDate($0.day,inSameDayAs:date) }) }
        let peak = max(1,values.max() ?? 0)
        return HStack(alignment:.bottom,spacing:5) {
            ForEach(0..<7,id:\.self) { n in
                let date = days[n]
                let active = selected == date
                Button { selected = active ? nil:date; all=false } label:{
                    VStack(spacing:8) {
                        Text(values[n]>0 ? duration(values[n]):" ").font(.system(size:10)).lineLimit(1).minimumScaleFactor(0.65)
                        Capsule().fill(values[n]>0 ? Color.primary.opacity(selected == nil || active ? 0.87:0.32):Color.secondary.opacity(0.16))
                            .frame(width:16,height:max(4,88*values[n]/peak))
                        Text(["一","二","三","四","五","六","日"][n]).font(.caption).foregroundStyle(active || calendar.isDateInToday(date) ? Color.primary:.secondary)
                    }.frame(maxWidth:.infinity).contentShape(Rectangle())
                }.accessibilityLabel("\(dateText(date))，阅读\(duration(values[n]))")
            }
        }.frame(height:138,alignment:.bottom)
    }
}

struct BookDetails:View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let original:Book
    @State private var picking = false
    @State private var notice = ""
    @State private var working = false
    var saved:Book? { library.state.books.first(where:{$0.id==original.id}) }
    var book:Book { saved ?? (library.current?.id==original.id ? library.current : nil) ?? original }
    var onRead:((Book)->Void)? = nil
    @State private var coverOptions=false
    @State private var showPhotos=false
    @State private var photo:PhotosPickerItem?
    @State private var weRead=false
    var body:some View {
        BookPage(title:book.title,author:book.author,busy:working) { width in
            Cover(book:book).frame(width:width)
        } content:{
            if saved != nil {
                HStack {
                    Label(book.progress.map { "已读 \(Int($0*100))%" } ?? "未读",systemImage:"book")
                    Spacer()
                    Label("\(book.marks?.count ?? 0) 个书签",systemImage:"bookmark")
                }.font(.subheadline).foregroundStyle(.secondary)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).font(.subheadline) }
        } actions:{
                BookAction(title:book.coverFile == nil ? "添加封面":"更换封面",icon:"photo") { coverOptions=true }.disabled(working)
            BookAction(title:library.current == nil ? (book.progress == nil ? "开始阅读":"继续阅读"):"返回阅读",icon:"book",primary:true) {
                if library.current==nil { onRead?(book) }
                dismiss()
            }.disabled(working)
        }
        .confirmationDialog("更换封面",isPresented:$coverOptions,titleVisibility:.visible) {
            Button("从相册选取") { showPhotos=true }
            Button("从文件中选取") { picking=true }
            Button("从微信读书找封面") { weRead=true }
            if book.coverFile != book.originalCover { Button("恢复原封面") { updateCover(book.originalCover) } }
        }
        .sheet(isPresented:$weRead) {
            WeReadCoverPicker(title:book.title,author:book.author) { file in
                updateCover(file); notice="封面已更新"
            }
        }
        .interactiveDismissDisabled(working)
        .photosPicker(isPresented:$showPhotos,selection:$photo,matching:.images)
        .onChange(of:photo) { _,item in
            guard let item,!working else { return }
            working=true
            Task {
                defer { working=false;photo=nil }
                do {
                    guard let data=try await item.loadTransferable(type:Data.self) else { throw Issue("未能读取照片") }
                    updateCover(try Disk.saveCover(await Disk.coverJPEG(data)));notice="封面已更新"
                } catch { notice=error.localizedDescription }
            }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.image]) { result in
            do { setCover(try result.get()) } catch { notice=error.localizedDescription }
        }
    }
    func updateCover(_ file:String?) {
        guard let i = library.state.books.firstIndex(where:{$0.id==original.id}) else { return }
        library.state.books[i].coverFile = file
        if library.current?.id==original.id { library.current?.coverFile=file }
    }
    func setCover(_ url:URL) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { updateCover(try await Disk.cover(url));notice="封面已更新" }
            catch { notice=error.localizedDescription }
        }
    }
}

private struct ReadingHeatmap:View {
    let rows:[ReadingDay]
    let selected:Date?
    let select:(Date)->Void
    @Environment(\.colorScheme) var scheme
    private let cal=Calendar.current
    private func shade(_ seconds:Double)->Color {
        let i=seconds<=0 ? 0:seconds<600 ? 1:seconds<1800 ? 2:seconds<3600 ? 3:4
        let levels=scheme == .dark ? [0x31343A,0x304866,0x436FA5,0x6399D9,0xA2C9FF]:[0xEDEFF3,0xCDDEF6,0x91B8ED,0x508BD8,0x215FAB]
        return Color(hex:levels[i])
    }
    private func date(_ offset:Int)->Date {
        cal.date(byAdding:.day,value:offset,to:cal.startOfDay(for:Date()))!
    }
    private func label(_ day:Date,_ seconds:Double)->String {
        let m=cal.component(.month,from:day),d=cal.component(.day,from:day)
        let value=seconds>0 && seconds<60 ? "不足 1 分钟":"\(Int(seconds/60)) 分钟"
        return "\(m)月\(d)日 · "+value
    }
    var body:some View {
        let today=date(0),start=date(-364)
        let offset=(cal.component(.weekday,from:today)+5)%7
        let totals=rows.reduce(into:[Date:Double]()) { $0[cal.startOfDay(for:$1.day),default:0]+=$1.seconds }
        let count=totals.filter { $0.key>=start && $0.key<=today && $0.value>0 }.count
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("阅读热力图").font(.headline)
                Spacer()
                Text("近一年 · \(count) 天").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment:.bottom,spacing:7) {
                VStack(spacing:0) {
                    ForEach(0..<7,id:\.self) { n in
                        Text(n.isMultiple(of:2) ? ["一","","三","","五","","日"][n]:"").frame(height:18)
                    }
                }.font(.caption2).foregroundStyle(.secondary)
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.bottom,spacing:0) {
                        ForEach(0...52,id:\.self) { w in
                            let monday=(w-52)*7-offset
                            let first=date(monday)
                            VStack(spacing:0) {
                                Text(cal.component(.day,from:first)<=7 ? "\(cal.component(.month,from:first))月":"")
                                    .font(.system(size:10)).foregroundStyle(.secondary)
                                    .fixedSize().frame(width:18,height:22)
                                ForEach(0..<7,id:\.self) { n in
                                    let day=date(monday+n)
                                    let value=totals[day] ?? 0
                                    if day<start || day>today { Color.clear.frame(width:18,height:18) }
                                    else {
                                        Button { select(day) } label:{
                                            RoundedRectangle(cornerRadius:3).fill(shade(value)).frame(width:14,height:14)
                                                .overlay { if day==selected { RoundedRectangle(cornerRadius:3).stroke(Color.primary,lineWidth:1.5) } }
                                                .frame(width:18,height:18).contentShape(Rectangle())
                                        }.accessibilityLabel(label(day,value))
                                    }
                                }
                            }
                        }
                    }
                }.frame(height:148).defaultScrollAnchor(.trailing)
            }
            HStack(spacing:4) {
                if let selected { Text(label(selected,totals[selected] ?? 0)).lineLimit(1).minimumScaleFactor(0.75) }
                else { Text("左右滑动查看").foregroundStyle(.secondary) }
                Spacer()
                Text("少")
                ForEach([0,1,600,1800,3600],id:\.self) { value in
                    RoundedRectangle(cornerRadius:2).fill(shade(Double(value))).frame(width:11,height:11)
                }
                Text("多")
            }.font(.caption2)
        }.buttonStyle(.plain).padding(16).crystal(RoundedRectangle(cornerRadius:24))
    }
}
