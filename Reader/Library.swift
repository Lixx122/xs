import SwiftUI
import ImageIO

struct PageMark: Codable, Identifiable, Equatable {
    var id = UUID()
    let chapter:Int
    let title:String
    let offset:Int
    let page:Int
    let quote:String
    let edition:String
    func position(in chapters:[Chapter],book:Book)->Int? {
        if chapters.indices.contains(chapter) && (edition==book.dataID || chapters[chapter].title.clean==title.clean) { return chapter }
        return chapters.firstIndex{$0.title.clean==title.clean}
    }
}

struct Book: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var title: String
    var author: String
    var art: Int
    var edition:String?
    var dataID:String { edition ?? id }
    var marks:[PageMark]?
    var fileHash:String?
    var coverFile:String?
    var originalCover:String?
    var fixed:Bool?
    var chapter = 0
    var offset = 0
    var progress: Double?
    var lastOpened = Date.distantPast
    var chapterCount: Int?
    var lastChapterTitle: String?
}
enum Resources {
    static func url(_ name:String,_ ext:String) -> URL? {
        #if os(macOS)
        if let path = ProcessInfo.processInfo.environment["FOLIO_RESOURCES"] {
            let dir = ext == "png" ? "Art/" : (ext == "js" ? "../Android/assets/" : "")
            let url = URL(fileURLWithPath:path).appendingPathComponent(dir+name+"."+ext)
            return FileManager.default.fileExists(atPath:url.path) ? url : nil
        }
        #endif
        return Bundle.main.url(forResource:name,withExtension:ext)
    }
}
// Retain only the last decoded directory, keyed by the actual file revision.
private actor RecentDirectory {
    static let shared=RecentDirectory()
    private var entry:(URL,Date,Int,[Chapter])?
    func read(_ url:URL)throws->[Chapter] {
        let stamp=try url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
        if let (path,date,size,chapters)=entry,path==url,date==stamp.contentModificationDate,size==stamp.fileSize {return chapters}
        let chapters=try Disk.read([Chapter].self,url)
        entry=nil
        if let date=stamp.contentModificationDate,let size=stamp.fileSize,size<=8_000_000 {
            entry=(url,date,size,chapters)
        }
        return chapters
    }
}
enum Disk {
    static let folder:URL = {
        #if os(macOS)
        if ProcessInfo.processInfo.environment["FOLIO_RESOURCES"] != nil {
            return URL.temporaryDirectory.appendingPathComponent("FolioCheck-"+UUID().uuidString)
        }
        #endif
        return URL.applicationSupportDirectory.appendingPathComponent("JianshanOpenLibrary")
    }()
    static func read<T:Decodable>(_ type:T.Type,_ url:URL) throws -> T {
        try JSONDecoder().decode(type,from:Data(contentsOf:url))
    }
    static func save<T:Encodable>(_ value:T,_ name:String) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try JSONEncoder().encode(value).write(to:folder.appendingPathComponent(name),options:.atomic)
    }
    static func load(_ book:Book) async throws -> [Chapter] {
        let url = folder.appendingPathComponent(book.dataID)
        let result = try await RecentDirectory.shared.read(url)
        guard !result.isEmpty else { throw Issue("找不到章节") }
        return result
    }
}

@Observable @MainActor final class Library {
    struct State: Codable {
        var awards:[PrizeGroup]?
        var books: [Book] = []
    }
    @ObservationIgnored private var delayedRecord:Task<Void,Never>?
    @ObservationIgnored private let writes=DispatchQueue(label:"reader.library.save",qos:.utility)
    @ObservationIgnored private var recording=false
    var state = State() { didSet { if !recording { persist() } } }
    func flushPosition() {
        if delayedRecord != nil { persist(background:true) }
        writes.sync {}
    }
    var message: String?
    var current:Book?
    var details:Book?
    var importStatus="正在载入"
    var busy = false
    let history = ReadingHistory()
    private var writable = true
    init(preview:Bool = false) {
        writable = !preview
        let url = Disk.folder.appendingPathComponent("library.json")
        if writable { UserDefaults.standard.removeObject(forKey:"search.history.v1") }
        if writable && FileManager.default.fileExists(atPath:url.path) {
            do {
                var saved = try Disk.read(State.self,url)
                // Older editions stored other entries in the same array. Keep local files only.
                if !UserDefaults.standard.bool(forKey:"localLibraryV1") {
                    let raw = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any]
                    let local = (raw?["books"] as? [[String:Any]] ?? []).filter { $0["entry"] == nil }.compactMap { $0["id"] as? String }
                    let ids = Set(local)
                    saved.books.removeAll { !ids.contains($0.id) || $0.id.allSatisfy(\.isNumber) }
                    if var groups=saved.awards {
                        for i in groups.indices {
                            for (rank,prize) in groups[i].entries where prize.id.contains("://") {
                                groups[i].entries[rank]?.id=UUID().uuidString
                            }
                        }
                        saved.awards=groups
                    }
                    try Disk.save(saved,"library.json")
                    UserDefaults.standard.set(true,forKey:"localLibraryV1")
                }
                state = saved
            }
            catch { writable = false; message = "书架读取失败，已暂停写入以保护原数据。" }
        }
    }
    private func persist(background:Bool=false) {
        delayedRecord?.cancel(); delayedRecord=nil
        guard writable else { return }
        let snapshot=state
        if background {
            writes.async { [weak self] in
                do { try Disk.save(snapshot,"library.json") }
                catch {
                    let reason=error.localizedDescription
                    Task { @MainActor [weak self] in self?.message=reason }
                }
            }
        }else{
            do { try writes.sync { try Disk.save(snapshot,"library.json") } }
            catch { message=error.localizedDescription }
        }
    }
    func open(_ book:Book) {
        guard let idx = state.books.firstIndex(where:{$0.id == book.id}) else { return }
        recording=true
        state.books[idx].lastOpened = Date()
        recording=false
        persist(background:true)
        current = state.books[idx]
    }
    func record(_ book:Book, chapter:Int, offset:Int, progress:Double, chapterTitle:String? = nil, chapterCount:Int? = nil) {
        guard let idx = state.books.firstIndex(where:{$0.id == book.id && $0.dataID==book.dataID}) else {
            if var trial=current,trial.dataID==book.dataID {
                trial.chapter=chapter;trial.offset=offset;trial.progress=progress
                if let chapterTitle { trial.lastChapterTitle=chapterTitle }
                if let chapterCount { trial.chapterCount=chapterCount }
                current=trial
            }
            return
        }
        if state.books[idx].chapter==chapter && state.books[idx].offset==offset && state.books[idx].progress==progress { return }
        var copy = state.books[idx]
        copy.chapter = chapter; copy.offset = offset; copy.progress = progress
        if let chapterTitle { copy.lastChapterTitle=chapterTitle }
        if let chapterCount { copy.chapterCount=chapterCount }
        // Coalesce flips instead of encoding every imported rule on the page-turn path.
        recording=true
        state.books[idx] = copy
        recording=false
        delayedRecord?.cancel()
        delayedRecord=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(850)) } catch { return }
            self?.persist(background:true)
        }
    }
    func store(_ book:Book,_ chapters:[Chapter]) throws {
        try Disk.save(chapters,book.dataID)
        state.books.insert(book,at:0)
        open(book)
    }
    func importBook(_ url:URL) async {
        guard writable else { message="书架处于只读状态，暂时无法导入。";return }
        guard !busy else { message="正在导入，请稍候再试。";return }
        busy=true;importStatus="正在导入"
        defer { busy=false }
        let access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // iCloud 云盘里还没下载到本地的文件：先触发下载并等它落地，否则后面复制会失败。
        await fetchIfNeeded(url)
        do {
            // 先复制到应用自己的临时目录，绕开 iCloud 未下载、文件提供者未授权等读取失败。
            let copy=try? staged(url)
            defer { if let copy { try? FileManager.default.removeItem(at:copy.deletingLastPathComponent()) } }
            let source=copy ?? url
            let parsed = try await Task.detached { try LocalFile.readBook(source) }.value
            var book = parsed.0
            let chapters = parsed.1
            // 按用户设置的「书名清理」关键词删掉书名里的词和符号
            book.title = TitleClean.apply(book.title)
            do { try store(book,chapters) }
            catch { Disk.discard(book);throw error }
            // 导入成功后后台尝试微信读书精确匹配封面；没有 Key 或匹配不到时静默跳过，不打扰。
            if book.coverFile == nil { Task { @MainActor in await autoFillCovers(only:[book.id]) } }
        } catch { message="导入失败：" + error.localizedDescription }
    }
    private func staged(_ url:URL) throws -> URL {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("import-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let name=url.lastPathComponent.isEmpty ? "book.dat":url.lastPathComponent
        let dest=dir.appendingPathComponent(name)
        try FileManager.default.copyItem(at:url,to:dest)
        return dest
    }
    // iCloud 云盘里未下载的文件：触发下载并最多等 9 秒，下载好了再返回。
    private func fetchIfNeeded(_ url:URL) async {
        let key:URLResourceKey = .ubiquitousItemDownloadingStatusKey
        guard let status = try? url.resourceValues(forKeys:[key]).ubiquitousItemDownloadingStatus,
              status == .notDownloaded else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at:url)
        for _ in 0..<60 {
            try? await Task.sleep(for:.milliseconds(150))
            if let now = try? url.resourceValues(forKeys:[key]).ubiquitousItemDownloadingStatus, now == .current { return }
        }
    }
    func remove(_ book:Book) {
        state.books.removeAll { $0.id==book.id }
        Disk.discard(book)
    }
    func rename(_ book:Book,to title:String) {
        guard let idx=state.books.firstIndex(where:{$0.id==book.id}) else { return }
        state.books[idx].title=title
        if current?.id==book.id { current?.title=title }
        if details?.id==book.id { details?.title=title }
    }
}

struct ReadingDay:Codable,Identifiable {
    var day:Date
    var bookID:String
    var title:String
    var author:String
    var art:Int
    var seconds:TimeInterval
    var coverFile:String?
    var id:String { bookID + String(day.timeIntervalSince1970) }
}

@MainActor @Observable final class ReadingHistory {
    private(set) var days:[ReadingDay]
    private let defaults:UserDefaults
    init(defaults:UserDefaults = .standard) {
        self.defaults = defaults
        days = (try? JSONDecoder().decode([ReadingDay].self,from:defaults.data(forKey:"days-v1") ?? Data())) ?? []
    }
    func add(_ book:Book,from start:Date,to end:Date) {
        guard end>start, end.timeIntervalSince(start)<210 else { return }
        let calendar = Calendar.current
        var instant = start
        while instant<end {
            guard let interval = calendar.dateInterval(of:.day,for:instant) else { break }
            let stop = min(end,interval.end)
            let seconds = stop.timeIntervalSince(instant)
            if let i = days.lastIndex(where:{$0.day==interval.start && $0.bookID==book.id}) {
                days[i].seconds += seconds
            } else {
                days.append(ReadingDay(day:interval.start,bookID:book.id,title:book.title,author:book.author,art:book.art,seconds:seconds,coverFile:book.coverFile))
            }
            instant = stop
        }
        defaults.set(try? JSONEncoder().encode(days),forKey:"days-v1")
    }
}

struct ReadingMeter:ViewModifier {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var last:Date?
    @State private var expires = Date.distantPast
    let book:Book
    let visible:Bool
    let event:Int
    func flush(_ now:Date) {
        guard let last else { return }
        library.history.add(book,from:last,to:min(expires,now))
        self.last = now<expires ? now:nil
    }
    func restart() {
        let now = Date()
        flush(now)
        if visible && phase == .active {
            last = now; expires = now.addingTimeInterval(180)
        } else { last = nil }
    }
    func body(content:Content)->some View {
        content.onAppear { restart() }
            .onChange(of:visible) { _,_ in restart() }
            .onChange(of:phase) { _,_ in restart() }
            .onChange(of:event) { _,_ in restart() }
            .onDisappear { flush(Date());last = nil }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(10)) } catch { return }
                    flush(Date())
                }
            }
    }
}

extension Disk {
    static func cover(_ url:URL) async throws -> String {
        let data = try LocalFile.file(url)
        return try saveCover(await coverJPEG(data))
    }
    static func coverJPEG(_ data:Data) async throws -> Data {
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:900]
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else { throw Issue("封面不是可读取的图片") }
        return try jpeg(image)
    }
    static func jpeg(_ image:CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes,"public.jpeg" as CFString,1,nil) else { throw Issue("无法保存封面") }
        CGImageDestinationAddImage(target,image,nil)
        guard CGImageDestinationFinalize(target) else { throw Issue("无法生成封面") }
        return bytes as Data
    }
    static func saveCover(_ bytes:Data) throws -> String {
        let name = UUID().uuidString + ".jpg"
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try bytes.write(to:folder.appendingPathComponent(name),options:.atomic)
        return name
    }
    static func discard(_ book:Book) {
        guard UUID(uuidString:book.dataID) != nil else { return }
        for name in [book.dataID,book.dataID+"-pages",book.dataID+"-body"] {
            try? FileManager.default.removeItem(at:folder.appendingPathComponent(name))
        }
    }
}

extension Library {
    func importFolder(_ folder:URL) async {
        guard writable,!busy else {return}
        busy=true;importStatus="正在扫描文件夹…"
        let access=folder.startAccessingSecurityScopedResource()
        defer {
            if access { folder.stopAccessingSecurityScopedResource() }
            busy=false;importStatus="正在载入"
        }
        await fetchIfNeeded(folder)
        let scan=await Task.detached { ()->([URL],Int) in
            var urls=[URL](),errors=0
            let keys:[URLResourceKey]=[.isRegularFileKey,.isSymbolicLinkKey]
            guard let it=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles,.skipsPackageDescendants],errorHandler:{ _,_ in errors+=1;return true }) else { return ([],1) }
            while let url=it.nextObject() as? URL {
                guard LocalFile.bookExtensions.contains(url.pathExtension.lowercased()) else {continue}
                guard let v=try? url.resourceValues(forKeys:Set(keys)) else {errors+=1;continue}
                if v.isRegularFile==true && v.isSymbolicLink != true { urls.append(url) }
            }
            return (urls.sorted{$0.path.localizedStandardCompare($1.path) == .orderedAscending},errors)
        }.value
        var known=Set(state.books.compactMap(\.fileHash))
        var added=0,duplicates=0,failed=scan.1
        for (i,url) in scan.0.enumerated() {
            importStatus="正在导入  \(i+1) / \(scan.0.count)\n"+url.lastPathComponent
            do {
                let hashes=known
                let result=try await Task.detached { () throws -> Book? in
                    let bytes=try LocalFile.file(url,limit:150_000_000)
                    let digest=LocalFile.hash(bytes)
                    if hashes.contains(digest) { return nil }
                    let parsed=try LocalFile.readBook(url,bytes:bytes,digest:digest)
                    var book=parsed.0
                    let chapters=parsed.1
                    book.title=TitleClean.apply(book.title)
                    do {try Disk.save(chapters,book.dataID)}
                    catch {Disk.discard(book);throw error}
                    return book
                }.value
                guard let book=result else {duplicates+=1;continue}
                if let digest=book.fileHash {known.insert(digest)}
                state.books.insert(book,at:0);added+=1
            }catch { failed+=1 }
        }
        message=scan.0.isEmpty && failed==0 ? "没有找到支持的书籍文件" : "已导入 \(added) 本，跳过重复 \(duplicates) 本，失败 \(failed) 项。"
        // 文件夹批量导入后，后台把所有缺封面的书过一遍精确匹配。
        if added > 0 { Task { @MainActor in await autoFillCovers() } }
    }
}
