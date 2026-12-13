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
            // 쪽마다 크기 배율(units와 같은 순서). 30%~300%
            var scaleOf: [Int: Double] = [:]
            if let sc = block.scale {
                for (i, k) in block.units.enumerated() where i < sc.count { scaleOf[k] = min(3, max(0.3, sc[i].isFinite ? sc[i] : 1)) }
            }
            func hOf(_ k: Int) -> Double { H * (scaleOf[k] ?? 1) }
            func wOf(_ k: Int) -> Double { hOf(k) * src.units[k].w / max(1, src.units[k].h) }
            // 한 칸에 놓을 것: 펼침면이면 (왼쪽, 오른쪽), 한 쪽씩·가로 쪽이면 혼자
            enum Slot { case solo(Int), pair(Int?, Int?) }
            var slots: [Slot] = []
            if L.mode == "grid" {
                slots = units.map { .solo($0) }
            } else {
                // 사진·슬라이드는 책 쪽이 아니므로 짝을 짓지 않습니다.
                let loose = src.kind == .images || src.kind == .slides
                for k in units {
                    // 가로로 넓은 쪽(가로 PDF 등)도 짝을 짓지 않고 혼자 놓습니다.
                    if loose || src.units[k].wide { slots.append(.solo(k)); continue }
                    let num = k + 1 + src.opts.offset   // 책 쪽 번호로 짝을 맞춥니다(홀수 오른쪽).
                    let isLeft = L.firstLeft ? (abs(num) % 2 == 1) : (num % 2 == 0)
                    if isLeft {
                        slots.append(.pair(k, nil))
                    } else if case .pair(let l?, nil)? = slots.last, l == k - 1 {
                        slots[slots.count - 1] = .pair(l, k)
                    } else {
                        slots.append(.pair(nil, k))
                    }
                }
            }
            // 칸 → (쪽 또는 빈자리, 너비, 높이)
            func cells(_ s: Slot) -> [(k: Int?, w: Double, h: Double)] {
                switch s {
                case .solo(let k): return [(k, wOf(k), hOf(k))]
                case .pair(let l, let r):
                    let lw = l.map(wOf) ?? r.map(wOf) ?? H * 0.7
                    let rw = r.map(wOf) ?? lw
                    return [(l, lw, l.map(hOf) ?? 0), (r, rw, r.map(hOf) ?? 0)]
                }
            }
            let labelH = D.pageNumbers ? 60.0 : 0
            var start = 0
            while start < slots.count {
                let row = Array(slots[start..<min(slots.count, start + perRow)])
                if start > 0 { y += L.gapY }
                let rc = row.map(cells)
                let rowH = (rc.flatMap { $0.map(\.h) }.max() ?? H) + labelH
                var x = L.margin
                for cs in rc {
                    for c in cs {
                        if let k = c.k {
                            items.append(LayoutItem(kind: "image", source: src.id, unit: k, x: x, y: y, w: c.w, h: c.h))
                            if D.pageNumbers, !src.units[k].label.isEmpty {
                                items.append(LayoutItem(kind: "label", source: src.id, unit: k, x: x, y: y + c.h + 10, w: c.w, h: 40, text: src.units[k].label, size: labelSize))
                            }
                        }
                        x += c.w
                    }
                    right = max(right, x)
                    x += L.gapX
                }
                y += rowH
                start += perRow
            }
            y += L.gapY
        }
        let width = right + L.margin
        let headW = max(1200, right - L.margin)
        let fixedHead = head.map { LayoutItem(kind: $0.kind, x: $0.x, y: $0.y, w: headW, h: $0.h, text: $0.text, size: $0.size) }
        let fixedBooks = items.map { $0.kind == "book" ? LayoutItem(kind: "book", source: $0.source, x: $0.x, y: $0.y, w: headW, h: $0.h, text: $0.text, size: $0.size) : $0 }
        return SheetLayout(name: sheet.name, width: width, height: y - L.gapY + L.margin, items: fixedHead + fixedBooks)
    }
}
