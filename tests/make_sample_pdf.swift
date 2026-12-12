// 시험용 가짜 교과서 PDF(30쪽, 목차 2단계)를 만듭니다.
// 사용: swift tests/make_sample_pdf.swift <출력.pdf>
import AppKit
import PDFKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
var box = CGRect(x: 0, y: 0, width: 595, height: 842)

struct Unit { let title: String; let start: Int; let lessons: [(String, Int)]; let color: NSColor }
let units = [
    Unit(title: "1. 물질의 상태", start: 3, lessons: [("1차시 고체와 액체", 4), ("2차시 기체", 7), ("3차시 정리", 10)], color: .systemTeal),
    Unit(title: "2. 동물의 한살이", start: 13, lessons: [("1차시 배추흰나비", 14), ("2차시 곤충의 한살이", 18)], color: .systemOrange),
    Unit(title: "3. 지구의 모습", start: 23, lessons: [("1차시 지구와 달", 24), ("2차시 정리", 28)], color: .systemPurple),
]

func unitFor(_ p: Int) -> Unit? { units.last { $0.start <= p } }

guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { fatalError("PDF context") }
for p in 1...30 {
    ctx.beginPDFPage(nil)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let u = unitFor(p)
    (u?.color ?? .systemGray).withAlphaComponent(0.18).setFill()
    NSBezierPath(rect: box).fill()
    let side = p % 2 == 0 ? "왼쪽" : "오른쪽"
    let head = p == 1 ? "시험용 과학 교과서" : p == 2 ? "차례" : (u?.title ?? "")
    (head as NSString).draw(at: NSPoint(x: 50, y: 760), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.black])
    ("\(p)" as NSString).draw(at: NSPoint(x: p % 2 == 0 ? 50 : 470, y: 330), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 140), .foregroundColor: NSColor.black])
    ("PDF \(p)쪽 · 펼침면 \(side)" as NSString).draw(at: NSPoint(x: 50, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.darkGray])
    for line in 0..<8 {
        NSColor.gray.setFill()
        NSBezierPath(rect: NSRect(x: 50, y: 680 - line * 34, width: 495 - (line % 3) * 60, height: 10)).fill()
    }
    ctx.endPDFPage()
}
ctx.closePDF()

// 파일에서 연 문서에 붙인 목차는 저장되지 않아, 빈 문서에 쪽을 옮겨 담은 뒤 목차를 붙입니다.
let drawn = PDFDocument(url: out)!
let doc = PDFDocument()
for i in 0..<drawn.pageCount { doc.insert(drawn.page(at: i)!.copy() as! PDFPage, at: i) }
let root = PDFOutline()
doc.outlineRoot = root
func add(_ parent: PDFOutline, _ label: String, _ page: Int) -> PDFOutline {
    let o = PDFOutline()
    o.label = label
    o.destination = PDFDestination(page: doc.page(at: page - 1)!, at: CGPoint(x: 0, y: 842))
    parent.insertChild(o, at: parent.numberOfChildren)
    return o
}
for u in units {
    let uo = add(root, u.title, u.start)
    for (t, pg) in u.lessons { _ = add(uo, t, pg) }
}
let tmp = out.deletingLastPathComponent().appendingPathComponent(".outline-\(UUID().uuidString).pdf")
guard doc.write(to: tmp) else { fatalError("목차 넣은 PDF 저장 실패") }
_ = try FileManager.default.replaceItemAt(out, withItemAt: tmp)
print("ok \(doc.pageCount)쪽, 목차 \(root.numberOfChildren)개")
