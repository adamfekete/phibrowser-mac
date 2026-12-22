// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import Combine

/// The Pull Requests folder of one sidebar list: the pull requests of the
/// Space's browser profile, each row owning the page opened from it. None of
/// them are bookmarks, so nothing here is saved, synced or draggable.
final class PullRequestFolderSidebarItem: NSObject, SidebarItem, ContextMenuRepresentable {
    private weak var browserState: BrowserState?
    private let store: PullRequestFolderStore
    @Published private(set) var isExpanded = true
    /// A closed folder stands in for the active page inside it.
    @Published private(set) var isActive = false
    private(set) var childrenItems: [SidebarItem] = []
    private var rowsByURL: [String: PullRequestSidebarItem] = [:]
    private let messageItem = PullRequestFolderMessageItem()

    init(browserState: BrowserState) {
        self.browserState = browserState
        store = browserState.pullRequestFolderStore
        super.init()
    }

    var id: AnyHashable { "pull-request-folder" }
    var title: String {
        NSLocalizedString("sidebar.pullRequestFolder.title", value: "Pull Requests",
                          comment: "Sidebar pull request folder - Name of the folder that lists the user's open GitHub pull requests")
    }
    var url: String? { nil }
    var iconName: String? { nil }
    var faviconUrl: String? { nil }
    var isExpandable: Bool { true }
    var hasChildren: Bool { !childrenItems.isEmpty }
    var depth: Int { 0 }
    var itemType: SidebarItemType { .pullRequestFolder }
    var isSelectable: Bool { false }
    var isBookmark: Bool { false }

    func performAction(with owner: SidebarTabListItemOwner?) {
        owner?.toggleItemExpanded(self)
    }

    /// Returns whether rows came, went or moved. Keeps the row object of a
    /// pull request that is still there: the outline animates by object identity.
    @MainActor
    @discardableResult
    func update() -> Bool {
        guard let browserState else { return false }
        let list = store.list(forProfile: browserState.profileId)
        if list == PullRequestList() { store.refreshOnIntent(profileId: browserState.profileId) }

        let openTabs = Dictionary(
            browserState.tabs.compactMap { tab in browserState.pullRequestURL(owning: tab).map { ($0, tab) } },
            uniquingKeysWith: { first, _ in first })
        let listed = list.pullRequests ?? []
        let listedURLs = Set(listed.map(\.url))
        // A page stays in the folder until it is closed, also after its pull
        // request was merged or before the first answer from GitHub.
        let unlistedURLs = openTabs.keys.filter { !listedURLs.contains($0) }.sorted()

        let rows = (listed.map(\.url) + unlistedURLs).map { url in
            rowsByURL[url] ?? PullRequestSidebarItem(url: url, browserState: browserState)
        }
        for (row, pullRequest) in zip(rows, listed) { row.pullRequest = pullRequest }
        for row in rows {
            row.isListed = listedURLs.contains(row.pullRequestURL)
            row.tab = openTabs[row.pullRequestURL]
            row.isActive = row.tab != nil && row.tab === browserState.focusingTab
        }
        rowsByURL = Dictionary(uniqueKeysWithValues: rows.map { ($0.pullRequestURL, $0) })

        messageItem.show(Self.message(for: list), action: list.failure == .notSignedIn ? { [weak browserState] in
            browserState?.openTab("https://github.com/login")
        } : nil)
        let previousIds = childrenItems.map(\.id)
        childrenItems = (messageItem.message.isEmpty ? [] : [messageItem]) + rows
        updateExpansion()
        return childrenItems.map(\.id) != previousIds
    }

    @MainActor
    func setExpanded(_ expanded: Bool) {
        guard let browserState else { return }
        store.setExpanded(expanded, in: browserState.spaceId)
        updateExpansion()
    }

    func row(owning tab: Tab) -> PullRequestSidebarItem? {
        rowsByURL.values.first { $0.tab === tab }
    }

    @MainActor
    private func updateExpansion() {
        guard let browserState else { return }
        isExpanded = store.isExpanded(in: browserState.spaceId)
        isActive = !isExpanded && rowsByURL.values.contains(where: \.isActive)
    }

    private static func message(for list: PullRequestList) -> String {
        switch list.failure {
        case .notSignedIn:
            return NSLocalizedString("sidebar.pullRequestFolder.signedOut", value: "Sign In to GitHub",
                                     comment: "Sidebar pull request folder - Row shown when the browser profile is not signed in to GitHub; clicking it opens GitHub's sign-in page")
        case .requestFailed:
            return NSLocalizedString("sidebar.pullRequestFolder.requestFailed", value: "Couldn’t update from GitHub",
                                     comment: "Sidebar pull request folder - Row shown above the last known pull requests when refreshing them failed")
        case nil:
            guard let pullRequests = list.pullRequests else {
                return NSLocalizedString("sidebar.pullRequestFolder.loading", value: "Loading…",
                                         comment: "Sidebar pull request folder - Row shown until the first pull requests arrive")
            }
            guard pullRequests.isEmpty else { return "" }
            return NSLocalizedString("sidebar.pullRequestFolder.empty", value: "No open pull requests",
                                     comment: "Sidebar pull request folder - Row shown when the user has no open pull requests or review requests")
        }
    }

    // MARK: - Context menu

    @MainActor
    func makeContextMenu(on menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(
            withTitle: NSLocalizedString("sidebar.pullRequestFolder.refreshAction", value: "Refresh",
                                     comment: "Sidebar pull request folder context menu - Fetch the pull requests again"),
            action: #selector(refresh), keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: NSLocalizedString("sidebar.pullRequestFolder.openGitHubAction", value: "Open Pull Requests on GitHub",
                                     comment: "Sidebar pull request folder context menu - Open GitHub's own pull request page"),
            action: #selector(openGitHub), keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: NSLocalizedString("sidebar.pullRequestFolder.removeAction", value: "Remove Folder",
                                     comment: "Sidebar pull request folder context menu - Stop showing the folder in this Space"),
            action: #selector(removeFolder), keyEquivalent: ""
        ).target = self
    }

    @MainActor @objc private func refresh() {
        guard let profileId = browserState?.profileId else { return }
        Task { await store.refresh(profileId: profileId) }
    }

    @objc private func openGitHub() {
        browserState?.openTab("https://github.com/pulls")
    }

    @MainActor @objc private func removeFolder() {
        guard let browserState else { return }
        store.setShown(false, in: browserState.spaceId)
    }
}

/// One pull request and, while it is open, its page.
final class PullRequestSidebarItem: SidebarItem, ObservableObject {
    let pullRequestURL: String
    /// The last answer that listed it; nil for a page restored before any did.
    @Published var pullRequest: GitHubPullRequest?
    @Published var isListed = true
    @Published var tab: Tab?
    @Published var isActive = false
    private weak var browserState: BrowserState?

    init(url: String, browserState: BrowserState) {
        pullRequestURL = url
        self.browserState = browserState
    }

    var id: AnyHashable { "pull-request:\(pullRequestURL)" }
    var title: String { pullRequest?.title ?? tab?.title ?? pullRequestURL }
    var url: String? { pullRequestURL }
    var iconName: String? { nil }
    var faviconUrl: String? { nil }
    var isExpandable: Bool { false }
    var hasChildren: Bool { false }
    var childrenItems: [SidebarItem] { [] }
    var depth: Int { 1 }
    var itemType: SidebarItemType { .pullRequest }
    var isSelectable: Bool { false }
    var isBookmark: Bool { false }

    func performAction(with owner: SidebarTabListItemOwner?) {
        MainActor.assumeIsolated { browserState?.openPullRequest(pullRequestURL) }
    }

    /// The row stays: only its page closes.
    func closePage() {
        tab?.close(recordingUndo: false)
    }
}

/// The folder's one line of text while it has something to say instead of, or
/// above, its pull requests.
final class PullRequestFolderMessageItem: SidebarItem {
    @Published private(set) var message = ""
    private var action: (() -> Void)?

    func show(_ message: String, action: (() -> Void)?) {
        if self.message != message { self.message = message }
        self.action = action
    }

    var id: AnyHashable { "pull-request-folder-message" }
    var title: String { message }
    var url: String? { nil }
    var iconName: String? { nil }
    var faviconUrl: String? { nil }
    var isExpandable: Bool { false }
    var hasChildren: Bool { false }
    var childrenItems: [SidebarItem] { [] }
    var depth: Int { 1 }
    var itemType: SidebarItemType { .pullRequest }
    var isActive: Bool { false }
    var isSelectable: Bool { false }
    var isBookmark: Bool { false }

    func performAction(with owner: SidebarTabListItemOwner?) { action?() }
}
