// Draws the app icon (1024×1024 PNG): a terminal window with a light side panel next to it, the panel
// holding three agent cards in the sidebar's status colors (等你 orange, 完成 green, 工作中 blue).
//
//   swift scripts/make-icon.swift <out.png>
//
// scripts/make-icon.sh turns it into packaging/AppIcon.icns.
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Top-left origin, like the design grid.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ path: CGPath, _ c: CGColor) {
    ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath()
}

func stroke(_ path: CGPath, _ c: CGColor, _ width: CGFloat) {
    ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(width); ctx.strokePath()
}

// Body: the macOS icon grid's 824×824 rounded square, with a soft drop shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rounded(body, 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.35))
fill(bodyPath, color(0x1B212B))
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let gradient = CGGradient(colorsSpace: space, colors: [color(0x323C4C), color(0x141920)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
ctx.restoreGState()
stroke(rounded(body.insetBy(dx: 1.5, dy: 1.5), 184), color(0xFFFFFF, 0.10), 3)

// Terminal window.
let term = CGRect(x: 178, y: 236, width: 456, height: 552)
fill(rounded(term, 44), color(0x0C1016))
stroke(rounded(term, 44), color(0xFFFFFF, 0.12), 3)
// Title bar dots.
for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
    fill(CGPath(ellipseIn: CGRect(x: 214 + CGFloat(i) * 38, y: 270, width: 22, height: 22), transform: nil), color(UInt32(c), 0.9))
}
// Prompt chevron and cursor.
ctx.setLineCap(.round); ctx.setLineJoin(.round)
let chevron = CGMutablePath()
chevron.move(to: CGPoint(x: 226, y: 372)); chevron.addLine(to: CGPoint(x: 272, y: 404)); chevron.addLine(to: CGPoint(x: 226, y: 436))
stroke(chevron, color(0x7EE787), 20)
fill(rounded(CGRect(x: 296, y: 424, width: 70, height: 16), 8), color(0x7EE787, 0.85))
// Output lines.
for (i, w) in [300.0, 220, 260, 160].enumerated() {
    fill(rounded(CGRect(x: 226, y: 500 + CGFloat(i) * 62, width: w, height: 18), 9), color(0xFFFFFF, 0.16))
}

// Side panel with three agent cards.
let panel = CGRect(x: 662, y: 236, width: 184, height: 552)
fill(rounded(panel, 40), color(0xF4F6F9))
let cards: [(UInt32, CGFloat)] = [(0xF59E0B, 270), (0x22C55E, 432), (0x3B82F6, 594)]
for (c, y) in cards {
    let card = CGRect(x: 684, y: y, width: 140, height: 140)
    let cardPath = rounded(card, 26)
    fill(cardPath, color(c, 0.16))
    ctx.saveGState()
    ctx.addPath(cardPath); ctx.clip()
    ctx.setFillColor(color(c)); ctx.fill(CGRect(x: card.minX, y: card.minY, width: 16, height: card.height))
    ctx.restoreGState()
    fill(CGPath(ellipseIn: CGRect(x: 716, y: y + 30, width: 34, height: 34), transform: nil), color(c))
    fill(rounded(CGRect(x: 716, y: y + 84, width: 86, height: 16), 8), color(0x1B212B, 0.22))
}

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out)") }
print("wrote \(out)")
