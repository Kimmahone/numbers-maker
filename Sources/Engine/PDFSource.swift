// 파일 한 권(PDF, 또는 PDF로 바꾼 그림·슬라이드·문서): 쪽 단위 계산, 목차, 그림 만들기
import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers

final class PDFSource {
    let id: String
    let url: URL            // 엔진이 여는 PDF(그림·슬라이드·문서는 바꿔 둔 임시 PDF)
    let doc: PDFDocument
    let kind: FileKind
    let origins: [URL]      // 사용자가 넣은 파일
    let displayName: String
    let isTemp: Bool
    private(set) var opts = SourceOpts()
    private(set) var units: [Unit] = []
    private(set) var toc: [TocEntry] = []
    private(set) var firstUnitOfPage: [Int] = []
    let hasTrim: Bool
    /// 가로 쪽 비율(0~1). 가로 PDF·슬라이드는 높고, 펼침면 스캔도 높습니다.
    let wideShare: Double
    /// 펼침면으로 스캔한 책일 수도 있음(가로 쪽이 대부분이고 PDF). 저절로 나누지 않고 안내만 합니다.
    var spreadLikely: Bool { kind == .pdf && doc.pageCount >= 2 && wideShare >= 0.6 }
    private(set) var rev = 0
    /// PDFDocument는 여러 스레드에서 동시에 그리면 안 되므로 한 줄로 세웁니다.
    let queue: DispatchQueue

    var name: String { displayName }
    var pageCount: Int { doc.pageCount }
    var folder: URL { (origins.first ?? url).deletingLastPathComponent() }

    init(id: String, url: URL, opts: SourceOpts = SourceOpts(), kind: FileKind = .pdf, origins: [URL]? = nil, name: String? = nil, isTemp: Bool = false) throws {
        let shown = (origins?.first ?? url).lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { throw Fail("파일이 없습니다: \(shown)") }
        guard let d = PDFDocument(url: url) else { throw Fail("PDF를 열지 못했습니다: \(shown)") }
        guard !d.isLocked else { throw Fail("암호가 걸린 PDF입니다. 암호를 푼 PDF로 넣어 주세요: \(shown)") }
        guard d.pageCount > 0 else { throw Fail("쪽이 없는 파일입니다: \(shown)") }
        self.id = id
        self.url = url
        self.doc = d
        self.kind = kind
        self.origins = origins ?? [url]
        self.displayName = name ?? url.deletingPathExtension().lastPathComponent
        self.isTemp = isTemp
        self.queue = DispatchQueue(label: "ntb.pdf.\(id)")
        var trim = false
        var landscape = 0
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            if i < 12 && PDFSource.hasTrimBox(p) { trim = true }
            let s = PDFSource.displaySize(p, .cropBox)
            if s.width / max(1, s.height) > 1.1 { landscape += 1 }
        }
        hasTrim = trim
        wideShare = Double(landscape) / Double(max(1, d.pageCount))
        self.opts = opts
        toc = PDFSource.readToc(d)
        computeUnits()
    }

    /// 같은 설정으로 새로 열기(만들기 작업이 화면의 미리보기와 부딪히지 않도록)
    func fresh() throws -> PDFSource { try PDFSource(id: id, url: url, opts: opts, kind: kind, origins: origins, name: displayName, isTemp: false) }

    func update(_ o: SourceOpts) {
        var o = o
        o.crop = min(0.2, max(0, o.crop))
        o.rot = o.rot.filter { $0.key >= 0 && $0.key < doc.pageCount && $0.value % 360 != 0 }.mapValues { (($0 % 360) + 360) % 360 }
        opts = o
        computeUnits()
    }

    // MARK: 쪽 단위

    static func hasTrimBox(_ p: PDFPage) -> Bool {
        let t = p.bounds(for: .trimBox), c = p.bounds(for: .cropBox)
        return t.width > 10 && t.height > 10 && (abs(t.width - c.width) > 2 || abs(t.height - c.height) > 2)
    }

    static func displaySize(_ p: PDFPage, _ box: PDFDisplayBox) -> CGSize {
        let b = p.bounds(for: box)
        let r = ((p.rotation % 360) + 360) % 360
        return (r == 90 || r == 270) ? CGSize(width: b.height, height: b.width) : b.size
    }

    func box(_ p: PDFPage) -> PDFDisplayBox { opts.trim && PDFSource.hasTrimBox(p) ? .trimBox : .cropBox }
    func rotation(_ page: Int) -> Int { opts.rot[page] ?? 0 }

    /// 돌린 뒤의 쪽 크기
    private func turnedSize(_ i: Int, _ p: PDFPage) -> CGSize {
        let s = PDFSource.displaySize(p, box(p))
        let r = rotation(i)
        return (r == 90 || r == 270) ? CGSize(width: s.height, height: s.width) : s
    }

    private func computeUnits() {
        var out: [Unit] = []
        var first: [Int] = []
        let c = CGFloat(opts.crop)
        for i in 0..<doc.pageCount {
            first.append(out.count)
            guard let p = doc.page(at: i) else { continue }
            let s = turnedSize(i, p)
            let w = Double(s.width * (1 - 2 * c)), h = Double(s.height * (1 - 2 * c))
            let r = rotation(i)
            if opts.split && w / max(1, h) > 1.1 {
                out.append(Unit(p: i, part: "left", w: w / 2, h: h, label: "", rot: r))
                out.append(Unit(p: i, part: "right", w: w / 2, h: h, label: "", rot: r))
            } else {
                out.append(Unit(p: i, part: "full", w: w, h: h, label: "", rot: r))
            }
        }
        units = out.enumerated().map { k, u in Unit(p: u.p, part: u.part, w: u.w, h: u.h, label: label(k, u), rot: u.rot) }
        firstUnitOfPage = first
        rev += 1
    }

    private func label(_ k: Int, _ u: Unit) -> String {
        if opts.offset == 0 && !opts.split, let l = doc.page(at: u.p)?.label, !l.isEmpty, l != String(u.p + 1) { return l }
        let n = k + 1 + opts.offset
        return n >= 1 ? String(n) : ""
    }

    func unitForPage(_ p: Int) -> Int { p >= 0 && p < firstUnitOfPage.count ? firstUnitOfPage[p] : 0 }

    // MARK: 목차

    static func readToc(_ doc: PDFDocument) -> [TocEntry] {
        var out: [TocEntry] = []
        func walk(_ node: PDFOutline, _ level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let c = node.child(at: i) else { continue }
                var page = c.destination?.page
                if page == nil, let a = c.action as? PDFActionGoTo { page = a.destination.page }
                if let p = page {
                    let idx = doc.index(for: p)
                    if idx != NSNotFound && idx >= 0 && idx < doc.pageCount {
                        out.append(TocEntry(level: level, title: cleanName(c.label ?? ""), page: idx))
                    }
                }
                walk(c, level + 1)
            }
        }
        if let root = doc.outlineRoot { walk(root, 1) }
        return out
    }

    // MARK: 그림

    /// queue 안에서 부릅니다. 돌리기 → 가장자리 자르기 → 반 나누기 순서로 계산합니다.
    func render(unit k: Int, longSide: Int) -> CGImage? {
        guard k >= 0 && k < units.count, let page = doc.page(at: units[k].p) else { return nil }
        let u = units[k]
        let b = box(page)
        let s = PDFSource.displaySize(page, b)       // PDF 쪽 그대로의 크기
        let rot = rotation(u.p)
        let t = (rot == 90 || rot == 270) ? CGSize(width: s.height, height: s.width) : s  // 돌린 뒤 크기
        let c = CGFloat(opts.crop)
        var r = CGRect(x: t.width * c, y: t.height * c, width: t.width * (1 - 2 * c), height: t.height * (1 - 2 * c))
        if u.part == "left" { r.size.width /= 2 }
        if u.part == "right" { r.origin.x += r.width / 2; r.size.width /= 2 }
        guard r.width > 1 && r.height > 1 else { return nil }
        let scale = CGFloat(longSide) / max(r.width, r.height)
        let pw = max(1, Int((r.width * scale).rounded())), ph = max(1, Int((r.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        // 시계 방향으로 돌립니다(CG는 y가 위로 커지므로 시계 방향 = 음의 각도).
        switch rot {
        case 90: ctx.translateBy(x: 0, y: s.width); ctx.rotate(by: -.pi / 2)
        case 180: ctx.translateBy(x: s.width, y: s.height); ctx.rotate(by: .pi)
        case 270: ctx.translateBy(x: s.height, y: 0); ctx.rotate(by: .pi / 2)
        default: break
        }
        page.draw(with: b, to: ctx)  // PDF 자체의 회전·상자 원점은 PDFKit이 맞춥니다.
        return ctx.makeImage()
    }

    func jpeg(unit k: Int, longSide: Int, quality: Double) -> Data? {
        guard let img = render(unit: k, longSide: longSide) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 고른 쪽을 새 PDF에 넣을 쪽으로. 자르기·나누기가 없으면 원래 쪽을 그대로(글자 그대로) 옮기고,
    /// 그렇지 않으면 그림으로 만듭니다. queue 안에서 부릅니다.
    func exportPage(unit k: Int) -> PDFPage? {
        guard k >= 0 && k < units.count, let page = doc.page(at: units[k].p) else { return nil }
        let u = units[k]
        if u.part == "full" && opts.crop == 0, let copy = page.copy() as? PDFPage {
            if box(page) == .trimBox { copy.setBounds(page.bounds(for: .trimBox), for: .cropBox) }
            copy.rotation = ((page.rotation + rotation(u.p)) % 360 + 360) % 360
            return copy
        }
        guard let img = render(unit: k, longSide: 2400) else { return nil }
        // 쪽 크기는 원래 크기(pt)로, 그림은 촘촘하게 둡니다.
        let ns = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        return PDFPage(image: ns, options: [.compressionQuality: 0.9, .mediaBox: NSValue(rect: CGRect(x: 0, y: 0, width: u.w, height: u.h))])
    }
}
