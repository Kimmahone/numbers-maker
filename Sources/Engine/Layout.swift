// 시트 한 장의 배치 계산. 화면 미리보기와 실제 Numbers 넣기가 같은 결과를 씁니다.
import Foundation

enum Layout {
    static let titleSize = 72.0
    static let goalSize = 40.0
    static let bookSize = 36.0
    static let labelSize = 28.0

    static func compute(_ sheet: JobSheet, sources: [String: PDFSource], _ L: LayoutOpts, _ D: DecoOpts) -> SheetLayout {
        let H = L.pageHeight
        let perRow = max(1, L.perRow)
        var items: [LayoutItem] = []
        var y = L.margin
        var head: [LayoutItem] = []
        if D.title {
            head.append(LayoutItem(kind: "title", x: L.margin, y: y, w: 0, h: 100, text: sheet.name, size: titleSize))
            y += 110
        }
        if D.goal {
            head.append(LayoutItem(kind: "goal", x: L.margin, y: y, w: 0, h: 60, text: D.goalText, size: goalSize))
            y += 80
        }
        if !head.isEmpty { y += 50 }

        let blocks = sheet.blocks.filter { b in sources[b.source] != nil && !b.units.isEmpty }
        let manyBooks = Set(blocks.map(\.source)).count > 1
        var right = L.margin + 1000

        for (bi, block) in blocks.enumerated() {
            let src = sources[block.source]!
            let units = block.units.filter { $0 >= 0 && $0 < src.units.count }
            guard !units.isEmpty else { continue }
            if bi > 0 { y += 40 }
            if manyBooks {
                items.append(LayoutItem(kind: "book", source: src.id, x: L.margin, y: y, w: 0, h: 50, text: src.name, size: bookSize))
                y += 70
            }
            func w(_ k: Int) -> Double { H * src.units[k].w / max(1, src.units[k].h) }
            // 한 줄에 놓을 칸들: 펼침면이면 (왼쪽, 오른쪽), 한 쪽씩이면 (그 쪽, 없음)
            var slots: [(l: Int?, r: Int?)] = []
            if L.mode == "grid" {
                slots = units.map { ($0, nil) }
            } else {
                for k in units {
                    let num = k + 1 + src.opts.offset   // 책 쪽 번호로 짝을 맞춥니다(홀수 오른쪽).
                    let isLeft = L.firstLeft ? (abs(num) % 2 == 1) : (num % 2 == 0)
                    if isLeft {
                        slots.append((k, nil))
                    } else if let last = slots.last, let l = last.l, last.r == nil, l == k - 1 {
                        slots[slots.count - 1].r = k
                    } else {
                        slots.append((nil, k))
                    }
                }
            }
            let rowH = H + (D.pageNumbers ? 60 : 0)
            var x = L.margin
            for (i, s) in slots.enumerated() {
                if i % perRow == 0 {
                    if i > 0 { y += rowH + L.gapY }
                    x = L.margin
                }
                var cx = x
                let pages: [Int?] = L.mode == "grid" ? [s.l] : [s.l, s.r]
                let lw = s.l.map(w) ?? s.r.map(w) ?? H * 0.7
                for (j, k) in pages.enumerated() {
                    let pw = k.map(w) ?? lw
                    if let k = k {
                        items.append(LayoutItem(kind: "image", source: src.id, unit: k, x: cx, y: y, w: pw, h: H))
                        if D.pageNumbers, !src.units[k].label.isEmpty {
                            items.append(LayoutItem(kind: "label", source: src.id, unit: k, x: cx, y: y + H + 10, w: pw, h: 40, text: src.units[k].label, size: labelSize))
                        }
                    }
                    cx += (j == 0 && L.mode != "grid") ? lw : pw
                }
                right = max(right, cx)
                x = cx + L.gapX
            }
            y += rowH
            y += L.gapY
        }
        let width = right + L.margin
        let headW = max(1200, right - L.margin)
        let fixedHead = head.map { LayoutItem(kind: $0.kind, x: $0.x, y: $0.y, w: headW, h: $0.h, text: $0.text, size: $0.size) }
        let fixedBooks = items.map { $0.kind == "book" ? LayoutItem(kind: "book", source: $0.source, x: $0.x, y: $0.y, w: headW, h: $0.h, text: $0.text, size: $0.size) : $0 }
        return SheetLayout(name: sheet.name, width: width, height: y - L.gapY + L.margin, items: fixedHead + fixedBooks)
    }
}
