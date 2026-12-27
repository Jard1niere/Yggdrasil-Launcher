import MetalKit
import CoreGraphics
import Foundation
import ImageIO
import simd

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let preview = CommandLine.arguments.contains("--preview")
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func gray(_ level: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    let value = level / 255
    return CGColor(colorSpace: colorSpace, components: [value, value, value, alpha])!
}

func bitmap(_ side: Int) -> CGContext {
    CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
              space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ image: CGImage, _ name: String) {
    let url = output.appendingPathComponent(name + ".png")
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination))
}


func render(_ points: [SilverPoint], renderer: SilverRenderer, resolution: Int) throws -> CGImage {
    let device = renderer.queue.device
    let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: resolution, height: resolution, mipmapped: false)
    spec.usage = .renderTarget
    spec.storageMode = .shared
    let color = device.makeTexture(descriptor: spec)!
    spec.storageMode = .private
    let pass = MTLRenderPassDescriptor()
    if renderer.samples > 1 {
        spec.textureType = .type2DMultisample
        spec.sampleCount = renderer.samples
        pass.colorAttachments[0].texture = device.makeTexture(descriptor: spec)
        pass.colorAttachments[0].resolveTexture = color
        pass.colorAttachments[0].storeAction = .multisampleResolve
    } else {
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].storeAction = .store
    }
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
    pass.colorAttachments[0].loadAction = .clear
    spec.pixelFormat = .depth32Float
    pass.depthAttachment.texture = device.makeTexture(descriptor: spec)
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    let data = device.makeBuffer(length: points.count * MemoryLayout<SilverPoint>.stride, options: .storageModeShared)!
    guard let command = renderer.encode(points, pass: pass, buffer: data) else { throw CocoaError(.featureUnsupported) }
    command.commit()
    command.waitUntilCompleted()
    if let error = command.error { throw error }
    let image = bitmap(resolution)
    color.getBytes(image.data!, bytesPerRow: image.bytesPerRow, from: MTLRegionMake2D(0,0,resolution,resolution), mipmapLevel: 0)
    let result = bitmap(resolution / 2)
    result.interpolationQuality = .high
    result.draw(image.makeImage()!, in: CGRect(x: 0, y: 0, width: resolution / 2, height: resolution / 2))
    return result.makeImage()!
}


// All the outlines are drawn at 1024 pt in a bottom-left coordinate system.
// Separate, overlapping pieces let light through the canopy into the trunk.
private func gradient(_ c: CGContext, _ from: CGPoint, _ to: CGPoint, _ stops: [(CGFloat, CGColor)]) {
    let colors = stops.map { $0.1 } as CFArray
    let locations = stops.map { $0.0 }
    let fill = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations)!
    c.drawLinearGradient(fill, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

private func glassPlate(in c: CGContext) {
    let plate = CGMutablePath()
    for index in 0...1024 {
        let a = CGFloat(index) * .pi / 512
        func curve(_ t: CGFloat) -> CGFloat { copysign(pow(abs(t), 0.414), t) * 412 }
        let p = CGPoint(x: 512 + curve(sin(a)), y: 512 + curve(cos(a)))
        if index == 0 { plate.move(to: p) } else { plate.addLine(to: p) }
    }
    plate.closeSubpath()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -16), blur: 30, color: gray(0, 0.38))
    c.addPath(plate)
    c.setFillColor(gray(65))
    c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(plate)
    c.clip()
    gradient(c, CGPoint(x: 332, y: 932), CGPoint(x: 692, y: 80), [
        (0, gray(151)), (0.22, gray(81)), (0.53, gray(38)), (0.8, gray(18)), (1, gray(65))
    ])
    func glow(x: CGFloat, y: CGFloat, radius: CGFloat, light: CGFloat, strength: CGFloat) {
        let origin = CGPoint(x: x, y: y)
        let fill = CGGradient(colorsSpace: colorSpace,
                              colors: [gray(light, strength), gray(light, 0)] as CFArray, locations: [0, 1])!
        c.drawRadialGradient(fill, startCenter: origin, startRadius: 0, endCenter: origin, endRadius: radius, options: [])
    }
    glow(x: 155, y: 823, radius: 640, light: 250, strength: 0.24)
    glow(x: 800, y: 185, radius: 650, light: 199, strength: 0.42)
    let wave = CGMutablePath()
    wave.move(to: CGPoint(x: 30, y: 153))
    wave.addCurve(to: CGPoint(x: 992, y: 768), control1: CGPoint(x: 569, y: 139), control2: CGPoint(x: 818, y: 479))
    wave.addLine(to: CGPoint(x: 992, y: 0))
    wave.addLine(to: .zero)
    wave.closeSubpath()
    c.saveGState()
    c.addPath(wave)
    c.clip()
    gradient(c, CGPoint(x: 805, y: 144), CGPoint(x: 418, y: 524), [
        (0, gray(0, 0.29)), (0.48, gray(212, 0.08)), (1, gray(245, 0.21))
    ])
    c.restoreGState()
    // A broad refracted edge and a very narrow specular edge share one outline.
    for (width, opacity): (CGFloat, CGFloat) in [(58, 0.04), (35, 0.08), (20, 0.13), (9, 0.44), (4, 0.9)] {
        c.saveGState()
        c.addPath(plate)
        c.setLineWidth(width)
        c.replacePathWithStrokedPath()
        c.clip()
        c.setAlpha(opacity)
        gradient(c, CGPoint(x: 212, y: 883), CGPoint(x: 832, y: 145), [
            (0, gray(255)), (0.26, gray(193)), (0.46, gray(52)), (0.7, gray(138)), (1, gray(250))
        ])
        c.restoreGState()
    }
    c.restoreGState()
}

private func canopy(_ upper: Bool) -> CGPath {
    // Reflect the right-hand contour in reverse order to keep a continuous
    // outline. A stroke across the trunk would split both glass pieces.
    let path = CGMutablePath()
    let start = CGPoint(x: 512, y: upper ? 612 : 470)
    var curves: [(CGPoint, CGPoint, CGPoint, CGPoint)] = []
    func arc(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat) {
        let from = curves.last?.3 ?? start
        curves.append((from, CGPoint(x: 512 + x1, y: y1), CGPoint(x: 512 + x2, y: y2), CGPoint(x: 512 + x3, y: y3)))
    }
    if upper {
        arc(30, 612, 65, 731, 188, 747)
        arc(210, 750, 219, 737, 213, 714)
        arc(186, 611, 89, 631, 45, 469)
        arc(30, 417, 28, 372, 0, 372)
    } else {
        arc(59, 579, 131, 544, 261, 627)
        arc(286, 643, 302, 629, 295, 600)
        arc(262, 458, 106, 518, 62, 390)
        arc(32, 303, 167, 335, 206, 258)
        arc(212, 246, 206, 235, 190, 234)
        arc(96, 226, 64, 292, 0, 292)
    }
    path.move(to: start)
    for (_, a, b, end) in curves {
        path.addCurve(to: end, control1: a, control2: b)
    }
    func reflect(_ p: CGPoint) -> CGPoint { CGPoint(x: 1024 - p.x, y: p.y) }
    for (from, a, b, _) in curves.reversed() {
        path.addCurve(to: reflect(from), control1: reflect(b), control2: reflect(a))
    }
    path.closeSubpath()
    return path
}

private func seed() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 498, y: 826))
    path.addQuadCurve(to: CGPoint(x: 526, y: 826), control: CGPoint(x: 512, y: 840))
    path.addCurve(to: CGPoint(x: 531, y: 670), control1: CGPoint(x: 591, y: 760), control2: CGPoint(x: 570, y: 710))
    path.addQuadCurve(to: CGPoint(x: 493, y: 670), control: CGPoint(x: 512, y: 650))
    path.addCurve(to: CGPoint(x: 498, y: 826), control1: CGPoint(x: 454, y: 710), control2: CGPoint(x: 433, y: 760))
    path.closeSubpath()
    return path
}

private func glass(_ path: CGPath, in c: CGContext, small: Bool) {
    let bounds = path.boundingBoxOfPath
    let start = CGPoint(x: bounds.midX - bounds.height * 0.12, y: bounds.maxY)
    let end = CGPoint(x: bounds.midX + bounds.height * 0.12, y: bounds.minY)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 1, height: -13), blur: 21, color: gray(0, 0.65))
    c.setFillColor(gray(235, 0.39))
    c.addPath(path)
    c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(path)
    c.clip()
    gradient(c, start, end, [
        (0, gray(255, 0.98)), (0.28, gray(251, 0.76)), (0.58, gray(207, 0.33)),
        (0.82, gray(251, 0.8)), (1, gray(225, 0.45))
    ])
    // An inner shadow follows the shape, with opposing highlights on the shoulders.
    let hollow = CGMutablePath()
    hollow.addRect(bounds.insetBy(dx: -90, dy: -90))
    hollow.addPath(path)
    for (dy, blur, light, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) in [
        (11, 17, 20, 0.4), (-11, 21, 255, 0.87), (4, 8, 255, 0.75), (-2, 3, 255, 1)
    ] {
        c.setShadow(offset: CGSize(width: dy * 0.34, height: dy), blur: blur, color: gray(light, alpha))
        c.addPath(hollow)
        c.setFillColor(gray(255))
        c.fillPath(using: .evenOdd)
    }
    c.setShadow(offset: .zero, blur: 0)
    c.setLineWidth(5)
    c.setStrokeColor(gray(255, 0.88))
    c.addPath(path)
    c.strokePath()
    if small {
        c.setFillColor(gray(255, 0.65))
        c.fill(bounds)
    }
    c.restoreGState()
}

func drawIcon(small: Bool) -> CGImage {
    let canvas = bitmap(2048)
    canvas.scaleBy(x: 2, y: 2)
    glassPlate(in: canvas)
    glass(canopy(true), in: canvas, small: small)
    glass(canopy(false), in: canvas, small: small)
    glass(seed(), in: canvas, small: small)
    return canvas.makeImage()!
}

private func resize(_ image: CGImage, side: Int) -> CGImage {
    let resized = bitmap(side)
    resized.interpolationQuality = .high
    resized.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    return resized.makeImage()!
}

func bigEndian(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
}
// swiftc -O Sources/{Relic,SilverRenderer}.swift tools/GenerateAppIcon.swift -o /tmp/ygg-art
// Run /tmp/ygg-art Resources from the MohistControl directory.
@main struct GenerateArt {
    static func main() throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try writeIcons()
        if CommandLine.arguments.contains("--icons-only") { return }
        let shader = try String(contentsOfFile: "Resources/Silver.metal", encoding: .utf8)
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let renderer = try SilverRenderer(device: device, shader: shader, samples: device.supportsTextureSampleCount(4) ? 4 : 1)
        for (index, points) in Relic.models.enumerated() {
            let image = try render(points, renderer: renderer, resolution: preview ? 800 : 2048)
            writePNG(image, "Silver-\(index)")
        }
    }

    static func writeIcons() throws {
        let representations: [(String, Int)] = [("icp4",16), ("icp5",32), ("icp6",64), ("ic07",128), ("ic08",256),
                                                 ("ic09",512), ("ic10",1024), ("ic11",32), ("ic12",64), ("ic13",256), ("ic14",512)]
        let large = drawIcon(small: false)
        let small = drawIcon(small: true)
        var chunks = Data()
        for (type, side) in representations {
            let name = "AppIcon-\(side)"
            let image = resize(side <= 64 ? small : large, side: side)
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, image, nil)
            precondition(CGImageDestinationFinalize(destination))
            if side == 1024 || preview { writePNG(image, name) }
            chunks.append(Data(type.utf8))
            chunks.append(bigEndian(UInt32(data.length + 8)))
            chunks.append(data as Data)
        }
        var icon = Data("icns".utf8)
        icon.append(bigEndian(UInt32(chunks.count + 8)))
        icon.append(chunks)
        try icon.write(to: output.appendingPathComponent("AppIcon.icns"), options: .atomic)
    }
}
