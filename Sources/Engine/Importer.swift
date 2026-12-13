// 여러 파일 형식을 PDF 한 권처럼 다룰 수 있게 바꿉니다.
//   PDF        그대로
//   그림        PNG·JPG·HEIC 등 → 한 장이 한 쪽인 PDF(사진의 회전 정보 반영)
//   슬라이드    PPT·PPTX·Keynote → Keynote로 PDF 내보내기
//   문서        Word·Pages·RTF → Pages로 PDF 내보내기
import Foundation
import AppKit
import PDFKit
import ImageIO

enum FileKind: String { case pdf, images, slides, doc }

struct Imported {
    let kind: FileKind
    let pdf: URL
    let origins: [URL]
    let name: String
    let isTemp: Bool
    var skipped: [String] = []
}

enum Importer {
    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp"]
    static let slideExts: Set<String> = ["ppt", "pptx", "pps", "ppsx", "key"]
    static let docExts: Set<String> = ["doc", "docx", "pages", "rtf"]
    static var allExts: Set<String> { Set(["pdf"]).union(imageExts).union(slideExts).union(docExts) }

    static func kind(of url: URL) -> FileKind? {
        let e = url.pathExtension.lowercased()
        if e == "pdf" { return .pdf }
        if imageExts.contains(e) { return .images }
        if slideExts.contains(e) { return .slides }
        if docExts.contains(e) { return .doc }
        return nil
    }

    /// 넣을 수 없는 형식이면 이유
    static func unsupportedReason(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "hwp", "hwpx": return "한글(HWP) 파일은 한글에서 PDF로 저장한 뒤 넣어 주세요: \(url.lastPathComponent)"
        case "xls", "xlsx", "numbers", "csv": return "표 파일은 넣을 수 없습니다. PDF로 저장한 뒤 넣어 주세요: \(url.lastPathComponent)"
        default: return "넣을 수 없는 형식입니다(PDF·그림·PPT·Keynote·Word·Pages): \(url.lastPathComponent)"
        }
    }

    /// 폴더는 바로 안의 파일로 펼칩니다(파일 이름 순: 1, 2, 10). Keynote·Pages 파일은 폴더 모양이어도 파일로 봅니다.
    static func expand(_ urls: [URL]) -> [(url: URL, folder: URL?)] {
        var out: [(URL, URL?)] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { out.append((u, nil)); continue }
            if isDir.boolValue && !["key", "pages", "numbers"].contains(u.pathExtension.lowercased()) {
                let items = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                let files = items.filter { kind(of: $0) != nil }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                out += files.map { ($0, u) }
            } else {
                out.append((u, nil))
            }
        }
        return out
    }

    /// 바꾼 PDF를 두는 곳(앱을 끝내면 지웁니다)
    static let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("ntb-import", isDirectory: true)
    static func newWorkFile(_ ext: String = "pdf") throws -> URL {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        return workDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    // MARK: 그림 → PDF

    /// 그림마다 한 쪽. 사진의 회전(EXIF)을 반영하고 긴 변은 3000px까지만 둡니다.
    static func imagesToPDF(_ urls: [URL]) throws -> (url: URL, skipped: [String]) {
        let doc = PDFDocument()
        var skipped: [String] = []
        for u in urls {
            let ok: Bool = autoreleasepool {
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return false }
                let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
                let pw = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, ph = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
                guard pw > 0, ph > 0 else { return false }
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: min(3000, max(pw, ph)),
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return false }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                guard let page = PDFPage(image: img, options: [.compressionQuality: 0.92]) else { return false }
                doc.insert(page, at: doc.pageCount)
                return true
            }
            if !ok { skipped.append(u.lastPathComponent) }
        }
        guard doc.pageCount > 0 else { throw Fail("그림을 읽지 못했습니다: \(urls.map(\.lastPathComponent).prefix(3).joined(separator: ", "))") }
        let out = try newWorkFile()
        guard doc.write(to: out) else { throw Fail("그림을 PDF로 바꾸지 못했습니다.") }
        return (out, skipped)
    }

    // MARK: 슬라이드·문서 → PDF (Keynote·Pages)

    /// Keynote(슬라이드) 또는 Pages(문서)로 열어 PDF로 내보냅니다. 사용자가 이미 열어 둔 같은 파일은 닫지 않습니다.
    static func officeToPDF(_ url: URL, kind: FileKind) throws -> URL {
        let app = kind == .slides ? "Keynote" : "Pages"
        guard let appID = installedIWork(app) else {
            throw Fail("\(url.lastPathComponent)을(를) 바꾸려면 \(app)가 필요합니다. App Store에서 \(app)를 설치하거나, PDF로 저장한 뒤 넣어 주세요.")
        }
        try launchIWork(appID, appName: app)
        let out = try newWorkFile()
        let quality = kind == .slides ? "PDF image quality:Best" : "image quality:Best"
        let script = """
            set inFile to POSIX file \(appleScriptString(url.path))
            set outFile to POSIX file \(appleScriptString(out.path))
            tell application id \(appleScriptString(appID))
            with timeout of 900 seconds
            set wasOpen to false
            try
            repeat with x in documents
            try
            if (POSIX path of (file of x as alias)) is (POSIX path of inFile) then set wasOpen to true
            end try
            end repeat
            end try
            set d to open inFile
            try
            export d to outFile as PDF with properties {\(quality)}
            on error
            export d to outFile as PDF
            end try
            if not wasOpen then close d saving no
            end timeout
            end tell
            return "ok"
            """
        try runOSAScript(script, label: "convert", appName: app)
        guard FileManager.default.fileExists(atPath: out.path) else {
            throw Fail("\(app)가 \(url.lastPathComponent)을(를) PDF로 바꾸지 못했습니다. \(app)에서 직접 PDF로 내보낸 뒤 넣어 주세요.")
        }
        return out
    }

    /// 한 번에 넣은 파일들을 책으로 묶습니다. 그림은 함께 넣은 것끼리 한 권, 나머지는 파일마다 한 권.
    /// already: 이미 넣은 파일이면 true(그림 말고). 다시 바꾸지 않습니다.
    static func load(_ urls: [URL], already: (URL) -> Bool = { _ in false }, log: (String) -> Void = { _ in }) -> (items: [Imported], errors: [(path: String, message: String)]) {
        var items: [Imported] = []
        var errors: [(String, String)] = []
        let expanded = expand(urls)
        // 그림 묶음: 폴더째 넣은 그림은 폴더마다, 낱장으로 넣은 그림은 한 묶음
        var imageGroups: [(key: String, folder: URL?, files: [URL])] = []
        let office = expanded.filter { [.slides, .doc].contains(kind(of: $0.url)) }.count
        var officeNo = 0
        for (u, folder) in expanded {
            guard FileManager.default.fileExists(atPath: u.path) else { errors.append((u.path, "파일이 없습니다: \(u.lastPathComponent)")); continue }
            guard let k = kind(of: u) else { errors.append((u.path, unsupportedReason(u))); continue }
            if k != .images && already(u) { errors.append((u.path, "이미 넣은 책입니다: \(u.lastPathComponent)")); continue }
            switch k {
            case .pdf:
                items.append(Imported(kind: .pdf, pdf: u, origins: [u], name: u.deletingPathExtension().lastPathComponent, isTemp: false))
            case .images:
                let key = folder?.path ?? ""
                if let i = imageGroups.firstIndex(where: { $0.key == key }) { imageGroups[i].files.append(u) }
                else { imageGroups.append((key, folder, [u])) }
            case .slides, .doc:
                officeNo += 1
                log("\(k == .slides ? "Keynote" : "Pages")로 PDF 만드는 중\(office > 1 ? " (\(officeNo)/\(office))" : ""): \(u.lastPathComponent)")
                do {
                    let pdf = try officeToPDF(u, kind: k)
                    items.append(Imported(kind: k, pdf: pdf, origins: [u], name: u.deletingPathExtension().lastPathComponent, isTemp: true))
                } catch {
                    errors.append((u.path, "\(error)"))
                }
            }
        }
        for g in imageGroups {
            log("그림 \(g.files.count)장을 쪽으로 만드는 중")
            do {
                let r = try imagesToPDF(g.files)
                let first = g.files[0].deletingPathExtension().lastPathComponent
                let name = g.folder?.lastPathComponent ?? (g.files.count == 1 ? first : "\(first) 외 \(g.files.count - 1)장")
                items.append(Imported(kind: .images, pdf: r.url, origins: g.files, name: name, isTemp: true, skipped: r.skipped))
            } catch {
                errors.append((g.files[0].path, "\(error)"))
            }
        }
        return (items, errors)
    }
}
