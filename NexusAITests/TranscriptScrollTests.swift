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
            var playback = ReplyPlayback()
            for _ in 0...7200 {
                let y = playback.advance(1.0 / 60, range: range, speed: 24, passes: 0)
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
        var player = ReplyPlayback()
        XCTAssertEqual(player.advance(2, range: range, speed: 24, passes: 0), 1248)
        let resized = try XCTUnwrap(ReplyScrollRange(reply: reply, viewport: 550, topInset: 0, maxOffset: 1800))
        XCTAssertEqual(player.advance(1, range: resized, speed: 48, passes: 0), 1296)
        let short = try XCTUnwrap(ReplyScrollRange(reply: reply, viewport: 970, topInset: 0, maxOffset: 1800))
        XCTAssertEqual(player.advance(0, range: short, speed: 48, passes: 0), short.end)
    }

    func testFiveSecondHoldAndExactPassCount() throws {
        let range = try XCTUnwrap(ReplyScrollRange(reply: CGRect(x: 0, y: 1200, width: 360, height: 980),
                                                   viewport: 740, topInset: 0, maxOffset: 1800))
        for passes in [1, 2, 5] {
            var player = ReplyPlayback()
            for index in 1...passes {
                XCTAssertEqual(player.advance(10, range: range, speed: 24, passes: passes), range.end)
                XCTAssertEqual(player.completed, index)
                XCTAssertEqual(player.advance(4.75, range: range, speed: 24, passes: passes), range.end)
                XCTAssertEqual(player.phase, .holding)
                XCTAssertEqual(player.advance(0.25, range: range, speed: 24, passes: passes), range.end)
                if index == passes {
                    XCTAssertEqual(player.phase, .finished)
                    XCTAssertEqual(player.advance(60, range: range, speed: 24, passes: passes), range.end)
                } else {
                    XCTAssertEqual(player.phase, .returning)
                    XCTAssertEqual(player.advance(1, range: range, speed: 24, passes: passes), range.start)
                }
            }
        }
    }

    func testDefaultSpeedAndLegacyPreferences() throws {
        let data = try JSONEncoder().encode(Preferences())
        var prefs = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(prefs.effectiveScrollSpeed, 24)
        XCTAssertEqual(prefs.effectiveScrollPasses, 0)
        prefs.autoScrollPasses = -3
        prefs.autoScrollSpeed = 900
        XCTAssertEqual(prefs.effectiveScrollPasses, 0)
        XCTAssertEqual(prefs.effectiveScrollSpeed, 72)
    }

    func testShortAndExactlyFittingRepliesNeverMove() {
        for height: CGFloat in [25, 500] {
            XCTAssertNil(ReplyScrollRange(reply: CGRect(x: 0, y: 3200, width: 320, height: height),
                                          viewport: 500, topInset: 0, maxOffset: 3900))
        }
    }
}
