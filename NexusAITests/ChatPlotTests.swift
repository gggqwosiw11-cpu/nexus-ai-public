import XCTest
@testable import NexusAI

final class ChatPlotTests: XCTestCase {
    func testChartsInsideMarkdown() throws {
        for kind in ["line", "bar", "scatter", "pie", "area", "cycle"] {
            let json = #"{"type":"\#(kind)","points":[[1,2],[3,4],[4,2]]}"#
            let source = "Before\n~~~chart\n\(json)\n~~~\nAfter"
            let blocks = try XCTUnwrap(AdaptiveMarkdown.tableBlocks(in: source))
            XCTAssertEqual(blocks.count, 3)
            guard case .plot(let plot) = blocks[1] else { return XCTFail() }
            XCTAssertEqual(plot.type.rawValue, kind)
        }
    }

    func testSingleSeriesChartJS() {
        let json = #"{"type":"bar","data":{"labels":["A","B"],"datasets":[{"label":"Δ","data":[-1,2]}]}}"#
        let plot = ChatPlot.decode(json, language: "json")
        XCTAssertEqual(plot?.points, [[0,-1],[1,2]])
        XCTAssertEqual(plot?.labels, ["A","B"])
    }

    func testInvalidDataRemainsCode() {
        for json in [#"{"type":"pie","points":[[1,-1]]}"#, #"{"type":"line","points":[[]]}"#,
                     #"{"type":"scatter","points":[[1,2]],"labels":[]}"#] {
            XCTAssertNil(ChatPlot.decode(json, language: "chart"))
        }
        XCTAssertNil(AdaptiveMarkdown.tableBlocks(in: "~~~chart\n{}"))
        XCTAssertNil(ChatPlot.decode("print(1)", language: "text"))
    }

    func testQualitativeSketchHasNoInventedScale() {
        let sketch = "p\n ↑\n │   2\n │   ↑ ╲\n │   │  ╰→ 3\n │   │     ↓\n │   1 ←── 4\n └──────────→ V"
        XCTAssertEqual(ChatPlot.decode(sketch, language: "text")?.schematic, true)
        XCTAssertNil(ChatPlot.decode(sketch.replacingOccurrences(of: "↓", with: "↑"), language: "text"))
    }
}
