import ImageIO
import SwiftUI

struct NexusLaunchView: View {
    let reduceMotion: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback: LaunchGIF?
    @State private var playbackStart: Date?

    private static let asset = Bundle.main.url(forResource: "Refined", withExtension: "gif")

    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            if !reduceMotion, let playback, let playbackStart {
                TimelineView(.animation(paused: scenePhase != .active)) { context in
                    Image(decorative: playback.frame(at: context.date.timeIntervalSince(playbackStart)), scale: 1)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                Image("LaunchPoster")
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening Nexus AI")
        .task(id: reduceMotion) {
            guard !reduceMotion, playback == nil, let url = Self.asset else { return }
            let decoder = Task.detached(priority: .utility) { LaunchGIF(url: url) }
            let animation = await withTaskCancellationHandler {
                await decoder.value
            } onCancel: {
                decoder.cancel()
            }
            guard !Task.isCancelled, let animation else { return }
            playback = animation
            playbackStart = Date()
        }
    }
}

private struct LaunchGIF {
    private var images: [CGImage] = []
    private var frameEnds: [TimeInterval] = []

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var end: TimeInterval = 0
        // The supplied GIF fades from and to black. Frame 7 matches the launch poster.
        let frameCount = CGImageSourceGetCount(source)
        let visibleFrames = frameCount == 34 ? 7..<28 : 0..<frameCount
        for index in visibleFrames {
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
        return images[frameEnds.firstIndex { elapsed < $0 } ?? images.count - 1]
    }
}
