// ntb — 넘버스 교과서 메이커 엔진
// PDF 한 권을 목차(책갈피)·쪽 범위대로 나눠 Numbers 시트마다 펼침면으로 깔아 줍니다.
// 그림 배치는 AppleScript(make new image)로 Numbers에 맡깁니다.

import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IONBF, 0)

struct Fail: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

func say(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

// MARK: - 옵션

struct Options {
    var command = ""
    var pdfs: [String] = []
    var outDir: String?
    var split = "auto"
    var ranges: String?
    var offset = 0
    var skipFront = false
    var layout = "spread"
    var perRow = 4
    var pageHeight = 800.0
    var gapX = 80.0
    var gapY = 160.0
    var margin = 100.0
    var firstLeft = false
    var lock = true
    var titles = true
    var longSide = 2000
    var quality = 0.85
    var app = "new"
    var verify = true
    var previewPDF: String?
    var printPaths = false
}

let usage = """
넘버스 교과서 메이커 (ntb)

  ntb plan <PDF> [옵션]       나눌 시트와 쪽을 미리 봅니다(JSON)
  ntb make <PDF...> [옵션]    Numbers 파일을 만듭니다(PDF 한 개 = Numbers 파일 한 개)

나누기
  --split auto|toc|toc:2|every:8|ranges|one
        auto  목차(책갈피)가 있으면 목차대로, 없으면 8쪽씩 (기본)
        toc:2 목차 둘째 단계(차시)까지 나누기
  --ranges "3-12 1단원; 13-22 2단원"   쪽 범위 직접 쓰기(PDF 쪽 번호, ; 또는 줄바꿈으로 구분)
  --offset 2           범위 숫자에 더할 값(교과서 쪽 + 2 = PDF 쪽일 때)
  --skip-front         목차 첫 항목 앞쪽(표지·차례)은 빼기
배치
  --layout spread|grid  spread = 책처럼 두 쪽 펼침면(기본), grid = 한 쪽씩
  --per-row 4           한 줄에 놓을 펼침면(grid면 쪽) 수
  --page-height 800     쪽 높이(pt)   --gap-x 80   --gap-y 160   --margin 100
  --first-left          1쪽을 왼쪽에 두기(기본: 홀수 쪽이 오른쪽)
  --no-lock             그림 잠그지 않기   --no-title   시트 제목 글상자 빼기
그 밖
  --out <폴더>          저장 폴더(기본: PDF와 같은 폴더). 같은 이름이 있으면 (2)를 붙여 새로 저장
  --long-side 2000      그림 긴 변 픽셀   --quality 0.85 (JPEG)
  --app new|legacy      새 Numbers 15 이상(기본, 앱 이름이 "Numbers Creator Studio"일 수 있음)
                        legacy = 예전 Numbers 14.5(새 버전 안내 창이 뜨면 자동화가 멈춥니다)
  --no-verify           저장 뒤 다시 열어 확인하지 않기
  --preview-pdf <파일>  확인할 때 PDF로도 내보내기(PDF 한 개일 때)
  --print-paths         결과를 JSON 대신 "저장 경로<탭>나눈 방법<탭>시트 수<탭>확인" 줄로 출력
"""

func parse(_ args: [String]) throws -> Options {
    var o = Options()
    var i = 0
    func value() throws -> String {
        i += 1
        guard i < args.count else { throw Fail("\(args[i - 1]) 뒤에 값이 필요합니다.") }
        return args[i]
    }
    func number(_ s: String) throws -> Double {
        guard let d = Double(s), d.isFinite else { throw Fail("숫자가 아닙니다: \(s)") }
        return d
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "plan", "make": if o.command.isEmpty { o.command = a } else { o.pdfs.append(a) }
        case "--split": o.split = try value()
        case "--ranges": o.ranges = try value(); if o.split == "auto" { o.split = "ranges" }
        case "--offset": o.offset = Int(try number(try value()))
        case "--skip-front": o.skipFront = true
        case "--layout": o.layout = try value()
        case "--per-row": o.perRow = max(1, Int(try number(try value())))
        case "--page-height": o.pageHeight = max(100, try number(try value()))
        case "--gap-x": o.gapX = max(0, try number(try value()))
        case "--gap-y": o.gapY = max(0, try number(try value()))
        case "--margin": o.margin = max(0, try number(try value()))
        case "--first-left": o.firstLeft = true
        case "--no-lock": o.lock = false
        case "--no-title": o.titles = false
        case "--out": o.outDir = try value()
        case "--long-side": o.longSide = min(6000, max(400, Int(try number(try value()))))
        case "--quality": o.quality = min(1, max(0.3, try number(try value())))
        case "--app": o.app = try value()
        case "--no-verify": o.verify = false
        case "--preview-pdf": o.previewPDF = try value()
        case "--print-paths": o.printPaths = true
        case "-h", "--help": print(usage); exit(0)
        default:
            if a.hasPrefix("--") { throw Fail("모르는 옵션입니다: \(a)") }
            o.pdfs.append(a)
        }
        i += 1
    }
    guard ["plan", "make"].contains(o.command) else { throw Fail(usage) }
    guard !o.pdfs.isEmpty else { throw Fail("PDF 파일을 지정해 주세요.") }
    guard ["spread", "grid"].contains(o.layout) else { throw Fail("--layout은 spread 또는 grid입니다.") }
    guard ["new", "legacy"].contains(o.app) else { throw Fail("--app은 new 또는 legacy입니다.") }
    return o
}

// MARK: - 목차와 시트 나누기

struct TocEntry: Codable { let level: Int; let title: String; let page: Int }
struct SheetPlan: Codable { var name: String; var pages: [Int] }  // pages: 0부터 세는 PDF 쪽

func tocEntries(_ doc: PDFDocument) -> [TocEntry] {
    var out: [TocEntry] = []
    func walk(_ node: PDFOutline, _ level: Int) {
        for i in 0..<node.numberOfChildren {
            guard let c = node.child(at: i) else { continue }
            var page = c.destination?.page
            if page == nil, let a = c.action as? PDFActionGoTo { page = a.destination.page }
            if let p = page {
                let idx = doc.index(for: p)
                if idx != NSNotFound && idx >= 0 && idx < doc.pageCount {
                    out.append(TocEntry(level: level, title: clean(c.label ?? ""), page: idx))
                }
            }
            walk(c, level + 1)
        }
    }
    if let root = doc.outlineRoot { walk(root, 1) }
    return out
}

func clean(_ s: String) -> String {
    let flat = s.components(separatedBy: .newlines).joined(separator: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .trimmingCharacters(in: .whitespaces)
    return String(flat.prefix(40))
}

func rangeName(_ a: Int, _ b: Int) -> String { a == b ? "\(a + 1)쪽" : "\(a + 1)-\(b + 1)쪽" }

func everySheets(_ count: Int, _ n: Int) -> [SheetPlan] {
    stride(from: 0, to: count, by: n).map { s in
        let e = min(count, s + n) - 1
        return SheetPlan(name: rangeName(s, e), pages: Array(s...e))
    }
}

func tocSheets(_ toc: [TocEntry], level forced: Int?, count: Int, skipFront: Bool) -> (sheets: [SheetPlan], level: Int)? {
    let maxLevel = toc.map(\.level).max() ?? 0
    var level = forced ?? 0
    if forced == nil {
        for l in 1...max(1, maxLevel) where Set(toc.filter { $0.level <= l }.map(\.page)).count >= 2 { level = l; break }
        if level == 0 { return nil }
    }
    // 같은 쪽에서 시작하는 항목은 가장 깊은(구체적인) 제목을 씁니다.
    var byPage: [Int: TocEntry] = [:]
    for e in toc where e.level <= level {
        if let old = byPage[e.page], old.level >= e.level { continue }
        byPage[e.page] = e
    }
    let starts = byPage.keys.sorted()
    guard !starts.isEmpty else { return nil }
    var sheets: [SheetPlan] = []
    if starts[0] > 0 && !skipFront { sheets.append(SheetPlan(name: "앞부분", pages: Array(0..<starts[0]))) }
    for (i, s) in starts.enumerated() {
        let e = i + 1 < starts.count ? starts[i + 1] - 1 : count - 1
        guard e >= s else { continue }
        let title = byPage[s]!.title
        sheets.append(SheetPlan(name: title.isEmpty ? rangeName(s, e) : title, pages: Array(s...e)))
    }
    return (sheets, level)
}

func rangeSheets(_ text: String, offset: Int, count: Int) throws -> [SheetPlan] {
    let items = text.components(separatedBy: CharacterSet(charactersIn: ";\n\r")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let re = try NSRegularExpression(pattern: #"^(\d+)\s*(?:[-~–]\s*(\d+))?\s*(.*)$"#)
    var out: [SheetPlan] = []
    for item in items {
        let ns = item as NSString
        guard let m = re.firstMatch(in: item, range: NSRange(location: 0, length: ns.length)) else {
            throw Fail("쪽 범위를 읽지 못했습니다: \"\(item)\" (예: 3-12 1단원)")
        }
        let a = Int(ns.substring(with: m.range(at: 1)))! + offset
        let b = (m.range(at: 2).location != NSNotFound ? Int(ns.substring(with: m.range(at: 2)))! : Int(ns.substring(with: m.range(at: 1)))!) + offset
        guard a >= 1, b >= a, b <= count else { throw Fail("\"\(item)\": PDF는 1~\(count)쪽입니다(offset \(offset) 적용 뒤 \(a)-\(b)).") }
        let title = clean(ns.substring(with: m.range(at: 3)))
        out.append(SheetPlan(name: title.isEmpty ? rangeName(a - 1, b - 1) : title, pages: Array((a - 1)...(b - 1))))
    }
    guard !out.isEmpty else { throw Fail("쪽 범위가 비어 있습니다.") }
    return out
}

func uniqueNames(_ sheets: [SheetPlan]) -> [SheetPlan] {
    var seen: [String: Int] = [:]
    return sheets.map { s in
        var s = s
        let base = s.name.isEmpty ? "시트" : s.name
        let n = (seen[base] ?? 0) + 1
        seen[base] = n
        s.name = n == 1 ? base : "\(base) (\(n))"
        return s
    }
}

func planSheets(_ doc: PDFDocument, _ o: Options, baseName: String) throws -> (sheets: [SheetPlan], how: String) {
    let count = doc.pageCount
    let toc = tocEntries(doc)
    var split = o.split
    if split == "auto" { split = toc.isEmpty ? "every:8" : "toc" }
    var result: [SheetPlan]
    var how: String
    if split == "toc" || split.hasPrefix("toc:") {
        let forced = split.hasPrefix("toc:") ? Int(split.dropFirst(4)) : nil
        if let r = tocSheets(toc, level: forced, count: count, skipFront: o.skipFront) {
            result = r.sheets; how = "목차 \(r.level)단계까지"
        } else {
            result = everySheets(count, 8); how = "목차가 없어 8쪽씩"
        }
    } else if split.hasPrefix("every:") {
        let n = max(1, Int(split.dropFirst(6)) ?? 8)
        result = everySheets(count, n); how = "\(n)쪽씩"
    } else if split == "ranges" {
        guard let r = o.ranges else { throw Fail("--split ranges에는 --ranges가 필요합니다.") }
        result = try rangeSheets(r, offset: o.offset, count: count); how = "직접 쓴 쪽 범위"
    } else if split == "one" {
        result = [SheetPlan(name: clean(baseName), pages: Array(0..<count))]; how = "한 시트에 모두"
    } else {
        throw Fail("--split 값을 모릅니다: \(split)")
    }
    return (uniqueNames(result), how)
}

// MARK: - 배치

struct Placed { let page: Int; let x: Double; let y: Double; let h: Double }

func pageAspect(_ page: PDFPage) -> Double {
    let b = page.bounds(for: .cropBox)
    let r = ((page.rotation % 360) + 360) % 360
    let (w, h) = (r == 90 || r == 270) ? (b.height, b.width) : (b.width, b.height)
    return h > 0 ? Double(w / h) : 0.707
}

func layout(_ pages: [Int], aspects: [Int: Double], _ o: Options) -> [Placed] {
    let H = o.pageHeight
    let top = o.margin + (o.titles ? 170 : 0)
    func w(_ p: Int) -> Double { H * (aspects[p] ?? 0.707) }
    var placed: [Placed] = []
    if o.layout == "grid" {
        for (i, p) in pages.enumerated() {
            let row = i / o.perRow, col = i % o.perRow
            let cellW = pages.map(w).max() ?? H * 0.707
            placed.append(Placed(page: p, x: o.margin + Double(col) * (cellW + o.gapX), y: top + Double(row) * (H + o.gapY), h: H))
        }
        return placed
    }
    // 책처럼: 기본은 짝수 쪽이 왼쪽, 홀수 쪽이 오른쪽(1쪽 = 오른쪽 표지).
    var spreads: [(l: Int?, r: Int?)] = []
    for p in pages {
        let num = p + 1
        let isLeft = o.firstLeft ? (num % 2 == 1) : (num % 2 == 0)
        if isLeft {
            spreads.append((p, nil))
        } else if let last = spreads.last, let l = last.l, last.r == nil, l == p - 1 {
            spreads[spreads.count - 1].r = p
        } else {
            spreads.append((nil, p))
        }
    }
    var x = o.margin
    for (i, s) in spreads.enumerated() {
        if i % o.perRow == 0 { x = o.margin }
        let y = top + Double(i / o.perRow) * (H + o.gapY)
        let lw = s.l.map(w) ?? s.r.map(w)!
        let rw = s.r.map(w) ?? lw
        if let l = s.l { placed.append(Placed(page: l, x: x, y: y, h: H)) }
        if let r = s.r { placed.append(Placed(page: r, x: x + lw, y: y, h: H)) }
        x += lw + rw + o.gapX
    }
    return placed
}

// MARK: - 그림 만들기

func render(_ page: PDFPage, longSide: Int, quality: Double, to url: URL) throws {
    let a = pageAspect(page)
    let (pw, ph) = a >= 1 ? (longSide, max(1, Int((Double(longSide) / a).rounded()))) : (max(1, Int((Double(longSide) * a).rounded())), longSide)
    guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Fail("그림 버퍼를 만들지 못했습니다.") }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
    ctx.interpolationQuality = .high
    let b = page.bounds(for: .cropBox)
    let r = ((page.rotation % 360) + 360) % 360
    let ptW = (r == 90 || r == 270) ? b.height : b.width
    let s = CGFloat(pw) / ptW
    ctx.scaleBy(x: s, y: s)
    page.draw(with: .cropBox, to: ctx)  // 회전·원점은 PDFKit이 맞춥니다.
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw Fail("JPEG를 만들지 못했습니다.") }
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Fail("JPEG를 저장하지 못했습니다: \(url.path)") }
}

// MARK: - AppleScript

func q(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func appID(_ o: Options) -> String { o.app == "legacy" ? "com.apple.iWork.Numbers" : "com.apple.Numbers" }

/// Numbers를 뒤에서 먼저 띄웁니다. 끝난 기록만 남은 상태(-600 오류)를 피하려는 것입니다.
func launchNumbers(_ o: Options) throws {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", appID(o)]
    try open.run()
    open.waitUntilExit()
    guard open.terminationStatus == 0 else {
        throw Fail(o.app == "legacy" ? "예전 Numbers(14.5)를 찾지 못했습니다." : "Numbers 15 이상을 찾지 못했습니다. App Store에서 Numbers를 설치하거나 --app legacy를 써 보세요.")
    }
    for _ in 0..<60 {
        if (try? runAppleScript("tell application id \(q(appID(o))) to get version", label: "launch")) != nil { return }
        Thread.sleep(forTimeInterval: 0.5)
    }
    throw Fail("Numbers가 응답하지 않습니다. Numbers에 열린 안내 창이 있는지 확인해 주세요.")
}

func runAppleScript(_ source: String, label: String) throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-scripts", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("\(label)-\(UUID().uuidString).applescript")
    try source.write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = [file.path]
    let out = Pipe()
    p.standardOutput = out
    let err = Pipe()
    p.standardError = err
    // 진행 기록(log)은 바로바로 보여 줍니다.
    err.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        if !d.isEmpty, let s = String(data: d, encoding: .utf8) { FileHandle.standardError.write(s.data(using: .utf8)!) }
    }
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    err.fileHandleForReading.readabilityHandler = nil
    let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard p.terminationStatus == 0 else { throw Fail("Numbers 자동화가 실패했습니다(\(label)). 위 메시지를 확인해 주세요.") }
    return text
}

struct BuiltSheet { let plan: SheetPlan; let placed: [Placed]; let titleWidth: Double }

func buildScript(_ sheets: [BuiltSheet], images: [Int: URL], output: URL, _ o: Options) -> String {
    var s = "set outFile to POSIX file \(q(output.path))\n"
    s += "tell application id \(q(appID(o)))\n"
    s += "with timeout of 1800 seconds\n"
    s += "set theDoc to make new document\n"
    for (i, b) in sheets.enumerated() {
        s += "log \(q("시트 \(i + 1)/\(sheets.count): \(b.plan.name) (\(b.plan.pages.count)쪽)"))\n"
        if i == 0 {
            s += "set sh to sheet 1 of theDoc\nset name of sh to \(q(b.plan.name))\n"
        } else {
            s += "tell theDoc to set sh to make new sheet with properties {name:\(q(b.plan.name))}\n"
        }
        s += "try\ndelete every table of sh\nend try\n"
        s += "tell sh\n"
        if o.titles {
            s += "set t to make new text item with properties {object text:\(q(b.plan.name))}\n"
            s += "set position of t to {\(Int(o.margin)), \(Int(o.margin))}\n"
            s += "set width of t to \(Int(b.titleWidth))\n"
            s += "try\nset font of object text of t to \"AppleSDGothicNeo-Bold\"\nend try\n"
            s += "set size of object text of t to 72\n"
        }
        for p in b.placed {
            s += "set img to make new image with properties {file:(POSIX file \(q(images[p.page]!.path))), position:{\(Int(p.x.rounded())), \(Int(p.y.rounded()))}, height:\(Int(p.h.rounded()))}\n"
            if o.lock { s += "set locked of img to true\n" }
        }
        s += "end tell\n"
    }
    s += "save theDoc in outFile\nclose theDoc saving no\n"
    s += "end timeout\nend tell\nreturn \"ok\"\n"
    return s
}

func verifyScript(_ output: URL, preview: String?, _ o: Options) -> String {
    var s = "set inFile to POSIX file \(q(output.path))\n"
    if let p = preview { s += "set pvFile to POSIX file \(q(p))\n" }
    s += """
    tell application id \(q(appID(o)))
    with timeout of 600 seconds
    set d to open inFile
    set out to ""
    repeat with sh in sheets of d
    set firstPos to ""
    if (count of images of sh) > 0 then
    set pp to position of image 1 of sh
    set firstPos to ((item 1 of pp) as integer as text) & "," & ((item 2 of pp) as integer as text) & "," & ((height of image 1 of sh) as integer as text) & "," & (locked of image 1 of sh as text)
    end if
    set out to out & (name of sh) & tab & (count of images of sh) & tab & (count of tables of sh) & tab & (count of text items of sh) & tab & firstPos & linefeed
    end repeat

    """
    if preview != nil { s += "export d to pvFile as PDF\n" }
    s += "close d saving no\nend timeout\nend tell\nreturn out\n"
    return s
}

// MARK: - 실행

func uniqueOutput(dir: URL, base: String) -> URL {
    var url = dir.appendingPathComponent("\(base).numbers")
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = dir.appendingPathComponent("\(base) (\(n)).numbers"); n += 1
    }
    return url
}

func openPDF(_ path: String) throws -> PDFDocument {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard FileManager.default.fileExists(atPath: url.path) else { throw Fail("PDF가 없습니다: \(path)") }
    guard let doc = PDFDocument(url: url) else { throw Fail("PDF를 열지 못했습니다: \(path)") }
    guard !doc.isLocked else { throw Fail("암호가 걸린 PDF입니다. 암호를 푼 PDF로 다시 시도해 주세요: \(path)") }
    guard doc.pageCount > 0 else { throw Fail("쪽이 없는 PDF입니다: \(path)") }
    return doc
}

struct PlanOut: Codable {
    let pdf: String; let pageCount: Int; let how: String
    let toc: [TocEntry]; let sheets: [SheetPlanOut]
}
struct SheetPlanOut: Codable { let name: String; let firstPage: Int; let lastPage: Int; let pageCount: Int }

func makeOne(_ path: String, _ o: Options) throws -> [String: Any] {
    let started = Date()
    let doc = try openPDF(path)
    let pdfURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let base = pdfURL.deletingPathExtension().lastPathComponent
    let (sheets, how) = try planSheets(doc, o, baseName: base)
    say("[\(base)] \(doc.pageCount)쪽 → 시트 \(sheets.count)개 (\(how))")

    var aspects: [Int: Double] = [:]
    for i in 0..<doc.pageCount { if let p = doc.page(at: i) { aspects[i] = pageAspect(p) } }
    let built = sheets.map { sp -> BuiltSheet in
        let placed = layout(sp.pages, aspects: aspects, o)
        let right = placed.map { $0.x + $0.h * (aspects[$0.page] ?? 0.707) }.max() ?? (o.margin + 1000)
        return BuiltSheet(plan: sp, placed: placed, titleWidth: max(1200, right - o.margin))
    }

    let work = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    var images: [Int: URL] = [:]
    let needed = Set(sheets.flatMap(\.pages)).sorted()
    for (n, i) in needed.enumerated() {
        try autoreleasepool {
            let url = work.appendingPathComponent(String(format: "p%04d.jpg", i + 1))
            try render(doc.page(at: i)!, longSide: o.longSide, quality: o.quality, to: url)
            images[i] = url
        }
        if (n + 1) % 20 == 0 || n + 1 == needed.count { say("  그림 \(n + 1)/\(needed.count)") }
    }
    let imageBytes = images.values.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }

    let outDir = URL(fileURLWithPath: ((o.outDir ?? pdfURL.deletingLastPathComponent().path) as NSString).expandingTildeInPath, isDirectory: true)
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let output = uniqueOutput(dir: outDir, base: base)
    try launchNumbers(o)
    say("  Numbers에 넣는 중 → \(output.lastPathComponent)")
    _ = try runAppleScript(buildScript(built, images: images, output: output, o), label: "make")
    guard FileManager.default.fileExists(atPath: output.path) else { throw Fail("저장된 파일이 보이지 않습니다: \(output.path)") }

    var result: [String: Any] = [
        "pdf": pdfURL.path, "output": output.path, "pages": doc.pageCount, "how": how,
        "sheets": built.map { ["name": $0.plan.name, "pages": $0.plan.pages.count, "first": $0.plan.pages.first! + 1, "last": $0.plan.pages.last! + 1] },
        "imagesMB": Double(imageBytes) / 1_048_576,
    ]
    if o.verify {
        say("  다시 열어 확인하는 중")
        let report = try runAppleScript(verifyScript(output, preview: o.previewPDF, o), label: "verify")
        var rows: [[String: Any]] = []
        var ok = true
        let lines = report.split(separator: "\n").map(String.init)
        for (i, line) in lines.enumerated() {
            let f = line.components(separatedBy: "\t")
            guard f.count >= 5 else { continue }
            let expect = i < built.count ? built[i] : nil
            let good = expect != nil && f[0] == expect!.plan.name && Int(f[1]) == expect!.placed.count && f[2] == "0" && Int(f[3]) == (o.titles ? 1 : 0)
            if !good { ok = false }
            rows.append(["name": f[0], "images": Int(f[1]) ?? -1, "tables": Int(f[2]) ?? -1, "textItems": Int(f[3]) ?? -1, "firstImage": f[4], "ok": good])
        }
        if lines.count != built.count { ok = false }
        result["verify"] = ["ok": ok, "sheets": rows]
        if !ok { say("  확인 결과가 계획과 다릅니다. verify 항목을 보세요.") }
    }
    result["fileMB"] = Double(folderSize(output)) / 1_048_576
    result["seconds"] = Int(Date().timeIntervalSince(started))
    return result
}

func folderSize(_ url: URL) -> Int {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
    if !isDir.boolValue { return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
    var total = 0
    if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
        for case let f as URL in e { total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    }
    return total
}

func printJSON(_ obj: Any) {
    if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), let s = String(data: d, encoding: .utf8) { print(s) }
}

do {
    let o = try parse(Array(CommandLine.arguments.dropFirst()))
    if o.command == "plan" {
        var outs: [Any] = []
        for path in o.pdfs {
            let doc = try openPDF(path)
            let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let (sheets, how) = try planSheets(doc, o, baseName: base)
            let po = PlanOut(pdf: path, pageCount: doc.pageCount, how: how, toc: tocEntries(doc),
                             sheets: sheets.map { SheetPlanOut(name: $0.name, firstPage: $0.pages.first! + 1, lastPage: $0.pages.last! + 1, pageCount: $0.pages.count) })
            let d = try JSONEncoder().encode(po)
            outs.append(try JSONSerialization.jsonObject(with: d))
        }
        printJSON(outs.count == 1 ? outs[0] : outs)
    } else {
        if o.previewPDF != nil && o.pdfs.count > 1 { throw Fail("--preview-pdf는 PDF 한 개일 때만 씁니다.") }
        var results: [Any] = []
        var failed = false
        for path in o.pdfs {
            do { results.append(try makeOne(path, o)) }
            catch { failed = true; say("✗ \(path): \(error)"); results.append(["pdf": path, "error": "\(error)"]) }
        }
        if o.printPaths {
            for case let r as [String: Any] in results where r["output"] != nil {
                let v = (r["verify"] as? [String: Any])?["ok"] as? Bool
                print("\(r["output"]!)\t\(r["how"]!)\t\((r["sheets"] as? [Any])?.count ?? 0)\t\(v.map { $0 ? "확인함" : "확인 다름" } ?? "확인 안 함")")
            }
        } else {
            printJSON(results)
        }
        exit(failed ? 1 : 0)
    }
} catch {
    say("\(error)")
    exit(2)
}
