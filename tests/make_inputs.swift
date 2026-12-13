// 시험 파일: 가로 PDF(슬라이드 비율 6쪽), 섞인 PDF, 그림 폴더(PNG·JPG, EXIF 회전 1장)
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
func pdf(_ name: String, _ sizes: [CGSize], _ color: NSColor) {
    let url = dir.appendingPathComponent(name)
    var box = CGRect(origin: .zero, size: sizes[0])
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    for (i, s) in sizes.enumerated() {
        var b = CGRect(origin: .zero, size: s)
        let d = NSData(bytes: &b, length: MemoryLayout<CGRect>.size)
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: d] as CFDictionary)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        color.withAlphaComponent(0.2).setFill(); NSBezierPath(rect: b).fill()
        NSColor.black.setStroke(); let p = NSBezierPath(rect: b.insetBy(dx: 10, dy: 10)); p.lineWidth = 6; p.stroke()
        ("\(i + 1)" as NSString).draw(at: NSPoint(x: 40, y: s.height - 200), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 150)])
        ("\(name) · \(Int(s.width))×\(Int(s.height)) · 위" as NSString).draw(at: NSPoint(x: 40, y: s.height - 260), withAttributes: [.font: NSFont.systemFont(ofSize: 26)])
        ("아래" as NSString).draw(at: NSPoint(x: 40, y: 30), withAttributes: [.font: NSFont.systemFont(ofSize: 26)])
        ctx.endPDFPage()
    }
    ctx.closePDF()
}
pdf("가로 슬라이드.pdf", Array(repeating: CGSize(width: 960, height: 540), count: 6), .systemBlue)
pdf("섞인 쪽.pdf", [CGSize(width: 595, height: 842), CGSize(width: 842, height: 595), CGSize(width: 595, height: 842), CGSize(width: 595, height: 842), CGSize(width: 842, height: 595)], .systemGreen)

let imgDir = dir.appendingPathComponent("활동 사진")
try? FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
func image(_ name: String, _ w: Int, _ h: Int, _ text: String, _ color: NSColor, orientation: Int? = nil) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    color.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
    (text as NSString).draw(at: NSPoint(x: 40, y: h - 220), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 120), .foregroundColor: NSColor.white])
    ("위쪽" as NSString).draw(at: NSPoint(x: 40, y: h - 300), withAttributes: [.font: NSFont.systemFont(ofSize: 50), .foregroundColor: NSColor.white])
    NSGraphicsContext.restoreGraphicsState()
    let url = imgDir.appendingPathComponent(name)
    let type = name.hasSuffix("png") ? UTType.png : UTType.jpeg
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [:]
    if let o = orientation { props[kCGImagePropertyOrientation] = o }
    CGImageDestinationAddImage(dest, rep.cgImage!, props as CFDictionary)
    CGImageDestinationFinalize(dest)
}
image("1.png", 1200, 1600, "사진1", .systemRed)
image("2.jpg", 1600, 1200, "사진2", .systemTeal)
image("10.jpg", 1200, 900, "사진10", .systemPurple)
// 옆으로 누운 사진(EXIF 6: 시계 방향으로 90° 돌려서 보여야 함)
image("3 누운 사진.jpg", 1600, 1200, "사진3", .systemOrange, orientation: 6)
print("ok")
