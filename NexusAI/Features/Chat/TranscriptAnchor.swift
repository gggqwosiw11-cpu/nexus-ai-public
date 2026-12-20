import SwiftUI
import UIKit

struct ReplyScrollRange: Equatable {
    let start: CGFloat
    let end: CGFloat

    init?(reply: CGRect, viewport: CGFloat, topInset: CGFloat, maxOffset: CGFloat) {
        guard viewport > 0 else { return nil }
        start = reply.minY - topInset
        end = min(maxOffset, reply.maxY - topInset - viewport)
        guard end - start > 1 else { return nil }
    }

    func offset(elapsed: TimeInterval) -> CGFloat {
        let distance = Double(end - start)
        let reading = max(1, distance / 24)
        let returning = min(3, max(0.65, distance / 650))
        let phase = elapsed.truncatingRemainder(dividingBy: reading + returning)
        if phase < reading { return start + (end - start) * (phase / reading) }
        let t = (phase - reading) / returning
        return end - (end - start) * t * t * (3 - 2 * t)
    }
}

/// A non-interactive marker behind the final row of the existing SwiftUI scroll view.
struct TranscriptAnchor: UIViewRepresentable {
    let id: UUID
    let generating: Bool
    let complete: Bool
    let enabled: Bool
    let paused: Bool
    let jump: Int
    @Binding var detached: Bool

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.configure(self)
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) { view.detach() }

    final class Marker: UIView {
        private weak var scroll: UIScrollView?
        private var sizeObservation: NSKeyValueObservation?
        private var boundsObservation: NSKeyValueObservation?
        private var state: TranscriptAnchor?
        private var following = true
        private var reading = false
        private var display: CADisplayLink?
        private var interval: ReplyScrollRange?
        private var origin: CFTimeInterval?
        private var pending = false

        func configure(_ next: TranscriptAnchor) {
            isUserInteractionEnabled = false
            let previous = state
            state = next
            if previous?.id != next.id || previous?.jump != next.jump {
                stop()
                reading = false
                follow(true)
            } else if next.complete && next.enabled && following &&
                        (previous?.generating == true || previous?.enabled == false) {
                reading = true
            }
            if !next.enabled || !next.complete { reading = false }
            if next.paused || !reading { stop() }
            scheduleLayout()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { scheduleLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            scheduleLayout()
        }

        private func scheduleLayout() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                guard self.window != nil else { return }
                if self.scroll == nil { self.attach() }
                self.align()
            }
        }

        private func attach() {
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard let scroll = parent as? UIScrollView else { return }
            self.scroll = scroll
            scroll.panGestureRecognizer.addTarget(self, action: #selector(dragged))
            sizeObservation = scroll.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
                if change.oldValue != change.newValue { self?.scheduleLayout() }
            }
            boundsObservation = scroll.observe(\.bounds, options: [.old, .new]) { [weak self] view, change in
                if change.oldValue?.size != change.newValue?.size {
                    self?.align()
                } else if view.isDragging || view.isDecelerating {
                    self?.userMoved(view)
                }
            }
        }

        func detach() {
            stop()
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(dragged))
            sizeObservation = nil
            boundsObservation = nil
            scroll = nil
        }

        @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
            guard let scroll else { return }
            if gesture.state == .began {
                reading = false
                stop()
            }
            userMoved(scroll)
        }

        private func userMoved(_ view: UIScrollView) {
            follow(maxOffset(view) - view.contentOffset.y < 12)
        }

        private func follow(_ value: Bool) {
            guard following != value || state?.detached == value else { return }
            following = value
            DispatchQueue.main.async { [weak self] in
                guard let self, let state = self.state else { return }
                state.detached = !self.following
            }
        }

        private func maxOffset(_ view: UIScrollView) -> CGFloat {
            max(-view.adjustedContentInset.top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
        }

        private func align() {
            guard let view = scroll, following, !view.isDragging, !view.isDecelerating,
                  view.bounds.height > 0, view.contentSize.height > 0 else { return }
            let bottom = maxOffset(view)
            let inset = view.adjustedContentInset
            if state?.generating == true, state?.enabled == true {
                move(view, to: min(bottom, convert(bounds, to: view).minY - inset.top))
                return
            }
            if reading, let range = ReplyScrollRange(reply: convert(bounds, to: view),
                    viewport: view.bounds.height - inset.top - inset.bottom, topInset: inset.top, maxOffset: bottom) {
                guard state?.paused == false else { return }
                if interval != range {
                    interval = range
                    origin = nil
                    move(view, to: range.start)
                }
                if display == nil {
                    let link = CADisplayLink(target: self, selector: #selector(tick))
                    link.add(to: .main, forMode: .common)
                    display = link
                }
            } else {
                stop()
                move(view, to: bottom)
            }
        }

        private func move(_ view: UIScrollView, to y: CGFloat) {
            if abs(view.contentOffset.y - y) > 0.1 {
                view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
            }
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let view = scroll, let interval, window != nil else { stop(); return }
            guard !view.isTracking, !view.isDragging, !view.isDecelerating else { return }
            if origin == nil { origin = link.timestamp }
            move(view, to: interval.offset(elapsed: link.timestamp - (origin ?? link.timestamp)))
        }

        private func stop() {
            display?.invalidate()
            display = nil
            interval = nil
            origin = nil
        }
    }
}
