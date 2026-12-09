import ImageIO
import SwiftUI

struct NexusLaunchView: View {
    let reduceMotion: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback: LaunchGIF?

    private static let asset = Bundle.main.url(forResource: "Refined", withExtension: "gif")

    var body: some View {
        ZStack {
            Color(white: 9.0 / 255).ignoresSafeArea()
            if !reduceMotion, let playback {
                TimelineView(.animation(paused: scenePhase != .active)) { timeline in
                    picture(playback.frame(at: timeline.date))
                }
            } else if let still = reduceMotion ? Self.accessibleFrame : Self.openingFrame {
                picture(still)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening Nexus AI")
        .task(id: reduceMotion) {
            guard !reduceMotion, let url = Self.asset else { return }
            let decoder = Task.detached(priority: .userInitiated) { LaunchGIF(url: url) }
            let animation = await withTaskCancellationHandler {
                await decoder.value
            } onCancel: {
                decoder.cancel()
            }
            guard !Task.isCancelled else { return }
            playback = animation
        }
    }

    private func picture(_ frame: CGImage) -> some View {
        Image(decorative: frame, scale: 1)
            .resizable()
            .scaledToFit()
    }

    // The supplied GIF starts on a dark frame; Reduce Motion uses its settled logo.
    private static let openingFrame = still(at: 0)
    private static let accessibleFrame = still(at: 24)

    private static func still(at index: Int) -> CGImage? {
        guard let asset, let source = CGImageSourceCreateWithURL(asset as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, index, nil)
    }
}

private struct LaunchGIF {
    private var images: [CGImage] = []
    private var frameEnds: [TimeInterval] = []
    private var started = Date()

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
        started = Date()
    }

    func frame(at date: Date) -> CGImage {
        let duration = frameEnds[frameEnds.count - 1]
        let elapsed = max(0, date.timeIntervalSince(started)).truncatingRemainder(dividingBy: duration)
        return images[frameEnds.firstIndex { elapsed < $0 } ?? 0]
    }
}
