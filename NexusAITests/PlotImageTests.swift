import XCTest
import UIKit
@testable import NexusAI

final class PlotImageTests: XCTestCase {
    func testRussianDescriptionsWithMissingImages() throws {
        let reply = """
        1. График в координатах V(T)
        Направление стрелок:
        - 1 → 2 — вправо;
        - 2 → 3 — вверх;
        - 3 → 4 — влево;
        - 4 → 1 — вниз по диагонали.
        2. График в координатах p(V)
        Направление стрелок:
        - 1 → 2 — вверх;
        - 2 → 3 — вправо и вниз по гиперболе;
        - 3 → 4 — вниз;
        - 4 → 1 — влево.
        """
        let blocks = try XCTUnwrap(AdaptiveMarkdown.tableBlocks(in: reply))
        let plots = blocks.compactMap { block -> ChatPlot? in
            if case .plot(let plot) = block { return plot }
            return nil
        }
        XCTAssertEqual(plots.map { $0.title ?? "" }, ["V(T)", "p(V)"])
        XCTAssertTrue(plots.allSatisfy { $0.schematic == true })
        XCTAssertEqual(plots.last?.curvedCycle, true)
        XCTAssertNil(AdaptiveMarkdown.tableBlocks(in: reply.replacingOccurrences(of: "1 → 2", with: "2 → 1")))
    }

    func testVPSIntent() {
        let prompt = "Сгенерируй фото шрафиков"
        XCTAssertTrue(PlotImage.requested(prompt))
        XCTAssertFalse(ChatPlot.guidance(prompt).isEmpty)
        XCTAssertFalse(PlotImage.needsGenerator(prompt))
        XCTAssertTrue(PlotImage.needsGenerator("Сгенерируй фото кота"))
        XCTAssertTrue(PlotImage.needsGenerator("Нарисуй кота"))
        XCTAssertFalse(PlotImage.needsGenerator("Опиши фото"))
    }

    @MainActor
    func testTwoGraphsBecomeRealPNGAttachments() throws {
        let reply = """
        ~~~chart
        {"type":"cycle","xLabel":"T","yLabel":"V","schematic":true,"points":[[1,1],[4,1],[4,3],[3,3]]}
        ~~~
        ~~~chart
        {"type":"cycle","xLabel":"V","yLabel":"p","schematic":true,"curvedCycle":true,"points":[[1,1],[1,6],[3,2],[3,1]]}
        ~~~
        """
        var media = ReplyMedia()
        try PlotImage.attach(to: &media, text: reply)
        XCTAssertEqual(media.items.count, 2)
        for file in media.items {
            XCTAssertEqual(file.mimeType, "image/png")
            let image = try XCTUnwrap(UIImage(data: file.data))
            XCTAssertGreaterThan(image.size.width, 1200)
            XCTAssertGreaterThan(image.size.height, 500)
            let shot = XCTAttachment(image: image)
            shot.name = file.name
            shot.lifetime = .keepAlways
            add(shot)
        }
        try PlotImage.attach(to: &media, text: reply)
        XCTAssertEqual(media.items.count, 2)
        var empty = ReplyMedia()
        XCTAssertThrowsError(try PlotImage.attach(to: &empty, text: "Вот графики\n![](sandbox:/missing.png)"))
    }
}
