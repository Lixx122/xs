import Foundation

struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ text:String) { errorDescription = text }
}
extension String {
    var clean: String { trimmingCharacters(in:.whitespacesAndNewlines) }
}
struct Chapter: Codable {
    var title: String
    var text: String = ""
    var start:Int?
    var length:Int?
}
extension String {
    var normalizedTitle:String {
        let plain = self.clean.replacingOccurrences(of:"(?i)[（\\[【(](?:完本|完结|精校版|完整版|全文阅读|无删减|连载中|小说|正版)[）\\]】)]$",with:"",options:.regularExpression)
        let folded = plain.folding(options:[.widthInsensitive,.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"zh_CN"))
        let simplified = folded.applyingTransform(StringTransform("Traditional-Simplified"),reverse:false) ?? folded
        return simplified.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
import ImageIO
import JavaScriptCore
import CryptoKit
import zlib

// Central-directory sizes let us bound decompression before allocating. No path is extracted.
private struct BookArchive {
    let data:Data
    struct Item { let offset:Int, size:Int, length:Int, method:Int, crc:UInt32 }
    private var items=[String:Item]()
    var names:[String] { Array(items.keys) }
    static let bad=Issue("压缩文档损坏、已加密或格式不支持")
    init(_ bytes:Data) throws {
        data=bytes
        guard bytes.count>=22 else { throw Self.bad }
        let end=bytes.count-22
        guard let e=stride(from:end,through:max(0,end-65535),by:-1).first(where:{
            bytes.le32($0)==0x06054b50 && $0+bytes.le16($0+20)==end
        }) else { throw Self.bad }
        let count=bytes.le16(e+10)
        var p=bytes.le32(e+16)
        guard count<=10000, p+bytes.le32(e+12)<=e else { throw Self.bad }
        for _ in 0..<count {
            guard p+46<=e,bytes.le32(p)==0x02014b50,bytes.le16(p+8)&1==0 else { throw Self.bad }
            let len=bytes.le16(p+28), next=p+46+len+bytes.le16(p+30)+bytes.le16(p+32)
            let local=bytes.le32(p+42)
            guard next<=e,local+30<=e,bytes.le32(local)==0x04034b50 else { throw Self.bad }
            let key=String(decoding:bytes[p+46..<p+46+len],as:UTF8.self)
            let offset=local+30+bytes.le16(local+26)+bytes.le16(local+28)
            let size=bytes.le32(p+20),length=bytes.le32(p+24)
            guard offset+size<=e,items[key]==nil else { throw Self.bad }
            if !key.hasSuffix("/") && !key.hasPrefix("__MACOSX/") {
                items[key]=Item(offset:offset,size:size,length:length,method:bytes.le16(p+10),crc:UInt32(bytes.le32(p+16)))
            }
            p=next
        }
    }
    func read(_ name:String,limit:Int) throws -> Data {
        guard let i=items[name],i.length<=limit else { throw Issue("文件缺失或解压后超过大小限制") }
        let output:Data
        if i.method==0 && i.size==i.length {
            output=data.subdata(in:i.offset..<i.offset+i.size)
        } else if i.method==8 {
            var bytes=Data(count:i.length+1)
            try data.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
                try bytes.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) in
                    var z=z_stream()
                    guard inflateInit2_(&z,-MAX_WBITS,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else { throw Self.bad }
                    defer { inflateEnd(&z) }
                    z.next_in=UnsafeMutablePointer(mutating:input.bindMemory(to:UInt8.self).baseAddress!.advanced(by:i.offset))
                    z.avail_in=UInt32(i.size)
                    z.next_out=out.bindMemory(to:UInt8.self).baseAddress!
                    z.avail_out=UInt32(out.count)
                    guard inflate(&z,Z_FINISH)==Z_STREAM_END, z.total_out==i.length else { throw Self.bad }
                }
            }
            bytes.removeLast()
            output=bytes
        } else { throw Self.bad }
        let sum=output.withUnsafeBytes { crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,UInt32($0.count)) }
        guard sum==i.crc else { throw Self.bad }
        return output
    }
}
private extension Data {
    func le16(_ n:Int)->Int { Int(self[n]) | Int(self[n+1])<<8 }
    func le32(_ n:Int)->Int { le16(n) | le16(n+2)<<16 }
}

enum LocalFile {
    static let images:Set<String>=["jpg","jpeg","png","gif","bmp","webp"]
    static let archives:Set<String>=["epub","epubd","equb","zip","fbz","odt","ods","odp","ott","docx","docm","dotx","pptx","pptm","ppsx","xlsx","xlsm","cbz"]
    static let textParts:Set<String>=["xml","rels","svg","opf","xhtml","html","xht","htm","txt","fb2","md","markdown"]
    static func file(_ url:URL,limit:Int=20_000_000) throws -> Data {
        guard url.isFileURL else { throw Issue("请选择本地文件") }
        let access=url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size<=limit else { throw Issue("文件超过 \(limit/1_000_000) MB") }
        return try Data(contentsOf:url,options:.mappedIfSafe)
    }
    static func decode(_ data:Data)throws -> String {
        if data.starts(with:[0xff,0xfe]) || data.starts(with:[0xfe,0xff]),let t=String(data:data,encoding:.utf16) { return t }
        let gb=String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let t=String(data:data,encoding:.utf8) ?? String(data:data,encoding:gb) else { throw Issue("无法解码，请使用 UTF-8、UTF-16 或 GB18030") }
        return t
    }
    static func body(_ book:Book,_ chapter:Chapter)throws -> String {
        guard let start=chapter.start,let length=chapter.length else { return chapter.text }
        guard start>=0,(1...200000).contains(length),UUID(uuidString:book.dataID) != nil else { throw Issue("无效的章节") }
        let handle=try FileHandle(forReadingFrom:Disk.folder.appendingPathComponent(book.dataID+"-body"))
        defer { try? handle.close() }
        try handle.seek(toOffset:UInt64(start))
        guard let data=try handle.read(upToCount:length),data.count==length,let value=String(data:data,encoding:.utf8) else { throw Issue("章节文件不完整") }
        return value
    }
    static let bookExtensions=Set("epub epubd equb fb2 fbz mobi azw azw3 prc pdb pdf cbz doc docx docm dotx odt ott txt text md markdown mdown mkd rst org asciidoc adoc tex rtf html htm xhtml xht shtml".split(separator:" ").map(String.init))
    static func hash(_ data:Data)->String { Data(SHA256.hash(data:data)).base64EncodedString() }
    static func readBook(_ url:URL,bytes:Data?=nil,digest:String?=nil)throws -> (Book,[Chapter]) {
        let ext=url.pathExtension.lowercased()
        var book=Book(title:url.deletingPathExtension().lastPathComponent,author:"本地书籍",art:Int.random(in:1...6))
        let data=try bytes ?? file(url,limit:150_000_000)
        book.fileHash=digest ?? hash(data)
        let packed=archives.contains(ext) || data.starts(with:[80,75,3,4])
        var payload:[String:Any]=["name":url.lastPathComponent]
        var pages=[String](), archive:BookArchive?
        let writer=TextIndex(book)
        var success=false
        defer { if !success { Disk.discard(book) } }
        if packed {
            let zip=try BookArchive(data)
            archive=zip
            var files=[String:String](),remaining=180_000_000,inline=0
            var sections=[String:[[String:String]]]()
            for name in zip.names.sorted() {
                let suffix=(name as NSString).pathExtension.lowercased()
                if images.contains(suffix) { pages.append(name) }
                if ext != "cbz" && textParts.contains(suffix) {
                    if suffix=="rels" && name != "word/_rels/document.xml.rels" { continue }
                    let bytes=try zip.read(name,limit:remaining)
                    remaining-=bytes.count
                    let body=name=="word/document.xml" || ["html","htm","xhtml","xht"].contains(suffix)
                    if body && (bytes.count>2_000_000 || inline+bytes.count>6_000_000) {
                        let parts=try writer.append(bytes,markup:true,label:(name as NSString).lastPathComponent)
                        sections[name]=parts.map { ["title":$0.title,"start":String($0.start!),"length":String($0.length!)] }
                    } else {
                        inline+=bytes.count
                        guard inline<=24_000_000 else { throw Issue("文档结构过大，建议转换为 PDF") }
                        files[name]=try decode(bytes)
                    }
                }
            }
            pages.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            if ext=="cbz" || (ext=="zip" && files.isEmpty && sections.isEmpty) {
                guard !pages.isEmpty else { throw Issue("未找到图片页") }
            } else {
                payload["images"]=pages;payload["sections"]=sections;payload["files"]=files;pages=[]
            }
        } else if ext=="pdf" {
            guard let source=CGDataProvider(data:data as CFData),let pdf=CGPDFDocument(source),pdf.isUnlocked,(1...10000).contains(pdf.numberOfPages) else { throw Issue("无法打开 PDF，请检查文件是否损坏或加密") }
            pages=Array(repeating:"pdf",count:pdf.numberOfPages)
        } else if images.contains(ext) { pages=["image"] }
        else if data.count>2_000_000 && ["txt","text","md","markdown","log","rst","csv","tsv","html","htm","xhtml"].contains(ext) {
            let toc=try writer.append(data,markup:["html","htm","xhtml"].contains(ext),label:"正文")
            guard !toc.isEmpty else { throw Issue("未找到正文") }
            success=true;return (book,toc)
        }
        else if ext=="doc" {payload["wordSize"]=data.count}
        else if ["mobi","azw","azw3","prc","pdb"].contains(ext) { guard data.count<=24_000_000 else { throw Issue("旧格式文档过大，请转换为 DOCX 或 PDF") };payload["binary"]=data.base64EncodedString() }
        else { payload["text"]=try decode(data) }
        func fixedBook() throws -> (Book,[Chapter]) {
            book.fixed=true
            let dest=Disk.folder.appendingPathComponent(book.id+"-pages")
            try FileManager.default.createDirectory(at:Disk.folder,withIntermediateDirectories:true)
            try data.write(to:dest,options:.atomic)
            let list=pages.enumerated().map { Chapter(title:"第 \($0.offset+1) 页",text:$0.element) }
            let image=try render(book,list[0],0,limit:900)
            book.originalCover=try? Disk.saveCover(Disk.jpeg(image))
            book.coverFile=book.originalCover
            success=true
            return (book,list)
        }
        if !pages.isEmpty { return try fixedBook() }
        // The only executable code comes from our bundled parser. Document data is an argument.
        guard let script=Resources.url("books","js"),let context=JSContext() else { throw Issue("找不到本地解析器") }
        if ext=="doc" && !packed {
            let read:@convention(block) (Int)->String = { start in
                guard start>=0,start<data.count else {return ""}
                return data[start..<min(start+131072,data.count)].base64EncodedString()
            }
            context.setObject(read,forKeyedSubscript:"readWordBytes" as NSString)
        }
        context.evaluateScript(try String(contentsOf:script,encoding:.utf8))
        let result=context.objectForKeyedSubscript("parseBook")?.call(withArguments:[payload])
        if let ex=context.exception { throw Issue(ex.toString() ?? "文档解析失败") }
        guard let dict=result?.toDictionary(),let items=dict["chapters"] as? [[String:String]] else { throw Issue("未找到可读正文") }
        if let t=dict["title"] as? String,!t.clean.isEmpty { book.title=t }
        if let a=dict["author"] as? String,!a.clean.isEmpty { book.author=a }
        if dict["imageOnly"] as? Bool == true, let names=payload["images"] as? [String],!names.isEmpty {
            pages=names;return try fixedBook()
        }
        guard !items.isEmpty else { throw Issue("未找到正文") }
        func setCover(_ bytes:Data) {
            let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:900]
            guard let src=CGImageSourceCreateWithData(bytes as CFData,nil),
                  let img=CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else { return }
            book.originalCover=try? Disk.saveCover(Disk.jpeg(img))
            book.coverFile=book.originalCover
        }
        if let archive {
            for path in dict["covers"] as? [String] ?? [] {
                if let bytes=try? archive.read(path,limit:24_000_000) { setCover(bytes) }
                if book.coverFile != nil { break }
            }
        } else if let s=dict["embedded"] as? String,!s.isEmpty,let bytes=Data(base64Encoded:s) { setCover(bytes) }
        var toc=items.map{Chapter(title:$0["title"] ?? "正文",text:$0["text"] ?? "",start:$0["start"].flatMap(Int.init),length:$0["length"].flatMap(Int.init))}
        // Keep inline and already-indexed chapters in their original order.
        if toc.reduce(0,{ $0 + $1.text.utf8.count }) > 128_000 {
            try writer.indexInline(&toc)
        }
        success=true
        return (book,toc)
    }
    static func render(_ book:Book,_ chapter:Chapter,_ index:Int,limit:Int=2400)throws -> CGImage {
        let url=Disk.folder.appendingPathComponent(book.dataID+"-pages")
        let bad=Issue("这一页无法显示")
        if chapter.text=="pdf" {
            guard let pdf=CGPDFDocument(url as CFURL),let page=pdf.page(at:index+1) else { throw bad }
            let size=page.getBoxRect(.cropBox).size
            guard size.width>0,size.height>0,size.width.isFinite,size.height.isFinite else { throw bad }
            let k=CGFloat(limit)/max(size.width,size.height)
            var w=max(1,Int(size.width*k)),h=max(1,Int(size.height*k))
            if page.rotationAngle%180 != 0 { swap(&w,&h) }
            guard let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw bad }
            let bounds=CGRect(x:0,y:0,width:w,height:h)
            c.setFillColor(gray:1,alpha:1);c.fill(bounds)
            c.concatenate(page.getDrawingTransform(.cropBox,rect:bounds,rotate:0,preserveAspectRatio:true))
            c.drawPDFPage(page)
            guard let image=c.makeImage() else { throw bad }
            return image
        }
        let bytes=try Data(contentsOf:url,options:.mappedIfSafe)
        let input=chapter.text=="image" ? bytes:try BookArchive(bytes).read(chapter.text,limit:24_000_000)
        let options:[CFString:Any]=[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:limit]
        guard let src=CGImageSourceCreateWithData(input as CFData,nil),let img=CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else { throw bad }
        return img
    }
}

// Large chapters are kept in one seekable UTF-8 file. Only ranges enter the JSON table of contents.
private final class TextIndex {
    let url:URL
    var offset=0
    var chapters=0
    init(_ book:Book){url=Disk.folder.appendingPathComponent(book.dataID+"-body")}

    func indexInline(_ toc:inout [Chapter]) throws {
        let fm=FileManager.default
        try fm.createDirectory(at:Disk.folder,withIntermediateDirectories:true)
        if !fm.fileExists(atPath:url.path) { try Data().write(to:url) }
        let out=try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        var start=Int(try out.seekToEnd())
        for i in toc.indices where toc[i].start == nil && !toc[i].text.isEmpty {
            let bytes=Data(toc[i].text.utf8)
            guard bytes.count<=200_000 else { continue }
            try out.write(contentsOf:bytes)
            toc[i].start=start;toc[i].length=bytes.count;toc[i].text=""
            start+=bytes.count
        }
    }

    func append(_ data:Data,markup:Bool,label:String)throws -> [Chapter] {
        let fm=FileManager.default
        try fm.createDirectory(at:Disk.folder,withIntermediateDirectories:true)
        if !fm.fileExists(atPath:url.path) { try Data().write(to:url) }
        let out=try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        try out.seekToEnd()
        var result=[Chapter](),title=label,chapterStart=offset,hasText=false
        let heading=try NSRegularExpression(pattern:#"(?im)^[ \t　]*(?:第[零一二三四五六七八九十百千万两〇\d]+[部卷回章节篇]|chapter\s+[ivxlcdm\d]+\b|#{1,6} )[^\r\n]{0,82}$"#)
        // 同一章正文可能跨多个 16KB 读取块：块内只续写正文，不在块边界另起「· 2」新章；
        // 只有遇到下一个章节标题行或读到文件末尾时才结束当前章。
        func write(_ text:String)throws {
            let value=text.clean
            if value.isEmpty { return }
            let bytes=Data(value.utf8)
            guard chapters<32000,offset+bytes.count<=300_000_000 else {throw Issue("文档展开后过大")}
            try out.write(contentsOf:bytes)
            offset+=bytes.count;hasText=true
        }
        func finish() {
            guard hasText else { return }
            result.append(Chapter(title:title,start:chapterStart,length:offset-chapterStart))
            chapters+=1;hasText=false
        }
        let utf16=data.starts(with:[255,254]) || data.starts(with:[254,255])
        let encoding:String.Encoding=utf16 ? (data.first==255 ? .utf16LittleEndian:.utf16BigEndian):.utf8
        let gb=String.Encoding(rawValue:CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        var pos=utf16 ? 2:(data.starts(with:[239,187,191]) ? 3:0),actual=encoding
        var insideTag=false
        while pos<data.count {
            try autoreleasepool {
                var end=min(pos+16384,data.count)
                if end<data.count {
                    let newline:UInt8=10
                    if utf16 {
                        while end>pos+8192 && data[end-(encoding == .utf16LittleEndian ? 2:1)] != newline { end-=2 }
                    } else if let last=data[(pos+8192)..<end].lastIndex(of:newline){ end=last+1 }
                }
                func chunk(_ enc:String.Encoding)->String? {
                    for trim in 0...(end==data.count ? 0:3) where !utf16 || trim%2==0 {
                        if let s=String(data:data[pos..<(end-trim)],encoding:enc){end-=trim;return s}
                    }
                    return nil
                }
                var decoded=chunk(actual)
                if decoded==nil && actual == .utf8 { actual=gb;decoded=chunk(gb) }
                guard var raw=decoded else {throw Issue("文件编码异常，请转换成 UTF-8")}
                pos=end
                if markup {
                    if insideTag {raw="<"+raw}
                    if let open=raw.lastIndex(of:"<"),!raw[open...].contains(">"){raw=String(raw[..<open]);insideTag=true}
                    else {insideTag=false}
                    raw=raw.replacingOccurrences(of:#"(?i)</(?:\w+:)?(?:p|h[1-6]|div|tr)>|<br\b[^>]*>"#,with:"\n",options:.regularExpression)
                        .replacingOccurrences(of:"<[^>]*>",with:"",options:.regularExpression)
                    for (from,to) in [("&lt;","<"),("&gt;",">"),("&quot;","\""),("&apos;","'"),("&nbsp;"," "),("&amp;","&")] {
                        raw=raw.replacingOccurrences(of:from,with:to)
                    }
                }
                let source=raw as NSString
                var first=0
                for m in heading.matches(in:raw,range:NSRange(location:0,length:source.length)) {
                    try write(source.substring(with:NSRange(location:first,length:m.range.location-first)))
                    finish()
                    title=source.substring(with:m.range).clean
                    chapterStart=offset
                    first=NSMaxRange(m.range)
                }
                try write(source.substring(from:first))
            }
        }
        finish()
        return result
    }
}
