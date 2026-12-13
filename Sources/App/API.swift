// 화면이 부르는 기능들
import Foundation
import AppKit
import PDFKit
import UniformTypeIdentifiers

final class AppAPI {
    let webRoot: URL
    let appName: String
    let appVersion: String
    private let lock = NSLock()
    private var sources: [String: PDFSource] = [:]
    private var order: [String] = []
    private var nextID = 1
    private var madeFiles = Set<String>()
    /// 파일 넣기는 PPT·Word를 바꾸느라 오래 걸릴 수 있어 뒤에서 하고, 화면은 상태를 물어봅니다.
    private var imports: [String: (done: Bool, message: String, result: [String: Any])] = [:]
    let runner = JobRunner()
    private static let settingsKey = "ntb.settings.v1"

    init(webRoot: URL, appName: String, appVersion: String) {
        self.webRoot = webRoot.standardizedFileURL
        self.appName = appName
        self.appVersion = appVersion
    }

    private func source(_ id: String) -> PDFSource? { lock.lock(); defer { lock.unlock() }; return sources[id] }
    private var allSources: [String: PDFSource] { lock.lock(); defer { lock.unlock() }; return sources }

    func handle(_ r: HTTPRequest) -> HTTPResponse {
        if r.path == "/thumb" { return thumb(r) }
        if !r.path.hasPrefix("/api/") { return staticFile(r.path) }
        let body = (try? JSONSerialization.jsonObject(with: r.body.isEmpty ? Data("{}".utf8) : r.body)) as? [String: Any] ?? [:]
        do {
            switch r.path {
            case "/api/info": return info()
            case "/api/sources/add": return startImport((body["paths"] as? [String]) ?? [])
            case "/api/sources/add/status": return importStatus(body["job"] as? String ?? "")
            case "/api/sources/pick": return .json(["paths": pickFiles()])  // 넣기는 화면이 따로 부릅니다(바꾸는 동안 안내).
            case "/api/sources/update": return try updateSource(body)
            case "/api/sources/rotate": return try rotate(body)
            case "/api/sources/remove":
                lock.lock(); let id = body["id"] as? String ?? ""; let gone = sources[id]; sources[id] = nil; order.removeAll { $0 == id }; lock.unlock()
                if let g = gone, g.isTemp { try? FileManager.default.removeItem(at: g.url) }  // 바꿔 둔 임시 PDF
                return .json(["ok": true])
            case "/api/extract": return try extract(body)
            case "/api/sources/order":
                // 주 교재를 바꾸면 순서를 기억합니다(화면을 다시 열어도 같은 순서).
                let ids = body["ids"] as? [String] ?? []
                lock.lock(); if Set(ids) == Set(order) && ids.count == order.count { order = ids }; lock.unlock()
                return .json(["ok": true])
            case "/api/plan": return try plan(body)
            case "/api/layout":
                let job = try decodeJob(r.body)
                let srcs = allSources
                return .encodable(job.sheets.map { Layout.compute($0, sources: srcs, job.layout, job.deco) })
            case "/api/estimate":
                let job = try decodeJob(r.body)
                let e = estimateMB(job, sources: allSources)
                return .json(["images": e.images, "mb": e.mb])
            case "/api/folder/pick": return pickFolder()
            case "/api/make": return try make(r.body)
            case "/api/status": return .encodable(runner.status)
            case "/api/cancel": runner.cancel(); return .json(["ok": true])
            case "/api/reveal", "/api/open": return try openMade(body["path"] as? String ?? "", reveal: r.path == "/api/reveal")
            case "/api/settings/save":
                if let s = body["settings"], let d = try? JSONSerialization.data(withJSONObject: s), d.count < 64 * 1024 {
                    UserDefaults.standard.set(String(data: d, encoding: .utf8), forKey: AppAPI.settingsKey)
                }
                return .json(["ok": true])
            default: return .error("없는 기능입니다: \(r.path)", status: 404)
            }
        } catch {
            return .error("\(error)")
        }
    }

    // MARK: 정보·설정

    private func info() -> HTTPResponse {
        var settings: Any = NSNull()
        if let s = UserDefaults.standard.string(forKey: AppAPI.settingsKey), let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) { settings = o }
        return .json(["name": appName, "version": appVersion, "numbers": numbersInfo(), "settings": settings,
                      "sources": order.compactMap { source($0) }.map(sourceInfo)])
    }

    // MARK: 책

    private func startImport(_ paths: [String]) -> HTTPResponse {
        let id = UUID().uuidString
        lock.lock(); imports[id] = (false, "파일을 넣는 중", [:]); lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let r = self.addSources(paths, progress: { m in self.lock.lock(); self.imports[id]?.message = m; self.lock.unlock() })
            self.lock.lock(); self.imports[id] = (true, "", r); self.lock.unlock()
        }
        return .json(["job": id])
    }

    private func importStatus(_ id: String) -> HTTPResponse {
        lock.lock(); defer { lock.unlock() }
        guard let j = imports[id] else { return .error("넣기 작업을 찾지 못했습니다.", status: 404) }
        if !j.done { return .json(["done": false, "message": j.message]) }
        imports[id] = nil
        var r = j.result
        r["done"] = true
        return .json(r)
    }

    /// PDF·그림·슬라이드·문서를 넣습니다. 그림은 함께 넣은 것끼리 한 권, 나머지는 파일마다 한 권.
    /// 가로 쪽은 그대로 둡니다(두 쪽 한 장 나누기는 사용자가 켭니다).
    func addSources(_ paths: [String], progress: @escaping (String) -> Void = { _ in }) -> [String: Any] {
        var added: [[String: Any]] = []
        var errors: [[String: String]] = []
        let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        let existing = allSources.values
        // 이미 넣은 파일은 다시 바꾸지 않습니다.
        let r = Importer.load(urls, already: { u in existing.contains(where: { $0.origins.count == 1 && $0.origins[0] == u }) }, log: progress)
        for e in r.errors { errors.append(["path": e.path, "message": e.message]) }
        for it in r.items {
            if it.kind == .images, existing.contains(where: { $0.kind == .images && $0.origins == it.origins }) {
                errors.append(["path": it.origins[0].path, "message": "이미 넣은 그림입니다: \(it.name)"])
                try? FileManager.default.removeItem(at: it.pdf)
                continue
            }
            do {
                lock.lock(); let id = "b\(nextID)"; nextID += 1; lock.unlock()
                let s = try PDFSource(id: id, url: it.pdf, kind: it.kind, origins: it.origins, name: it.name, isTemp: it.isTemp)
                lock.lock(); sources[id] = s; order.append(id); lock.unlock()
                added.append(sourceInfo(s))
                if !it.skipped.isEmpty { errors.append(["path": it.origins[0].path, "message": "읽지 못한 그림 \(it.skipped.count)장: \(it.skipped.prefix(3).joined(separator: ", "))"]) }
            } catch {
                if it.isTemp { try? FileManager.default.removeItem(at: it.pdf) }
                errors.append(["path": it.origins[0].path, "message": "\(error)"])
            }
        }
        return ["sources": added, "errors": errors]
    }

    /// 고른 PDF 쪽들을 시계 방향으로 돌립니다(by: 90 | -90 | 180). 이 쪽이 놓인 모든 곳에 함께 적용됩니다.
    private func rotate(_ body: [String: Any]) throws -> HTTPResponse {
        guard let s = source(body["id"] as? String ?? "") else { throw Fail("책을 찾지 못했습니다.") }
        let pages = (body["pages"] as? [Int] ?? []).filter { $0 >= 0 && $0 < s.pageCount }
        let by = body["by"] as? Int ?? 90
        var opts = s.opts
        for p in pages { opts.rot[p] = (((opts.rot[p] ?? 0) + by) % 360 + 360) % 360 }
        if body["reset"] as? Bool == true { for p in pages { opts.rot[p] = nil } }
        s.queue.sync { s.update(opts) }
        return .json(sourceInfo(s))
    }

    /// 고른 쪽만 새 PDF로 저장합니다(저장할 곳은 사용자가 고릅니다).
    private func extract(_ body: [String: Any]) throws -> HTTPResponse {
        let items = (body["items"] as? [[String: Any]] ?? []).compactMap { d -> (PDFSource, Int)? in
            guard let s = source(d["source"] as? String ?? ""), let u = d["unit"] as? Int, u >= 0, u < s.units.count else { return nil }
            return (s, u)
        }
        guard let first = items.first?.0 else { throw Fail("저장할 쪽을 골라 주세요.") }
        let suggested = safeFileName(cleanName(body["name"] as? String ?? "") .isEmpty ? "\(first.name) 고른 쪽" : cleanName(body["name"] as? String ?? ""))
        let target: URL? = DispatchQueue.main.sync {
            let p = NSSavePanel()
            p.title = "고른 쪽을 PDF로 저장"
            p.prompt = "저장"
            p.allowedContentTypes = [.pdf]
            p.nameFieldStringValue = suggested + ".pdf"
            p.directoryURL = first.folder
            p.canCreateDirectories = true
            NSApp.activate(ignoringOtherApps: true)
            return p.runModal() == .OK ? p.url : nil
        }
        guard let out = target else { return .json(["cancelled": true]) }
        let doc = PDFDocument()
        for (s, u) in items {
            let page: PDFPage? = s.queue.sync { autoreleasepool { s.exportPage(unit: u) } }
            guard let pg = page else { throw Fail("\(s.name) \(u + 1)번째 쪽을 옮기지 못했습니다.") }
            doc.insert(pg, at: doc.pageCount)
        }
        guard doc.write(to: out) else { throw Fail("PDF를 저장하지 못했습니다: \(out.lastPathComponent)") }
        lock.lock(); madeFiles.insert(out.path); lock.unlock()
        return .json(["path": out.path, "pages": doc.pageCount])
    }

    /// 앱을 끝낼 때 바꿔 둔 임시 PDF를 지웁니다.
    func cleanup() {
        try? FileManager.default.removeItem(at: Importer.workDir)
    }

    private func updateSource(_ body: [String: Any]) throws -> HTTPResponse {
        guard let s = source(body["id"] as? String ?? "") else { throw Fail("책을 찾지 못했습니다.") }
        let o = body["opts"] as? [String: Any] ?? [:]
        var opts = s.opts
        if let v = o["split"] as? Bool { opts.split = v }
        if let v = o["trim"] as? Bool { opts.trim = v }
        if let v = o["crop"] as? Double { opts.crop = v }
        if let v = o["offset"] as? Int { opts.offset = max(-2000, min(2000, v)) }
        s.queue.sync { s.update(opts) }
        return .json(sourceInfo(s))
    }

    private func sourceInfo(_ s: PDFSource) -> [String: Any] {
        [
            "id": s.id, "name": s.name, "kind": s.kind.rawValue, "files": s.origins.count,
            "path": s.origins.first?.path ?? s.url.path, "folder": s.folder.path,
            "pageCount": s.pageCount, "rev": s.rev, "hasTrim": s.hasTrim, "spreadLikely": s.spreadLikely, "wideShare": s.wideShare,
            "opts": ["split": s.opts.split, "trim": s.opts.trim, "crop": s.opts.crop, "offset": s.opts.offset],
            "units": s.units.map { ["p": $0.p, "part": $0.part, "w": $0.w, "h": $0.h, "label": $0.label, "rot": $0.rot, "wide": $0.wide] },
            "toc": s.toc.map { ["level": $0.level, "title": $0.title, "page": $0.page, "unit": s.unitForPage($0.page)] },
        ]
    }

    private func plan(_ body: [String: Any]) throws -> HTTPResponse {
        guard let s = source(body["source"] as? String ?? "") else { throw Fail("책을 찾지 못했습니다.") }
        let mode = body["mode"] as? String ?? "toc"
        let r: (how: String, sheets: [PlannedSheet])
        if mode == "ranges" {
            // 화면에서는 보이는 쪽 번호로 씁니다: 보이는 번호 = 순서 + offset
            let sheets = try Planner.ranges(body["text"] as? String ?? "", s, offset: -s.opts.offset)
            r = ("직접 쓴 범위(\(sheets.count)개)", sheets)
        } else {
            r = Planner.auto(s, mode: mode, every: body["every"] as? Int ?? 8)
        }
        return .json(["how": r.how, "sheets": r.sheets.map { ["name": $0.name, "units": $0.units] }])
    }

    private func thumb(_ r: HTTPRequest) -> HTTPResponse {
        guard let s = source(r.query["s"] ?? ""), let k = Int(r.query["u"] ?? "") else { return .error("쪽을 찾지 못했습니다.", status: 404) }
        let w = min(1800, max(80, Int(r.query["w"] ?? "") ?? 320))
        let data: Data? = s.queue.sync { autoreleasepool { s.jpeg(unit: k, longSide: w, quality: 0.7) } }
        guard let d = data else { return .error("그림을 만들지 못했습니다.", status: 404) }
        return HTTPResponse(status: 200, type: "image/jpeg", body: d, cache: "private, max-age=600")
    }

    // MARK: 만들기

    private func decodeJob(_ d: Data) throws -> JobSpec {
        do { return try JSONDecoder().decode(JobSpec.self, from: d) } catch { throw Fail("작업 설정을 읽지 못했습니다: \(error)") }
    }

    private func make(_ d: Data) throws -> HTTPResponse {
        guard !runner.isRunning else { return .error("이미 만드는 중입니다.", status: 409) }
        let job = try decodeJob(d)
        let srcs = allSources
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let st = self?.runner.run(job, sources: srcs)
            if let outs = st?.outputs { self?.lock.lock(); outs.forEach { self?.madeFiles.insert($0.path) }; self?.lock.unlock() }
        }
        return .json(["started": true])
    }

    private func openMade(_ path: String, reveal: Bool) throws -> HTTPResponse {
        lock.lock(); let ok = madeFiles.contains(path); lock.unlock()
        guard ok else { throw Fail("이 앱이 만든 파일만 열 수 있습니다.") }
        let url = URL(fileURLWithPath: path)
        DispatchQueue.main.async {
            if reveal {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Numbers") {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return .json(["ok": true])
    }

    // MARK: 고르기 창

    private func pickFiles() -> [String] {
        DispatchQueue.main.sync {
            let p = NSOpenPanel()
            p.title = "파일 고르기"
            p.message = "PDF · 그림(PNG·JPG·HEIC) · PPT·Keynote · Word·Pages. 그림이 든 폴더도 됩니다."
            p.prompt = "넣기"
            p.allowsMultipleSelection = true
            p.canChooseDirectories = true
            p.allowedContentTypes = Importer.allExts.sorted().compactMap { UTType(filenameExtension: $0) } + [.folder]
            NSApp.activate(ignoringOtherApps: true)
            return p.runModal() == .OK ? p.urls.map(\.path) : []
        }
    }

    private func pickFolder() -> HTTPResponse {
        let path: String? = DispatchQueue.main.sync {
            let p = NSOpenPanel()
            p.title = "저장할 폴더"
            p.prompt = "여기에 저장"
            p.canChooseFiles = false
            p.canChooseDirectories = true
            p.canCreateDirectories = true
            NSApp.activate(ignoringOtherApps: true)
            return p.runModal() == .OK ? p.url?.path : nil
        }
        return path.map { .json(["path": $0]) } ?? .json(["cancelled": true])
    }

    // MARK: 화면 파일

    private func staticFile(_ path: String) -> HTTPResponse {
        let rel = path == "/" ? "index.html" : String(path.dropFirst())
        let url = webRoot.appendingPathComponent(rel).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(webRoot.resolvingSymlinksInPath().path + "/"), let d = try? Data(contentsOf: url) else { return .error("없는 파일입니다.", status: 404) }
        let types = ["html": "text/html; charset=utf-8", "css": "text/css; charset=utf-8", "js": "text/javascript; charset=utf-8",
                     "woff2": "font/woff2", "svg": "image/svg+xml", "png": "image/png", "txt": "text/plain; charset=utf-8"]
        return HTTPResponse(status: 200, type: types[url.pathExtension.lowercased()] ?? "application/octet-stream", body: d)
    }
}
