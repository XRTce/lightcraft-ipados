// Makes the iPad icon from the project's own (assets/app-icon/lightcraft-1024.png): iPadOS rounds the corners itself and
// wants no transparency, so the amber field goes to the edges. Run on a Mac: swift scripts/app-icon.swift
import AppKit

let here = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let source = NSImage(contentsOf: here.appending(path: "engine/assets/app-icon/lightcraft-1024.png"))!
    .cgImage(forProposedRect: nil, context: nil, hints: nil)!

func write(_ size: Int, to path: String) {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    let all = CGRect(x: 0, y: 0, width: size, height: size)
    context.setFillColor(CGColor(srgbRed: 0xf2 / 255, green: 0xa5 / 255, blue: 0x16 / 255, alpha: 1))
    context.fill(all)
    // (the source has a margin of 12 of its 1024 pixels around rounded corners: both go under iPadOS's own mask)
    context.draw(source, in: all.insetBy(dx: -Double(size) * 0.0135, dy: -Double(size) * 0.0135))
    try! NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: here.appending(path: path))
}
write(1024, to: "App/Resources/Assets.xcassets/AppIcon.appiconset/icon.png")
write(384, to: "App/Resources/Assets.xcassets/Mark.imageset/mark.png")
