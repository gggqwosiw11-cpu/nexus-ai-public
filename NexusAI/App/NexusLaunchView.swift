import ImageIO
import SwiftUI

struct NexusLaunchView: View {
    let reduceMotion: Bool
    let minimumShown: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback: LaunchGIF?
    @State private var decoded = false
    @State private var exposure = LaunchExposure()

    private static let asset = Bundle.main.url(forResource: "Refined", withExtension: "gif")

    var body: some View {
        ZStack {
            Color(white: 9.0 / 255).ignoresSafeArea()
            TimelineView(.animation(paused: scenePhase != .active)) { _ in
                let elapsed = exposure.elapsed(at: ProcessInfo.processInfo.systemUptime)
                let ready = scenePhase == .active
                    && exposure.hasShownMinimum(elapsed: elapsed, animated: !reduceMotion && playback != nil)
                Group {
                    if !reduceMotion, let playback {
                        picture(playback.frame(at: elapsed))
                    } else if (reduceMotion || decoded), let still = Self.accessibleFrame {
                        picture(still)
                    }
                }
                .onChange(of: ready) { if $0 { minimumShown() } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening Nexus AI")
        .onAppear { updateExposure() }
        .onChange(of: reduceMotion) { _ in
            exposure = LaunchExposure()
            updateExposure()
        }
        .onChange(of: decoded) { _ in updateExposure() }
        .onChange(of: scenePhase) { _ in updateExposure() }
        .task(id: reduceMotion) {
            guard !reduceMotion, !decoded else { return }
            guard let url = Self.asset else { decoded = true; return }
            let decoder = Task.detached(priority: .userInitiated) { LaunchGIF(url: url) }
            let animation = await withTaskCancellationHandler {
                await decoder.value
            } onCancel: {
                decoder.cancel()
            }
            guard !Task.isCancelled else { return }
            playback = animation
            decoded = true
        }
    }

    private func updateExposure() {
        exposure.setActive(scenePhase == .active && (reduceMotion || decoded),
                           at: ProcessInfo.processInfo.systemUptime)
    }

    private func picture(_ frame: CGImage) -> some View {
        Image(decorative: frame, scale: 1)
            .resizable()
            .scaledToFit()
    }

    // The supplied GIF starts on a dark frame; the static state uses its settled logo.
    private static let accessibleFrame = still(at: 24)

    private static func still(at index: Int) -> CGImage? {
        guard let asset, let source = CGImageSourceCreateWithURL(asset as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, index, nil)
    }
}

struct LaunchExposure {
    private var accumulated = 0.0
    private var activeSince: TimeInterval?

    mutating func setActive(_ active: Bool, at time: TimeInterval) {
        if active {
            if activeSince == nil { activeSince = time }
        } else {
            accumulated = elapsed(at: time)
            activeSince = nil
        }
    }

    func elapsed(at time: TimeInterval) -> TimeInterval {
        accumulated + (activeSince.map { max(0, time - $0) } ?? 0)
    }

    func hasShownMinimum(elapsed: TimeInterval, animated: Bool) -> Bool {
        elapsed >= (animated ? 0.85 : 0.25)
    }
}

private struct LaunchGIF {
    private var images: [CGImage] = []
    private var frameEnds: [TimeInterval] = []

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var end: TimeInterval = 0
        for index in 0..<CGImageSourceGetCount(source) {
            guard !Task.isCancelled, let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime as String] as? Double) ?? 0.1
            end += delay > 0 ? delay : 0.1
            images.append(frame)
            frameEnds.append(end)
        }
        guard !images.isEmpty else { return nil }
    }

    func frame(at elapsed: TimeInterval) -> CGImage {
        let duration = frameEnds[frameEnds.count - 1]
        let cycle = elapsed.truncatingRemainder(dividingBy: duration)
        return images[frameEnds.firstIndex { cycle < $0 } ?? 0]
    }
}
