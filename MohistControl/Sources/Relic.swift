import Foundation
import simd

// A control point describes the centre of a silver strand and its radius.
typealias SilverPoint = SIMD4<Float>
private typealias Strand = [SilverPoint]

enum Relic: String, CaseIterable {
    case yggdrasil = "Yggdrasil"
    case ravens = "Huginn & Muninn"
    case hammer = "Mjölnir"
    case knot = "Valknut"
    case serpent = "Jörmungandr"
    case bridge = "Bifröst"

    var name: String {
        switch self {
        case .yggdrasil: "世界树"
        case .ravens: "奥丁的双鸦"
        case .hammer: "雷神之锤"
        case .knot: "奥丁之结"
        case .serpent: "环世之蛇"
        case .bridge: "彩虹桥"
        }
    }

    private var strands: [Strand] {
        switch self {
        case .yggdrasil: tree()
        case .ravens: birds()
        case .hammer: mjolnir()
        case .knot: valknut()
        case .serpent: midgard()
        case .bridge: bifrost()
        }
    }

    // Use the tree as a common set of tracks. Matching position and direction
    // keeps left and right branches on their own side in every intermediate pose.
    static let intervals = 160
    static let models: [[SilverPoint]] = {
        let objects = allCases.map { relic in
            relic.strands.map(smooth).sorted { length($0) > length($1) }
        }
        let reference = objects.max { $0.count < $1.count }!
        return objects.map { object in
            var tracks = Array(repeating: Strand(), count: reference.count)
            for strand in object {
                let loop = strand.first == strand.last
                let phases = loop ? 16 : 1
                var best = (cost: Float.infinity, slot: 0, offset: 0, direction: 1)
                for slot in tracks.indices where tracks[slot].isEmpty {
                    for phase in 0..<phases {
                        for direction in [1, -1] {
                            let offset = loop ? phase * intervals / phases : (direction < 0 ? intervals : 0)
                            var cost: Float = 0
                            for index in stride(from: 0, through: intervals, by: 10) {
                                let sample = offset + direction * index
                                let p = strand[loop ? (sample + intervals) % intervals : sample]
                                cost += simd_distance_squared(p, reference[slot][index])
                            }
                            if cost < best.cost { best = (cost, slot, offset, direction) }
                        }
                    }
                }
                tracks[best.slot] = (0...intervals).map { index in
                    let sample = best.offset + best.direction * index
                    return strand[loop ? (sample + intervals) % intervals : sample]
                }
            }
            // Unused branches retract into the closest part of the destination.
            let anchors = object.flatMap { path in stride(from: 0, through: intervals, by: 4).map { path[$0] } }
            for slot in tracks.indices where tracks[slot].isEmpty {
                let middle = reference[slot][intervals / 2]
                var root = anchors.min { simd_distance_squared($0, middle) < simd_distance_squared($1, middle) }!
                root.w = 0
                tracks[slot] = Array(repeating: root, count: intervals + 1)
            }
            return tracks.flatMap { $0 }
        }
    }()

    private static func length(_ path: Strand) -> Float {
        zip(path, path.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }

    // Keep the ends of open strands fixed and wrap both derivatives at a loop.
    // A lightly compensated cubic B-spline rounds the shoulders of tight bends.
    private static func smooth(_ knots: Strand) -> Strand {
        let last = knots.count - 1
        let loop = simd_distance(knots[0], knots[last]) < 0.001
        func point(_ i: Int) -> SilverPoint {
            if loop { return knots[(i + last) % last] }
            if i < 0 { return knots[0] * 2 - knots[1] }
            if i > last { return knots[last] * 2 - knots[last - 1] }
            return knots[i]
        }
        var controls = (0...last).map { i in
            point(i) + (point(i) * 2 - point(i - 1) - point(i + 1)) * 0.12
        }
        let before = loop ? controls[last - 1] : controls[0] * 2 - controls[1]
        let after = loop ? controls[1] : controls[last] * 2 - controls[last - 1]
        controls.insert(before, at: 0)
        controls.append(after)
        // Parameterize by distance so long arcs and short bends have even motion.
        var path = [SilverPoint]()
        var distances: [Float] = []
        var length: Float = 0
        let steps = max(16, intervals * 2 / last)
        for i in 0..<last {
            let a = controls[i], b = controls[i + 1], c = controls[i + 2], d = controls[i + 3]
            let origin = (a + b * 4 + c) / 6
            let tangent = (c - a) / 2
            let curve = (a - b * 2 + c) / 2
            let bend = (d - a + (b - c) * 3) / 6
            for step in 0..<steps {
                let t = Float(step) / Float(steps)
                var p = origin + (tangent + (curve + bend * t) * t) * t
                p.w = max(0, p.w)
                if let previous = path.last { length += simd_distance(previous, p) }
                distances.append(length)
                path.append(p)
            }
        }
        let end = loop ? path[0] : knots[last]
        length += simd_distance(path.last!, end)
        path.append(end)
        distances.append(length)
        var cursor = 1
        var result = [path[0]]
        for index in 1..<intervals {
            let distance = length * Float(index) / Float(intervals)
            while cursor < path.count - 1, distances[cursor] < distance { cursor += 1 }
            let span = max(0.00001, distances[cursor] - distances[cursor - 1])
            let t = (distance - distances[cursor - 1]) / span
            result.append(path[cursor - 1] + (path[cursor] - path[cursor - 1]) * t)
        }
        return result + [end]
    }

    private func mirror(_ paths: [Strand]) -> [Strand] {
        paths + paths.map { path in path.map { SilverPoint(-$0.x, $0.y, $0.z, $0.w) } }
    }

    private func arc(radius: Float, height: Float = 0, z: Float = 0, gauge: Float,
                     from: Float = 0, to: Float = 360) -> Strand {
        (0...40).map { i in
            let a = (from + (to - from) * Float(i) / 40) * .pi / 180
            return SilverPoint(radius * sin(a), height + radius * cos(a), z, gauge)
        }
    }

    // Root and crown return to the same circle. Each fork narrows to a chiselled tip.
    private func tree() -> [Strand] {
        let ring = arc(radius: 89, z: -15, gauge: 4.4)
        let heart: Strand = [[-2,-76,-2,3],[3,-54,3,12],[1,-33,4,11],[-4,-8,2,9],
                             [1,14,3,6],[0,39,6,3],[-1,53,5,0]]
        let bud: Strand = [[0,36,5,0],[0,47,5,6],[0,59,5,8],[0,72,5,3],[0,81,5,0]]
        return [ring, heart, bud] + mirror([
            [[-2,-44,-5,3],[4,-19,7,8],[19,4,14,8],[41,13,11,7],[61,18,1,5],[77,32,-6,1],[81,40,-11,0]],
            [[5,-18,-4,5],[5,4,2,8],[17,26,8,6],[37,42,4,5],[46,64,0,0]],
            [[11,15,8,2],[16,34,7,5],[14,50,4,4],[21,65,-1,2],[31,75,-8,0]],
            [[24,29,-2,2],[36,34,4,5],[53,36,8,4],[65,47,2,0]],
            [[39,11,10,4],[50,20,6,4],[58,28,0,0]],
            [[17,-1,13,3],[33,2,12,4],[48,-2,6,4],[66,-1,2,2],[75,6,0,0]],
            [[-4,-23,2,3],[3,-42,8,9],[18,-55,10,7],[40,-62,2,5],[59,-65,-12,1]],
            [[3,-36,-4,6],[17,-43,2,6],[38,-43,6,4],[55,-49,4,1],[67,-51,0,0]],
            [[12,-54,3,5],[21,-67,10,5],[34,-78,-7,1]],
            [[-3,-50,4,4],[4,-69,8,6],[1,-85,-10,2]],
            [[23,-44,0,3],[35,-36,1,4],[44,-25,1,0]]
        ])
    }

    private func birds() -> [Strand] {
        let sun = arc(radius: 19, height: 62, z: -20, gauge: 4)
        let star: Strand = [[0,49,-20,0],[0,62,-20,7],[0,75,-20,0]]
        return [sun, star] + mirror([
            [[4,14,11,0],[12,26,11,5],[26,31,9,9],[39,20,8,11],[43,-2,4,12],
             [37,-26,5,11],[21,-42,7,7],[-10,-57,4,4],[-32,-77,-4,0]],
            [[9,18,11,1],[25,19,11,4],[32,12,10,5],[31,-9,12,7],[19,-32,16,5],[1,-46,8,0]],
            [[28,22,18,0],[34,28,18,3],[36,24,18,0]],
            [[37,0,4,4],[54,22,6,9],[72,39,1,8],[83,61,-2,4],[86,76,-5,0]],
            [[44,-6,0,3],[63,15,5,8],[82,31,1,6],[94,51,-3,0]],
            [[41,-16,1,4],[56,0,13,8],[80,11,3,6],[95,27,1,0]],
            [[39,-24,4,3],[60,-13,8,7],[76,-8,1,5],[94,3,0,0]],
            [[32,-32,0,3],[48,-26,5,7],[71,-25,6,4],[85,-19,0,0]],
            [[28,-40,2,3],[44,-38,1,5],[60,-44,2,2],[73,-42,0,0]],
            [[29,-24,4,3],[16,-45,11,6],[9,-62,4,4],[13,-83,0,0]],
            [[27,-33,-3,3],[36,-48,3,5],[29,-59,7,4],[37,-70,0,0]]
        ])
    }

    private func mjolnir() -> [Strand] {
        var parts: [Strand] = [
            arc(radius: 13, height: 71, gauge: 5),
            [[0,60,0,9],[0,35,0,12],[0,-5,0,12],[0,-31,0,14],[0,-65,0,13]],
            [[-73,-48,-4,8],[-58,-47,-4,15],[0,-48,-4,18],[58,-47,-4,15],[73,-48,-4,8]],
            [[-78,-61,-2,4],[-62,-64,-1,9],[0,-69,5,13],[62,-64,-1,9],[78,-61,-2,4]],
            arc(radius: 16, height: -49, z: 16, gauge: 4),
            [[0,-33,14,0],[0,-49,20,8],[0,-69,14,0]]
        ]
        for index in 0..<5 {
            let h: Float = 44 - Float(index) * 14
            parts.append([[-13,h+2,1,2],[-9,h,11,4],[7,h-4,12,4],[13,h-7,4,2]])
        }
        return parts + mirror([
            [[0,-28,0,9],[18,-24,0,10],[36,-17,0,9],[57,-8,0,9],[63,-5,0,6],
             [75,-26,0,10],[83,-54,0,8],[81,-63,0,4]],
            [[25,-49,11,5],[32,-39,12,7],[57,-22,6,7],[68,-29,6,7],[71,-47,6,6],[59,-54,14,7],[34,-53,12,5],[25,-49,11,5]],
            [[36,-46,7,1],[52,-37,16,4],[58,-42,17,4],[53,-50,13,1]],
            [[0,60,1,4],[17,54,2,5],[18,49,5,4],[1,46,13,2]]
        ])
    }

    private func valknut() -> [Strand] {
        var parts = [Strand]()
        for turn in 0..<3 {
            let a = Float(turn) * 2 * .pi / 3
            let outline: Strand = [[0,88,0,6],[-6,80,0,6],[-31,36,11,6],[-52,0,-9,6],[-58,-12,0,6],
                                   [-44,-13,4,6],[0,-13,12,6],[44,-13,-12,6],[58,-12,0,6],[52,0,10,6],
                                   [31,36,-12,6],[6,80,0,6],[0,88,0,6]]
            for inner in [false, true] {
                parts.append(outline.map { point in
                    let x = inner ? point.x * 0.62 : point.x
                    let y = inner ? (point.y - 23) * 0.62 + 23 : point.y
                    return SilverPoint(x * cos(a) - y * sin(a), x * sin(a) + y * cos(a), point.z, inner ? 2.5 : 5)
                })
            }
        }
        return parts
    }

    private func midgard() -> [Strand] {
        var body = arc(radius: 79, z: 1, gauge: 10, from: 32, to: 344)
        for i in body.indices { body[i].w = 2 + 10 * Float(i) / 40 }
        body += [[-10,82,7,14],[2,79,12,13],[15,74,9,9],[23,65,7,1]]
        let head: Strand = [[-16,76,4,7],[-1,67,12,8],[9,60,12,5],[24,60,4,0]]
        let horn: Strand = [[-11,80,13,6],[-29,94,5,5],[-45,97,0,0]]
        let eye: Strand = [[-8,80,23,0],[-3,81,25,3],[4,78,23,0]]
        let tail: Strand = [[46,64,2,4],[33,70,4,4],[19,67,6,3],[7,68,6,0]]
        var parts = [body, head, horn, eye, tail, arc(radius: 51, z: -5, gauge: 4)]
        for scale: Float in [-0.75,0,0.75] {
            parts.append((0...24).map { i in
                let a = Float(i) * .pi / 24
                return SilverPoint(scale * 48 * sin(a), 51 * cos(a), 25 * sin(a), 2.6)
            })
            parts.append((0...24).map { i in
                let a = Float(i) * .pi / 24
                let radius: Float = scale == 0 ? 51 : 39
                return SilverPoint(radius * cos(a), scale * 44 - 8 * sin(a), 33 * sin(a), 2.6)
            })
        }
        return parts
    }

    private func bifrost() -> [Strand] {
        var arches = [Strand]()
        for radius: Float in [87, 71, 55, 39] {
            arches.append(arc(radius: radius, height: -24, gauge: 4.8, from: -90, to: 90))
        }
        return arches + mirror([
            [[-4,-12,3,1],[23,-14,1,3],[38,-27,2,6],[65,-31,2,9],[85,-28,2,7],[98,-17,1,0]],
            [[33,-28,6,4],[49,-43,9,6],[68,-46,6,6],[86,-39,1,1]],
            [[24,-36,0,0],[42,-54,3,5],[60,-58,0,4],[73,-54,0,0]],
            [[12,-9,3,1],[20,-31,5,4],[29,-49,4,4],[42,-68,0,1]],
            [[1,-9,7,2],[3,-33,7,5],[9,-61,6,4],[16,-78,1,0]],
            [[0,5,4,3],[2,-8,7,6],[0,-21,6,2]]
        ]) + [[[0,56,6,1],[0,74,4,6],[0,91,4,0]], [[-17,74,1,0],[0,74,7,5],[17,74,1,0]]]
    }
}
