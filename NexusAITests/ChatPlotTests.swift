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
        XCTAssertNil(ChatPlot.decode(#"{"type":"cycle","curvedCycle":true,"points":[[0,0],[1,1],[2,2]]}"#, language: "chart"))
    }

    func testQualitativeSketchHasNoInventedScale() {
        let sketch = "p\n ↑\n │   2\n │   ↑ ╲\n │   │  ╰→ 3\n │   │     ↓\n │   1 ←── 4\n └──────────→ V"
        XCTAssertEqual(ChatPlot.decode(sketch, language: "text")?.schematic, true)
        XCTAssertNil(ChatPlot.decode(sketch.replacingOccurrences(of: "↓", with: "↑"), language: "text"))
    }

    func testRecognizesLegacyPressureVolumeDiagramWithOriginAndCurvedIsotherm() throws {
        let sketch = """
        p
        ↑
        │
        │  2 •
        │  ↑ ╲
        │    ╲ ↘
        │          • 3
        │          ↓
        │  1 • ←──── 4 •
        0──────────────→ V
        """
        let answer = """
        2. График в координатах p(V)
        Направление стрелок: 1 → 2 вверх, 2 → 3 вправо и вниз по гиперболе.
        ```text
        \(sketch)
        ```
        """
        let blocks = try XCTUnwrap(AdaptiveMarkdown.tableBlocks(in: answer))
        guard let plot = blocks.compactMap({ block -> ChatPlot? in
            if case .plot(let plot) = block { return plot }
            return nil
        }).first else { return XCTFail("Legacy p(V) sketch should render as a chart") }
        XCTAssertEqual(plot.labels, ["1", "2", "3", "4"])
        XCTAssertEqual(plot.curvedCycle, true)
        XCTAssertTrue(plot.sourceSketch?.contains("0") == true)
    }

    func testPlotGuidanceCoversRussianMisspellingsAndMultipleCharts() {
        XCTAssertFalse(ChatPlot.guidance("Построй график и сгенерируй фото шрафиков").isEmpty)
        XCTAssertFalse(ChatPlot.guidance("Начертить графики по условию").isEmpty)
        XCTAssertTrue(ChatPlot.guidance("Объясни решение без графиков").contains("every requested graph in its own fenced"))
        XCTAssertTrue(ChatPlot.guidance("Объясни решение без графиков").contains("curvedCycle:true"))
        XCTAssertTrue(ChatPlot.guidance("нарисуй кота").isEmpty)
        XCTAssertTrue(ChatPlot.guidance("hello").isEmpty)
    }

    func testRecognizesLegacyVolumeTemperatureSketch() {
        let sketch = """
        V
        ↑
        │        4 • ←── 3 •
        │           ↑       ↓
        │
        │  1 • ───→ 2 •
        0────────────────────→ T
        """
        let plot = ChatPlot.decode(sketch, language: "text")
        XCTAssertEqual(plot?.title, "V–T")
        XCTAssertEqual(plot?.xLabel, "T")
        XCTAssertEqual(plot?.yLabel, "V")
    }
}
