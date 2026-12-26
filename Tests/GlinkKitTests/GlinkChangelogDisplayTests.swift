import XCTest
@testable import GlinkKit

final class GlinkChangelogDisplayTests: XCTestCase {
    func testBugFixTagVariants() {
        for tag in ["BugFix", "bugfix", "bug_fix", "bug-fix", " BUG FIX\n"] {
            XCTAssertEqual(GlinkChangeTag.formatted(tag), "Bug Fix", tag)
        }
    }

    func testOtherTagsKeepTheirSpellingAfterTrimming() {
        XCTAssertEqual(GlinkChangeTag.formatted("Feature"), "Feature")
        XCTAssertEqual(GlinkChangeTag.formatted("Improvement"), "Improvement")
        XCTAssertEqual(GlinkChangeTag.formatted("  iOS_beta-2\n"), "iOS_beta-2")
        XCTAssertEqual(GlinkChangeTag.formatted(""), "")
        XCTAssertEqual(GlinkChangeTag.formatted(" \t\n"), "")
    }

    func testDigestHeadingUsesTrimmedServerTitle() {
        let title = "What's new from v75.3.0 to v75.6.2"
        XCTAssertEqual(GlinkDigestView.heading(title: " \(title)\n", fromVersion: "75.3.0"), title)
    }

    func testBlankDigestTitleFallsBackToVersionWithOnePrefix() {
        for title in ["", " \t\n"] {
            for version in ["75.3.0", "v75.3.0"] {
                XCTAssertEqual(GlinkDigestView.heading(title: title, fromVersion: version), "What's new since v75.3.0")
            }
        }
    }
}
