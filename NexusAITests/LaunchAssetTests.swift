import CryptoKit
import ImageIO
import XCTest

final class LaunchAssetTests: XCTestCase {
    func testBundledLaunchGIFMatchesSuppliedAnimation() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Refined", withExtension: "gif"))
        let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, "f6a2f7839b1de2c8ad0d946127e7f42d366d5480d2401f9f65ba7ebd2062e6dd")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 34)
        let poster = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 24, nil))
        XCTAssertEqual(poster.width, 390)
        XCTAssertEqual(poster.height, 640)
    }
}
