import AppKit
import OrganizerCore

/// The approved artwork uses black ink and a blue bolt on white. Render the
/// outline as template ink so the same glyphs work in menus and dark windows.
@MainActor
enum VisibilityIcon {
    static let open = glyph(x: 92, y: 127, width: 134, height: 86)
    static let closed = glyph(x: 335, y: 147, width: 123, height: 58)
    static let slashed = glyph(x: 795, y: 116, width: 133, height: 107)
    static let locked = glyph(x: 1028, y: 127, width: 133, height: 95, grayInk: true)
    private static let lightBolt = glyph(x: 117, y: 196, width: 1020, height: 872, dark: false)
    private static let darkBolt = glyph(x: 117, y: 196, width: 1020, height: 872, dark: true)

    static func image(_ rule: ItemVisibility, dark: Bool) -> NSImage {
        switch rule {
        case .visible: open
        case .hidden: closed
        case .activity: dark ? darkBolt : lightBolt
        case .alwaysHidden: slashed
        }
    }

    private static func glyph(x: Int, y: Int, width: Int, height: Int, grayInk: Bool = false, dark: Bool? = nil) -> NSImage {
        let resource = dark == nil ? "VisibilityEyes" : "ActivityEye"
        let box = CGRect(x: x, y: y, width: width, height: height)
        let side = 72
        guard let url = Bundle.module.url(forResource: resource, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)?.cropping(to: box),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return NSImage(systemSymbolName: "eye", accessibilityDescription: nil) ?? NSImage()
        }
        let h = CGFloat(side) * box.height / box.width
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: (CGFloat(side) - h) / 2, width: CGFloat(side), height: h))
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            // White contributes equally to R and B, blue contributes only to B.
            let red = Int(bytes[i]), blue = max(red, Int(bytes[i + 2]))
            let bolt = dark == nil ? 0 : blue - red
            let ink = dark == true ? 255 - blue : 0
            let alpha = dark == nil ? min(255, (255 - red) * (grayInk ? 5 : 3) / 3) : 255 - red
            bytes[i] = UInt8(ink)
            bytes[i + 1] = UInt8(ink + bolt / 2)
            bytes[i + 2] = UInt8(ink + bolt)
            bytes[i + 3] = UInt8(alpha)
        }
        let result = NSImage(cgImage: context.makeImage()!, size: NSSize(width: 18, height: 18))
        result.isTemplate = dark == nil
        return result
    }
}
