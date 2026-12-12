// 시트 자동 나누기: 목차 / 몇 쪽씩 / 한 시트 / 쪽 범위
import Foundation

struct PlannedSheet: Codable { let name: String; let units: [Int] }

enum Planner {
    static func rangeName(_ s: PDFSource, _ a: Int, _ b: Int) -> String {
        let la = s.units[a].label.isEmpty ? "(\(a + 1))" : s.units[a].label
        let lb = s.units[b].label.isEmpty ? "(\(b + 1))" : s.units[b].label
        return a == b ? "\(la)쪽" : "\(la)-\(lb)쪽"
    }

    static func every(_ s: PDFSource, _ n: Int) -> [PlannedSheet] {
        let count = s.units.count, n = max(1, n)
        return stride(from: 0, to: count, by: n).map { a in
            let b = min(count, a + n) - 1
            return PlannedSheet(name: rangeName(s, a, b), units: Array(a...b))
        }
    }

    /// mode: toc(단원) | toc2(한 단계 더) | every | one
    static func auto(_ s: PDFSource, mode: String, every n: Int = 8) -> (how: String, sheets: [PlannedSheet]) {
        let count = s.units.count
        switch mode {
        case "every":
            return ("\(max(1, n))쪽씩", named(every(s, n)))
        case "one":
            return ("한 시트에 모두", [PlannedSheet(name: cleanName(s.name), units: Array(0..<count))])
        default:
            let toc = s.toc
            let maxLevel = toc.map(\.level).max() ?? 0
            var base = 0
            if maxLevel > 0 {
                for l in 1...maxLevel where Set(toc.filter { $0.level <= l }.map(\.page)).count >= 2 { base = l; break }
            }
            guard base > 0 else { return ("목차가 없어 8쪽씩", named(every(s, 8))) }
            let level = mode == "toc2" ? min(maxLevel, base + 1) : base
            // 같은 쪽에서 시작하는 항목은 가장 깊은(구체적인) 제목을 씁니다.
            var byUnit: [Int: TocEntry] = [:]
            for e in toc where e.level <= level {
                let u = s.unitForPage(e.page)
                if let old = byUnit[u], old.level >= e.level { continue }
                byUnit[u] = e
            }
            let starts = byUnit.keys.sorted()
            var out: [PlannedSheet] = []
            if let f = starts.first, f > 0 { out.append(PlannedSheet(name: "앞부분", units: Array(0..<f))) }
            for (i, a) in starts.enumerated() {
                let b = i + 1 < starts.count ? starts[i + 1] - 1 : count - 1
                guard b >= a else { continue }
                let t = byUnit[a]!.title
                out.append(PlannedSheet(name: t.isEmpty ? rangeName(s, a, b) : t, units: Array(a...b)))
            }
            let how = level == base ? "목차 \(level)단계(\(starts.count)개)" : "목차 \(level)단계까지(\(starts.count)개)"
            return (how, named(out))
        }
    }

    /// "3-12 1단원; 13-22 2단원" 꼴. 숫자는 쪽 순서(1부터, 나누기를 켜면 반쪽 기준) + offset.
    static func ranges(_ text: String, _ s: PDFSource, offset: Int = 0) throws -> [PlannedSheet] {
        let count = s.units.count
        let items = text.components(separatedBy: CharacterSet(charactersIn: ";\n\r")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let re = try NSRegularExpression(pattern: #"^(\d+)\s*(?:[-~–]\s*(\d+))?\s*(.*)$"#)
        var out: [PlannedSheet] = []
        for item in items {
            let ns = item as NSString
            guard let m = re.firstMatch(in: item, range: NSRange(location: 0, length: ns.length)) else {
                throw Fail("쪽 범위를 읽지 못했습니다: \"\(item)\" (예: 3-12 1단원)")
            }
            let a0 = Int(ns.substring(with: m.range(at: 1)))!
            let b0 = m.range(at: 2).location != NSNotFound ? Int(ns.substring(with: m.range(at: 2)))! : a0
            let a = a0 + offset, b = b0 + offset
            guard a >= 1, b >= a, b <= count else { throw Fail("\"\(item)\": 쪽 번호는 \(1 - offset)~\(count - offset) 사이로 써 주세요.") }
            let title = cleanName(ns.substring(with: m.range(at: 3)))
            out.append(PlannedSheet(name: title.isEmpty ? rangeName(s, a - 1, b - 1) : title, units: Array((a - 1)...(b - 1))))
        }
        guard !out.isEmpty else { throw Fail("쪽 범위가 비어 있습니다.") }
        return named(out)
    }

    private static func named(_ sheets: [PlannedSheet]) -> [PlannedSheet] {
        let names = uniqueNames(sheets.map(\.name))
        return zip(sheets, names).map { PlannedSheet(name: $1, units: $0.units) }
    }
}
