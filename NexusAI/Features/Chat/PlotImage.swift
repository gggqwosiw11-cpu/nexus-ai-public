import SwiftUI

enum PlotImage {
    static func requested(_ input: String) -> Bool {
        let text = input.lowercased()
        return ["фото", "картинк", "изображен", "рисунк", "png", "jpeg", "image", "picture", "photo"].contains { text.contains($0) }
    }

    static func needsGenerator(_ input: String) -> Bool {
        guard ChatPlot.guidance(input).isEmpty else { return false }
        let text = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let commands = ["сгенерируй", "создай", "сделай", "generate", "create", "make"]
        return text.hasPrefix("нарисуй ") || text.hasPrefix("draw ") ||
            (requested(text) && commands.contains(where: { text.hasPrefix($0) }))
    }

    @MainActor
    static func render(_ plot: ChatPlot, index: Int) throws -> GeneratedMedia {
        let content = ChatPlotView(plot: plot, exporting: true)
            .frame(width: 440).fixedSize(horizontal: false, vertical: true)
            .padding(16).background(Color.white)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .medium)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else { throw ProviderError.invalidMedia }
        return try GeneratedMedia(name: "Chart-\(index).png", mimeType: "image/png", data: data)
    }

    @MainActor
    static func attach(to media: inout ReplyMedia, text: String) throws {
        guard media.items.isEmpty else { return }
        let plots = AdaptiveMarkdown.parse(text).compactMap { block -> ChatPlot? in
            if case .plot(let plot) = block { return plot }
            return nil
        }
        guard !plots.isEmpty else { throw MissingPlot() }
        guard plots.count <= GeneratedMedia.maximumCount else { throw ProviderError.mediaTooLarge }
        for (index, plot) in plots.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool { media.append(try render(plot, index: index + 1)) }
        }
    }

    struct MissingPlot: LocalizedError {
        var errorDescription: String? {
            "Модель не вернула данные для графика. Уточните оси и точки или пришлите условие задачи ещё раз."
        }
    }
}

struct SharePlotButton: View {
    let plot: ChatPlot
    @State private var output: Output?
    @State private var failed = false

    private struct Output: Identifiable {
        let id = UUID()
        let data: Data
    }

    var body: some View {
        Button {
            do {
                output = Output(data: try PlotImage.render(plot, index: 1).data)
            } catch { failed = true }
        } label: {
            Label("PNG", systemImage: "square.and.arrow.up")
                .font(.subheadline).frame(minWidth: 64, minHeight: 44)
        }
        .accessibilityLabel("Поделиться графиком в PNG")
        .accessibilityIdentifier("sharePlotPNG")
        .sheet(item: $output) { item in
            Activity(data: item.data)
        }
        .alert("Не удалось создать PNG", isPresented: $failed) { Button("OK") {} }
    }

    private struct Activity: UIViewControllerRepresentable {
        let data: Data
        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [UIImage(data: data).map { $0 as Any } ?? data], applicationActivities: nil)
        }
        func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
    }
}
