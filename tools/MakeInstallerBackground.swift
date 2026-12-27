import AppKit
import CoreText
import ImageIO

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let imageURL = URL(fileURLWithPath: CommandLine.arguments[2])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil)!
let tree = CGImageSourceCreateImageAtIndex(source, 0, nil)!

func gray(_ lightness: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(gray: lightness, alpha: alpha)
}

func paint(scale: Int) throws {
    let ctx = CGContext(data: nil, width: 720 * scale, height: 432 * scale,
                        bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    ctx.interpolationQuality = .high
    func caption(_ value: String, font: String, size: CGFloat, kern: CGFloat,
                 at x: CGFloat, _ y: CGFloat, light: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: font, size: size) ?? NSFont.systemFont(ofSize: size),
            .foregroundColor: NSColor(white: light, alpha: 1), .kern: kern
        ]
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes)), ctx)
    }
    let backdrop = CGGradient(colorsSpace: space, colors: [gray(0.055), gray(0.13), gray(0.28)] as CFArray,
                              locations: [0, 0.56, 1])!
    ctx.drawLinearGradient(backdrop, start: CGPoint(x: 200, y: 36), end: CGPoint(x: 705, y: 440),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.saveGState()
    ctx.setAlpha(0.67)
    ctx.draw(tree, in: CGRect(x: 392, y: 69, width: 447, height: 447))
    ctx.restoreGState()
    let veil = CGGradient(colorsSpace: space, colors: [gray(0.052, 1), gray(0.052, 0.91), gray(0.052, 0)] as CFArray,
                          locations: [0, 0.45, 1])!
    ctx.drawLinearGradient(veil, start: .zero, end: CGPoint(x: 0, y: 375), options: [])
    caption("Yggdrasil", font: "Futura-Bold", size: 53, kern: -2.7, at: 54, 323, light: 0.967)
    caption("MINECRAFT SERVER  /  macOS", font: "PTMono-Regular", size: 11, kern: 1.05,
            at: 56, 289, light: 0.8)
    ctx.setLineWidth(0.65)
    ctx.setStrokeColor(gray(1, 0.24))
    ctx.strokeLineSegments(between: [CGPoint(x: 56, y: 240), CGPoint(x: 664, y: 240)])
    caption("DRAG TO INSTALL", font: "PTMono-Regular", size: 10, kern: 1.8, at: 302, 153, light: 0.85)
    ctx.setLineWidth(1.25)
    ctx.setStrokeColor(gray(0.83))
    ctx.move(to: CGPoint(x: 288, y: 131))
    ctx.addLine(to: CGPoint(x: 432, y: 131))
    ctx.move(to: CGPoint(x: 424, y: 139))
    ctx.addLine(to: CGPoint(x: 432, y: 131))
    ctx.addLine(to: CGPoint(x: 424, y: 123))
    ctx.strokePath()
    let filename = scale == 1 ? "dmg-background.png" : "dmg-background@2x.png"
    let url = destination.appendingPathComponent(filename)
    let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    let props = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
    CGImageDestinationAddImage(output, ctx.makeImage()!, props as CFDictionary)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
try paint(scale: 1)
try paint(scale: 2)
