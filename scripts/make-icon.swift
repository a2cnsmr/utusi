// アプリのアイコンを描く: swift scripts/make-icon.swift
// Resources/AppIcon.icns と、README 用の Resources/icon.png を作る
import AppKit

func draw(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let g = context.cgContext
    g.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }

    // 藍色の地
    let tile = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186)
    NSGradient(starting: color(0x2C62A8), ending: color(0x173F78))!.draw(in: tile, angle: -90)

    // 少し傾けて、手で重ねた感じにする
    g.translateBy(x: 512, y: 512)
    g.rotate(by: -5 * .pi / 180)
    g.translateBy(x: -512, y: -512)

    // 元の紙（線だけ）
    let back = rounded(NSRect(x: 292, y: 372, width: 330, height: 410), 52)
    back.lineWidth = 40
    color(0xFFFFFF, 0.62).setStroke()
    // 写しと重なる部分は描かず、すき間を空ける
    let front = NSRect(x: 402, y: 242, width: 350, height: 430)
    g.saveGState()
    let outside = NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    outside.append(rounded(front.insetBy(dx: -36, dy: -36), 92))
    outside.windingRule = .evenOdd
    outside.addClip()
    back.stroke()
    g.restoreGState()

    // 写した紙（塗り）と、文字の行
    color(0xFFFFFF).setFill()
    rounded(front, 60).fill()
    color(0x235492).setFill()
    for (y, width) in [(548, 206), (440, 206), (332, 126)] as [(CGFloat, CGFloat)] {
        rounded(NSRect(x: 474, y: y, width: width, height: 40), 20).fill()
    }
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let set = fm.temporaryDirectory.appendingPathComponent("utusi-\(UUID().uuidString).iconset")
try fm.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: set) }
for points in [16, 32, 128, 256, 512] {
    try draw(points).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try draw(points * 2).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else { fatalError("iconutil が失敗しました") }
try draw(256).write(to: URL(fileURLWithPath: "Resources/icon.png"))
