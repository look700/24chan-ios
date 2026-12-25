import XCTest
import UIKit
import SwiftUI
@testable import Chan24

final class AppearanceTests: XCTestCase {
    func testSixBuiltInStylesAreAvailable() {
        XCTAssertEqual(ReaderStyle.allCases.count, 6)
        XCTAssertEqual(Set(ReaderStyle.allCases.map(\.rawValue)).count, 6)
    }

    func testModernKeepsInsetLayoutWhileOtherStylesUseFullWidth() {
        XCTAssertFalse(ReaderStyle.modern.usesFullBleedThreadLayout)
        for style in ReaderStyle.allCases where style != .modern {
            XCTAssertTrue(style.usesFullBleedThreadLayout, "\(style.rawValue) should use the available content width")
        }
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
        let compact = ReaderAppearance(style: .dvach, colorScheme: .light, layoutDensity: .compact)
        let spacious = ReaderAppearance(style: .dvach, colorScheme: .light, layoutDensity: .spacious)

        XCTAssertNotEqual(light.cacheKey, dark.cacheKey)
        XCTAssertNotEqual(light.cacheKey, serif.cacheKey)
        XCTAssertNotEqual(compact.cacheKey, spacious.cacheKey)
    }

    func testClassicBoardPalettesAreDistinct() {
        let dvach = ReaderPalette(style: .dvach, colorScheme: .light)
        let fourChan = ReaderPalette(style: .fourChan, colorScheme: .light)

        XCTAssertFalse(UIColor(dvach.canvas).isEqual(UIColor(fourChan.canvas)))
        XCTAssertFalse(UIColor(dvach.accent).isEqual(UIColor(fourChan.accent)))
        XCTAssertFalse(UIColor(dvach.link).isEqual(UIColor(fourChan.link)))
    }

    func testStyleDefaultDensityIsDistinctAndUserCanOverrideIt() {
        XCTAssertEqual(ReaderStyle.dvach.defaultLayoutDensity, .compact)
        XCTAssertEqual(ReaderStyle.fourChan.defaultLayoutDensity, .compact)
        XCTAssertEqual(ReaderStyle.modern.defaultLayoutDensity, .standard)
        XCTAssertEqual(ReaderStyle.paper.defaultLayoutDensity, .spacious)

        let paperDefault = ReaderLayoutMetrics(style: .paper, density: .styleDefault)
        let paperCompact = ReaderLayoutMetrics(style: .paper, density: .compact)
        XCTAssertEqual(paperDefault.cardPadding, 14)
        XCTAssertEqual(paperCompact.cardPadding, 7)
        XCTAssertLessThan(paperCompact.catalogGridSpacing, paperDefault.catalogGridSpacing)
    }

    func testDensityKeepsBothBottomPanelsAtStableHeight() {
        let compact = ReaderLayoutMetrics(style: .terminal, density: .compact)
        let standard = ReaderLayoutMetrics(style: .modern, density: .standard)
        let spacious = ReaderLayoutMetrics(style: .paper, density: .spacious)

        XCTAssertEqual(compact.tabBarHeight, standard.tabBarHeight)
        XCTAssertEqual(standard.tabBarHeight, spacious.tabBarHeight)
    }

    func testReadingDensityStillOverridesStyleSpacing() {
        let metrics = ReaderLayoutMetrics(style: .modern, density: .standard)

        XCTAssertLessThan(metrics.postPadding(readingDensity: 0), metrics.postPadding(readingDensity: 1))
        XCTAssertGreaterThan(metrics.postPadding(readingDensity: 2), metrics.postPadding(readingDensity: 1))
        XCTAssertLessThan(metrics.threadSpacing(readingDensity: 0), metrics.threadSpacing(readingDensity: 2))
    }

    func testAppearanceResolvesStyleDefaultFont() {
        let terminal = ReaderAppearance(style: .terminal, colorScheme: .dark)
        let paper = ReaderAppearance(style: .paper, colorScheme: .light)
        XCTAssertEqual(terminal.resolvedFontFamily, .monospaced)
        XCTAssertEqual(paper.resolvedFontFamily, .serif)
    }
}
