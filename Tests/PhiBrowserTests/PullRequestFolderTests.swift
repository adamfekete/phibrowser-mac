// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import XCTest
@testable import Phi

@MainActor
final class PullRequestFolderTests: XCTestCase {
    private static func pullRequest(
        _ number: Int, standing: GitHubPullRequest.Standing = .authored
    ) -> GitHubPullRequest {
        GitHubPullRequest(url: "https://github.com/o/r/pull/\(number)", number: number, title: "PR \(number)",
                          repository: "o/r", author: "someone", isDraft: false, standing: standing)
    }

    private static func scriptItem(_ number: Int, author: String = #"{"displayLogin":"someone"}"#) -> String {
        #"{"number":\#(number),"title":"PR \#(number)","permalink":"https://github.com/o/r/pull/\#(number)","#
            + #""repoNameWithOwner":"o/r","author":\#(author),"isDraft":false,"state":"OPEN"}"#
    }

    // MARK: - GitHub's answer

    func testOwnPullRequestsComeFirstAndApprovedOnesLast() throws {
        let lists = [[1, 2], [3, 2], [4], [5]]
            .map { "[\($0.map { Self.scriptItem($0) }.joined(separator: ","))]" }
        let pullRequests = try GitHubPullRequestSearch.pullRequests(
            fromScriptResult: "{\"lists\":[\(lists.joined(separator: ","))]}")

        XCTAssertEqual(pullRequests.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(pullRequests.map(\.standing), [.authored, .authored, .reviewRequested, .approved, .approved])
    }

    func testDeletedAuthorIsAccepted() throws {
        let json = "{\"lists\":[[\(Self.scriptItem(1, author: "null"))],[],[],[]]}"
        XCTAssertEqual(try GitHubPullRequestSearch.pullRequests(fromScriptResult: json).map(\.author), [""])
    }

    func testSignedOutProfileIsReported() {
        XCTAssertThrowsError(try GitHubPullRequestSearch.pullRequests(fromScriptResult: #"{"signedOut":true}"#)) {
            XCTAssertEqual($0 as? GitHubSession.Failure, .notSignedIn)
        }
    }

    // MARK: - Store

    func testProfilesKeepSeparateLists() async throws {
        let store = PullRequestFolderStore(defaults: try makeDefaults()) { profileId in
            if profileId == "Personal" { throw GitHubSession.Failure.notSignedIn }
            return [Self.pullRequest(1)]
        }
        await store.refresh(profileId: "Work")
        await store.refresh(profileId: "Personal")

        XCTAssertEqual(store.list(forProfile: "Work").pullRequests?.map(\.number), [1])
        XCTAssertNil(store.list(forProfile: "Work").failure)
        XCTAssertNil(store.list(forProfile: "Personal").pullRequests)
        XCTAssertEqual(store.list(forProfile: "Personal").failure, .notSignedIn)
    }

    func testFailedRefreshKeepsTheLastPullRequests() async throws {
        var isOffline = false
        let store = PullRequestFolderStore(defaults: try makeDefaults()) { _ in
            if isOffline { throw GitHubSession.Failure.requestFailed }
            return [Self.pullRequest(1)]
        }
        await store.refresh(profileId: "Default")
        isOffline = true
        await store.refresh(profileId: "Default")

        XCTAssertEqual(store.list(forProfile: "Default").pullRequests?.map(\.number), [1])
        XCTAssertEqual(store.list(forProfile: "Default").failure, .requestFailed)
    }

    func testHoverRefreshesEachProfileAtMostOnceInAWhile() async throws {
        var fetched: [String] = []
        let store = PullRequestFolderStore(defaults: try makeDefaults()) { profileId in
            fetched.append(profileId)
            return []
        }
        await store.refresh(profileId: "Work")
        store.refreshOnIntent(profileId: "Work")
        store.refreshOnIntent(profileId: "Personal")
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(fetched, ["Work", "Personal"])
    }

    func testShownAndCollapsedSpacesAreRemembered() throws {
        let defaults = try makeDefaults()
        let store = PullRequestFolderStore(defaults: defaults) { _ in [] }
        store.setShown(true, in: "work")
        store.setExpanded(false, in: "work")

        let reopened = PullRequestFolderStore(defaults: defaults) { _ in [] }
        XCTAssertTrue(reopened.isShown(in: "work"))
        XCTAssertFalse(reopened.isShown(in: "personal"))
        XCTAssertFalse(reopened.isExpanded(in: "work"))
    }

    // MARK: - In the sidebar list

    func testListShowsPullRequestsAboveTheTabsAndKeepsThemCollapsed() async throws {
        var latest = [Self.pullRequest(1), Self.pullRequest(2)]
        let (harness, store) = try await makeHarness { latest }

        XCTAssertEqual(harness.pullRequestNumbers, [1, 2])
        let folderRow = try XCTUnwrap(harness.folderRow)
        XCTAssertLessThan(folderRow, harness.outline.row(forItem: harness.state.tabs[0]))
        let firstTabIndex = harness.outline.childIndex(forItem: harness.state.tabs[0])
        XCTAssertEqual(harness.controller.calculateTabDestinationIndex(from: firstTabIndex), 0)

        let keptRow = harness.pullRequestRows[1]
        latest = [Self.pullRequest(3), Self.pullRequest(2, standing: .approved)]
        await store.refresh(profileId: "Default")
        await harness.wait { harness.pullRequestNumbers == [3, 2] }
        XCTAssertEqual(harness.pullRequestNumbers, [3, 2])
        XCTAssertTrue(harness.pullRequestRows[1] === keptRow)

        let folder = try XCTUnwrap(harness.outline.item(atRow: folderRow) as? PullRequestFolderSidebarItem)
        harness.controller.toggleItemExpanded(folder)
        await harness.wait { harness.pullRequestRows.isEmpty }
        latest = []
        await store.refresh(profileId: "Default")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(harness.pullRequestRows.isEmpty)
        XCTAssertFalse(harness.outline.isItemExpanded(folder), "a refresh must not reopen a closed folder")

        store.setShown(false, in: harness.state.spaceId)
        await harness.wait { harness.folderRow == nil }
        XCTAssertNil(harness.folderRow)
        await harness.tearDown()
    }

    func testOpenedPageBelongsToItsRow() async throws {
        let (harness, _) = try await makeHarness { [Self.pullRequest(1), Self.pullRequest(2)] }
        let ordinaryTabs = harness.state.normalTabs.map(\.guid)

        let page = harness.openPage(ofPullRequest: 2)
        await harness.wait { harness.pullRequestRows.last?.isActive == true }

        XCTAssertEqual(harness.state.normalTabs.map(\.guid), ordinaryTabs, "the page must not be listed twice")
        XCTAssertEqual(harness.pullRequestNumbers, [1, 2])
        XCTAssertTrue(harness.pullRequestRows[1].tab === page)
        XCTAssertNil(harness.pullRequestRows[0].tab)

        let tabCount = harness.state.tabs.count
        harness.state.focuseTab(harness.state.tabs[0])
        await harness.wait { harness.pullRequestRows.last?.isActive == false }
        XCTAssertFalse(harness.pullRequestRows[1].isActive)
        harness.pullRequestRows[1].performAction(with: nil)
        XCTAssertTrue(harness.state.focusingTab === page, "a second click returns to the open page")
        XCTAssertEqual(harness.state.tabs.count, tabCount)

        harness.state.closeTab(page.guid)
        await harness.wait { harness.pullRequestRows.last?.tab == nil }
        XCTAssertNil(harness.pullRequestRows[1].tab)
        XCTAssertEqual(harness.pullRequestNumbers, [1, 2], "closing the page keeps the row")
        await harness.tearDown()
    }

    func testOpenPageOutlivesItsPullRequestInTheList() async throws {
        var latest = [Self.pullRequest(1), Self.pullRequest(2)]
        let (harness, store) = try await makeHarness { latest }
        let page = harness.openPage(ofPullRequest: 1)
        await harness.wait { harness.pullRequestRows.first?.tab != nil }

        latest = [Self.pullRequest(2)]
        await store.refresh(profileId: "Default")
        await harness.wait { harness.pullRequestNumbers == [2, 1] }
        XCTAssertEqual(harness.pullRequestNumbers, [2, 1])
        XCTAssertEqual(harness.pullRequestRows.map(\.isListed), [true, false])

        harness.state.closeTab(page.guid)
        await harness.wait { harness.pullRequestNumbers == [2] }
        XCTAssertEqual(harness.pullRequestNumbers, [2])
        await harness.tearDown()
    }

    func testRemovingTheFolderTurnsItsPagesIntoTabs() async throws {
        let (harness, store) = try await makeHarness { [Self.pullRequest(1)] }
        let page = harness.openPage(ofPullRequest: 1)
        XCTAssertFalse(harness.state.normalTabs.contains { $0 === page })

        store.setShown(false, in: harness.state.spaceId)
        await harness.wait { harness.state.normalTabs.contains { $0 === page } }
        XCTAssertTrue(harness.state.normalTabs.contains { $0 === page })
        XCTAssertNil(page.guidInLocalDB)
        await harness.tearDown()
    }

    private static var nextWindowId = 9_301

    private func makeHarness(
        fetch: @escaping () -> [GitHubPullRequest]
    ) async throws -> (SidebarTabListHarness, PullRequestFolderStore) {
        let store = PullRequestFolderStore(defaults: try makeDefaults()) { _ in fetch() }
        await store.refresh(profileId: "Default")
        Self.nextWindowId += 1
        let harness = try SidebarTabListHarness(
            windowId: Self.nextWindowId, ungrouped: 2, pullRequestFolderStore: store)
        store.setShown(true, in: harness.state.spaceId)
        await harness.wait { harness.pullRequestRows.count == fetch().count }
        return (harness, store)
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "PullRequestFolderTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

@MainActor
private extension SidebarTabListHarness {
    var items: [Any] { (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) } }
    var pullRequestRows: [PullRequestSidebarItem] { items.compactMap { $0 as? PullRequestSidebarItem } }
    var pullRequestNumbers: [Int?] { pullRequestRows.map { $0.pullRequest?.number } }
    var folderRow: Int? { items.firstIndex { $0 is PullRequestFolderSidebarItem } }

    /// The tab Chromium hands back for a click on that pull request's row.
    func openPage(ofPullRequest number: Int) -> Tab {
        let url = "https://github.com/o/r/pull/\(number)"
        let tab = Tab(guid: 990_000 + number, url: url, isActive: true, index: state.tabs.count, title: "Page",
                      customGuid: "github-pr:\(url)")
        state.handleNewTabFromChromium(tab, context: nil)
        state.focuseTab(tab)
        return tab
    }

    /// `pump` would hold the main queue, which delivers the store's changes,
    /// for as long as an async test runs it.
    func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
