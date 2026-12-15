import SwiftUI

// A lightweight snapshot keeps a prize independent of library membership and reading progress.
struct Prize:Codable,Identifiable {
    var id:String
    var title:String
    var author:String
    var art:Int
    var file:String?
    var citation=""
    init(_ book:Book) {
        id=book.id;title=book.title;author=book.author;art=book.art
        file=book.coverFile
    }
    func sameWork(_ other:Prize)->Bool {
        id==other.id || (title.normalizedTitle==other.title.normalizedTitle && author.normalizedTitle==other.author.normalizedTitle)
    }
}
struct PrizeGroup:Identifiable,Codable {
    var id=UUID().uuidString
    var name:String
    var limit=3
    var entries:[Int:Prize]=[:]
    static var overall:PrizeGroup { PrizeGroup(id:"overall",name:"总榜") }
    mutating func exchange(_ a:Int,_ b:Int) {
        let old=entries[a]
        entries[a]=entries[b];entries[b]=old
    }
}
private struct Medal:View {
    let rank:Int
    @Environment(\.colorScheme) var scheme
    var body:some View {
        let colors=scheme == .dark ? [0xF1CD79,0xC3D3E3,0xEBAD88]:[0xA87118,0x667C92,0xAC623A]
        ZStack {
            if rank<=3 {
                Image(systemName:"laurel.leading").offset(x:-19)
                Image(systemName:"laurel.trailing").offset(x:19)
            }
            Text(String(rank)).font(.system(size:rank<=3 ? 22:18,weight:.semibold,design:.serif))
        }.font(.system(size:32,weight:.regular))
         .foregroundStyle(rank<=3 ? Color(hex:colors[rank-1]):Color.secondary)
         .frame(width:58,height:46).accessibilityLabel("第\(rank)名")
    }
}
private struct PrizeCover:View {
    @Environment(Library.self) var library
    let prize:Prize
    let width:CGFloat
    var body:some View {
        let saved=library.state.books.first { $0.id==prize.id }
        let book=saved ?? Book(id:prize.id,title:prize.title,author:prize.author,art:prize.art,coverFile:prize.file)
        Group {
            Cover(book:book)
        }.frame(width:width,height:width*1.44).clipShape(RoundedRectangle(cornerRadius:5))
            .shadow(color:.black.opacity(0.15),radius:6,y:5)
    }
}
struct Awards:View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Library.self) private var library
    @State private var selected=""
    @State private var edit:PrizeGroup?
    @State private var rank:Int?
    @State private var deleting=false
    @State private var moving:Int?
    private var groups:[PrizeGroup] { library.state.awards ?? [.overall] }
    private var group:PrizeGroup? { groups.first { $0.id==selected } ?? groups.first }
    private func commit(_ value:PrizeGroup) {
        var items=groups
        if let i=items.firstIndex(where:{$0.id==value.id}) { items[i]=value }
        else { items.append(value) }
        library.state.awards=items;selected=value.id
    }
    private func create() { edit=PrizeGroup(name:"") }
    var body:some View {
        VStack(spacing:12) {
            HStack {
                Text("奖项").font(.system(size:30,weight:.bold))
                Spacer()
                Button(action:create) { Image(systemName:"plus").frame(width:44,height:44) }
                    .crystal(Circle(),press:true).accessibilityLabel("新增奖项")
            }.font(.title3).padding(.horizontal,22)
            if let group {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:8) {
                            ForEach(groups) { item in
                                Button { selected=item.id } label:{
                                    Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                        .padding(.horizontal,17).frame(height:39)
                                        .background(item.id==group.id ? Color.primary.opacity(0.11):Color.clear,in:Capsule())
                                }.crystal(Capsule(),press:true).id(item.id)
                            }
                        }.padding(.horizontal,22).padding(.vertical,4)
                    }.onChange(of:selected) { _,id in withAnimation { scroll.scrollTo(id,anchor:.center) } }
                }
                ScrollView {
                    VStack(spacing:14) {
                        HStack {
                            Text("\(group.entries.count) / \(group.limit) 席").font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Button("编辑名称与名额",systemImage:"slider.horizontal.3") { edit=group }
                                Button("删除分组",systemImage:"trash",role:.destructive) { deleting=true }
                            } label:{ Label("管理",systemImage:"slider.horizontal.3").font(.subheadline).frame(minHeight:38) }
                        }
                        ForEach(1...group.limit,id:\.self) { place in card(group,place) }
                    }.padding(.horizontal,20).padding(.bottom,110)
                }.id(group.id)
            } else {
                ContentUnavailableView { Label("我的读书奖",systemImage:"trophy") }
                    description:{ Text("创建一份榜单，写下你想颁给每本书的奖。") }
                    actions:{ Button("新增奖项",action:create).buttonStyle(.bordered) }
            }
        }.buttonStyle(.plain).foregroundStyle(.primary)
        .background(LinearGradient(colors:[Color(hex:0xDAB971).opacity(0.14),.clear],startPoint:.topLeading,endPoint:.center).ignoresSafeArea())
        .background(Color(hex:scheme == .dark ? 0x111317:0xFAFAFA).ignoresSafeArea())
        .sheet(item:$edit) { draft in
            PrizeSettings(value:draft,others:groups.filter{$0.id != draft.id},save:commit)
        }
        .sheet(isPresented:Binding(get:{rank != nil},set:{if !$0 {rank=nil}})) {
            if let rank,let group {
                PrizeEditor(group:group,rank:rank,save:commit)
            }
        }
        .confirmationDialog("删除这个分组和全部颁奖词？",isPresented:$deleting,titleVisibility:.visible) {
            Button("删除分组",role:.destructive) {
                let id=group?.id
                library.state.awards=groups.filter { $0.id != id };selected=""
            }
        }
        .confirmationDialog("调整名次，已占用的名次会交换",isPresented:Binding(get:{moving != nil},set:{if !$0 {moving=nil}}),titleVisibility:.visible,presenting:moving) { from in
            if let group {
                ForEach(1...group.limit,id:\.self) { to in
                    if to != from {
                        Button("第 \(to) 名  "+(group.entries[to]?.title ?? "空缺")) {
                            var value=group;value.exchange(from,to);commit(value)
                        }
                    }
                }
            }
        }
    }
    private func card(_ group:PrizeGroup,_ place:Int)->some View {
        let prize=group.entries[place]
        return VStack(alignment:.leading,spacing:0) {
            Button { rank=place } label:{
                HStack(spacing:12) {
                    Medal(rank:place)
                    if let prize {
                        PrizeCover(prize:prize,width:place==1 ? 72:52)
                        VStack(alignment:.leading,spacing:6) {
                            Text(prize.title).font(.system(size:18,weight:.semibold,design:.serif)).lineLimit(3)
                            Text(prize.author.isEmpty ? "作者未知":prize.author).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("选择获奖书籍").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    Image(systemName:prize==nil ? "plus":"pencil").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            if let prize {
                Divider().padding(.vertical,14)
                HStack {
                    Text("颁奖词").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if group.limit>1 {
                        Button("调整名次") { moving=place }.font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button { rank=place } label:{
                    Text(prize.citation.isEmpty ? "写下获奖理由…":prize.citation)
                        .font(.system(size:15,design:.serif)).lineSpacing(6)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,8)
                }
            }
        }.padding(16).modifier(RankFinish(place:place))
    }
}

private struct PrizeSettings:View {
    @Environment(\.dismiss) private var dismiss
    @State var value:PrizeGroup
    let others:[PrizeGroup]
    let save:(PrizeGroup)->Void
    var body:some View {
        NavigationStack {
            Form {
                TextField("奖项名称，如仙侠榜、年度总奖",text:$value.name)
                Stepper("名额  \(value.limit) / 10",value:$value.limit,in:1...10)
                if others.contains(where:{$0.name==value.name.clean}) { Text("名称已使用，请换一个名称。") }
                if value.limit < (value.entries.keys.max() ?? 0) { Text("请先移走或清空超出名额的获奖书籍。") }
            }.navigationTitle("奖项设置")
             .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { value.name=value.name.clean;save(value);dismiss() }
                        .disabled(value.name.clean.isEmpty || value.limit < (value.entries.keys.max() ?? 0) || others.contains(where:{$0.name==value.name.clean}))
                }
            }
        }.presentationDetents([.medium])
    }
}

private struct PrizeEditor:View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let group:PrizeGroup
    let rank:Int
    let save:(PrizeGroup)->Void
    @State private var selected:Prize?
    @State private var citation=""
    @State private var scope=0
    @State private var keyword=""
    @State private var confirming=false
    init(group:PrizeGroup,rank:Int,save:@escaping (PrizeGroup)->Void) {
        self.group=group;self.rank=rank;self.save=save
        _selected=State(initialValue:group.entries[rank])
        _citation=State(initialValue:group.entries[rank]?.citation ?? "")
    }
    private var local:[Prize] {
        var items=library.state.books.map(Prize.init)
        if scope==1 {
            let books=Dictionary(library.state.books.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
            var seen=Set<String>()
            items=library.history.days.reversed().compactMap { day in
                guard seen.insert(day.bookID).inserted else { return nil }
                return Prize(books[day.bookID] ?? Book(id:day.bookID,title:day.title,author:day.author,art:day.art,coverFile:day.coverFile))
            }
            items += library.state.books.filter { $0.progress != nil && !seen.contains($0.id) }.map(Prize.init)
        }
        return items.filter { keyword.clean.isEmpty || ($0.title+$0.author).localizedCaseInsensitiveContains(keyword.clean) }
    }
    private func duplicate(_ book:Prize)->Bool {
        group.entries.contains { $0.key != rank && $0.value.sameWork(book) }
    }
    var body:some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:14) {
                        Color.clear.frame(height:1).id("top")
                        if let selected {
                            HStack {
                                PrizeCover(prize:selected,width:56)
                                VStack(alignment:.leading,spacing:5) {
                                    Text(selected.title).font(.headline)
                                    Text(selected.author).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Medal(rank:rank)
                            }
                            Text("颁奖词与获奖理由").font(.subheadline.weight(.medium)).frame(maxWidth:.infinity,alignment:.leading)
                            TextEditor(text:$citation).scrollContentBackground(.hidden).frame(minHeight:104)
                                .padding(10).background(.thinMaterial,in:RoundedRectangle(cornerRadius:16))
                            if duplicate(selected) { Text("本组已有这本书，请在榜单上调整名次。").font(.footnote) }
                        }
                        Picker("选书",selection:$scope) {
                            Text("书架").tag(0);Text("读过").tag(1)
                        }.pickerStyle(.segmented)
                        HStack {
                            TextField("筛选书名或作者",text:$keyword)
                        }.padding(.horizontal,16).frame(height:46).crystal(Capsule())
                            let items=local
                            if items.isEmpty { Text("这里还没有匹配的书籍").foregroundStyle(.secondary) }
                            ForEach(items) { book in option(book,proxy:proxy) }
                        if group.entries[rank] != nil {
                            Button("清空此名次",role:.destructive) { confirming=true }.padding()
                        }
                    }.padding(.horizontal,20).padding(.bottom,40)
                }.scrollDismissesKeyboard(.interactively)
            }.navigationTitle("\(group.name) · 第 \(rank) 名")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        guard var book=selected,!duplicate(book) else { return }
                        book.citation=citation.clean
                        var value=group;value.entries[rank]=book;save(value);dismiss()
                    }.disabled(selected.map(duplicate) ?? true)
                }
            }
        }
        .confirmationDialog("清空此名次和颁奖词？",isPresented:$confirming,titleVisibility:.visible) {
            Button("清空",role:.destructive) { var value=group;value.entries[rank]=nil;save(value);dismiss() }
        }
        .onChange(of:scope) { _,_ in keyword="" }
    }
    private func option(_ book:Prize,proxy:ScrollViewProxy)->some View {
        Button {
            if selected?.id != book.id { citation=group.entries[rank]?.id==book.id ? group.entries[rank]?.citation ?? "":"" }
            selected=book
            withAnimation { proxy.scrollTo("top",anchor:.top) }
        } label:{
            HStack(spacing:14) {
                PrizeCover(prize:book,width:46)
                VStack(alignment:.leading,spacing:5) {
                    Text(book.title).font(.headline)
                    Text(book.author).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected?.id==book.id { Image(systemName:"checkmark.circle.fill") }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}


struct BookHonor:Identifiable {
    let id:String
    let name:String
    let rank:Int
    let citation:String
    static func list(_ book:Book,in groups:[PrizeGroup]?)->[BookHonor] {
        guard let groups,!groups.isEmpty else { return [] }
        let key=Prize(book)
        var result=[BookHonor]()
        for g in groups {
            if let slot=g.entries.first(where:{$0.value.id==book.id || $0.value.sameWork(key)}) {
                result.append(BookHonor(id:g.id,name:g.name,rank:slot.key,citation:slot.value.citation))
            }
        }
        return result.sorted { $0.rank < $1.rank }
    }
    var color:Color {
        switch rank {
        case 1: return Color(hex:0xB57B1C)
        case 2: return Color(hex:0x7186A0)
        case 3: return Color(hex:0xB26C43)
        default: return .secondary
        }
    }
}
struct ShelfHonor:View {
    let awards:[BookHonor]
    var body:some View {
        if let first=awards.first {
            let quote=first.citation.trimmingCharacters(in:.whitespacesAndNewlines)
            VStack(spacing:7) {
                HStack(spacing:5) {
                    Image(systemName:"trophy.fill").foregroundStyle(first.color)
                    Text(first.name).lineLimit(1)
                    Text("第\(first.rank)名").fixedSize()
                    if awards.count>1 { Text("+\(awards.count-1)").foregroundStyle(.secondary).fixedSize() }
                }.font(.system(size:13,weight:.medium))
                if !quote.isEmpty {
                    HStack(spacing:0) {
                        Text("“").fixedSize()
                        Text(quote).lineLimit(1)
                        Text("”").fixedSize()
                    }.font(.system(size:14,design:.serif)).foregroundStyle(Color.primary.opacity(0.74))
                }
            }.padding(.horizontal,32).contentShape(Rectangle())
        }
    }
}
struct HonorDetails:View {
    let awards:[BookHonor]
    var body:some View {
        ForEach(awards) { item in
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Image(systemName:"trophy.fill").foregroundStyle(item.color)
                    Text(item.name).fontWeight(.semibold)
                    Spacer()
                    Text("第 \(item.rank) 名")
                }.font(.subheadline)
                if !item.citation.isEmpty { Text(item.citation).font(.system(size:16,design:.serif)).lineSpacing(5).fixedSize(horizontal:false,vertical:true) }
            }.padding(16).background(item.color.opacity(0.09),in:RoundedRectangle(cornerRadius:18))
        }
    }
}
private struct RankFinish:ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let place:Int
    func body(content:Content)->some View {
        let shape=RoundedRectangle(cornerRadius:24,style:.continuous)
        let podium=place<=3
        let dark=scheme == .dark
        let tones=dark ? [0x4C3921,0x303D4D,0x4A3026]:[0xF8E3AB,0xD6E1EF,0xEFC9AF]
        let ends=dark ? [0x2C251D,0x222931,0x2D211E]:[0xFFF9EA,0xF7FAFE,0xFFF5ED]
        let plain=dark ? 0x202225:0xFFFFFF
        let start=Color(hex:podium ? tones[place-1]:plain)
        let end=Color(hex:podium ? ends[place-1]:plain)
        content.background {
            shape.fill(LinearGradient(colors:[start,end],startPoint:.topLeading,endPoint:.bottomTrailing))
                .overlay { if podium {
                    shape.fill(LinearGradient(colors:[.clear,.white.opacity(dark ? 0.05:0.38),.clear],startPoint:.top,endPoint:.bottomTrailing))
                    shape.strokeBorder(.white.opacity(dark ? 0.12:0.8),lineWidth:1)
                } }
                .shadow(color:.black.opacity(0.055),radius:11,y:4)
        }
    }
}
