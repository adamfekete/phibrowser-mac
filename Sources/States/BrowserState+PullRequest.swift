// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Foundation

/// Pages opened from the Pull Requests folder. Like a bookmark's, such a page
/// belongs to its sidebar row and stays out of the tab list. The binding is the
/// tab's stored guid, so Chromium brings it back with the tab after a relaunch.
extension BrowserState {
    private static let pullRequestGuidPrefix = "github-pr:"

    var showsPullRequestFolder: Bool {
        !isIncognito && !layoutMode.isTraditional
            && MainActor.assumeIsolated { pullRequestFolderStore.isShown(in: spaceId) }
    }

    /// The pull request whose row owns `tab`, or nil when the tab list shows it.
    func pullRequestURL(owning tab: Tab) -> String? {
        guard showsPullRequestFolder, let url = Self.pullRequestURL(boundTo: tab),
              splitGroup(forTabId: tab.guid) == nil else { return nil }
        return url
    }

    @MainActor
    func openPullRequest(_ url: String) {
        guard let tab = tabs.first(where: { Self.pullRequestURL(boundTo: $0) == url }) else {
            createTab(url, customGuid: Self.pullRequestGuidPrefix + url, focusAfterCreate: true)
            return
        }
        tab.webContentWrapper?.setAsActiveTab()
        focuseTab(tab)
    }

    /// Once the folder is removed, its open pages become ordinary tabs.
    @MainActor
    func releasePullRequestTabsIfFolderRemoved() {
        guard !pullRequestFolderStore.isShown(in: spaceId) else { return }
        for tab in tabs where Self.pullRequestURL(boundTo: tab) != nil {
            setBinding(nil, for: tab)
        }
    }

    private static func pullRequestURL(boundTo tab: Tab) -> String? {
        guard let guid = tab.guidInLocalDB, guid.hasPrefix(pullRequestGuidPrefix) else { return nil }
        return String(guid.dropFirst(pullRequestGuidPrefix.count))
    }
}
