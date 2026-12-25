import XCTest
@testable import Reader2ch

final class AppearanceTests: XCTestCase {
    func testSixBuiltInStylesAreAvailable() {
        XCTAssertEqual(ReaderStyle.allCases.count, 6)
        XCTAssertEqual(Set(ReaderStyle.allCases.map(\.rawValue)).count, 6)
    }

    func testStyleDefaultsUseExpectedTypography() {
        XCTAssertEqual(ReaderStyle.terminal.defaultFontFamily, .monospaced)
        XCTAssertEqual(ReaderStyle.paper.defaultFontFamily, .serif)
        XCTAssertEqual(ReaderStyle.dvach.defaultFontFamily, .system)
        XCTAssertEqual(ReaderStyle.fourChan.defaultFontFamily, .system)
    }

    func testAppearanceCacheKeyIncludesVisualInputs() {
        let light = ReaderAppearance(style: .dvach, colorScheme: .light, fontFamily: .styleDefault)
        let dark = ReaderAppearance(style: .dvach, colorScheme: .dark, fontFamily: .styleDefault)
        let serif = ReaderAppearance(style: .dvach, colorScheme: .light, fontFamily: .serif)

        XCTAssertNotEqual(light.cacheKey, dark.cacheKey)
        XCTAssertNotEqual(light.cacheKey, serif.cacheKey)
    }

    func testAppearanceResolvesStyleDefaultFont() {
        let terminal = ReaderAppearance(style: .terminal, colorScheme: .dark)
        let paper = ReaderAppearance(style: .paper, colorScheme: .light)
        XCTAssertEqual(terminal.resolvedFontFamily, .monospaced)
        XCTAssertEqual(paper.resolvedFontFamily, .serif)
    }
}
