import Foundation
import XCTest
@testable import LightmillCore

final class UpdateCheckTests: XCTestCase {
    func v(_ s: String) -> ReleaseVersion { ReleaseVersion(s)! }

    func testVersionsParseAsTagsNameThem() {
        XCTAssertEqual(v("v0.2.0").description, "0.2.0")
        XCTAssertEqual(v("0.1.0-alpha.2").description, "0.1.0-alpha.2")
        XCTAssertEqual(v("1.2").description, "1.2.0")
        XCTAssertEqual(v("v1.0.0+build.7").description, "1.0.0")
        XCTAssertTrue(v("0.1.0-alpha.1").isPrerelease)
        XCTAssertFalse(v("0.1.0").isPrerelease)
        for bad in ["", "v", "latest", "1.2.3.4", "1..2", "1.2.x", "1.0.0-", "1.0.0-alpha..1", "-1.0.0"] {
            XCTAssertNil(ReleaseVersion(bad), bad)
        }
    }

    func testVersionsOrderAsSemanticVersioningSays() {
        // semver.org's own example, plus the alphas Lightmill releases.
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                       "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.1.0", "2.0.0"].map(v)
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            XCTAssertLessThan(a, b, "\(a) < \(b)")
            XCTAssertFalse(b < a, "\(b) < \(a)")
        }
        XCTAssertLessThan(v("0.1.0-alpha.9"), v("0.1.0-alpha.10"))
        XCTAssertLessThan(v("0.9.0"), v("0.10.0"))
        XCTAssertEqual(v("v0.2"), v("0.2.0"))
    }

    func releases(_ list: [(String, Bool, Bool)]) -> Data {
        let items = list.map { tag, pre, draft in
            #"{"tag_name": "\#(tag)", "prerelease": \#(pre), "draft": \#(draft), "name": "Lightmill \#(tag)", "assets": []}"#
        }
        return Data("[\(items.joined(separator: ","))]".utf8)
    }

    func testAnAlphaHearsOfNewerAlphasAndReleases() throws {
        let list = releases([("v0.1.0-alpha.3", true, true),   // a draft isn't published
                             ("v0.1.0-alpha.2", true, false),
                             ("v0.1.0-alpha.1", true, false)])
        XCTAssertEqual(try UpdateCheck.newest(in: list, newerThan: v("0.1.0-alpha.1")), v("0.1.0-alpha.2"))
        XCTAssertNil(try UpdateCheck.newest(in: list, newerThan: v("0.1.0-alpha.2")))
        let withRelease = releases([("v0.1.0", false, false), ("v0.1.0-alpha.2", true, false)])
        XCTAssertEqual(try UpdateCheck.newest(in: withRelease, newerThan: v("0.1.0-alpha.2")), v("0.1.0"))
    }

    func testAFullReleaseHearsOnlyOfFullReleases() throws {
        let list = releases([("v0.3.0-alpha.1", true, false), ("v0.2.1", false, false), ("v0.2.0", false, false)])
        XCTAssertEqual(try UpdateCheck.newest(in: list, newerThan: v("0.2.0")), v("0.2.1"))
        XCTAssertNil(try UpdateCheck.newest(in: list, newerThan: v("0.2.1")))
        // A prerelease tag that isn't marked as one still counts as a prerelease.
        XCTAssertNil(try UpdateCheck.newest(in: releases([("v0.3.0-beta.1", false, false)]), newerThan: v("0.2.1")))
    }

    func testTagsThatArentVersionsAreSkipped() throws {
        let list = releases([("nightly", true, false), ("camera-survey-2", false, false), ("v0.2.0", false, false)])
        XCTAssertEqual(try UpdateCheck.newest(in: list, newerThan: v("0.1.0")), v("0.2.0"))
        XCTAssertNil(try UpdateCheck.newest(in: Data("[]".utf8), newerThan: v("0.1.0")))
        XCTAssertThrowsError(try UpdateCheck.newest(in: Data(#"{"message": "API rate limit exceeded"}"#.utf8), newerThan: v("0.1.0")))
    }

    func testAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(UpdateCheck.isDue(.init(), now: now))
        XCTAssertFalse(UpdateCheck.isDue(.init(checked: now.addingTimeInterval(-23 * 3600)), now: now))
        XCTAssertTrue(UpdateCheck.isDue(.init(checked: now.addingTimeInterval(-24 * 3600)), now: now))
        XCTAssertTrue(UpdateCheck.isDue(.init(checked: now.addingTimeInterval(3600)), now: now), "the clock went back")
    }

    func testRunAsksGitHubOnlyWhenDueAndRemembersWhatItFound() async {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let list = releases([("v0.1.0-alpha.2", true, false), ("v0.1.0-alpha.1", true, false)])
        let asked = Counter()
        let fetch: @Sendable (URL) async throws -> Data = { url in
            await asked.add()
            XCTAssertEqual(url, UpdateCheck.releasesURL)
            return list
        }
        let first = await UpdateCheck.run(.init(), current: v("0.1.0-alpha.1"), now: now, fetch: fetch)
        XCTAssertEqual(first, .init(checked: now, available: "0.1.0-alpha.2"))
        let later = await UpdateCheck.run(first, current: v("0.1.0-alpha.1"), now: now.addingTimeInterval(3600), fetch: fetch)
        XCTAssertEqual(later, first)
        let asks = await asked.value
        XCTAssertEqual(asks, 1)

        // The next day, on the new version: nothing newer, so nothing to tell.
        let updated = await UpdateCheck.run(first, current: v("0.1.0-alpha.2"), now: now.addingTimeInterval(86400), fetch: fetch)
        XCTAssertNil(updated.available)

        // No network: what was known stays, and the next try waits a day.
        let offline = await UpdateCheck.run(first, current: v("0.1.0-alpha.1"), now: now.addingTimeInterval(86400)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(offline, .init(checked: now.addingTimeInterval(86400), available: "0.1.0-alpha.2"))
    }

    func testTheNoticeShowsANewerVersionUntilDismissed() {
        let found = UpdateCheck.State(checked: Date(), available: "0.1.0-alpha.2")
        XCTAssertEqual(UpdateCheck.notice(found, current: v("0.1.0-alpha.1")), v("0.1.0-alpha.2"))
        XCTAssertNil(UpdateCheck.notice(found, current: v("0.1.0-alpha.2")), "already running it")
        var dismissed = found
        dismissed.dismissed = "0.1.0-alpha.2"
        XCTAssertNil(UpdateCheck.notice(dismissed, current: v("0.1.0-alpha.1")))
        dismissed.available = "0.1.0-alpha.3"
        XCTAssertEqual(UpdateCheck.notice(dismissed, current: v("0.1.0-alpha.1")), v("0.1.0-alpha.3"), "a later version shows again")
        XCTAssertNil(UpdateCheck.notice(.init(), current: v("0.1.0")))
    }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}
