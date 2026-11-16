// Flight Day brand assets. Coordinates match design/BRAND.md sections 6 and 8 and the SVG masters.
// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift scripts/make-icons.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let root = repo.appendingPathComponent("Apps")
let brand = repo.appendingPathComponent("../omarchy-wall/design/brand").standardized
let fm = FileManager.default
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func render(_ width: Int, _ height: Int, opaque: Bool, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
    c.clear(CGRect(x: 0, y: 0, width: width, height: height))
    c.translateBy(x: 0, y: CGFloat(height)); c.scaleBy(x: 1, y: -1) // SVG's top-left origin.
    c.setShouldAntialias(true)
    draw(c, CGFloat(width), CGFloat(height))
    return c.makeImage()!
}
func write(_ image: CGImage, _ url: URL) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination), "Could not write \(url.lastPathComponent)")
}
func json(_ value: Any, _ url: URL) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
func linear(_ c: CGContext, _ colors: [CGColor], _ locations: [CGFloat], _ start: CGPoint, _ end: CGPoint) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    c.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ c: CGContext, _ colors: [CGColor], _ locations: [CGFloat], center: CGPoint, radius: CGFloat) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    c.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
}
func halfSun(_ c: CGContext, center: CGPoint, radius: CGFloat) {
    c.move(to: CGPoint(x: center.x - radius, y: center.y))
    c.addArc(center: center, radius: radius, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    c.closePath()
}

// Master #back, in the exact 1024-point grid. The horizontal bands extend for tvOS, with no stretched geometry.
func back(_ c: CGContext, x: CGFloat = 0, width: CGFloat = 1024) {
    c.saveGState()
    c.addRect(CGRect(x: x, y: 0, width: width, height: 1024)); c.clip()
    linear(c, [color(0x05070F), color(0x0C1328), color(0x1A2547)], [0, 0.55, 1], .zero, CGPoint(x: 0, y: 1024))
    radial(c, [color(0xFF8A3D, 0.55), color(0xFF8A3D, 0.16), color(0xFF8A3D, 0)], [0, 0.45, 1], center: CGPoint(x: 536.4, y: 658), radius: 560)
    for (px, py, radius, alpha) in [(214.0, 236.0, 5.0, 0.55), (330, 140, 3.5, 0.4), (868, 520, 4, 0.35)] {
        c.setFillColor(color(0xF1F3F9, alpha))
        c.fillEllipse(in: CGRect(x: px - radius, y: py - radius, width: 2 * radius, height: 2 * radius))
    }
    c.saveGState()
    c.addRect(CGRect(x: x, y: 658, width: width, height: 366)); c.clip()
    linear(c, [color(0x1A1420), color(0x0A0D18), color(0x05070D)], [0, 0.18, 1], CGPoint(x: 0, y: 658), CGPoint(x: 0, y: 1024))
    c.restoreGState()
    c.saveGState()
    halfSun(c, center: CGPoint(x: 536.4, y: 598.8), radius: 148); c.clip()
    linear(c, [color(0xFFC56B), color(0xFF8A3D)], [0, 1], CGPoint(x: 0, y: 450.8), CGPoint(x: 0, y: 598.8))
    c.restoreGState()
    c.setStrokeColor(color(0xFFD9A8)); c.setLineWidth(32); c.setLineCap(.butt)
    c.move(to: CGPoint(x: x, y: 658)); c.addLine(to: CGPoint(x: x + width, y: 658)); c.strokePath()
    c.restoreGState()
}
func front(_ c: CGContext) {
    let trail = CGMutablePath()
    trail.move(to: CGPoint(x: 255.2, y: 584))
    trail.addCurve(to: CGPoint(x: 699.2, y: 206.6), control1: CGPoint(x: 255.2, y: 391.6), control2: CGPoint(x: 425.4, y: 236.2))
    c.saveGState()
    c.addPath(trail.copy(strokingWithWidth: 51.8, lineCap: .round, lineJoin: .round, miterLimit: 10)); c.clip()
    linear(c, [color(0xF1F3F9, 0.45), color(0xF1F3F9, 0.9), color(0xFFFFFF)], [0, 0.55, 1], CGPoint(x: 255.2, y: 584), CGPoint(x: 699.2, y: 206.6))
    c.restoreGState()
    c.saveGState()
    c.addEllipse(in: CGRect(x: 671.1, y: 89.7, width: 211.6, height: 211.6)); c.clip()
    radial(c, [color(0xFFE3B8, 0.55), color(0xFFE3B8, 0)], [0, 1], center: CGPoint(x: 776.9, y: 195.5), radius: 105.8)
    c.restoreGState()
    c.setFillColor(color(0xFFFFFF)); c.fillEllipse(in: CGRect(x: 736.2, y: 154.8, width: 81.4, height: 81.4))
}
func master(_ c: CGContext, width: CGFloat, height: CGFloat, includeFront: Bool = true) {
    c.saveGState()
    let scale = height / 1024, offset = (width - height) / 2
    c.translateBy(x: offset, y: 0); c.scaleBy(x: scale, y: scale)
    back(c, x: -offset / scale, width: width / scale)
    if includeFront { front(c) }
    c.restoreGState()
}
func mark(_ c: CGContext, mono: Bool = false) {
    c.setFillColor(color(mono ? 0xFFFFFF : 0xFF8A3D))
    halfSun(c, center: CGPoint(x: 56, y: 72), radius: 20); c.fillPath()
    c.setStrokeColor(color(mono ? 0xFFFFFF : 0xF1F3F9)); c.setLineWidth(7); c.setLineCap(.round)
    c.move(to: CGPoint(x: 10, y: 80)); c.addLine(to: CGPoint(x: 90, y: 80)); c.strokePath()
    c.move(to: CGPoint(x: 18, y: 70))
    c.addCurve(to: CGPoint(x: 78, y: 19), control1: CGPoint(x: 18, y: 44), control2: CGPoint(x: 41, y: 23)); c.strokePath()
    c.setFillColor(color(mono ? 0xFFFFFF : 0xF1F3F9))
    c.fillEllipse(in: CGRect(x: 83, y: 12, width: 11, height: 11))
}

// Read the actual outlined Inter wordmark: no font substitution or external rendering dependency.
final class WordmarkReader: NSObject, XMLParserDelegate {
    var outline: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes values: [String: String]) {
        if elementName == "path", values["fill"] == "#F1F3F9", let data = values["d"], data.count > 100 { outline = data }
    }
}
func outlinedPath(_ data: String) -> CGPath {
    let regex = try! NSRegularExpression(pattern: #"[HLMQVZ]|[-+]?(?:\d*\.\d+|\d+\.?\d*)(?:[eE][-+]?\d+)?"#)
    let tokens = regex.matches(in: data, range: NSRange(data.startIndex..., in: data)).map { String(data[Range($0.range, in: data)!]) }
    var i = 0, command = "", current = CGPoint.zero, start = CGPoint.zero
    let path = CGMutablePath()
    func number() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i])!) }
    func point() -> CGPoint { let x = number(); return CGPoint(x: x, y: number()) }
    while i < tokens.count {
        if tokens[i].count == 1, "HLMQVZ".contains(tokens[i]) { command = tokens[i]; i += 1 }
        switch command {
        case "M": current = point(); start = current; path.move(to: current); command = "L"
        case "L": current = point(); path.addLine(to: current)
        case "H": current.x = number(); path.addLine(to: current)
        case "V": current.y = number(); path.addLine(to: current)
        case "Q": let control = point(); current = point(); path.addQuadCurve(to: current, control: control)
        case "Z": path.closeSubpath(); current = start; command = ""
        default: fatalError("Unsupported outlined wordmark command")
        }
    }
    return path
}
let reader = WordmarkReader()
let parser = XMLParser(contentsOf: brand.appendingPathComponent("flightday-lockup.svg"))!
parser.delegate = reader
precondition(parser.parse() && reader.outline != nil, "Flight Day lockup master missing")
let wordmark = outlinedPath(reader.outline!)
func lockup(_ c: CGContext, x: CGFloat, y: CGFloat, height: CGFloat) {
    c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: height / 100, y: height / 100)
    mark(c)
    c.setFillColor(color(0xF1F3F9)); c.addPath(wordmark); c.fillPath()
    c.restoreGState()
}

let iconSet = root.appendingPathComponent("Assets/Assets.xcassets/AppIcon.appiconset")
let square = render(1024, 1024, opaque: true) { c, w, h in master(c, width: w, height: h) }
write(square, iconSet.appendingPathComponent("icon-1024.png"))
write(square, iconSet.appendingPathComponent("icon-dark-1024.png"))
write(render(1024, 1024, opaque: true) { c, w, h in
    c.setFillColor(color(0x000000)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let side = w * 0.62
    c.translateBy(x: (w - side) / 2, y: (h - side) / 2); c.scaleBy(x: side / 100, y: side / 100)
    mark(c, mono: true)
}, iconSet.appendingPathComponent("icon-tinted-1024.png"))
var images: [[String: Any]] = [
    ["filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"],
    ["filename": "icon-dark-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024", "appearances": [["appearance": "luminosity", "value": "dark"]]],
    ["filename": "icon-tinted-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024", "appearances": [["appearance": "luminosity", "value": "tinted"]]],
    ["filename": "icon-1024.png", "idiom": "universal", "platform": "watchos", "size": "1024x1024"]
]
for (points, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
    let pixels = points * scale
    let image = render(pixels, pixels, opaque: false) { c, w, h in
        let inset = w * 0.1, side = w * 0.8
        c.addPath(CGPath(roundedRect: CGRect(x: inset, y: inset, width: side, height: side), cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil)); c.clip()
        c.translateBy(x: inset, y: inset); master(c, width: side, height: side)
    }
    let filename = "mac-\(points)@\(scale)x.png"
    write(image, iconSet.appendingPathComponent(filename))
    images.append(["filename": filename, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
}
json(["images": images, "info": ["author": "xcode", "version": 1]], iconSet.appendingPathComponent("Contents.json"))

let tv = root.appendingPathComponent("tvOS/Assets.xcassets")
let tvBrand = tv.appendingPathComponent("App Icon & Top Shelf Image.brandassets")
json(["assets": [
    ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
    ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"]
], "info": ["author": "xcode", "version": 1]], tvBrand.appendingPathComponent("Contents.json"))
func stack(_ name: String, width: Int, height: Int, scales: [Int]) {
    let dir = tvBrand.appendingPathComponent(name)
    json(["layers": [["filename": "Front.imagestacklayer"], ["filename": "Back.imagestacklayer"]], "info": ["author": "xcode", "version": 1]], dir.appendingPathComponent("Contents.json"))
    for layer in ["Front", "Back"] {
        let layerDir = dir.appendingPathComponent("\(layer).imagestacklayer")
        json(["info": ["author": "xcode", "version": 1]], layerDir.appendingPathComponent("Contents.json"))
        var records: [[String: String]] = []
        for scale in scales {
            let image = render(width * scale, height * scale, opaque: layer == "Back") { c, w, h in
                if layer == "Back" { master(c, width: w, height: h, includeFront: false) }
                else { c.translateBy(x: (w - h) / 2, y: 0); c.scaleBy(x: h / 1024, y: h / 1024); front(c) }
            }
            let filename = "\(layer.lowercased())@\(scale)x.png"
            write(image, layerDir.appendingPathComponent("Content.imageset/\(filename)"))
            records.append(["filename": filename, "idiom": "tv", "scale": "\(scale)x"])
        }
        json(["images": records, "info": ["author": "xcode", "version": 1]], layerDir.appendingPathComponent("Content.imageset/Contents.json"))
    }
}
stack("App Icon.imagestack", width: 400, height: 240, scales: [1,2])
stack("App Icon - App Store.imagestack", width: 1280, height: 768, scales: [1])
for (name, width) in [("Top Shelf Image.imageset", 1920), ("Top Shelf Image Wide.imageset", 2320)] {
    let dir = tvBrand.appendingPathComponent(name)
    var records: [[String: String]] = []
    for scale in [1,2] {
        let image = render(width * scale, 720 * scale, opaque: true) { c, w, h in
            master(c, width: w, height: h, includeFront: false)
            lockup(c, x: w * 0.11, y: h * 0.32, height: h * 0.18)
        }
        let filename = "shelf@\(scale)x.png"
        write(image, dir.appendingPathComponent(filename))
        records.append(["filename": filename, "idiom": "tv", "scale": "\(scale)x"])
    }
    json(["images": records, "info": ["author": "xcode", "version": 1]], dir.appendingPathComponent("Contents.json"))
}
func launchAssets(_ catalog: URL, idiom: String, scales: [Int]) {
    json(["colors": [["idiom": "universal", "color": ["color-space": "srgb", "components": ["red": "0x0A", "green": "0x0E", "blue": "0x1A", "alpha": "1.000"]]]],
          "info": ["author": "xcode", "version": 1]], catalog.appendingPathComponent("LaunchBackground.colorset/Contents.json"))
    var records: [[String: String]] = []
    for scale in scales {
        let image = render(96 * scale, 96 * scale, opaque: false) { c, w, _ in c.scaleBy(x: w / 100, y: w / 100); mark(c) }
        let filename = "mark@\(scale)x.png"
        write(image, catalog.appendingPathComponent("LaunchMark.imageset/\(filename)"))
        records.append(["filename": filename, "idiom": idiom, "scale": "\(scale)x"])
    }
    json(["images": records, "info": ["author": "xcode", "version": 1]], catalog.appendingPathComponent("LaunchMark.imageset/Contents.json"))
}
launchAssets(root.appendingPathComponent("Assets/Assets.xcassets"), idiom: "universal", scales: [1,2,3])
launchAssets(tv, idiom: "tv", scales: [1,2])
print("Flight Day icons, appearance variants, tvOS layers, Top Shelf and launch marks written.")
