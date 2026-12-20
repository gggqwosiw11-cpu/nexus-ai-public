import XCTest
@testable import NexusAI

final class TranscriptScrollTests: XCTestCase {
    func testEveryFrameStaysInReplyAcrossMultipleCycles() throws {
        for height: CGFloat in [240, 512, 800] {
            let reply = CGRect(x: 0, y: 2800, width: 350, height: 1100)
            let range = try XCTUnwrap(ReplyScrollRange(reply: reply, viewport: height, topInset: 10, maxOffset: 5000))
            XCTAssertEqual(range.start, 2790)
            XCTAssertEqual(range.end, reply.maxY - height - 10)
            var previous = range.start
            var returns = 0
            var reachedEnd = false
            for tick in 0...7200 {
                let y = range.offset(elapsed: Double(tick) / 60)
                XCTAssertGreaterThanOrEqual(y + 10, reply.minY - 0.001)
                XCTAssertLessThanOrEqual(y + 10 + height, reply.maxY + 0.001)
                XCTAssertLessThan(abs(y - previous), 18)
                if y >= range.end - 1 { reachedEnd = true }
                if reachedEnd && y < range.start + 1 { returns += 1; reachedEnd = false }
                previous = y
            }
            XCTAssertGreaterThanOrEqual(returns, 2)
        }
    }

    func testKeyboardResizeKeepsReadingPositionInsideTheNewBounds() throws {
        let reply = CGRect(x: 0, y: 1200, width: 360, height: 980)
        let range = try XCTUnwrap(ReplyScrollRange(reply: reply, viewport: 410, topInset: 0, maxOffset: 1800))
        XCTAssertEqual(range.offset(elapsed: range.elapsed(at: 1300)), 1300, accuracy: 0.1)
        XCTAssertEqual(range.offset(elapsed: range.elapsed(at: 1900)), range.end, accuracy: 0.1)
        let short = try XCTUnwrap(ReplyScrollRange(reply: reply, viewport: 970, topInset: 0, maxOffset: 1800))
        XCTAssertEqual(short.offset(elapsed: short.elapsed(at: 1205)), 1205, accuracy: 0.1)
    }

    func testShortAndExactlyFittingRepliesNeverMove() {
        for height: CGFloat in [25, 500] {
            XCTAssertNil(ReplyScrollRange(reply: CGRect(x: 0, y: 3200, width: 320, height: height),
                                          viewport: 500, topInset: 0, maxOffset: 3900))
        }
    }
}
