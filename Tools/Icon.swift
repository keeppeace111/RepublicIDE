// Compile with ./swift-build.sh Tools/Icon.swift -o .build/makeIcon
// Run from the project root. All geometry is drawn at each target resolution.
import AppKit
import CoreGraphics

private typealias Point = CGPoint
private let space = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ value: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: space,
        components: [
            CGFloat((value >> 16) & 255) / 255,
            CGFloat((value >> 8) & 255) / 255, CGFloat(value & 255) / 255, alpha,
        ])!
}

private func p(_ x: CGFloat, _ y: CGFloat) -> Point { Point(x: x, y: y) }
private func path(_ pts: [Point], rounding: CGFloat = 0) -> CGPath {
    let shape = CGMutablePath()
    let count = pts.count
    func inwards(_ a: Point, _ b: Point) -> Point {
        let t = min(rounding / max(1, hypot(a.x - b.x, a.y - b.y)), 0.35)
        return p(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }
    for i in 0..<count {
        let a = pts[i]
        let prev = pts[(i + count - 1) % count]
        let next = pts[(i + 1) % count]
        if i == 0 { shape.move(to: inwards(a, prev)) } else { shape.addLine(to: inwards(a, prev)) }
        if rounding > 0 {
            shape.addQuadCurve(to: inwards(a, next), control: a)
        }
    }
    shape.closeSubpath()
    return shape
}

private func plate() -> CGPath {
    let outline = CGMutablePath()
    outline.move(to: p(512, 100))
    for quarter in 0..<4 {
        func rotated(_ x: CGFloat, _ y: CGFloat) -> Point {
            switch quarter {
            case 1: return p(1024 - y, x)
            case 2: return p(1024 - x, 1024 - y)
            case 3: return p(y, 1024 - x)
            default: return p(x, y)
            }
        }
        outline.addLine(to: rotated(646, 100))
        outline.addCurve(to: rotated(835, 130), control1: rotated(751, 100), control2: rotated(792, 105))
        outline.addCurve(to: rotated(894, 189), control1: rotated(860, 144), control2: rotated(880, 164))
        outline.addCurve(to: rotated(924, 378), control1: rotated(919, 232), control2: rotated(924, 273))
        outline.addLine(to: rotated(924, 512))
    }
    outline.closeSubpath()
    return outline
}

private func render(_ pixels: Int) -> Data {
    let sample = pixels < 256 ? 4 : (pixels < 1024 ? 2 : 1)
    let n = pixels * sample
    func canvas(_ dimension: Int) -> CGContext {
        CGContext(
            data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
            bytesPerRow: dimension * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let ctx = canvas(n)
    ctx.translateBy(x: 0, y: CGFloat(n))
    ctx.scaleBy(x: CGFloat(n) / 1024, y: -CGFloat(n) / 1024)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    let unit = CGFloat(n) / 1024
    func layer(_ body: () -> Void) {
        ctx.saveGState()
        body()
        ctx.restoreGState()
    }
    func gradient(_ a: Point, _ b: Point, _ colors: [CGColor], over shape: CGPath? = nil) {
        layer {
            if let shape {
                ctx.addPath(shape)
                ctx.clip()
            }
            let fill = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
            ctx.drawLinearGradient(
                fill, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }
    func line(_ shape: CGPath, _ width: CGFloat, _ ink: CGColor) {
        ctx.addPath(shape)
        ctx.setLineWidth(width)
        ctx.setStrokeColor(ink)
        ctx.strokePath()
    }
    func shadow(_ shape: CGPath, _ ink: CGColor, _ y: CGFloat, _ blur: CGFloat, _ fill: CGColor) {
        layer {
            ctx.setShadow(offset: CGSize(width: 0, height: -y * unit), blur: blur * unit, color: ink)
            ctx.addPath(shape)
            ctx.setFillColor(fill)
            ctx.fillPath()
        }
    }
    let base = plate()
    shadow(base, color(0x05091A, 0.35), 15, 27, color(0x0E162B))
    shadow(base, color(0x080D22, 0.20), 3, 5, color(0x11182E))
    layer {
        ctx.addPath(base)
        ctx.clip()
        gradient(p(360, 75), p(670, 906), [color(0x263654), color(0x161E36), color(0x0D1327)])
        line(base, 6, color(0x111933, 0.65))
        let ring = base.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 2)
        gradient(
            p(465, 101), p(520, 825), [color(0xD0E8FF, 0.32), color(0xAFD2FD, 0.045), color(0x8EB5FA, 0.16)],
            over: ring)
    }

    // A four-panel, forward-tilted kite with a tiny terminal mark.
    ctx.translateBy(x: 8, y: 17)
    let tip = p(625, 194)
    let right = p(794, 516)
    let tail = p(396, 817)
    let left = p(224, 344)
    let center = p(538, 431)
    let kite = path([tip, right, tail, left], rounding: 26)
    let chevron = path(
        [
            p(474, 347), p(597, 489), p(415, 563), p(392, 506),
            p(495, 464), p(428, 387),
        ], rounding: 12)
    let silhouette = CGMutablePath()
    silhouette.addPath(kite)
    silhouette.addPath(chevron)
    layer {
        ctx.setShadow(offset: CGSize(width: 0, height: -18 * unit), blur: 33 * unit, color: color(0x020722, 0.50))
        ctx.addPath(silhouette)
        ctx.setFillColor(color(0x2C64FF))
        ctx.fillPath(using: .evenOdd)
    }
    layer {
        ctx.addPath(silhouette)
        ctx.clip(using: .evenOdd)
        gradient(tip, tail, [color(0x95C5FF), color(0x497BFF), color(0x835BFF)])
        gradient(
            p(741, 428), p(410, 815), [color(0x5D93FF), color(0x405DFF), color(0x6850DE)],
            over: path([left, center, right, tail]))
        gradient(
            left, p(525, 474), [color(0xA8F9FF), color(0x5FCEFF), color(0x429FFF)],
            over: path([tip, left, center]))
        gradient(
            p(303, 404), p(450, 711), [color(0x399BFF), color(0x146BFF), color(0x3140C2)],
            over: path([left, center, tail]))
        gradient(
            p(625, 199), p(727, 525), [color(0xC1DEFF), color(0x9BB7FF), color(0x7487FF)],
            over: path([tip, right, center]))
        if pixels >= 128 {
            line(kite, 4, color(0xE1FFFF, 0.28))
            line(chevron, 3, color(0xD4E8FF, 0.21))
        }
    }
    let output = canvas(pixels)
    output.interpolationQuality = .high
    output.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return NSBitmapImageRep(cgImage: output.makeImage()!).representation(using: .png, properties: [:])!
}

private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
private let destination = root.appendingPathComponent("Resources/AppIcon.icns")
try FileManager.default.createDirectory(
    at: root.appendingPathComponent(".build"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(
    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

// Encode native PNG-backed ICNS elements, including every Retina slot.
private func block(_ type: String, _ bytes: Data) -> Data {
    var chunk = Data(type.utf8)
    var length = UInt32(bytes.count + 8).bigEndian
    withUnsafeBytes(of: &length) { chunk.append(contentsOf: $0) }
    chunk.append(bytes)
    return chunk
}
private var payload = Data()
for (dimension, types) in [
    (16, ["icp4"]), (32, ["icp5", "ic11"]), (64, ["ic12"]),
    (128, ["ic07"]), (256, ["ic08", "ic13"]), (512, ["ic09", "ic14"]), (1024, ["ic10"]),
] {
    let data = render(dimension)
    for type in types { payload.append(block(type, data)) }
    if dimension == 1024 { try data.write(to: root.appendingPathComponent(".build/icon.png")) }
}
private let result = block("icns", payload)
guard let icon = NSImage(data: result), icon.isValid,
    icon.representations.contains(where: { $0.pixelsWide == 1024 })
else {
    fatalError("Icon validation failed")
}
try result.write(to: destination, options: .atomic)
