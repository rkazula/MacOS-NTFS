// Draws the app icon: a glossy USB stick on a deep blue squircle.
// Usage: swift scripts/make-icon.swift <output.png>   (1024×1024)
import AppKit
import CoreGraphics
import CoreText

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: locations)!
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work top-down like a design tool.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

// MARK: Squircle base (macOS icon grid: 824 pt body, 100 pt margin)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 36, color: rgb(0x000000, 0.35))
ctx.addPath(squircle)
ctx.setFillColor(rgb(0x1B2A6B))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
// Deep indigo → electric blue, top to bottom.
ctx.drawLinearGradient(gradient([rgb(0x4F8BFF), rgb(0x2F49D1), rgb(0x1A1F6E)], [0, 0.55, 1]),
                       start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
// Cyan glow behind the stick.
ctx.drawRadialGradient(gradient([rgb(0x6FF3FF, 0.55), rgb(0x6FF3FF, 0)], [0, 1]),
                       startCenter: CGPoint(x: 560, y: 470), startRadius: 0,
                       endCenter: CGPoint(x: 560, y: 470), endRadius: 430, options: [])
// Soft sheen across the top.
ctx.drawRadialGradient(gradient([rgb(0xFFFFFF, 0.28), rgb(0xFFFFFF, 0)], [0, 1]),
                       startCenter: CGPoint(x: 330, y: 150), startRadius: 0,
                       endCenter: CGPoint(x: 330, y: 150), endRadius: 520, options: [])
// Faint concentric "signal" rings.
for (i, r) in [250.0, 330, 410].enumerated() {
    ctx.addEllipse(in: CGRect(x: 560 - r, y: 470 - r, width: r * 2, height: r * 2))
    ctx.setStrokeColor(rgb(0xBFF6FF, 0.13 - CGFloat(i) * 0.035))
    ctx.setLineWidth(5)
    ctx.strokePath()
}
ctx.restoreGState()

// Thin bright rim.
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(rgb(0xFFFFFF, 0.22))
ctx.setLineWidth(4)
ctx.strokePath()

// MARK: USB stick, tilted
ctx.saveGState()
ctx.translateBy(x: 492, y: 512)
ctx.rotate(by: -.pi / 7)

let stickW: CGFloat = 300, stickH: CGFloat = 470
let stickRect = CGRect(x: -stickW / 2, y: -stickH / 2 + 60, width: stickW, height: stickH)

// Metal connector.
let plug = CGRect(x: -stickW / 2 + 52, y: stickRect.minY - 190, width: stickW - 104, height: 210)
let plugPath = CGPath(roundedRect: plug, cornerWidth: 22, cornerHeight: 22, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 24, color: rgb(0x000020, 0.45))
ctx.addPath(plugPath)
ctx.setFillColor(rgb(0xC9D2DE))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(plugPath)
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x8E9BAE), rgb(0xF4F7FB), rgb(0xD6DDE7), rgb(0x8592A6)], [0, 0.35, 0.6, 1]),
                       start: CGPoint(x: plug.minX, y: 0), end: CGPoint(x: plug.maxX, y: 0), options: [])
ctx.restoreGState()
for x in [plug.minX + 46, plug.maxX - 46 - 44] {
    let hole = CGPath(roundedRect: CGRect(x: x, y: plug.minY + 46, width: 44, height: 44),
                      cornerWidth: 7, cornerHeight: 7, transform: nil)
    ctx.addPath(hole)
    ctx.setFillColor(rgb(0x2A3446))
    ctx.fillPath()
}

// Body.
let bodyPath = CGPath(roundedRect: stickRect, cornerWidth: 74, cornerHeight: 74, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 28), blur: 46, color: rgb(0x000020, 0.5))
ctx.addPath(bodyPath)
ctx.setFillColor(rgb(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xEEF3FA), rgb(0xC9D6EA)], [0, 0.5, 1]),
                       start: CGPoint(x: stickRect.minX, y: stickRect.minY),
                       end: CGPoint(x: stickRect.maxX, y: stickRect.maxY), options: [])
// Glossy stripe.
ctx.addPath(CGPath(roundedRect: CGRect(x: stickRect.minX + 26, y: stickRect.minY + 22, width: 42, height: stickH - 44),
                   cornerWidth: 21, cornerHeight: 21, transform: nil))
ctx.setFillColor(rgb(0xFFFFFF, 0.8))
ctx.fillPath()
ctx.restoreGState()

// Label plate.
let plate = CGRect(x: stickRect.minX + 92, y: stickRect.minY + 118, width: stickW - 164, height: 300)
let platePath = CGPath(roundedRect: plate, cornerWidth: 34, cornerHeight: 34, transform: nil)
ctx.saveGState()
ctx.addPath(platePath)
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x2D6BFF), rgb(0x1937B8)], [0, 1]),
                       start: CGPoint(x: 0, y: plate.minY), end: CGPoint(x: 0, y: plate.maxY), options: [])
ctx.restoreGState()

// "NTFS" on the plate, reading along the stick.
ctx.saveGState()
ctx.translateBy(x: plate.midX, y: plate.midY)
ctx.rotate(by: -.pi / 2)
ctx.scaleBy(x: 1, y: -1) // Core Text draws bottom-up
let font = CTFontCreateWithName("SFProRounded-Black" as CFString, 84, nil)
let fallback = NSFont.systemFont(ofSize: 84, weight: .black)
let useFont: CTFont = CTFontCopyFullName(font) as String == "SF Pro Rounded Black" ? font : fallback as CTFont
let attr = NSAttributedString(string: "NTFS", attributes: [
    .font: useFont, .foregroundColor: NSColor.white, .kern: 6,
])
let line = CTLineCreateWithAttributedString(attr)
let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
ctx.textPosition = CGPoint(x: -bounds.width / 2 - bounds.minX, y: -bounds.height / 2 - bounds.minY)
CTLineDraw(line, ctx)
ctx.restoreGState()

// Activity light.
let led = CGPoint(x: stickRect.midX + 14, y: stickRect.minY + 62)
ctx.drawRadialGradient(gradient([rgb(0x7CFFE4, 0.9), rgb(0x7CFFE4, 0)], [0, 1]),
                       startCenter: led, startRadius: 0, endCenter: led, endRadius: 48, options: [])
ctx.addEllipse(in: CGRect(x: led.x - 15, y: led.y - 15, width: 30, height: 30))
ctx.setFillColor(rgb(0x3BFFD0))
ctx.fillPath()
ctx.restoreGState()

// MARK: Two-way arrows badge (Mac ⇄ stick), bottom right
let badgeCenter = CGPoint(x: 752, y: 752)
let badgeR: CGFloat = 106
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 26, color: rgb(0x000020, 0.45))
ctx.addEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
ctx.setFillColor(rgb(0xFFFFFF))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x3BFFD0), rgb(0x12B7E6)], [0, 1]),
                       start: CGPoint(x: 0, y: badgeCenter.y - badgeR), end: CGPoint(x: 0, y: badgeCenter.y + badgeR), options: [])
ctx.restoreGState()

func arrow(y: CGFloat, pointingRight: Bool) {
    let half: CGFloat = 56, head: CGFloat = 30
    let dir: CGFloat = pointingRight ? 1 : -1
    let tail = CGPoint(x: badgeCenter.x - half * dir, y: y)
    let tip = CGPoint(x: badgeCenter.x + half * dir, y: y)
    ctx.move(to: tail)
    ctx.addLine(to: tip)
    ctx.move(to: CGPoint(x: tip.x - head * dir, y: y - head))
    ctx.addLine(to: tip)
    ctx.addLine(to: CGPoint(x: tip.x - head * dir, y: y + head))
}
arrow(y: badgeCenter.y - 30, pointingRight: true)
arrow(y: badgeCenter.y + 30, pointingRight: false)
ctx.setStrokeColor(rgb(0x0B2A6F))
ctx.setLineWidth(20)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()

// MARK: Write
let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
