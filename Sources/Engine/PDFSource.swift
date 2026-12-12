// PDF 한 권: 쪽 단위 계산, 목차, 그림 만들기
import Foundation
import PDFKit
import ImageIO
import UniformTypeIdentifiers

final class PDFSource {
    let id: String
    let url: URL
    let doc: PDFDocument
    private(set) var opts = SourceOpts()
    private(set) var units: [Unit] = []
    private(set) var toc: [TocEntry] = []
    private(set) var firstUnitOfPage: [Int] = []
    let hasTrim: Bool
    let spreadLikely: Bool
    private(set) var rev = 0
    /// PDFDocument는 여러 스레드에서 동시에 그리면 안 되므로 한 줄로 세웁니다.
    let queue: DispatchQueue

    var name: String { url.deletingPathExtension().lastPathComponent }
    var pageCount: Int { doc.pageCount }

    init(id: String, url: URL, opts: SourceOpts = SourceOpts()) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Fail("PDF가 없습니다: \(url.lastPathComponent)") }
        guard let d = PDFDocument(url: url) else { throw Fail("PDF를 열지 못했습니다: \(url.lastPathComponent)") }
        guard !d.isLocked else { throw Fail("암호가 걸린 PDF입니다. 암호를 푼 PDF로 넣어 주세요: \(url.lastPathComponent)") }
        guard d.pageCount > 0 else { throw Fail("쪽이 없는 PDF입니다: \(url.lastPathComponent)") }
        self.id = id
        self.url = url
        self.doc = d
        self.queue = DispatchQueue(label: "ntb.pdf.\(id)")
        var trim = false
        var landscape = 0
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            if i < 12 && PDFSource.hasTrimBox(p) { trim = true }
            let s = PDFSource.displaySize(p, .cropBox)
            if s.width / max(1, s.height) > 1.2 { landscape += 1 }
        }
        hasTrim = trim
        spreadLikely = d.pageCount >= 2 && Double(landscape) >= Double(d.pageCount) * 0.6
        self.opts = opts
        toc = PDFSource.readToc(d)
        computeUnits()
    }

    /// 같은 설정으로 새로 열기(만들기 작업이 화면의 미리보기와 부딪히지 않도록)
    func fresh() throws -> PDFSource { try PDFSource(id: id, url: url, opts: opts) }

    func update(_ o: SourceOpts) {
        var o = o
        o.crop = min(0.2, max(0, o.crop))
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

    private func computeUnits() {
        var out: [Unit] = []
        var first: [Int] = []
        let c = CGFloat(opts.crop)
        for i in 0..<doc.pageCount {
            first.append(out.count)
            guard let p = doc.page(at: i) else { continue }
            let s = PDFSource.displaySize(p, box(p))
            let w = Double(s.width * (1 - 2 * c)), h = Double(s.height * (1 - 2 * c))
            if opts.split && w / max(1, h) > 1.1 {
                out.append(Unit(p: i, part: "left", w: w / 2, h: h, label: ""))
                out.append(Unit(p: i, part: "right", w: w / 2, h: h, label: ""))
            } else {
                out.append(Unit(p: i, part: "full", w: w, h: h, label: ""))
            }
        }
        units = out.enumerated().map { k, u in Unit(p: u.p, part: u.part, w: u.w, h: u.h, label: label(k, u)) }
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

    /// queue 안에서 부릅니다.
    func render(unit k: Int, longSide: Int) -> CGImage? {
        guard k >= 0 && k < units.count, let page = doc.page(at: units[k].p) else { return nil }
        let u = units[k]
        let b = box(page)
        let s = PDFSource.displaySize(page, b)
        let c = CGFloat(opts.crop)
        var r = CGRect(x: s.width * c, y: s.height * c, width: s.width * (1 - 2 * c), height: s.height * (1 - 2 * c))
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
        page.draw(with: b, to: ctx)  // 회전·상자 원점은 PDFKit이 맞춥니다.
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
}
