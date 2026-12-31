// Makes the icon of LightCraft Link from the project's own lynx (engine/assets/app-icon/lightcraft-1024.png): blue where
// LightCraft is amber, and two links of a chain. Run on a Mac: swift scripts/link-icon.swift
import AppKit

let here = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let source = NSImage(contentsOf: here.appending(path: "engine/assets/app-icon/lightcraft-1024.png"))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func canvas(_ size: Int) -> CGContext {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func color(_ c: [Double]) -> CGColor { CGColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1) }
let amber = [242.0, 165, 22], blue = [58.0, 134, 176], paper = [244.0, 238, 224]

// The drawing is black and paper on amber: how much amber a pixel has is how far red is from blue.
let art = canvas(1024), all = CGRect(x: 0, y: 0, width: 1024, height: 1024)
art.setFillColor(color(amber))
art.fill(all)
art.draw(source, in: all.insetBy(dx: -14, dy: -14))
let pixels = art.data!.bindMemory(to: UInt8.self, capacity: 1024 * 1024 * 4)
for i in stride(from: 0, to: 1024 * 1024 * 4, by: 4) {
    let share = min(1, max(0, (Double(pixels[i]) - Double(pixels[i + 2]) - 20) / 200))
    for c in 0..<3 { pixels[i + c] = UInt8(min(255, max(0, Double(pixels[i + c]) + share * (blue[c] - amber[c])))) }
}

// The Mac's shape: 824 of 1024, with a shadow below.
let icon = canvas(1024), field = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: field, cornerWidth: 186, cornerHeight: 186, transform: nil)
icon.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
icon.setFillColor(color(blue))
icon.addPath(shape)
icon.fillPath()
icon.setShadow(offset: .zero, blur: 0, color: nil)
icon.saveGState()
icon.addPath(shape)
icon.clip()
icon.draw(art.makeImage()!, in: field)
icon.restoreGState()

// The chain, on a round field of its own so that it reads in small sizes.
let middle = CGPoint(x: 734, y: 290), radius = 156.0
icon.setFillColor(color(amber))
icon.setStrokeColor(color(paper))
icon.setLineWidth(20)
icon.addEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
icon.drawPath(using: .fillStroke)
icon.translateBy(x: middle.x, y: middle.y)
icon.rotate(by: .pi / 4)
func link(_ x: Double) { icon.addPath(CGPath(roundedRect: CGRect(x: x - 64, y: -38, width: 128, height: 76), cornerWidth: 38, cornerHeight: 38, transform: nil)) }
for x in [-50.0, 50] {
    icon.setFillColor(color(amber))
    link(x)
    icon.fillPath()
    // (amber around the second one, so that it lies over the first)
    for (width, c) in [(46.0, amber), (26.0, [24.0, 22, 20])] {
        icon.setStrokeColor(color(c))
        icon.setLineWidth(width)
        link(x)
        icon.strokePath()
    }
}

let folder = here.appending(path: "mac/Resources/Assets.xcassets/AppIcon.appiconset")
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let whole = icon.makeImage()!
var images: [String] = []
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let size = points * scale, small = canvas(size), name = "icon-\(size).png"
    small.interpolationQuality = .high
    small.draw(whole, in: CGRect(x: 0, y: 0, width: size, height: size))
    try! NSBitmapImageRep(cgImage: small.makeImage()!).representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    images.append(#"    { "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(points)x\#(points)" }"#)
}
let info = #""info" : { "author" : "xcode", "version" : 1 }"#
try! "{\n  \"images\" : [\n\(images.joined(separator: ",\n"))\n  ],\n  \(info)\n}\n".write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
try! "{\n  \(info)\n}\n".write(to: folder.deletingLastPathComponent().appending(path: "Contents.json"), atomically: true, encoding: .utf8)
