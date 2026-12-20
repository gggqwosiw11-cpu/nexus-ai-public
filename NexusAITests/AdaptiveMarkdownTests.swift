import XCTest
@testable import NexusAI

final class AdaptiveMarkdownTests: XCTestCase {
    func testParsesTableAndKeepsSurroundingMarkdown() {
        let source = "Before\n\n| Name | Details |\n| --- | :---: |\n| **A** | `x|y` |\n\nAfter"
        let blocks = AdaptiveMarkdown.parse(source)
        XCTAssertEqual(blocks.count, 3)
        guard case .table(let table) = blocks[1] else { return XCTFail("Expected table") }
        XCTAssertEqual(table.headers, ["Name", "Details"])
        XCTAssertEqual(table.rows, [["**A**", "`x|y`"]])
        XCTAssertNotNil(AdaptiveMarkdown.tableBlocks(in: source))
    }

    func testEscapedPipesAndFenceContentAreNotMistakenForColumnsOrTables() {
        let source = "| A | B |\n| --- | --- |\n| left\\|right | value |\n\n```md\n| X | Y |\n| --- | --- |\n```"
        let blocks = AdaptiveMarkdown.parse(source)
        guard case .table(let table) = blocks.first else { return XCTFail("Expected first table") }
        XCTAssertEqual(table.rows.first, ["left|right", "value"])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertNotNil(AdaptiveMarkdown.tableBlocks(in: source))
        XCTAssertNil(AdaptiveMarkdown.tableBlocks(in: "```md\n| X | Y |\n| --- | --- |\n```"))
    }

    func testTrailingEscapedPipeRemainsInTheLastCell() {
        let blocks = AdaptiveMarkdown.parse("A | B\n--- | ---\nleft | right\\|")
        guard case .table(let table) = blocks.first else { return XCTFail("Expected table") }
        XCTAssertEqual(table.rows.first, ["left", "right|"])
    }

    func testColumnWeightsGrowForLongerContentAndStayBounded() {
        let weights = AdaptiveMarkdown.columnWeights(headers: ["A", "B"], rows: [["short", String(repeating: "long", count: 40)]])
        XCTAssertEqual(weights.count, 2)
        XCTAssertGreaterThan(weights[1], weights[0])
        XCTAssertLessThanOrEqual(weights[1], 3)
        XCTAssertEqual(AdaptiveMarkdown.columnWeights(headers: [], rows: []), [])
    }
}
