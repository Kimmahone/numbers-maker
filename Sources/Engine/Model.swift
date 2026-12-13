// 엔진이 주고받는 자료 모양. 화면(JS)·명령줄·Numbers 자동화가 함께 씁니다.
import Foundation

struct Fail: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

/// 파일(책)마다 고르는 처리
struct SourceOpts: Codable, Equatable {
    var split = false   // 두 쪽이 한 장에 든 가로 쪽을 반으로 나누기(펼침면 스캔). 저절로 켜지 않습니다.
    var trim = true     // 인쇄용 재단선·도련(TrimBox)이 있으면 빼기
    var crop = 0.0      // 가장자리 자르기(한 변 비율, 0~0.2)
    var offset = 0      // 쪽 번호 맞추기: 보이는 번호 = 쪽 순서 + offset
    var rot: [Int: Int] = [:]  // PDF 쪽(0부터)마다 시계 방향 돌리기: 90 | 180 | 270
}

/// Numbers에 그림 한 장으로 들어가는 단위. 보통 PDF 한 쪽, 나누기를 켜면 반쪽.
struct Unit: Codable {
    let p: Int          // PDF 쪽(0부터)
    let part: String    // full | left | right
    let w: Double       // 표시 크기(pt, 돌린 뒤)
    let h: Double
    let label: String   // 쪽 번호로 보일 글
    var rot = 0         // 이 쪽을 돌린 각도
    /// 가로로 넓은 쪽(슬라이드·가로 PDF). 펼침면 배치에서 짝을 짓지 않고 혼자 놓습니다.
    var wide: Bool { w / max(1, h) > 1.1 }
}

struct TocEntry: Codable { let level: Int; let title: String; let page: Int }

struct JobBlock: Codable {
    var source: String
    var units: [Int]
    var scale: [Double]? = nil   // units와 같은 순서로 쪽마다 크기 배율(1 = 기본)
}
struct JobSheet: Codable { var name: String; var blocks: [JobBlock] }

struct LayoutOpts: Codable {
    var mode = "spread"     // spread | grid
    var perRow = 4
    var pageHeight = 800.0
    var gapX = 80.0
    var gapY = 160.0
    var margin = 100.0
    var firstLeft = false
}

struct DecoOpts: Codable {
    var title = true
    var goal = false
    var goalText = "학습 목표: "
    var pageNumbers = false
    var lock = true
}

struct OutputOpts: Codable {
    var dir: String?
    var baseName: String?
    var mode = "single"     // single | perSheet
    var quality = "normal"  // light | normal | sharp
    var app = "new"         // new | legacy
    var verify = true
}

struct JobSpec: Codable {
    var sheets: [JobSheet]
    var layout = LayoutOpts()
    var deco = DecoOpts()
    var output = OutputOpts()
}

/// 그림 품질 묶음
func qualityPreset(_ q: String) -> (longSide: Int, jpeg: Double) {
    switch q {
    case "light": return (1400, 0.72)
    case "sharp": return (2800, 0.9)
    default: return (2000, 0.82)
    }
}

/// 시트 한 장에 놓일 것들(좌표는 Numbers pt)
struct LayoutItem: Codable {
    let kind: String            // image | title | goal | label | book
    var source: String? = nil
    var unit: Int? = nil
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    var text: String? = nil
    var size: Double? = nil
}

struct SheetLayout: Codable {
    let name: String
    let width: Double
    let height: Double
    let items: [LayoutItem]
    var imageCount: Int { items.filter { $0.kind == "image" }.count }
    var textCount: Int { items.filter { $0.kind != "image" }.count }
}

func cleanName(_ s: String, limit: Int = 60) -> String {
    let flat = s.components(separatedBy: .newlines).joined(separator: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .trimmingCharacters(in: .whitespaces)
    return String(flat.prefix(limit))
}

func uniqueNames(_ names: [String], fallback: String = "시트") -> [String] {
    var seen: [String: Int] = [:]
    return names.map { raw in
        let base = raw.isEmpty ? fallback : raw
        let n = (seen[base] ?? 0) + 1
        seen[base] = n
        return n == 1 ? base : "\(base) (\(n))"
    }
}
