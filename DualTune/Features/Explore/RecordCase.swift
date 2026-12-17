import SwiftUI

/// One compositing boundary per case. CATransformLayer preserves depth inside it.
@MainActor
final class RecordCase {
    let layer = CALayer()
    private let solid = CATransformLayer()
    private let front = CALayer()
    private let shade = CALayer()
    private var edges: [CALayer] = []
    private var load: Task<Void, Never>?
    private var detail: Task<Void, Never>?
    private var hasDetail = false
    private let record: CrateRecord
    private(set) var ink: CrateInk
    var sampled: (() -> Void)?

    init(_ record: CrateRecord) {
        self.record = record
        ink = record.stock
        layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 320)
        solid.frame = layer.bounds
        layer.addSublayer(solid)
        front.frame = solid.bounds
        front.contentsGravity = .resizeAspectFill
        front.masksToBounds = true
        front.isDoubleSided = false
        solid.addSublayer(front)
        shade.frame = front.bounds
        shade.backgroundColor = UIColor.black.cgColor
        front.addSublayer(shade)

        let back = CALayer()
        back.frame = solid.bounds
        back.backgroundColor = UIColor(white: 0.055, alpha: 1).cgColor
        back.transform = CATransform3DTranslate(CATransform3DMakeRotation(.pi, 0, 1, 0), 0, 0, 22)
        back.shadowColor = UIColor.black.cgColor
        back.shadowOpacity = 0.65
        back.shadowRadius = 9
        back.shadowOffset = CGSize(width: 0, height: 4)
        back.shadowPath = UIBezierPath(rect: back.bounds).cgPath
        solid.addSublayer(back)

        for side in 0..<4 {
            let edge = CALayer()
            edge.bounds = CGRect(x: 0, y: 0, width: 320, height: 22)
            edge.position = CGPoint(x: 160, y: 160)
            edge.isDoubleSided = false
            let vertical = side >= 2
            let sign: CGFloat = side.isMultiple(of: 2) ? -1 : 1
            var pose = CATransform3DMakeTranslation(vertical ? sign * 160 : 0, vertical ? 0 : sign * 160, -11)
            if vertical { pose = CATransform3DRotate(pose, .pi / 2, 0, 0, 1) }
            edge.transform = CATransform3DRotate(pose, (vertical ? sign : -sign) * .pi / 2, 1, 0, 0)
            solid.addSublayer(edge)
            edges.append(edge)
        }
        printCase()
        guard let url = record.cover else { return }
        load = Task { [weak self] in
            let image = await ImageCacheManager.shared.loadImage(for: url)
            let sampledInk = await CratePress.shared.ink(for: url)
            guard let self, !Task.isCancelled else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let sampledInk { self.ink = sampledInk }
            self.printCase()
            if let image, !self.hasDetail { self.front.contents = image.cgImage }
            CATransaction.commit()
            self.sampled?()
        }
    }

    private static let placeholders = NSCache<NSString, UIImage>()

    private func printCase() {
        let print = CrateSpine(record: record, ink: ink).impression()
        for edge in edges { edge.contents = print }
        front.backgroundColor = UIColor(ink.paper).cgColor
        if front.contents == nil {
            let key = UIColor(ink.type).isEqual(UIColor.black) ? "black" : "white"
            if let cached = Self.placeholders.object(forKey: key as NSString) {
                front.contents = cached.cgImage
                return
            }
            let placeholder = UIGraphicsImageRenderer(size: front.bounds.size).image { ctx in
                let cg = ctx.cgContext
                cg.setStrokeColor(UIColor(ink.type).withAlphaComponent(0.32).cgColor)
                for radius in stride(from: 24, through: 136, by: 4) {
                    cg.strokeEllipse(in: front.bounds.insetBy(dx: CGFloat(radius), dy: CGFloat(radius)))
                }
            }
            Self.placeholders.setObject(placeholder, forKey: key as NSString)
            front.contents = placeholder.cgImage
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        guard let parent = layer.superlayer else { return false }
        let local = layer.convert(point, from: parent)
        return ([front] + edges).contains { face in
            let corners = [CGPoint.zero, CGPoint(x: face.bounds.width, y: 0),
                           CGPoint(x: face.bounds.width, y: face.bounds.height),
                           CGPoint(x: 0, y: face.bounds.height)]
            let path = CGMutablePath()
            path.addLines(between: corners.map { layer.convert($0, from: face) })
            path.closeSubpath()
            return path.contains(local)
        }
    }
    // Only request a high resolution variant once focus has settled.
    func focus(_ focused: Bool) {
        guard !hasDetail, let url = record.cover else { return }
        guard focused else {
            detail?.cancel()
            detail = nil
            return
        }
        guard detail == nil else { return }
        detail = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled,
                  let image = await ImageCacheManager.shared.loadImage(for: url, large: true)?.cgImage,
                  !Task.isCancelled, let self else { return }
            self.hasDetail = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.front.contents = image
            CATransaction.commit()
        }
    }

    func remove() {
        detail?.cancel()
        load?.cancel()
        layer.removeFromSuperlayer()
    }

    func position(at center: CGPoint, distance: CGFloat, wide: Bool, unit: CGFloat, reduced: Bool) {
        let u = abs(distance)
        let sign: CGFloat = distance < 0 ? -1 : 1
        let first = min(u, 1), rest = max(0, u - 1)
        let angle = reduced ? 0 : (wide ? 55 * first : 54 * first + 1.2 * rest) * .pi / 180
        let size = wide ? 254 / 320.0 * (1 - 0.17 * first - 0.065 * rest) : 1 - 0.106 * first - 0.055 * rest
        let perspective: CGFloat = wide ? 1030 : 1480
        let offset: CGFloat
        if wide {
            offset = Self.interpolate([0, 187, 260, 318, 366, 407, 446], u)
        } else {
            // Near zero tilt the face projects farther than the recessed back edge.
            let faceEdge = 160 * size * cos(angle) / (1 - size * 160 * sin(angle) / perspective)
            let backEdge = size * (160 * cos(angle) + 22 * sin(angle))
                / (1 - size * (160 * sin(angle) - 22 * cos(angle)) / perspective)
            offset = Self.interpolate([160, 230, 276, 314, 344, 380, 415], u) - max(faceEdge, backEdge)
        }
        var pose = CATransform3DIdentity
        pose.m34 = -1 / perspective
        pose = CATransform3DRotate(pose, (wide ? -sign : sign) * angle, wide ? 0 : 1, wide ? 1 : 0, 0)
        solid.transform = CATransform3DScale(pose, size, size, size)
        let shift = sign * unit * offset
        layer.position = CGPoint(x: center.x + (wide ? shift : 0), y: center.y + (wide ? 0 : shift))
        layer.setAffineTransform(CGAffineTransform(scaleX: unit, y: unit))
        layer.zPosition = 10 - u
        layer.opacity = Float(min(1, max(0, (wide ? 5.4 : 5) - u)))
        shade.opacity = Float(min(0.87, (wide ? 0.18 : 0.128) * u))
    }

    private static func interpolate(_ points: [CGFloat], _ x: CGFloat) -> CGFloat {
        let i = min(Int(x), points.count - 2)
        return points[i] + (points[i + 1] - points[i]) * (x - CGFloat(i))
    }
}
