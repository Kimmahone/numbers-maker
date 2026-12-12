// W05 Grid 느낌의 앱 아이콘(1024px PNG): 라임 바탕, 굵은 검은 테두리와 단단한 그림자, 펼친 책 두 쪽.
// 사용: swift tools/make_icon.swift <출력.png>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let S = 1024.0
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ink = NSColor(srgbRed: 0x11 / 255, green: 0x14 / 255, blue: 0x16 / 255, alpha: 1)
let lime = NSColor(srgbRed: 0xC8 / 255, green: 0xF2 / 255, blue: 0x4A / 255, alpha: 1)
let paper = NSColor(srgbRed: 0xFF / 255, green: 0xFD / 255, blue: 0xF5 / 255, alpha: 1)
let pink = NSColor(srgbRed: 0xF1 / 255, green: 0xB7 / 255, blue: 0xD8 / 255, alpha: 1)

func box(_ r: NSRect, fill: NSColor, line: CGFloat, shadow: CGFloat) {
    ink.setFill()
    NSBezierPath(rect: r.offsetBy(dx: shadow, dy: -shadow)).fill()
    fill.setFill()
    NSBezierPath(rect: r).fill()
    ink.setStroke()
    let p = NSBezierPath(rect: r.insetBy(dx: line / 2, dy: line / 2))
    p.lineWidth = line
    p.stroke()
}
// 바탕 판
box(NSRect(x: 92, y: 132, width: 800, height: 800), fill: lime, line: 36, shadow: 40)
// 펼친 두 쪽
box(NSRect(x: 196, y: 300, width: 300, height: 420), fill: paper, line: 24, shadow: 0)
box(NSRect(x: 488, y: 300, width: 300, height: 420), fill: paper, line: 24, shadow: 0)
// 쪽 안의 줄
ink.setFill()
for i in 0..<4 {
    NSBezierPath(rect: NSRect(x: 246, y: 620 - i * 70, width: 200 - (i % 2) * 60, height: 22)).fill()
    NSBezierPath(rect: NSRect(x: 538, y: 620 - i * 70, width: 200 - ((i + 1) % 2) * 60, height: 22)).fill()
}
// 오른쪽 위 분홍 표(시트 탭)
box(NSRect(x: 640, y: 760, width: 170, height: 90), fill: pink, line: 20, shadow: 0)
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("ok")
