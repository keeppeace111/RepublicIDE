import AppKit
import ImageIO
import PDFKit

// SVG uses a static AppKit image representation. Do not instantiate a browser
// or resolve documents referenced by the figure on the local machine.
private final class StaticSVG: NSObject, XMLParserDelegate {
    var depth = 0, count = 0
    var invalid = false
    private var css = ""
    private var inStyle = false
    private static let local = try! NSRegularExpression(pattern: #"(?i)url\(\s*['"]?\s*#[a-z0-9_.:-]+\s*['"]?\s*\)"#)
    private func safeCSS(_ text: String) -> Bool {
        if text.contains("\\") || text.contains("@") || text.contains("/*") { return false }
        guard text.localizedCaseInsensitiveContains("url") else { return true }
        let plain = Self.local.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        return !plain.localizedCaseInsensitiveContains("url")
    }
    private func reject(_ p: XMLParser) { invalid = true; p.abortParsing() }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String]) {
        depth += 1
        count += 1
        let n = name.lowercased()
        if depth > 160 || count > 300_000 || (depth == 1 && n != "svg") ||
            ["script","foreignobject","iframe","animate","animatemotion","animatetransform","set","image-set"].contains(n) {
            return reject(parser)
        }
        if n == "style" { inStyle = true }
        for (raw, value) in attrs {
            let key = raw.lowercased().split(separator: ":").last ?? ""
            if key.hasPrefix("on") || key == "src" || key == "base" { return reject(parser) }
            if key == "href" {
                if value.hasPrefix("#") { continue }
                // Embedded raster figures are local bytes, never external URLs.
                if n == "image" && (value.hasPrefix("data:image/png;base64,") || value.hasPrefix("data:image/jpeg;base64,")) { continue }
                return reject(parser)
            }
            if key == "style" || value.contains("(") {
                if !safeCSS(value) { return reject(parser) }
            }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { if inStyle { css += s } }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if inStyle { css += String(decoding: data, as: UTF8.self) }
    }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { reject(parser) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        if name.lowercased() == "style" {
            if !safeCSS(css) { return reject(parser) }
            inStyle = false
            css = ""
        }
    }
    func read(_ url: URL) throws -> NSImage {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cap = 32 * 1024 * 1024
        guard let data = try handle.read(upToCount: cap + 1), data.count <= cap else { throw KError("SVG 超过 32 MiB 或内容为空。") }
        guard !data.contains(0), data.range(of: Data("<!ENTITY".utf8)) == nil else { throw KError("无法预览含自定义实体或非 UTF-8 编码的 SVG。") }
        let xml = XMLParser(data: data)
        xml.delegate = self
        xml.shouldProcessNamespaces = true
        xml.shouldResolveExternalEntities = false
        xml.externalEntityResolvingPolicy = .never
        guard xml.parse(), !invalid, count > 0 else { throw KError("SVG 格式无效，或包含外部引用及交互内容。") }
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
            image.size.width <= 1_000_000, image.size.height <= 1_000_000
        else { throw KError("无法解析 SVG 图片或尺寸。") }
        image.cacheMode = .never
        return image
    }
}

struct PreviewImage {
    let size: NSSize
    let pixels: CGImage?
    let vector: NSImage?
    let orientation: Int
    var detail: String {
        let unit = pixels == nil ? "  ·  矢量" : " px"
        return "\(Int(size.width)) × \(Int(size.height))" + unit
    }

    static func read(_ url: URL, svg: Bool) throws -> Self {
        if svg {
            let image = try StaticSVG().read(url)
            return Self(size: image.size, pixels: nil, vector: image, orientation: 1)
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int,
            let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { throw KError("无法解析图片，请检查文件是否完整。") }
        guard w <= 200_000, h <= 200_000, w * h <= 300_000_000 else {
            throw KError("图片尺寸超出预览范围，请先导出缩略图。")
        }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let size = NSSize(width: orientation >= 5 ? h : w, height: orientation >= 5 ? w : h)
        // Keep a file-backed, native-resolution image. Only the view transform
        // depends on viewport size. ImageIO may defer decompression until paint.
        let options = [kCGImageSourceShouldCache: false, kCGImageSourceShouldCacheImmediately: false]
        guard let image = CGImageSourceCreateImageAtIndex(src, 0, options as CFDictionary) else {
            throw KError("图片解码失败。")
        }
        return Self(size: size, pixels: image, vector: nil, orientation: orientation)
    }
}

// This empty document defines scroll limits without allocating a backing store
// at the zoomed document size. Only its viewport-sized child paints content.
final class PreviewExtent: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = nil }
}

// Draw into the scroll view's visible clip. A large zoom never creates a
// full-size NSBitmapImageRep or a new rasterization for each zoom level.
final class PreviewCanvas: NSView {
    var image: PreviewImage?
    var scale: CGFloat = 1
    var angle = 0
    var light = true
    var page: PDFPage?
    var selection: PDFSelection?
    private var baseSize: NSSize {
        if let image { return image.size }
        guard let ref = page?.pageRef else { return .zero }
        let size = ref.getBoxRect(.cropBox).size
        return ref.rotationAngle % 180 == 0 ? size : NSSize(width: size.height, height: size.width)
    }
    var dimensions: NSSize {
        let size = baseSize
        return angle % 180 == 0 ? size : NSSize(width: size.height, height: size.width)
    }
    private var placement: CGAffineTransform {
        let extent = superview?.bounds ?? bounds
        return CGAffineTransform(translationX: extent.midX - frame.minX, y: extent.midY - frame.minY)
            .rotated(by: -CGFloat(angle) * .pi / 180).scaledBy(x: scale, y: scale)
    }
    private var paper: NSRect {
        let size = baseSize
        return NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }
    private func pageTransform(_ ref: CGPDFPage) -> CGAffineTransform {
        ref.getDrawingTransform(.cropBox, rect: paper, rotate: 0, preserveAspectRatio: true).concatenating(placement)
    }
    func highlight(_ match: PDFSelection?) {
        selection = match
        needsDisplay = true
        if let page, let ref = page.pageRef, let match {
            let rect = match.bounds(for: page).applying(pageTransform(ref)).insetBy(dx: -15, dy: -15)
            superview?.scrollToVisible(rect.offsetBy(dx: frame.minX, dy: frame.minY))
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard image != nil || page != nil, let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setFillColor((light || page != nil ? NSColor.white : NSColor(kd: 0x202227)).cgColor)
        cg.fill(paper.applying(placement))
        cg.interpolationQuality = .high
        if let page, let ref = page.pageRef {
            // Render the visible clip of a single page at display resolution.
            // No PDFView tile surfaces, browser, action handling or page bitmap cache.
            cg.concatenate(pageTransform(ref))
            cg.clip(to: ref.getBoxRect(.cropBox))
            cg.drawPDFPage(ref)
            if let selection {
                cg.setBlendMode(.multiply)
                cg.setFillColor(NSColor(kd: 0xFFD44F, a: 0.78).cgColor)
                cg.fill(selection.bounds(for: page).insetBy(dx: -1, dy: -1))
            }
        } else if let image {
            cg.concatenate(placement)
            if let bitmap = image.pixels {
                switch image.orientation {
                case 2: cg.scaleBy(x: -1, y: 1)
                case 3: cg.rotate(by: .pi)
                case 4: cg.scaleBy(x: 1, y: -1)
                case 5: cg.rotate(by: -.pi / 2); cg.scaleBy(x: 1, y: -1)
                case 6: cg.rotate(by: -.pi / 2)
                case 7: cg.rotate(by: .pi / 2); cg.scaleBy(x: 1, y: -1)
                case 8: cg.rotate(by: .pi / 2)
                default: break
                }
                let w = CGFloat(bitmap.width), h = CGFloat(bitmap.height)
                cg.draw(bitmap, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            }
            else { image.vector?.draw(in: paper, from: .zero, operation: .sourceOver, fraction: 1) }
        }
    }
}
