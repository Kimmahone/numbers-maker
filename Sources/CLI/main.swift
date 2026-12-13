// ntb — 명령줄로 쓰는 엔진(화면 앱과 같은 엔진)
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
func say(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

let usage = """
ntb plan <파일> [옵션]      나눌 시트와 쪽을 미리 봅니다(JSON)
ntb make <파일...> [옵션]   Numbers 파일을 만듭니다(파일 한 개 = 결과 하나)
                           파일: PDF · 그림(PNG·JPG·HEIC…) · 그림 폴더 · PPT·Keynote · Word·Pages

나누기  --split toc|toc2|every:8|one|ranges   --ranges "3-12 1단원; 13-22 2단원"  --offset 0
책      --split-spreads(두 쪽 한 장 나누기)  --no-trim  --crop 0.03  --label-offset 0
배치    --layout spread|grid  --per-row 4  --page-height 800  --gap-x 80  --gap-y 160  --first-left
꾸미기  --no-title  --goal  --page-numbers  --no-lock
저장    --out <폴더>  --per-sheet  --quality light|normal|sharp  --app new|legacy  --no-verify
"""

struct CLIOptions {
    var command = ""
    var pdfs: [String] = []
    var split = "toc"
    var ranges: String?
    var offset = 0
    var src = SourceOpts()
    var job = JobSpec(sheets: [])
}

func parse(_ args: [String]) throws -> CLIOptions {
    var o = CLIOptions()
    var i = 0
    func value() throws -> String {
        i += 1
        guard i < args.count else { throw Fail("\(args[i - 1]) 뒤에 값이 필요합니다.") }
        return args[i]
    }
    func num() throws -> Double {
        let v = try value()
        guard let d = Double(v), d.isFinite else { throw Fail("숫자가 아닙니다: \(v)") }
        return d
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "plan", "make": if o.command.isEmpty { o.command = a } else { o.pdfs.append(a) }
        case "--split": o.split = try value()
        case "--ranges": o.ranges = try value(); o.split = "ranges"
        case "--offset": o.offset = Int(try num())
        case "--split-spreads": o.src.split = true
        case "--no-trim": o.src.trim = false
        case "--crop": o.src.crop = try num()
        case "--label-offset": o.src.offset = Int(try num())
        case "--layout": o.job.layout.mode = try value()
        case "--per-row": o.job.layout.perRow = max(1, Int(try num()))
        case "--page-height": o.job.layout.pageHeight = max(100, try num())
        case "--gap-x": o.job.layout.gapX = max(0, try num())
        case "--gap-y": o.job.layout.gapY = max(0, try num())
        case "--first-left": o.job.layout.firstLeft = true
        case "--no-title": o.job.deco.title = false
        case "--goal": o.job.deco.goal = true
        case "--page-numbers": o.job.deco.pageNumbers = true
        case "--no-lock": o.job.deco.lock = false
        case "--out": o.job.output.dir = try value()
        case "--per-sheet": o.job.output.mode = "perSheet"
        case "--quality": o.job.output.quality = try value()
        case "--app": o.job.output.app = try value()
        case "--no-verify": o.job.output.verify = false
        case "-h", "--help": print(usage); exit(0)
        default:
            if a.hasPrefix("--") { throw Fail("모르는 옵션입니다: \(a)\n\n\(usage)") }
            o.pdfs.append(a)
        }
        i += 1
    }
    guard ["plan", "make"].contains(o.command), !o.pdfs.isEmpty else { throw Fail(usage) }
    guard ["spread", "grid"].contains(o.job.layout.mode) else { throw Fail("--layout은 spread 또는 grid입니다.") }
    guard ["light", "normal", "sharp"].contains(o.job.output.quality) else { throw Fail("--quality는 light, normal, sharp 중 하나입니다.") }
    return o
}

func plan(_ s: PDFSource, _ o: CLIOptions) throws -> (String, [PlannedSheet]) {
    if o.split == "ranges" { return ("직접 쓴 쪽 범위", try Planner.ranges(o.ranges ?? "", s, offset: o.offset)) }
    if o.split.hasPrefix("every:") { return Planner.auto(s, mode: "every", every: Int(o.split.dropFirst(6)) ?? 8) }
    if o.split == "toc:2" { return Planner.auto(s, mode: "toc2") }
    return Planner.auto(s, mode: o.split)
}

func printJSON(_ v: Any) {
    if let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]), let s = String(data: d, encoding: .utf8) { print(s) }
}

do {
    let o = try parse(Array(CommandLine.arguments.dropFirst()))
    var all: [Any] = []
    var failed = false
    var books: [(path: String, item: Imported?, error: String?)] = []
    for path in o.pdfs {
        let r = Importer.load([URL(fileURLWithPath: (path as NSString).expandingTildeInPath)], log: { say($0) })
        books += r.items.map { (path, $0, nil) }
        books += r.errors.map { (path, nil, $0.message) }
    }
    for (n, b) in books.enumerated() {
        let path = b.path
        do {
            guard let it = b.item else { throw Fail(b.error ?? "넣지 못했습니다.") }
            let url = it.origins[0]
            let s = try PDFSource(id: "b\(n)", url: it.pdf, opts: o.src, kind: it.kind, origins: it.origins, name: it.name, isTemp: it.isTemp)
            let (how, sheets) = try plan(s, o)
            if o.command == "plan" {
                all.append(["pdf": url.path, "pages": s.pageCount, "units": s.units.count, "how": how,
                            "toc": s.toc.map { ["level": $0.level, "title": $0.title, "page": $0.page + 1] },
                            "sheets": sheets.map { ["name": $0.name, "first": $0.units.first! + 1, "last": $0.units.last! + 1, "count": $0.units.count] }])
                continue
            }
            say("[\(s.name)] \(s.pageCount)쪽 → 시트 \(sheets.count)개 (\(how))")
            var job = o.job
            job.sheets = sheets.map { JobSheet(name: $0.name, blocks: [JobBlock(source: s.id, units: $0.units)]) }
            let runner = JobRunner()
            var last = ""
            runner.onLog = { m in
                guard m != last else { return }
                last = m
                if m.hasPrefix("쪽 그림"), let n = Int(m.split(separator: " ")[2].split(separator: "/")[0]), n % 20 != 0 { return }
                say("  " + m)
            }
            let st = runner.run(job, sources: [s.id: s])
            if st.state != "done" { failed = true; say("✗ \(st.message)") }
            let enc = try JSONSerialization.jsonObject(with: JSONEncoder().encode(st))
            all.append(["pdf": url.path, "how": how, "status": enc])
        } catch {
            failed = true
            say("✗ \(path): \(error)")
            all.append(["pdf": path, "error": "\(error)"])
        }
    }
    try? FileManager.default.removeItem(at: Importer.workDir)   // 바꿔 둔 임시 PDF
    printJSON(all.count == 1 ? all[0] : all)
    exit(failed ? 1 : 0)
} catch {
    say("\(error)")
    exit(2)
}
