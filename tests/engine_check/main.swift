// 엔진 점검: 그림·폴더 넣기, 가로 쪽, 쪽마다 크기, 돌리기, 고른 쪽 PDF 저장
// 1) 시험 파일:  swiftc -O -o /tmp/mk tests/make_inputs.swift && /tmp/mk <입력폴더>
// 2) 점검:      swiftc -O -o /tmp/chk Sources/Engine/*.swift tests/engine_check/main.swift && /tmp/chk <입력폴더> <결과폴더>
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

let base = URL(fileURLWithPath: CommandLine.arguments[1])
let out = URL(fileURLWithPath: CommandLine.arguments[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var bad = 0
func ok(_ c: Bool, _ m: String) { print((c ? "✓ " : "✗ ") + m); if !c { bad += 1 } }
func png(_ s: PDFSource, _ k: Int, _ name: String) {
    guard let img = s.render(unit: k, longSide: 300) else { ok(false, "render \(name)"); return }
    let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name + ".png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

// 1) 그림 폴더
let r = Importer.load([base.appendingPathComponent("활동 사진")])
ok(r.items.count == 1 && r.errors.isEmpty, "그림 폴더 → 책 1권")
let it = r.items[0]
ok(it.origins.map(\.lastPathComponent) == ["1.png", "2.jpg", "3 누운 사진.jpg", "10.jpg"], "이름 순서 1,2,3,10: \(it.origins.map(\.lastPathComponent))")
let img = try PDFSource(id: "i", url: it.pdf, kind: it.kind, origins: it.origins, name: it.name, isTemp: true)
ok(img.name == "활동 사진" && img.kind == .images, "이름·종류: \(img.name) \(img.kind)")
let sz = img.units.map { "\(Int($0.w))x\(Int($0.h))" }
print("  크기:", sz)
ok(img.units[2].h > img.units[2].w, "EXIF로 누운 사진이 세로로 바로 섬")
ok(img.units[1].wide && img.units[3].wide && !img.units[0].wide, "가로 사진 wide 표시")
ok(!img.spreadLikely, "그림은 펼침면 안내 안 함")
for k in 0..<img.units.count { png(img, k, "img-\(k + 1)") }
ok(img.folder.lastPathComponent == "활동 사진", "저장 폴더 = 원래 폴더: \(img.folder.path)")

var Ls = LayoutOpts(); Ls.perRow = 10
let li = Layout.compute(JobSheet(name: "사진", blocks: [JobBlock(source: "i", units: [0, 1, 2, 3])]), sources: ["i": img], Ls, DecoOpts())
let lx = li.items.filter { $0.kind == "image" }
ok(zip(lx, lx.dropFirst()).allSatisfy { abs($1.x - ($0.x + $0.w) - Ls.gapX) < 0.5 }, "사진은 펼침면에서도 짝 없이 한 장씩(빈 반쪽 없음)")

// 2) 낱장 그림 여러 장
let r2 = Importer.load(["1.png", "2.jpg"].map { base.appendingPathComponent("활동 사진/\($0)") })
ok(r2.items.count == 1 && r2.items[0].name == "1 외 1장", "낱장 2장 → 「1 외 1장」: \(r2.items.first?.name ?? "")")
// 넣을 수 없는 형식
let tmpH = out.appendingPathComponent("문서.hwp"); try? Data("x".utf8).write(to: tmpH)
let r3 = Importer.load([tmpH])
ok(r3.items.isEmpty && (r3.errors.first?.message.contains("PDF로 저장") ?? false), "HWP 안내: \(r3.errors.first?.message ?? "")")

// 3) 가로 PDF: 저절로 나누지 않음
let land = try PDFSource(id: "l", url: base.appendingPathComponent("가로 슬라이드.pdf"))
ok(land.units.count == 6 && land.units.allSatisfy { $0.part == "full" && $0.wide }, "가로 PDF 6쪽 그대로(나누지 않음)")
ok(land.spreadLikely, "가로 PDF는 펼침면 스캔일 수도 있어 안내만(spreadLikely)")
var L = LayoutOpts(); L.perRow = 2
let D = DecoOpts()
let lay = Layout.compute(JobSheet(name: "가로", blocks: [JobBlock(source: "l", units: [0, 1, 2, 3, 4, 5])]), sources: ["l": land], L, D)
let imgs = lay.items.filter { $0.kind == "image" }
ok(imgs.count == 6, "그림 6장")
let rows = Dictionary(grouping: imgs, by: { Int($0.y) }).count
ok(rows == 3, "가로 쪽은 혼자: 한 줄 2칸 → 3줄 (\(rows)줄)")
ok(abs(imgs[0].w / imgs[0].h - 960.0 / 540.0) < 0.01, "가로 비율 유지 \(Int(imgs[0].w))x\(Int(imgs[0].h))")
ok(imgs[1].x - (imgs[0].x + imgs[0].w) == L.gapX, "가로 쪽 사이에 빈 짝 자리 없음")

// 4) 섞인 PDF: 세로는 짝, 가로는 혼자
let mixed = try PDFSource(id: "m", url: base.appendingPathComponent("섞인 쪽.pdf"))
var L2 = LayoutOpts(); L2.perRow = 10
let lm = Layout.compute(JobSheet(name: "섞임", blocks: [JobBlock(source: "m", units: [0, 1, 2, 3, 4])]), sources: ["m": mixed], L2, D)
let mi = lm.items.filter { $0.kind == "image" }
let xs = mi.map { Int($0.x) }
print("  섞인 쪽 x:", xs, mi.map { Int($0.w) })
// 1쪽(오른쪽, 혼자 칸: 빈 왼쪽 + 1쪽), 2쪽 가로 혼자, 3쪽(오른쪽 → 빈 왼쪽+3), 4쪽(왼쪽)… 
ok(mi.count == 5, "섞인 쪽 그림 5장")

// 5) 쪽마다 크기
var L3 = LayoutOpts(); L3.mode = "grid"; L3.perRow = 3
let ls = Layout.compute(JobSheet(name: "크기", blocks: [JobBlock(source: "m", units: [0, 2, 3], scale: [1, 1.5, 0.5])]), sources: ["m": mixed], L3, D)
let si = ls.items.filter { $0.kind == "image" }
ok(si.map { Int($0.h) } == [800, 1200, 400], "쪽마다 높이 800/1200/400: \(si.map { Int($0.h) })")
let D2 = DecoOpts(title: true, goal: false, goalText: "", pageNumbers: true, lock: true)
let ls2 = Layout.compute(JobSheet(name: "크기", blocks: [JobBlock(source: "m", units: [0, 2], scale: [1, 1.5]), JobBlock(source: "m", units: [3])]), sources: ["m": mixed], L3, D2)
let labels = ls2.items.filter { $0.kind == "label" }
ok(labels.count == 3 && Int(labels[1].y) == Int(si[1].y + 1200 + 10), "쪽 번호는 각 그림 바로 아래")
let rowsY = Set(ls2.items.filter { $0.kind == "image" }.map { Int($0.y) })
print("  줄 y:", rowsY.sorted())
ok(Int(ls2.items.filter { $0.kind == "image" }.last!.y) == 260 + 1200 + 60 + 160 + 40, "큰 쪽이 있는 줄은 그만큼 높게")

// 6) 돌리기
var o = mixed.opts; o.rot = [0: 90, 2: 180, 3: 270]
mixed.update(o)
ok(Int(mixed.units[0].w) == 842 && Int(mixed.units[0].h) == 595 && mixed.units[0].rot == 90 && mixed.units[0].wide, "1쪽 90° → 가로 842x595")
ok(Int(mixed.units[2].w) == 595, "180°는 크기 그대로")
for k in [0, 2, 3] { png(mixed, k, "rot-\(k + 1)-\(mixed.units[k].rot)") }
png(mixed, 1, "rot-2-0")

// 7) 고른 쪽만 PDF로
let doc = PDFDocument()
for (s, k) in [(mixed, 0), (land, 3), (img, 2)] { if let p = s.exportPage(unit: k) { doc.insert(p, at: doc.pageCount) } }
let ex = out.appendingPathComponent("고른 쪽.pdf")
ok(doc.write(to: ex), "고른 쪽 PDF 저장")
let back = PDFDocument(url: ex)!
ok(back.pageCount == 3, "3쪽")
let b0 = PDFSource.displaySize(back.page(at: 0)!, .cropBox)
ok(b0.width > b0.height, "돌린 쪽이 PDF에서도 돌아가 있음 \(b0)")
let ext = try PDFSource(id: "x", url: ex)
for k in 0..<3 { png(ext, k, "extract-\(k + 1)") }
// 자르기 켠 쪽은 그림으로
var oc = land.opts; oc.crop = 0.1; land.update(oc)
let cp = land.exportPage(unit: 0)!
ok(abs(cp.bounds(for: .mediaBox).width - 960 * 0.8) < 2, "가장자리 자른 쪽은 자른 크기 그림: \(cp.bounds(for: .mediaBox).size)")
let cd = PDFDocument(); cd.insert(cp, at: 0); let cu = out.appendingPathComponent("자른 쪽.pdf"); cd.write(to: cu)
let cs = try PDFSource(id: "c", url: cu); png(cs, 0, "crop-1")
print("  자른 쪽 PDF 크기:", (try? FileManager.default.attributesOfItem(atPath: cu.path)[.size]) ?? 0)
try? FileManager.default.removeItem(at: Importer.workDir)
print(bad == 0 ? "모두 통과" : "실패 \(bad)개")
exit(bad == 0 ? 0 : 1)
