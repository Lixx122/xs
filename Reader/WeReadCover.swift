import SwiftUI
import Security
import Foundation

// MARK: - API Key（只存本机钥匙串）

enum WeReadKey {
    private static let service = "com.yuedu.folio.mod.weread"
    private static let account = "api_key"
    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    private static let fallback = "cover.key.fallback"   // 钥匙串不可用（重签名/描述文件异常）时的本机兜底
    static func load() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let text = String(data: data, encoding: .utf8),
           !text.isEmpty { return text }
        let saved = (UserDefaults.standard.string(forKey: fallback) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? nil : saved
    }
    @discardableResult
    static func save(_ value: String) -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        SecItemDelete(base as CFDictionary)
        var query = base
        query[kSecValueData as String] = Data(clean.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(query as CFDictionary, nil) == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallback)
            return true
        }
        UserDefaults.standard.set(clean, forKey: fallback)
        return true
    }
    static func clear() {
        SecItemDelete(base as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallback)
    }
}

// MARK: - 数据模型

struct WeReadBook: Identifiable, Equatable {
    let bookId: String
    let title: String
    let author: String
    let cover: String
    let isbn: String
    let publisher: String
    var id: String { bookId }
}

struct WeReadCandidate: Identifiable, Equatable {
    let book: WeReadBook
    let score: Double
    let exact: Bool
    var id: String { book.bookId }
}

// MARK: - 微信读书 Agent 网关

enum WeReadAPI {
    static let gateway = URL(string: "https://i.weread.qq.com/api/agent/gateway")!
    static let skillVersion = "1.0.7"

    static func call(_ apiName: String, _ params: [String: Any], key: String) async throws -> [String: Any] {
        var body: [String: Any] = ["api_name": apiName, "skill_version": skillVersion]
        for (k, v) in params { body[k] = v }
        var request = URLRequest(url: gateway)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Issue("微信读书服务返回 \(http.statusCode)")
        }
        guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Issue("微信读书返回格式异常")
        }
        if let code = dict["errCode"], !(code is NSNull), "\(code)" != "0" {
            throw Issue("微信读书接口错误：\(dict["errMsg"] ?? code)")
        }
        return dict
    }

    private static func text(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func parse(_ dict: [String: Any], into books: inout [WeReadBook], seen: inout Set<String>) {
        for group in dict["results"] as? [[String: Any]] ?? [] {
            for item in group["books"] as? [[String: Any]] ?? [] {
                guard let info = item["bookInfo"] as? [String: Any] else { continue }
                let id = text(info["bookId"])
                guard !id.isEmpty, !seen.contains(id) else { continue }
                seen.insert(id)
                books.append(WeReadBook(bookId: id,
                                        title: text(info["title"]),
                                        author: text(info["author"]),
                                        cover: text(info["cover"]),
                                        isbn: "",
                                        publisher: ""))
            }
        }
    }

    /// 同时搜电子书（scope 10）和网文小说（scope 16）：起点等平台的网文在微信读书归在网文分类里。
    /// keyword 只用书名，别拼作者：实测拼作者会把相关度带偏。
    static func search(key: String, keyword: String) async throws -> [WeReadBook] {
        var books: [WeReadBook] = []
        var seen = Set<String>()
        var lastError: Error?
        for (index, scope) in [10, 16].enumerated() {
            if index > 0 { try? await Task.sleep(for: .milliseconds(300)) }
            do {
                let dict = try await call("/store/search", ["keyword": keyword, "scope": scope, "count": 10, "context": "本地书库匹配封面"], key: key)
                parse(dict, into: &books, seen: &seen)
            } catch {
                lastError = error
            }
        }
        if books.isEmpty, let lastError { throw lastError }
        return books
    }

    static func info(key: String, bookId: String) async throws -> WeReadBook {
        let dict = try await call("/book/info", ["bookId": bookId], key: key)
        return WeReadBook(bookId: bookId,
                          title: text(dict["title"]),
                          author: text(dict["author"]),
                          cover: text(dict["cover"]),
                          isbn: text(dict["isbn"]),
                          publisher: text(dict["publisher"]))
    }

    static func download(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString), !urlString.isEmpty else { throw Issue("封面地址无效") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("https://weread.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Issue("封面下载失败（\(http.statusCode)）")
        }
        guard data.count > 800 else { throw Issue("封面下载失败") }
        return data
    }
}

// MARK: - 匹配打分

enum CoverMatch {
    private static let noise = ["全集", "全本", "完结", "精校", "校对", "无删减", "完整版", "典藏版",
                                "修订版", "精装版", "收藏版", "合集", "套装", "上册", "中册", "下册",
                                "上部", "中部", "下部", "小说", "电子书", "下载"]

    /// 比较用归一化：先去括号注释（版本/册数），再走 App 自带的 normalizedTitle（全半角、繁简、去标点），最后去掉版本噪音词。
    static func norm(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "[（(\\[【][^）)\\]】]{0,16}[）)\\]】]", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "全[一二三四五六七八九十百\\d]+[册卷部]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "第[一二三四五六七八九十百\\d]+[部卷册集季]", with: "", options: .regularExpression)
        s = s.normalizedTitle
        for w in noise { s = s.replacingOccurrences(of: w, with: "") }
        return s
    }

    /// 作者归一化：去括号注释，多个作者只取第一个，去掉「作者 / 著 / 译」等角色词。
    static func authorNorm(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "[（(\\[【][^）)\\]】]{0,16}[）)\\]】]", with: " ", options: .regularExpression)
        for sep in ["/", "、", "，", ",", ";", "；", "&"] {
            if let r = s.range(of: sep), r.lowerBound > s.startIndex { s = String(s[..<r.lowerBound]) }
        }
        s = s.normalizedTitle
        for w in ["作者", "原著", "原作", "编著", "主编", "著", "编", "译"] { s = s.replacingOccurrences(of: w, with: "") }
        return s
    }

    /// 主标题：去掉冒号、破折号后的副标题，用来二次搜索。
    static func mainTitle(_ raw: String) -> String {
        var cut = raw.endIndex
        for sep in ["：", ":", "——", "—", " - ", " – "] {
            if let r = raw.range(of: sep), r.lowerBound < cut { cut = r.lowerBound }
        }
        let head = String(raw[..<cut]).trimmingCharacters(in: .whitespaces)
        return head.count >= 2 ? head : raw
    }

    static func dice(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard x.count >= 2, y.count >= 2 else { return a == b ? 1 : 0 }
        var counts: [String: Int] = [:]
        for i in 0..<(x.count - 1) { counts[String(Array(x[i...i + 1])), default: 0] += 1 }
        var hit = 0
        for i in 0..<(y.count - 1) {
            let k = String(Array(y[i...i + 1]))
            if let c = counts[k], c > 0 { counts[k] = c - 1; hit += 1 }
        }
        return 2.0 * Double(hit) / Double(x.count - 1 + y.count - 1)
    }

    static func titleSimilarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        if a.contains(b) || b.contains(a) {
            return 0.55 + 0.35 * Double(min(a.count, b.count)) / Double(max(a.count, b.count))
        }
        return 0.85 * dice(a, b)
    }

    static func authorSimilarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        if a.contains(b) || b.contains(a) { return 0.8 }
        return 0.9 * dice(a, b)
    }

    /// 精确 = 归一化书名完全相等 且（本地没有作者 或 作者相似度 ≥ 0.8）。同分时保持书城返回顺序。
    static func rank(_ candidates: [WeReadBook], title: String, author: String) -> [WeReadCandidate] {
        let lt = norm(title), la = authorNorm(author)
        var scored: [(Int, WeReadCandidate)] = []
        for (i, c) in candidates.enumerated() {
            let ct = norm(c.title), ca = authorNorm(c.author)
            let ts = titleSimilarity(lt, ct)
            let asim = authorSimilarity(la, ca)
            let total: Double
            if !la.isEmpty && !ca.isEmpty { total = 0.72 * ts + 0.28 * asim }
            else if !la.isEmpty { total = 0.72 * ts + 0.28 * 0.35 }
            else { total = 0.9 * ts }
            let exact = ts >= 1.0 && (la.isEmpty || asim >= 0.8)
            scored.append((i, WeReadCandidate(book: c, score: total, exact: exact)))
        }
        scored.sort { a, b in
            if a.1.exact != b.1.exact { return a.1.exact }
            if abs(a.1.score - b.1.score) > 0.0001 { return a.1.score > b.1.score }
            return a.0 < b.0
        }
        return scored.map { $0.1 }
    }
}

// MARK: - 待确认状态 / 跳过名单

enum CoverSkip {
    private static let key = "cover.skip.v1"
    static func ids() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func add(_ id: String) {
        var s = ids(); s.insert(id); UserDefaults.standard.set(Array(s), forKey: key)
    }
    static func remove(_ id: String) {
        var s = ids(); s.remove(id); UserDefaults.standard.set(Array(s), forKey: key)
    }
}

/// 已经自动尝试过的书（避免每次启动重复请求；手动按钮 force 可重试）。
enum CoverTried {
    private static let key = "cover.tried.v1"
    static func ids() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func add(_ id: String) {
        var s = ids(); s.insert(id); UserDefaults.standard.set(Array(s), forKey: key)
    }
    static func reset() { UserDefaults.standard.removeObject(forKey: key) }
}

/// 自动加载门槛（百分比）。100 = 仅完全匹配；低于 100 时，匹配度达到门槛的候选直接写入。
enum CoverAuto {
    private static let key = "cover.auto.threshold"
    static let options: [Int] = [100, 90, 85, 80, 75, 70]
    static var threshold: Int {
        get {
            guard let v = UserDefaults.standard.object(forKey: key) as? Int else { return 100 }
            return options.contains(v) ? v : 100
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func label(_ value: Int) -> String { value >= 100 ? "仅完全匹配" : "匹配度 ≥ \(value)%" }
}

@MainActor
enum CoverFill {
    enum Status { case pending, notFound, failed }
    struct Report {
        var filled = 0, pending = 0, notFound = 0, failed = 0
        var summary: String {
            if filled + pending + notFound + failed == 0 { return "" }
            return "已补 \(filled) 本 · 待确认 \(pending) 本 · 未找到 \(notFound) 本" + (failed > 0 ? " · 失败 \(failed) 本" : "")
        }
    }
    static var running = false
    static var statuses: [String: Status] = [:]
    static func statusText(for id: String) -> String {
        if CoverSkip.ids().contains(id) { return "已跳过" }
        switch statuses[id] {
        case .pending?: return "待确认"
        case .notFound?: return "未找到"
        case .failed?: return "上次失败"
        case nil: return "未匹配"
        }
    }
}

// MARK: - 书库侧逻辑

extension Library {
    /// 封面文件名写回书架、当前阅读、详情页三处状态（originalCover 不动，恢复原封面仍可用）。
    func setCoverFile(_ file: String?, for bookID: String) {
        if let i = state.books.firstIndex(where: { $0.id == bookID }) { state.books[i].coverFile = file }
        if current?.id == bookID { current?.coverFile = file }
        if details?.id == bookID { details?.coverFile = file }
    }

    /// 下载封面 → 900px JPEG → 存入书库目录，返回文件名。
    func storeWeReadCover(url: String) async throws -> String {
        let data = try await WeReadAPI.download(url)
        let jpeg = try await Disk.coverJPEG(data)
        return try Disk.saveCover(jpeg)
    }

    /// 自动匹配：书名 + 作者对得上（或匹配度达到门槛）就写入封面，其余只记录状态，绝不乱猜。
    /// ids 为 nil 时处理书架上所有缺封面的书；没有 Key 时静默跳过。
    /// force 为 false 时跳过之前已尝试过的书；force 为 true 全部重试。
    @discardableResult
    func autoFillCovers(only ids: Set<String>? = nil, force: Bool = false) async -> CoverFill.Report {
        var report = CoverFill.Report()
        guard !CoverFill.running, let key = WeReadKey.load() else { return report }
        CoverFill.running = true
        defer { CoverFill.running = false }
        let skip = CoverSkip.ids()
        let tried = CoverTried.ids()
        let threshold = CoverAuto.threshold
        let targets = state.books.filter { b in
            b.coverFile == nil && !skip.contains(b.id) && !CoverMatch.norm(b.title).isEmpty
                && (ids == nil || ids!.contains(b.id)) && (force || !tried.contains(b.id))
        }
        for (i, book) in targets.enumerated() {
            if Task.isCancelled { break }
            do {
                var found = try await WeReadAPI.search(key: key, keyword: book.title.clean)
                var ranked = CoverMatch.rank(found, title: book.title, author: book.author)
                // 第一轮没达标：去掉副标题（冒号/破折号之后）用主标题再搜一次
                if !ranked.contains(where: { qualifies($0, threshold) }) {
                    let main = CoverMatch.mainTitle(book.title)
                    if CoverMatch.norm(main) != CoverMatch.norm(book.title) {
                        try? await Task.sleep(for: .milliseconds(300))
                        if let more = try? await WeReadAPI.search(key: key, keyword: main) {
                            found = mergeBooks(found, more)
                            ranked = CoverMatch.rank(found, title: book.title, author: book.author)
                        }
                    }
                }
                if let best = ranked.first(where: { qualifies($0, threshold) }) {
                    var url = best.book.cover
                    if let info = try? await WeReadAPI.info(key: key, bookId: best.book.bookId), !info.cover.isEmpty { url = info.cover }
                    if !url.isEmpty {
                        let file = try await storeWeReadCover(url: url)
                        setCoverFile(file, for: book.id)
                        CoverFill.statuses[book.id] = nil
                        CoverTried.add(book.id)
                        report.filled += 1
                    } else {
                        CoverFill.statuses[book.id] = .failed
                        report.failed += 1
                    }
                } else if ranked.isEmpty {
                    CoverFill.statuses[book.id] = .notFound
                    CoverTried.add(book.id)
                    report.notFound += 1
                } else {
                    CoverFill.statuses[book.id] = .pending
                    CoverTried.add(book.id)
                    report.pending += 1
                }
            } catch {
                CoverFill.statuses[book.id] = .failed
                report.failed += 1
            }
            if i < targets.count - 1 { try? await Task.sleep(for: .milliseconds(600)) }
        }
        return report
    }

    private func qualifies(_ c: WeReadCandidate, _ threshold: Int) -> Bool {
        c.exact || (threshold < 100 && c.score * 100 >= Double(threshold))
    }

    private func mergeBooks(_ a: [WeReadBook], _ b: [WeReadBook]) -> [WeReadBook] {
        var seen = Set(a.map { $0.bookId })
        var out = a
        for x in b where !seen.contains(x.bookId) { seen.insert(x.bookId); out.append(x) }
        return out
    }
}

// MARK: - 手动选封面（候选面板）

struct WeReadCoverPicker: View {
    let title: String
    let author: String
    var onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var keyword: String
    @State private var candidates: [WeReadCandidate] = []
    @State private var searching = false
    @State private var message = ""
    @State private var busyID: String?
    @State private var key = WeReadKey.load() ?? ""
    @State private var keyDraft = ""

    init(title: String, author: String, onPick: @escaping (String) -> Void) {
        self.title = title
        self.author = author
        self.onPick = onPick
        _keyword = State(initialValue: title.clean)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("微信读书封面").font(.system(size: 21, weight: .bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color.primary.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }.padding(.top, 24)
            if key.isEmpty {
                keyForm
            } else {
                searchBar
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(candidates) { c in row(c) }
                    }.padding(.bottom, 12)
                }
                if candidates.isEmpty && !searching && message.isEmpty {
                    Text("没有搜到。可以改一下搜索词，比如去掉副标题、卷号或系列名。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
        .onAppear {
            if !key.isEmpty && candidates.isEmpty {
                Task { @MainActor in await runSearch() }
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("书名", text: $keyword)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { @MainActor in await runSearch() } }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.primary.opacity(0.06), in: Capsule())
            Button { Task { @MainActor in await runSearch() } } label: {
                if searching {
                    ProgressView().controlSize(.small).frame(width: 52, height: 36)
                } else {
                    Text("搜索").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 52, height: 36)
                }
            }
            .buttonStyle(.plain)
            .background(Color.accentInk, in: Capsule())
            .disabled(searching)
        }
    }

    private var keyForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("需要微信读书 API Key").font(.system(size: 15, weight: .semibold))
            Text("到 weread.qq.com/r/weread-skills 扫码登录，复制 wrk- 开头的 Key。只保存在本机钥匙串，不上传。").font(.footnote).foregroundStyle(.secondary)
            SecureField("wrk-...", text: $keyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            Button { saveKey() } label: {
                Text("保存").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44).background(Color.accentInk, in: Capsule())
            }.buttonStyle(.plain)
        }
    }

    private func saveKey() {
        if WeReadKey.save(keyDraft) {
            key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            keyDraft = ""
            Task { @MainActor in await runSearch() }
        } else {
            message = "Key 不能为空"
        }
    }

    private func row(_ c: WeReadCandidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: URL(string: c.book.cover)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.primary.opacity(0.08)
            }
            .frame(width: 52, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(c.book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(c.book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(c.exact ? "完全匹配" : "相似 \(Int((c.score * 100).rounded()))%")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(c.exact ? Color.accentInk : Color.secondary)
                if busyID == c.book.bookId { ProgressView().controlSize(.small) }
            }
            Spacer(minLength: 4)
            Button { Task { @MainActor in await use(c) } } label: {
                Text("用这张").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.accentInk, in: Capsule())
            }.buttonStyle(.plain).disabled(busyID != nil)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
    }

    private func runSearch() async {
        guard let k = WeReadKey.load() else { key = ""; return }
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { message = "先输入书名"; return }
        searching = true
        message = ""
        defer { searching = false }
        do {
            let found = try await WeReadAPI.search(key: k, keyword: word)
            // 改过搜索词就不再拿原书名/作者打分，避免误导。
            let authorForRank = word == title.clean ? author : ""
            candidates = CoverMatch.rank(found, title: word, author: authorForRank)
            if candidates.isEmpty { message = "微信读书书城没有搜到「\(word)」" }
        } catch {
            candidates = []
            message = error.localizedDescription
        }
    }

    private func use(_ c: WeReadCandidate) async {
        guard let k = WeReadKey.load(), busyID == nil else { return }
        busyID = c.book.bookId
        defer { busyID = nil }
        do {
            var url = c.book.cover
            if let info = try? await WeReadAPI.info(key: k, bookId: c.book.bookId), !info.cover.isEmpty { url = info.cover }
            let data = try await WeReadAPI.download(url)
            let jpeg = try await Disk.coverJPEG(data)
            let file = try Disk.saveCover(jpeg)
            onPick(file)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - 封面补全（书架设置入口：批量精确匹配 + 缺封面列表）

struct CoverFixSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var key = WeReadKey.load() ?? ""
    @State private var keyDraft = ""
    @State private var editingKey = false
    @State private var running = false
    @State private var summary = ""
    @State private var threshold = CoverAuto.threshold
    @State private var picker: Book?

    private var missing: [Book] { library.state.books.filter { $0.coverFile == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("封面补全").font(.system(size: 21, weight: .bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color.primary.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }.padding(.top, 24).padding(.bottom, 6)
            if key.isEmpty || editingKey {
                keyForm
            } else {
                autoSection
                missingList
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
        .sheet(item: $picker) { b in
            WeReadCoverPicker(title: b.title, author: b.author) { file in
                library.setCoverFile(file, for: b.id)
                summary = "已为《\(b.title)》设置封面"
            }
        }
    }

    private var keyForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(key.isEmpty ? "需要微信读书 API Key" : "更换 API Key").font(.system(size: 15, weight: .semibold))
            Text("到 weread.qq.com/r/weread-skills 扫码登录，复制 wrk- 开头的 Key。只保存在本机钥匙串，不上传。").font(.footnote).foregroundStyle(.secondary)
            SecureField("wrk-...", text: $keyDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                Button { saveKey() } label: {
                    Text("保存").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 42).background(Color.accentInk, in: Capsule())
                }.buttonStyle(.plain)
                if !key.isEmpty {
                    Button { editingKey = false; keyDraft = "" } label: {
                        Text("取消").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.primary)
                            .frame(width: 72, height: 42).background(Color.primary.opacity(0.07), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            if !summary.isEmpty { Text(summary).font(.footnote).foregroundStyle(.secondary) }
        }.padding(.top, 6)
    }

    private func saveKey() {
        if WeReadKey.save(keyDraft) {
            key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            keyDraft = ""
            editingKey = false
            summary = ""
            Task { @MainActor in await runAuto() }
        } else {
            summary = "Key 不能为空"
        }
    }

    private var autoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自动加载门槛").font(.system(size: 14, weight: .medium))
                Spacer()
                Picker("自动加载门槛", selection: $threshold) {
                    ForEach(CoverAuto.options, id: \.self) { v in Text(CoverAuto.label(v)).tag(v) }
                }.labelsHidden().disabled(running)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            Button { Task { @MainActor in await runAuto() } } label: {
                HStack(spacing: 8) {
                    if running { ProgressView().controlSize(.small) }
                    Text(running ? "正在匹配…" : (missing.isEmpty ? "所有书都有封面了" : (threshold >= 100 ? "自动精确匹配（缺 \(missing.count) 本）" : "按 ≥\(threshold)% 自动匹配（缺 \(missing.count) 本）")))
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(running || missing.isEmpty ? Color.secondary : Color.white)
            .background(running || missing.isEmpty ? Color.primary.opacity(0.07) : Color.accentInk, in: Capsule())
            .disabled(running || missing.isEmpty)
            if !summary.isEmpty { Text(summary).font(.footnote).foregroundStyle(.secondary) }
            Text(threshold >= 100
                 ? "只自动写入书名、作者都完全对得上的封面；其余列在下面，点一本手动挑。"
                 : "匹配度 ≥ \(threshold)% 的候选会直接写入（同分取书城排序第一）。门槛越低越容易配错，写入前可先在书籍详情里预览效果；不合适的在下面手动改。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if !running {
                Button("更换 API Key") { keyDraft = ""; summary = ""; editingKey = true }
                    .font(.footnote).buttonStyle(.plain).foregroundStyle(Color.accentInk)
            }
        }
        .padding(.vertical, 8)
        .onChange(of: threshold) { _, value in CoverAuto.threshold = value }
    }

    private var missingList: some View {
        let list = missing
        return VStack(alignment: .leading, spacing: 8) {
            if !list.isEmpty {
                Text("缺封面的书（\(list.count)）").font(.system(size: 15, weight: .semibold)).padding(.top, 6)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(list) { b in
                            Button { picker = b } label: {
                                HStack(spacing: 12) {
                                    Cover(book: b).frame(width: 38)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(b.title).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(Color.primary)
                                        Text(b.author.isEmpty ? "未知作者" : b.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(CoverFill.statusText(for: b.id)).font(.caption).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                                .padding(.vertical, 6).padding(.horizontal, 10)
                            }
                            .buttonStyle(.plain)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                            .contextMenu {
                                if CoverSkip.ids().contains(b.id) {
                                    Button("恢复自动匹配") { CoverSkip.remove(b.id) }
                                } else {
                                    Button("跳过这本书") { CoverSkip.add(b.id) }
                                }
                            }
                        }
                    }.padding(.bottom, 12)
                }
            }
        }
    }

    private func runAuto() async {
        guard !running else { return }
        running = true
        let report = await library.autoFillCovers(force: true)
        running = false
        summary = report.summary
    }
}
