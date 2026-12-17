import SwiftUI

struct CrateStage: UIViewRepresentable {
    let records: [CrateRecord]
    let index: Int
    let wide: Bool
    let reduced: Bool
    let tiltRotation: Int
    let focus: (Int, CrateInk) -> Void
    let open: () -> Void
    let close: () -> Void

    static func dismantleUIView(_ view: StageView, coordinator: ()) { view.stopMotion() }

    func makeUIView(context: Context) -> StageView { StageView(self) }
    func updateUIView(_ view: StageView, context: Context) { view.configure(self) }
}

/// Native scrolling supplies inertia and targeting. Only the visible layers move per frame.
final class StageView: UIView, UIScrollViewDelegate {
    private var stage: CrateStage
    private let scroll = UIScrollView()
    private var boxes: [Int: RecordCase] = [:]
    private let tilt = CrateTilt()
    private var tilting = false
    private var current: Int
    private var previousSize: CGSize = .zero
    private var layingOut = false
    private var step: CGFloat = 1
    private var count: Int { stage.records.count }
    private var loops: Bool { count >= 12 }
    private var position: CGFloat { (stage.wide ? scroll.contentOffset.x : scroll.contentOffset.y) / step }

    init(_ stage: CrateStage) {
        self.stage = stage
        current = stage.index
        super.init(frame: .zero)
        scroll.delegate = self
        scroll.decelerationRate = .fast
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addSubview(scroll)
        tilt.advance = { [weak self] delta in self?.advance(delta) }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ next: CrateStage) {
        if stage.wide != next.wide || stage.reduced != next.reduced {
            previousSize = .zero
            setNeedsLayout()
        }
        stage = next
        updateMotion()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    func stopMotion() {
        tilt.stop()
        tilting = false
    }

    private func updateMotion() {
        let enabled = window != nil && stage.wide && count > 1 && stage.tiltRotation != 0
        tilt.configure(rotation: enabled ? stage.tiltRotation : 0)
        if !enabled && tilting && stage.wide { settle() }
        if !stage.wide { tilting = false }
    }

    private func settle() {
        tilting = false
        guard !scroll.isTracking, !scroll.isDecelerating else { return }
        scroll.setContentOffset(point(Int(position.rounded())), animated: !stage.reduced)
    }

    private func advance(_ delta: CGFloat) {
        guard !layingOut, previousSize != .zero, stage.wide else { return }
        guard !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else {
            tilt.suspend()
            return
        }
        guard delta != 0 else {
            if tilting { settle() }
            return
        }
        tilting = true
        var next = position + delta
        let length = CGFloat(count)
        if loops {
            if next < length { next += length }
            if next >= 2 * length { next -= length }
        } else {
            next = min(length - 1, max(0, next))
        }
        scroll.contentOffset = CGPoint(x: next * step, y: 0)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        tilting = false
        tilt.suspend()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != previousSize, bounds.width > 0, bounds.height > 0 else { return }
        layingOut = true
        previousSize = bounds.size
        scroll.frame = bounds
        step = max(1, stage.wide ? bounds.width * 0.22 : bounds.height * 0.22)
        let extent = CGFloat((loops ? count * 3 : count) - 1) * step
        scroll.contentSize = CGSize(width: bounds.width + (stage.wide ? extent : 0),
                                    height: bounds.height + (stage.wide ? 0 : extent))
        scroll.contentOffset = point(current + (loops ? count : 0))
        layingOut = false
        render()
    }

    private func point(_ slot: Int) -> CGPoint {
        let value = CGFloat(slot) * step
        return stage.wide ? CGPoint(x: value, y: 0) : CGPoint(x: 0, y: value)
    }

    private func render() {
        guard !layingOut, previousSize != .zero else { return }
        let p = position
        let nearest = Int(p.rounded())
        let radius = 5
        let low = max(0, nearest - radius)
        let high = min((loops ? 3 * count : count) - 1, nearest + radius)
        guard low <= high else { return }
        let unit = stage.wide ? min(bounds.width / 852, bounds.height / 330) : min(bounds.width / 393, bounds.height / 706)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let focused = min(high, max(low, nearest)) % count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in boxes.keys where !(low...high).contains(slot) {
            guard let box = boxes.removeValue(forKey: slot) else { continue }
            if loops, let replacement = (low...high).first(where: { $0 % count == slot % count }) {
                boxes[replacement] = box
            } else {
                box.remove()
            }
        }
        for slot in low...high {
            let item = slot % count
            let box: RecordCase
            if let existing = boxes[slot] {
                box = existing
            } else {
                box = RecordCase(stage.records[item])
                boxes[slot] = box
                layer.insertSublayer(box.layer, below: scroll.layer)
                box.sampled = { [weak self, weak box] in
                    guard let self, self.current == item, let box else { return }
                    self.stage.focus(item, box.ink)
                }
            }
            box.focus(item == focused)
            box.position(at: center, distance: CGFloat(slot) - p, wide: stage.wide, unit: unit, reduced: stage.reduced)
        }
        CATransaction.commit()
        if current != focused, let box = boxes[nearest] {
            current = focused
            stage.focus(current, box.ink)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { render() }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
        let proposed = (stage.wide ? target.pointee.x : target.pointee.y) / step
        let end = min((loops ? count * 3 : count) - 1, max(0, Int(proposed.rounded())))
        target.pointee = point(end)
    }

    private func recenter() {
        guard loops else { return }
        let slot = Int(position.rounded())
        if slot < count || slot >= count * 2 {
            scroll.contentOffset = point(count + current)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { recenter() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { recenter() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            scroll.setContentOffset(point((loops ? count : 0) + current), animated: false)
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        tilt.suspend()
        tilting = false
        let location = tap.location(in: self)
        let ordered = boxes.sorted { $0.value.layer.zPosition > $1.value.layer.zPosition }
        for (slot, box) in ordered where box.layer.opacity > 0.1 {
            guard box.contains(location) else { continue }
            if slot % count == current {
                stage.open()
            } else {
                scroll.setContentOffset(point(slot), animated: !stage.reduced)
            }
            return
        }
        if !stage.wide { stage.close() }
    }
}
