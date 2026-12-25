import SwiftUI
import Foundation

/// 导入书籍时按用户自定义的关键词清理书名：命中就从书名里删掉这些词和符号。
/// 只影响之后导入的书，不改书架里已有的书。
enum TitleClean {
    private static let key = "import.title.strip.v1"

    static var keywords: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set {
            var seen = Set<String>()
            let list = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .sorted { $0.count > $1.count }   // 长词先删，避免短词把长词拆坏
            UserDefaults.standard.set(list, forKey: key)
        }
    }

    /// 解析用户输入：每行一个，也支持逗号、顿号、分号分隔。
    static func parse(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: "\n\r,，、;；"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 从书名里删掉所有关键词；删完只剩空串或过短时保留原书名。
    static func apply(_ title: String) -> String {
        let words = keywords
        guard !words.isEmpty else { return title }
        var s = title
        for w in words {
            s = s.replacingOccurrences(of: w, with: "", options: [.caseInsensitive])
        }
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_－—–·|｜:：~～.。"))
        s = s.trimmingCharacters(in: trimSet)
        return s.count >= 1 ? s : title
    }
}

struct TitleCleanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = TitleClean.keywords.joined(separator: "\n")
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("书名清理").font(.system(size: 21, weight: .bold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32).background(Color.primary.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }.padding(.top, 24)
            Text("导入新书时，会从书名里删掉下面这些词和符号（每行一个，也可用逗号分隔）。只对之后导入的书生效，书架上已有的书不会被改名。").font(.footnote).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(8)
                .frame(minHeight: 150, maxHeight: 220)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 10) {
                Button { save() } label: {
                    Text("保存").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 42).background(Color.accentInk, in: Capsule())
                }.buttonStyle(.plain)
                Button { text = "" } label: {
                    Text("清空").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.primary)
                        .frame(width: 72, height: 42).background(Color.primary.opacity(0.07), in: Capsule())
                }.buttonStyle(.plain)
            }
            if saved { Text("已保存，之后导入的书生效").font(.footnote).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
        .onAppear { text = TitleClean.keywords.joined(separator: "\n") }
    }

    private func save() {
        TitleClean.keywords = TitleClean.parse(text)
        text = TitleClean.keywords.joined(separator: "\n")
        saved = true
    }
}
