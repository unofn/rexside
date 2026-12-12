// Draws the app icon (1024×1024 PNG): a dark obsidian-indigo squircle holding a pearlescent "r" branch
// emblem (left sidebar stem curving into an arch) with nested warm amber-coral and emerald-cyan accents.
//
//   swift scripts/make-icon.swift <out.png>
//
// scripts/make-icon.sh turns it into packaging/AppIcon.icns.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func squircle(in rect: CGRect, n: Double = 4.6) -> CGPath {
    let cx = rect.midX, cy = rect.midY
    let a = rect.width / 2, b = rect.height / 2
    let steps = 360
    let path = CGMutablePath()
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2.0 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * CGFloat(copysign(pow(abs(ct), 2.0 / n), ct))
        let y = cy + b * CGFloat(copysign(pow(abs(st), 2.0 / n), st))
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
        else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

func radialGlow(center: CGPoint, radius: CGFloat, hex: UInt32, alpha: CGFloat) {
    let g = CGGradient(colorsSpace: space, colors: [color(hex, alpha), color(hex, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

// Body: macOS icon grid's 824×824 continuous squircle with a soft drop shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let mask = squircle(in: body)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 28, color: color(0x000000, 0.30))
ctx.addPath(mask); ctx.setFillColor(color(0x000000)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(mask); ctx.clip()

let bg = CGGradient(colorsSpace: space,
                    colors: [color(0x252A3A), color(0x151822), color(0x0C0E15)] as CFArray,
                    locations: [0.0, 0.55, 1.0])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: body.minY), end: CGPoint(x: 512, y: body.maxY), options: [])
radialGlow(center: CGPoint(x: 610, y: 550), radius: 340, hex: 0xF65C82, alpha: 0.16)
radialGlow(center: CGPoint(x: 530, y: 710), radius: 280, hex: 0x38BDF8, alpha: 0.14)

// Main "r" emblem: left sidebar stem arching cleanly to the right.
let stemX: CGFloat = 352
let stemLine = CGMutablePath()
stemLine.move(to: CGPoint(x: stemX, y: 274))
stemLine.addLine(to: CGPoint(x: stemX, y: 748))

let archLine = CGMutablePath()
archLine.move(to: CGPoint(x: stemX, y: 548))
archLine.addCurve(to: CGPoint(x: 696, y: 314),
                  control1: CGPoint(x: stemX, y: 360),
                  control2: CGPoint(x: 500, y: 302))

let stemSolid = stemLine.copy(strokingWithWidth: 114, lineCap: .round, lineJoin: .round, miterLimit: 10)
let archSolid = archLine.copy(strokingWithWidth: 114, lineCap: .round, lineJoin: .round, miterLimit: 10)

let emblemBounds = CGRect(x: 280, y: 210, width: 490, height: 600)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 22), blur: 42, color: color(0x000000, 0.55))
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.addPath(stemSolid); ctx.addPath(archSolid)
ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
ctx.endTransparencyLayer()
ctx.restoreGState()

ctx.saveGState()
ctx.beginTransparencyLayer(auxiliaryInfo: nil)
ctx.addPath(stemSolid); ctx.addPath(archSolid)
ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
ctx.setBlendMode(.sourceIn)
let pearl = CGGradient(colorsSpace: space,
                       colors: [color(0xFFFFFF), color(0xEEF2FA), color(0xCBD5E6)] as CFArray,
                       locations: [0.0, 0.55, 1.0])!
ctx.drawLinearGradient(pearl, start: CGPoint(x: emblemBounds.maxX, y: emblemBounds.minY),
                       end: CGPoint(x: emblemBounds.minX, y: emblemBounds.maxY), options: [])
ctx.endTransparencyLayer()
ctx.restoreGState()

// Nested parallel branch pill (warm amber-coral).
let subLine = CGMutablePath()
subLine.move(to: CGPoint(x: 534, y: 550))
subLine.addLine(to: CGPoint(x: 684, y: 550))
let subSolid = subLine.copy(strokingWithWidth: 96, lineCap: .round, lineJoin: .round, miterLimit: 10)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 32, color: color(0x000000, 0.48))
ctx.addPath(subSolid); ctx.setFillColor(color(0xF65C82)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(subSolid); ctx.clip()
let subGrad = CGGradient(colorsSpace: space, colors: [color(0xFFB020), color(0xF65C82)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(subGrad, start: CGPoint(x: 730, y: 502), end: CGPoint(x: 486, y: 598), options: [])
ctx.addPath(subSolid); ctx.setStrokeColor(color(0xFFFFFF, 0.36)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// Companion status orb (emerald-cyan).
let dotSolid = CGPath(ellipseIn: CGRect(x: 486, y: 672, width: 104, height: 104), transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 26, color: color(0x000000, 0.48))
ctx.addPath(dotSolid); ctx.setFillColor(color(0x38BDF8)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(dotSolid); ctx.clip()
let dotGrad = CGGradient(colorsSpace: space, colors: [color(0x6EE7B7), color(0x38BDF8)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(dotGrad, start: CGPoint(x: 590, y: 672), end: CGPoint(x: 486, y: 776), options: [])
ctx.addPath(dotSolid); ctx.setStrokeColor(color(0xFFFFFF, 0.36)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// Crisp specular inner rim.
ctx.saveGState()
ctx.addPath(squircle(in: body.insetBy(dx: 1.5, dy: 1.5)))
ctx.setLineWidth(3)
ctx.replacePathWithStrokedPath()
ctx.clip()
let rim = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.24), color(0xFFFFFF, 0.06)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(rim, start: CGPoint(x: body.midX, y: body.minY), end: CGPoint(x: body.midX, y: body.maxY), options: [])
ctx.restoreGState()

ctx.restoreGState()

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out)") }
print("wrote \(out)")
