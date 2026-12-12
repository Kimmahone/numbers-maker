// 계산한 배치를 Numbers에 넣고 저장·확인합니다(AppleScript).
import Foundation
import AppKit

struct OutputResult: Codable {
    let path: String
    let sheets: Int
    let images: Int
    let mb: Double
    let verified: Bool?
    let detail: String
}

struct JobStatus: Codable {
    var state = "idle"          // idle | running | done | error | cancelled
    var phase = ""              // render | numbers | save | verify
    var done = 0
    var total = 0
    var message = ""
    var outputs: [OutputResult] = []
    var error: String?
    var elapsed: Double = 0
}

func appleScriptString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func numbersAppID(_ app: String) -> String { app == "legacy" ? "com.apple.iWork.Numbers" : "com.apple.Numbers" }

/// 고른 Numbers가 이 Mac에 없으면 설치된 다른 Numbers를 씁니다(예전 Numbers만 있는 Mac 등).
func resolvedNumbersApp(_ app: String) -> String {
    let has = { (a: String) in NSWorkspace.shared.urlForApplication(withBundleIdentifier: numbersAppID(a)) != nil }
    if has(app) { return app }
    let other = app == "legacy" ? "new" : "legacy"
    return has(other) ? other : app
}

/// 설치된 Numbers 정보
func numbersInfo() -> [String: Any] {
    var out: [String: Any] = [:]
    for (key, id) in [("new", "com.apple.Numbers"), ("legacy", "com.apple.iWork.Numbers")] {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let v = Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            out[key] = ["installed": true, "version": v, "name": url.deletingPathExtension().lastPathComponent]
        } else {
            out[key] = ["installed": false]
        }
    }
    return out
}

final class JobRunner {
    private let lock = NSLock()
    private var _status = JobStatus()
    private var cancelled = false
    private var current: Process?
    private var started = Date()
    var onLog: ((String) -> Void)?

    var status: JobStatus {
        lock.lock(); defer { lock.unlock() }
        var s = _status
        if s.state == "running" { s.elapsed = Date().timeIntervalSince(started) }
        return s
    }
    var isRunning: Bool { status.state == "running" }

    private func set(_ f: (inout JobStatus) -> Void) {
        lock.lock(); f(&_status); let m = _status.message; lock.unlock()
        onLog?(m)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = current
        lock.unlock()
        if let p = p, p.isRunning { p.terminate() }
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// 막히는(blocking) 실행. 앱에서는 뒤 스레드에서 부릅니다.
    @discardableResult
    func run(_ job: JobSpec, sources live: [String: PDFSource]) -> JobStatus {
        lock.lock()
        cancelled = false
        started = Date()
        _status = JobStatus(state: "running", phase: "render", message: "준비하는 중")
        lock.unlock()
        var openDocs: [String] = []
        let appID = numbersAppID(resolvedNumbersApp(job.output.app))
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            // 1) 같은 설정으로 PDF를 새로 열어 미리보기와 부딪히지 않게 합니다.
            var srcs: [String: PDFSource] = [:]
            for id in Set(job.sheets.flatMap { $0.blocks.map(\.source) }) {
                guard let s = live[id] else { throw Fail("책을 찾지 못했습니다. PDF를 다시 넣어 주세요.") }
                srcs[id] = try s.fresh()
            }
            let names = uniqueNames(job.sheets.map { cleanName($0.name) })
            var sheets = job.sheets
            for i in sheets.indices { sheets[i].name = names[i] }
            let layouts = sheets.map { Layout.compute($0, sources: srcs, job.layout, job.deco) }.filter { $0.imageCount > 0 }
            guard !layouts.isEmpty else { throw Fail("넣을 쪽이 없습니다. 시트에 쪽을 하나 이상 남겨 주세요.") }

            // 2) 그림 만들기
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let q = qualityPreset(job.output.quality)
            var files: [String: URL] = [:]
            var need: [(String, Int)] = []
            var seen = Set<String>()
            for l in layouts { for it in l.items where it.kind == "image" && seen.insert("\(it.source!)#\(it.unit!)").inserted { need.append((it.source!, it.unit!)) } }
            set { $0.phase = "render"; $0.total = need.count; $0.done = 0; $0.message = "쪽 그림 만드는 중" }
            for (n, (sid, k)) in need.enumerated() {
                if isCancelled { throw Fail("멈춤") }
                let url = work.appendingPathComponent("\(sid)-\(k).jpg")
                let ok: Bool = autoreleasepool {
                    guard let d = srcs[sid]!.jpeg(unit: k, longSide: q.longSide, quality: q.jpeg) else { return false }
                    return (try? d.write(to: url)) != nil
                }
                guard ok else { throw Fail("\(srcs[sid]!.name) \(k + 1)쪽 그림을 만들지 못했습니다.") }
                files["\(sid)#\(k)"] = url
                set { $0.done = n + 1; $0.message = "쪽 그림 \(n + 1)/\(need.count)" }
            }

            // 3) 저장할 곳
            let firstID = sheets.first(where: { !$0.blocks.isEmpty })?.blocks.first?.source
            let first = firstID.flatMap { srcs[$0] } ?? srcs.values.first!
            let dir = URL(fileURLWithPath: ((job.output.dir?.isEmpty == false ? job.output.dir! : first.url.deletingLastPathComponent().path) as NSString).expandingTildeInPath, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = safeFileName(job.output.baseName?.isEmpty == false ? job.output.baseName! : first.name)
            var groups: [(URL, [SheetLayout])] = []
            if job.output.mode == "perSheet" {
                let folder = uniqueURL(dir, base, ext: nil)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (i, l) in layouts.enumerated() {
                    groups.append((folder.appendingPathComponent(String(format: "%02d ", i + 1) + safeFileName(l.name) + ".numbers"), [l]))
                }
            } else {
                groups = [(uniqueURL(dir, base, ext: "numbers"), layouts)]
            }

            // 4) Numbers에 넣기
            try launchNumbers(appID)
            let totalSheets = layouts.count
            var sheetNo = 0
            set { $0.phase = "numbers"; $0.total = totalSheets; $0.done = 0; $0.message = "Numbers를 여는 중" }
            var results: [OutputResult] = []
            for (out, ls) in groups {
                let docID = try runScript("tell application id \(appleScriptString(appID)) to return id of (make new document)", label: "new")
                openDocs.append(docID)
                for (i, l) in ls.enumerated() {
                    if isCancelled { throw Fail("멈춤") }
                    sheetNo += 1
                    set { $0.done = sheetNo - 1; $0.message = "시트 \(sheetNo)/\(totalSheets): \(l.name)" }
                    _ = try runScript(sheetScript(appID: appID, docID: docID, first: i == 0, layout: l, files: files, deco: job.deco), label: "sheet")
                    set { $0.done = sheetNo }
                }
                set { $0.phase = "save"; $0.message = "저장하는 중: \(out.lastPathComponent)" }
                _ = try runScript("""
                    set outFile to POSIX file \(appleScriptString(out.path))
                    tell application id \(appleScriptString(appID))
                    with timeout of 1800 seconds
                    save document id \(appleScriptString(docID)) in outFile
                    close document id \(appleScriptString(docID)) saving no
                    end timeout
                    end tell
                    """, label: "save")
                openDocs.removeAll { $0 == docID }
                guard FileManager.default.fileExists(atPath: out.path) else { throw Fail("저장한 파일이 보이지 않습니다: \(out.path)") }
                var verified: Bool? = nil
                var detail = ""
                if job.output.verify {
                    set { $0.phase = "verify"; $0.message = "다시 열어 확인하는 중: \(out.lastPathComponent)" }
                    (verified, detail) = try verify(appID: appID, file: out, expected: ls)
                }
                results.append(OutputResult(path: out.path, sheets: ls.count, images: ls.reduce(0) { $0 + $1.imageCount },
                                            mb: Double(folderSize(out)) / 1_048_576, verified: verified, detail: detail))
            }
            set { $0.state = "done"; $0.phase = ""; $0.outputs = results; $0.message = "완성했습니다" }
        } catch {
            for d in openDocs {
                _ = try? runScript("tell application id \(appleScriptString(appID)) to close document id \(appleScriptString(d)) saving no", label: "close", allowCancelled: true)
            }
            let stopped = isCancelled
            set {
                $0.state = stopped ? "cancelled" : "error"
                $0.error = stopped ? nil : "\(error)"
                $0.message = stopped ? "멈췄습니다. 만들던 문서는 저장하지 않고 닫았습니다." : "\(error)"
            }
        }
        lock.lock(); _status.elapsed = Date().timeIntervalSince(started); let s = _status; lock.unlock()
        return s
    }

    // MARK: AppleScript

    private func sheetScript(appID: String, docID: String, first: Bool, layout l: SheetLayout, files: [String: URL], deco: DecoOpts) -> String {
        var s = "tell application id \(appleScriptString(appID))\nwith timeout of 1800 seconds\n"
        s += "set d to document id \(appleScriptString(docID))\n"
        if first {
            s += "set sh to sheet 1 of d\nset name of sh to \(appleScriptString(l.name))\n"
        } else {
            s += "tell d to set sh to make new sheet with properties {name:\(appleScriptString(l.name))}\n"
        }
        s += "try\ndelete every table of sh\nend try\ntell sh\n"
        for it in l.items {
            let x = Int(it.x.rounded()), y = Int(it.y.rounded())
            if it.kind == "image" {
                // 잠금까지 만들 때 한 번에 넣습니다(명령 수가 곧 걸리는 시간).
                s += "make new image with properties {file:(POSIX file \(appleScriptString(files["\(it.source!)#\(it.unit!)"]!.path))), position:{\(x), \(y)}, height:\(Int(it.h.rounded()))\(deco.lock ? ", locked:true" : "")}\n"
            } else {
                let bold = it.kind == "title" || it.kind == "book"
                let font = appleScriptString(bold ? "AppleSDGothicNeo-Bold" : "AppleSDGothicNeo-Regular")
                let color = it.kind == "label" ? "{26000, 26000, 26000}" : "{4000, 4400, 4800}"
                let lockIt = deco.lock && it.kind == "label" ? ", locked:true" : ""
                s += "set t to make new text item with properties {object text:\(appleScriptString(it.text ?? "")), position:{\(x), \(y)}, width:\(Int(it.w.rounded()))\(lockIt)}\n"
                s += "try\nset properties of object text of t to {font:\(font), size:\(Int(it.size ?? 36)), color:\(color)}\nend try\n"
            }
        }
        s += "end tell\nend timeout\nend tell\nreturn \"ok\"\n"
        return s
    }

    private func verify(appID: String, file: URL, expected: [SheetLayout]) throws -> (Bool, String) {
        let out = try runScript("""
            set inFile to POSIX file \(appleScriptString(file.path))
            tell application id \(appleScriptString(appID))
            with timeout of 600 seconds
            set d to open inFile
            set r to ""
            repeat with sh in sheets of d
            set r to r & (name of sh) & tab & (count of images of sh) & tab & (count of text items of sh) & tab & (count of tables of sh) & linefeed
            end repeat
            close d saving no
            end timeout
            end tell
            return r
            """, label: "verify")
        let rows = out.split(separator: "\n").map { $0.components(separatedBy: "\t") }.filter { $0.count >= 4 }
        var ok = rows.count == expected.count
        var bad: [String] = []
        for (i, e) in expected.enumerated() {
            guard i < rows.count else { break }
            let r = rows[i]
            if r[0] != e.name || Int(r[1]) != e.imageCount || Int(r[2]) != e.textCount || r[3] != "0" {
                ok = false
                bad.append("\(e.name): 그림 \(r[1])/\(e.imageCount), 글상자 \(r[2])/\(e.textCount)")
            }
        }
        if rows.count != expected.count { bad.append("시트 \(rows.count)/\(expected.count)") }
        return (ok, ok ? "시트 \(rows.count)개 모두 그림·글상자 수가 맞습니다" : bad.joined(separator: "; "))
    }

    func launchNumbers(_ appID: String) throws {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) != nil else {
            throw Fail(appID == "com.apple.Numbers" ? "Numbers를 찾지 못했습니다. App Store에서 Numbers를 설치해 주세요." : "예전 Numbers(14.5)를 찾지 못했습니다.")
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", appID]
        try open.run()
        open.waitUntilExit()
        for _ in 0..<60 {
            if (try? runScript("tell application id \(appleScriptString(appID)) to get version", label: "launch")) != nil { return }
            if isCancelled { throw Fail("멈춤") }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw Fail("Numbers가 대답하지 않습니다. Numbers에 열린 안내 창이 있으면 닫고 다시 해 주세요.")
    }

    @discardableResult
    func runScript(_ source: String, label: String, allowCancelled: Bool = false) throws -> String {
        if !allowCancelled && isCancelled { throw Fail("멈춤") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(label)-\(UUID().uuidString).applescript")
        try source.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = [file.path]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        lock.lock(); current = p; lock.unlock()
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let edata = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        lock.lock(); current = nil; lock.unlock()
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard p.terminationStatus == 0 else {
            if !allowCancelled && isCancelled { throw Fail("멈춤") }
            let e = String(data: edata, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if e.contains("-1743") {
                throw Fail("Numbers를 다룰 권한이 없습니다. 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 이 앱의 Numbers를 켠 뒤 다시 해 주세요.")
            }
            if e.contains("-600") { throw Fail("Numbers가 실행 중이 아닙니다. 잠시 뒤 다시 해 주세요.") }
            throw Fail("Numbers 자동화가 실패했습니다(\(label)): \(e.isEmpty ? "알 수 없는 오류" : e)")
        }
        return text
    }
}

// MARK: 파일 도움

func safeFileName(_ s: String) -> String {
    let bad = CharacterSet(charactersIn: "/:\\\0")
    let cleaned = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
    let t = cleanName(cleaned, limit: 80).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return t.isEmpty ? "Numbers 교과서" : t
}

func uniqueURL(_ dir: URL, _ base: String, ext: String?) -> URL {
    func make(_ n: Int) -> URL {
        let name = n == 1 ? base : "\(base) (\(n))"
        return ext.map { dir.appendingPathComponent("\(name).\($0)") } ?? dir.appendingPathComponent(name, isDirectory: true)
    }
    var n = 1
    while FileManager.default.fileExists(atPath: make(n).path) { n += 1 }
    return make(n)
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

/// 품질 설정으로 쪽 몇 장을 실제로 만들어 파일 크기를 어림합니다.
func estimateMB(_ job: JobSpec, sources: [String: PDFSource]) -> (images: Int, mb: Double) {
    var keys: [(String, Int)] = []
    var seen = Set<String>()
    for sh in job.sheets { for b in sh.blocks where sources[b.source] != nil { for k in b.units where seen.insert("\(b.source)#\(k)").inserted { keys.append((b.source, k)) } } }
    guard !keys.isEmpty else { return (0, 0) }
    let q = qualityPreset(job.output.quality)
    let picks = [keys[keys.count / 5], keys[keys.count / 2], keys[(keys.count * 4) / 5]]
    var bytes = 0, n = 0
    for (sid, k) in picks {
        guard let s = sources[sid] else { continue }
        let d: Data? = s.queue.sync { autoreleasepool { s.jpeg(unit: k, longSide: q.longSide, quality: q.jpeg) } }
        if let d = d { bytes += d.count; n += 1 }
    }
    guard n > 0 else { return (keys.count, 0) }
    return (keys.count, Double(bytes) / Double(n) * Double(keys.count) / 1_048_576 * 1.05)
}
