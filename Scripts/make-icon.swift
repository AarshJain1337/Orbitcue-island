import AppKit
import Foundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func gray(_ brightness: CGFloat, alpha: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: brightness, green: brightness, blue: brightness, alpha: alpha).cgColor
}

func drawIcon(_ context: CGContext, pixels: Int) {
    let small = pixels <= 32
    context.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)

    func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    func fill(_ path: CGPath, _ color: CGColor) {
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath()
    }
    func outline(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
        context.addPath(path)
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.strokePath()
    }
    func gradient(_ path: CGPath, colors: [CGColor], top: CGFloat, bottom: CGFloat) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        let paint = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        context.drawLinearGradient(paint, start: CGPoint(x: 512, y: top), end: CGPoint(x: 512, y: bottom),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 190)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -15), blur: 30, color: gray(0, alpha: 0.36))
    fill(tile, gray(0.06))
    context.restoreGState()
    gradient(tile, colors: [gray(0.23), gray(0.12), gray(0.065)], top: 924, bottom: 100)
    outline(tile, gray(1, alpha: 0.15), 5)

    let capsule = rounded(CGRect(x: 176, y: 321, width: 672, height: 382), 191)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -9), blur: 11, color: gray(1, alpha: 0.13))
    fill(capsule, gray(0))
    context.restoreGState()
    gradient(capsule, colors: [gray(0), gray(0.04)], top: 703, bottom: 321)
    outline(capsule, gray(1, alpha: small ? 0.32 : 0.19), small ? 20 : 5)

    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(gray(0.98))
    context.setLineWidth(small ? 65 : 53)
    context.move(to: CGPoint(x: 330, y: 598))
    context.addLine(to: CGPoint(x: 420, y: 512))
    context.addLine(to: CGPoint(x: 330, y: 426))
    context.strokePath()

    let bars: [(CGFloat, CGFloat, CGColor)] = [
        (525, 100, NSColor(srgbRed: 1, green: 0.53, blue: 0.34, alpha: 1).cgColor),
        (621, 226, NSColor(srgbRed: 0.65, green: 0.72, blue: 1, alpha: 1).cgColor),
        (717, 151, NSColor(srgbRed: 0.47, green: 0.57, blue: 1, alpha: 1).cgColor)
    ]
    for (x, height, color) in bars {
        let width: CGFloat = small ? 64 : 55
        fill(rounded(CGRect(x: x - width / 2, y: 512 - height / 2, width: width, height: height), width / 2), color)
    }
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.coderInvalidValue)
        }
        drawIcon(context, pixels: pixels)
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.coderInvalidValue)
        }
        let suffix = scale == 2 ? "@2x" : ""
        try data.write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
