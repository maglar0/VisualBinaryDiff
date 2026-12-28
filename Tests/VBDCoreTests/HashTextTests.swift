import XCTest
@testable import VBDCore

final class HashTextTests: XCTestCase {
    private let lower = String(repeating: "0123456789abcdef", count: 4)

    func testAcceptsLowercaseAndUppercaseHex() {
        XCTAssertEqual(HashText.normalizedClipboardHash(lower), lower)
        let upper = lower.uppercased()
        XCTAssertEqual(HashText.normalizedClipboardHash(upper), upper)
    }

    func testStripsSpacesTabsAndNewlines() {
        let spaced = "  \(lower.prefix(16))\n\t\(lower.dropFirst(16).prefix(16))  \r\n\(lower.dropFirst(32).prefix(16)) \(lower.dropFirst(48)) \n"
        XCTAssertEqual(HashText.normalizedClipboardHash(spaced), lower)
    }

    func testRejectsInvalidClipboardText() {
        XCTAssertNil(HashText.normalizedClipboardHash(""))
        XCTAssertNil(HashText.normalizedClipboardHash(String(lower.dropLast())))
        XCTAssertNil(HashText.normalizedClipboardHash(lower + "0"))
        let nonHex = "g" + lower.dropFirst()
        XCTAssertNil(HashText.normalizedClipboardHash(String(nonHex)))
        XCTAssertNil(HashText.normalizedClipboardHash("SHA256: \(lower)"))
        XCTAssertNil(HashText.normalizedClipboardHash("  \n\t "))
    }

    func testComparisonIgnoresCase() {
        XCTAssertTrue(HashText.hashesMatch(lower, lower.uppercased()))
        XCTAssertFalse(HashText.hashesMatch(lower, "f" + lower.dropFirst()))
        XCTAssertTrue(HashText.charactersMatch("a", "A"))
        XCTAssertFalse(HashText.charactersMatch("a", "b"))
        XCTAssertTrue(HashText.charactersMatch("9", "9"))
    }
}
