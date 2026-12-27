import MetalKit
import SwiftUI

// Six blend weights and two viewing angles form one interruptible animation.
// A quick second click starts with the currently visible mix, even halfway through a turn.
struct RelicPose: VectorArithmetic {
    private var values = SIMD8<Double>.zero
    static let zero = RelicPose()
    private init() {}
    private init(_ value: SIMD8<Double>) { values = value }

    init(_ relic: Relic, tilt: CGSize) {
        if let index = Relic.allCases.firstIndex(of: relic) { values[index] = 1 }
        values[6] = tilt.width
        values[7] = tilt.height
    }

    static func + (lhs: Self, rhs: Self) -> Self { Self(lhs.values + rhs.values) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(lhs.values - rhs.values) }
    mutating func scale(by rhs: Double) { values *= rhs }
    var magnitudeSquared: Double { (values * values).sum() }

    func vertices() -> [SilverPoint] {
        let models = Relic.models
        var points = [SilverPoint](repeating: .zero, count: models[0].count)
        var weightSquared: Float = 0
        for index in models.indices {
            let weight = Float(values[index])
            if abs(weight) < 0.00001 { continue }
            weightSquared += weight * weight
            let target = models[index]
            for vertex in points.indices { points[vertex] += target[vertex] * weight }
        }
        // Softly lift the silhouette through the middle of the blend. Keeping
        // the turn small avoids a sudden change of direction at the midpoint.
        let moving = max(0, 1 - weightSquared)
        let yaw = Float(values[6]) * 0.25 + moving * 0.19
        let pitch = Float(values[7]) * 0.20
        let rotation = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)) *
                       simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        for index in points.indices {
            let p = points[index]
            let xyz = rotation.act(SIMD3(p.x, p.y, p.z))
            points[index] = SilverPoint(xyz.x, xyz.y + moving * 3, xyz.z, max(0, p.w))
        }
        return points
    }
}

struct Exhibit: View {
    let piece: Relic
    private static let stills = Relic.allCases.indices.map { index in
        Bundle.main.url(forResource: "Silver-\(index)", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var tilt = CGSize.zero

    var body: some View {
        GeometryReader { proxy in
            let side = max(1, min(proxy.size.width * 0.94, proxy.size.height * 0.91))
            Group {
                if AnimatedRelic.renderer != nil {
                    AnimatedRelic(pose: RelicPose(piece, tilt: reduceMotion ? .zero : tilt))
                } else {
                    ZStack {
                        GroundShadow(points: RelicPose(piece, tilt: .zero).vertices())
                        if let index = Relic.allCases.firstIndex(of: piece), let image = Self.stills[index] {
                            Image(nsImage: image).resizable().interpolation(.high).id(piece)
                                .transition(.opacity)
                        } else {
                            SilverOutline(points: RelicPose(piece, tilt: .zero).vertices())
                        }
                    }
                }
            }
                .frame(width: side, height: side)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { location in
                    guard !reduceMotion, proxy.size.width > 0, proxy.size.height > 0 else { return }
                    switch location {
                    case .active(let p):
                        tilt = CGSize(width: 2 * p.x / proxy.size.width - 1, height: 2 * p.y / proxy.size.height - 1)
                    case .ended: tilt = .zero
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: tilt)
                .animation(reduceMotion ? nil : .smooth(duration: 1.12), value: piece)
        }
        .help(piece.rawValue + " · " + piece.name)
        .accessibilityHidden(true)
    }
}

private struct AnimatedRelic: View, Animatable {
    var pose: RelicPose
    var animatableData: RelicPose {
        get { pose }
        set { pose = newValue }
    }

    static let renderer: SilverRenderer? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let url = [
                  Bundle.main.url(forResource: "Silver", withExtension: "metal"),
                  Bundle(for: SilverCanvas.self).url(forResource: "Silver", withExtension: "metal")
              ].compactMap({ $0 }).first,
              let shader = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return try? SilverRenderer(device: device, shader: shader, samples: device.supportsTextureSampleCount(4) ? 4 : 1)
    }()

    var body: some View {
        let points = pose.vertices()
        ZStack {
            GroundShadow(points: points)
            if let renderer = Self.renderer {
                SilverView(renderer: renderer, points: points)
            }
        }
    }
}

// Project the lower edge of the actual silhouette. Reflections nearest the ground
// leave a denser core while the rest scatter into a softer, wider penumbra.
private struct GroundShadow: View {
    let points: [SilverPoint]

    var body: some View {
        Canvas { context, size in
            var depth = [CGFloat](repeating: 0, count: 64)
            let units = Float(depth.count) / 210
            for p in points where p.w > 0.01 {
                let projected: Float = p.x + p.z * 0.35 + 105
                let centre = projected * units - 0.5
                let mid = Int(centre)
                let radius = p.w * units
                let proximity = CGFloat(44 - p.y + p.w) / 150
                let weight = max(0, proximity) * min(1, CGFloat(p.w) / 2.8)
                let lo = max(mid - Int(radius) - 2, 0), hi = min(mid + Int(radius) + 3, depth.count)
                if lo >= hi { continue }
                for index in lo..<hi {
                    let coverage = max(0, min(1, radius + 1 - abs(Float(index) - centre)))
                    depth[index] = max(depth[index], weight * CGFloat(coverage))
                }
            }
            let width = size.width
            context.translateBy(x: 0, y: width * 0.984)
            context.scaleBy(x: 1, y: 0.19)
            for (i, value) in depth.enumerated() where value > 0 {
                let x = (CGFloat(i) + 0.5) * width / CGFloat(depth.count)
                let centre = CGPoint(x: (x - width * 0.5) * 0.64 + width * 0.5, y: -width * value * 0.025)
                let radius = width * (0.28 - value * 0.14)
                let shade = Color.black.opacity(0.038 * value * value)
                let gradient = Gradient(colors: [shade, shade.opacity(0.42), .clear])
                let bounds = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: bounds), with: .radialGradient(gradient, center: centre, startRadius: 0, endRadius: radius))
            }
        }
        .padding(.bottom, -28)
    }
}

// Keep the same morph and silhouette on machines without a Metal device.
// The Metal view is the normal renderer. SwiftUI previews and some off-screen
// capture paths do not provide a drawable, so the fallback keeps the same
// silhouette with layered highlights instead of turning the relic into a flat
// grey wireframe.
private struct SilverOutline: View {
    let points: [SilverPoint]

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: size.width / 210, y: -size.height / 210)

            let gradient = Gradient(stops: [
                .init(color: Color(white: 0.08), location: 0),
                .init(color: Color(white: 0.92), location: 0.20),
                .init(color: Color(white: 0.28), location: 0.42),
                .init(color: Color(white: 1.0), location: 0.62),
                .init(color: Color(white: 0.12), location: 0.84),
                .init(color: Color(white: 0.70), location: 1)
            ])

            for index in 1..<points.count where !index.isMultiple(of: Relic.intervals + 1) {
                let a = points[index - 1], b = points[index]
                let diameter = CGFloat(a.w + b.w)
                if diameter < 0.06 { continue }
                var edge = Path()
                edge.move(to: CGPoint(x: CGFloat(a.x), y: CGFloat(a.y)))
                edge.addLine(to: CGPoint(x: CGFloat(b.x), y: CGFloat(b.y)))

                let depth = max(0, min(1, Double((a.z + b.z) * 0.5 + 30) / 90))
                let shadow = Color(white: 0.04 + depth * 0.08)
                context.stroke(edge, with: .color(shadow),
                               style: StrokeStyle(lineWidth: diameter + 2.2, lineCap: .round))
                context.stroke(edge, with: .linearGradient(gradient,
                                                            startPoint: CGPoint(x: -105, y: 96),
                                                            endPoint: CGPoint(x: 105, y: -96)),
                               style: StrokeStyle(lineWidth: diameter, lineCap: .round))

                let sheen = Color.white.opacity(0.36 + depth * 0.26)
                context.stroke(edge, with: .color(sheen),
                               style: StrokeStyle(lineWidth: max(0.45, diameter * 0.16), lineCap: .round))
            }
        }
    }
}

private struct SilverView: NSViewRepresentable {
    let renderer: SilverRenderer
    let points: [SilverPoint]

    func makeNSView(context: Context) -> SilverCanvas { SilverCanvas(renderer: renderer) }
    func updateNSView(_ view: SilverCanvas, context: Context) {
        view.points = points
        view.needsDisplay = true
    }
}

private final class SilverCanvas: MTKView {
    let renderer: SilverRenderer
    var points = [SilverPoint]()
    override var isOpaque: Bool { false }

    init(renderer: SilverRenderer) {
        self.renderer = renderer
        super.init(frame: .zero, device: renderer.queue.device)
        sampleCount = renderer.samples
        depthStencilPixelFormat = .depth32Float
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        layer?.isOpaque = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
    }

    required init(coder: NSCoder) { fatalError("Use init(renderer:)") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard !points.isEmpty, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = device?.makeBuffer(length: points.count * MemoryLayout<SilverPoint>.stride, options: .storageModeShared),
              let command = renderer.encode(points, pass: pass, buffer: buffer) else { return }
        command.present(drawable)
        command.commit()
    }
}
