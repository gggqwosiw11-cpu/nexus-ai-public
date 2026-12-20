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

    var distance: Double { Double(end - start) }
}

/// Keep pass count and hold time independent of changes in viewport or speed.
struct ReplyPlayback {
    enum Phase: Equatable { case reading, holding, returning, finished }
    private(set) var phase: Phase = .reading
    private(set) var completed = 0
    private(set) var position: Double = 0
    private var time: TimeInterval = 0

    mutating func advance(_ dt: TimeInterval, range: ReplyScrollRange, speed: Int, passes: Int) -> CGFloat {
        let distance = range.distance
        switch phase {
        case .reading:
            position = min(distance, position + dt * Double(speed))
            if position >= distance {
                completed += 1
                phase = .holding
                time = 0
            }
        case .holding:
            position = distance
            time += dt
            if time >= 5 {
                phase = passes > 0 && completed >= passes ? .finished : .returning
                time = 0
            }
        case .returning:
            time += dt
            let t = min(1, time / min(3, max(0.65, distance / 650)))
            position = distance * (1 - t * t * (3 - 2 * t))
            if t >= 1 { phase = .reading }
        case .finished:
            position = distance
        }
        return range.start + CGFloat(position)
    }
}

/// A non-interactive marker behind the final row of the existing SwiftUI scroll view.
struct TranscriptAnchor: UIViewRepresentable {
    let id: UUID
    let viewportHeight: CGFloat
    let generating: Bool
    let complete: Bool
    let enabled: Bool
    let speed: Int
    let passes: Int
    let reduceMotion: Bool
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
        private var playback = ReplyPlayback()
        private var jumpStart: (time: CFTimeInterval, y: CGFloat)?
        private var previousTime: CFTimeInterval?
        private var pending = false

        func configure(_ next: TranscriptAnchor) {
            isUserInteractionEnabled = false
            let previous = state
            state = next
            if previous?.id != next.id || previous?.jump != next.jump {
                stop()
                reading = previous != nil && previous?.id != next.id && next.complete && next.enabled
                follow(true)
            } else if next.complete && next.enabled && following &&
                        (previous?.generating == true || previous?.enabled == false) {
                reading = true
            }
            if !next.enabled || !next.complete { reading = false }
            if !reading && jumpStart == nil { stop() }
            else if next.paused { jumpStart = nil; pause() }
            if let previous, previous.jump != next.jump, !next.reduceMotion, let scroll {
                // A tap cancels any remaining deceleration before starting the transition.
                scroll.setContentOffset(scroll.contentOffset, animated: false)
                jumpStart = (CACurrentMediaTime(), scroll.contentOffset.y)
                startDisplay()
            }
            if previous?.viewportHeight != next.viewportHeight { align() }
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
                    // Keep the keyboard transaction, then reconcile SwiftUI's restored offset.
                    self?.align()
                    self?.scheduleLayout()
                } else if view.isDragging || view.isDecelerating {
                    self?.userMoved(view)
                } else if let self, self.following, !self.reading, self.jumpStart == nil, !view.isTracking,
                          abs(self.maxOffset(view) - view.contentOffset.y) > 1 {
                    self.scheduleLayout()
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
            userMoved(scroll)
        }

        private func userMoved(_ view: UIScrollView) {
            if reading || jumpStart != nil { reading = false; stop() }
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
            guard jumpStart == nil, let view = scroll, following, !view.isDragging, !view.isDecelerating,
                  view.bounds.height > 0, view.contentSize.height > 0 else { return }
            let bottom = maxOffset(view)
            let inset = view.adjustedContentInset
            if state?.generating == true, state?.enabled == true {
                move(view, to: min(bottom, convert(bounds, to: view).minY - inset.top))
                return
            }
            if reading, let range = ReplyScrollRange(reply: convert(bounds, to: view),
                    viewport: view.bounds.height - inset.top - inset.bottom, topInset: inset.top, maxOffset: bottom) {
                guard let state, !state.paused else { return }
                if interval != range {
                    interval = range
                    move(view, to: playback.advance(0, range: range, speed: state.speed, passes: state.passes))
                }
                if playback.phase != .finished { startDisplay() }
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

        private func startDisplay() {
            guard display == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            if let fps = window?.screen.maximumFramesPerSecond, fps > 60 {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: Float(fps), preferred: Float(fps))
            }
            link.add(to: .main, forMode: .common)
            display = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            guard let view = scroll, let state, window != nil else { stop(); return }
            let dt = previousTime.map { min(0.1, max(0, link.timestamp - $0)) } ?? 0
            previousTime = link.timestamp
            guard !view.isTracking, !view.isDragging, !view.isDecelerating else { return }
            if let jumpStart {
                let t = CGFloat(min(1, max(0, (link.targetTimestamp - jumpStart.time) / 0.36)))
                let bottom = maxOffset(view)
                let remaining = (1 - t) * (1 - t) * (1 - t)
                move(view, to: bottom - max(0, bottom - jumpStart.y) * remaining)
                if t >= 1 { stop(); scheduleLayout() }
                return
            }
            guard let interval else { stop(); return }
            let y = playback.advance(dt, range: interval, speed: state.speed, passes: state.passes)
            move(view, to: y)
            if playback.phase == .finished { pause() }
        }

        private func pause() {
            display?.invalidate()
            display = nil
            previousTime = nil
        }

        private func stop() {
            pause()
            interval = nil
            playback = ReplyPlayback()
            jumpStart = nil
        }
    }
}
