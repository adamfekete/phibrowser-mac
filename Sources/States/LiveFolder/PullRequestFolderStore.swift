// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Combine
import Foundation

/// What one browser profile's GitHub account last answered.
struct PullRequestList: Equatable {
    /// Nil until the first answer.
    var pullRequests: [GitHubPullRequest]?
    var failure: GitHubSession.Failure?
}

/// The pull request lists behind every window's Pull Requests folder, one per
/// browser profile, and which Spaces show that folder.
@MainActor
final class PullRequestFolderStore: ObservableObject {
    static let shared = PullRequestFolderStore()

    static let refreshInterval: TimeInterval = 5 * 60
    /// Moving the pointer across the rows asks for a refresh on each one.
    static let intentRefreshInterval: TimeInterval = 15

    @Published private var lists: [String: PullRequestList] = [:]
    @Published private(set) var spaceIds: Set<String>

    private static let spaceIdsKey = "pullRequestFolderSpaceIds"
    private static let collapsedSpaceIdsKey = "pullRequestFolderCollapsedSpaceIds"

    private let defaults: UserDefaults
    private let fetch: (_ profileId: String) async throws -> [GitHubPullRequest]
    private var collapsedSpaceIds: Set<String>
    private var timer: Timer?
    private var lastRefreshes: [String: Date] = [:]
    private var refreshingProfileIds: Set<String> = []

    init(
        defaults: UserDefaults = .standard,
        fetch: @escaping (_ profileId: String) async throws -> [GitHubPullRequest] = GitHubSession.pullRequests
    ) {
        self.defaults = defaults
        self.fetch = fetch
        spaceIds = Set(defaults.stringArray(forKey: Self.spaceIdsKey) ?? [])
        collapsedSpaceIds = Set(defaults.stringArray(forKey: Self.collapsedSpaceIdsKey) ?? [])
        updatePolling()
    }

    func isShown(in spaceId: String) -> Bool { spaceIds.contains(spaceId) }

    func setShown(_ shown: Bool, in spaceId: String) {
        if shown { spaceIds.insert(spaceId) } else { spaceIds.remove(spaceId) }
        defaults.set(spaceIds.sorted(), forKey: Self.spaceIdsKey)
        updatePolling()
    }

    func isExpanded(in spaceId: String) -> Bool { !collapsedSpaceIds.contains(spaceId) }

    func setExpanded(_ expanded: Bool, in spaceId: String) {
        if expanded { collapsedSpaceIds.remove(spaceId) } else { collapsedSpaceIds.insert(spaceId) }
        defaults.set(collapsedSpaceIds.sorted(), forKey: Self.collapsedSpaceIdsKey)
    }

    func list(forProfile profileId: String) -> PullRequestList { lists[profileId] ?? PullRequestList() }

    /// The folder came on screen, the pointer reached it or the user opened it.
    func refreshOnIntent(profileId: String) {
        if let lastRefresh = lastRefreshes[profileId],
           Date().timeIntervalSince(lastRefresh) < Self.intentRefreshInterval { return }
        Task { await refresh(profileId: profileId) }
    }

    func refresh(profileId: String) async {
        guard refreshingProfileIds.insert(profileId).inserted else { return }
        defer { refreshingProfileIds.remove(profileId) }
        lastRefreshes[profileId] = Date()
        var latest = list(forProfile: profileId)
        do {
            latest.pullRequests = try await fetch(profileId)
            latest.failure = nil
        } catch {
            latest.failure = error as? GitHubSession.Failure ?? .requestFailed
        }
        if lists[profileId] != latest { lists[profileId] = latest }
    }

    private func updatePolling() {
        guard !spaceIds.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshShownFolders() }
        }
    }

    private func refreshShownFolders() {
        let profileIds = BrowserWindowControllersManager.shared.getAllWindows()
            .map(\.browserState)
            .filter { !$0.isIncognito && isShown(in: $0.spaceId) }
            .map(\.profileId)
        for profileId in Set(profileIds) {
            Task { await refresh(profileId: profileId) }
        }
    }
}
