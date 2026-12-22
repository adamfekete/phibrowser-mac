// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Foundation

struct GitHubPullRequest: Equatable {
    enum Standing {
        case authored
        case reviewRequested
        case approved
    }

    let url: String
    let number: Int
    let title: String
    let repository: String
    let author: String
    let isDraft: Bool
    let standing: Standing
}

/// The searches behind the folder, run by GitHub's own pull request page.
enum GitHubPullRequestSearch {
    /// In the folder's order: the user's own pull requests, then the ones
    /// waiting for their review, then everything already approved.
    private static let searches: [(filter: String, standing: GitHubPullRequest.Standing)] = [
        ("author:@me -review:approved", .authored),
        ("review-requested:@me -review:approved", .reviewRequested),
        ("author:@me review:approved", .approved),
        ("review-requested:@me review:approved", .approved),
    ]

    /// Resolves to a JSON string: one result list per search, or `signedOut`.
    static var script: String {
        let filters = searches
            .map { "\"is:pr is:open archived:false sort:updated-desc \($0.filter)\"" }
            .joined(separator: ", ")
        return """
            (async () => {
              const maxPages = 4;
              const loadPage = async (filter, number) => {
                const query = new URLSearchParams({ q: filter, page: number });
                const response = await fetch(`/pulls?${query}`, { headers: { Accept: "application/json" } });
                // GitHub answers 404, not 401, to a signed-out request.
                if (response.status === 401 || response.status === 404) throw "signedOut";
                if (!response.ok) throw new Error(`HTTP ${response.status}`);
                return (await response.json()).payload.pullsDashboardSurfaceContentRoute;
              };
              const search = async (filter) => {
                const first = await loadPage(filter, 1);
                const pageCount = Math.min(first.pageInfo.totalPages, maxPages);
                const others = [];
                for (let number = 2; number <= pageCount; number++) others.push(loadPage(filter, number));
                return [first, ...await Promise.all(others)].flatMap((page) => page.results);
              };
              try {
                return JSON.stringify({ lists: await Promise.all([\(filters)].map(search)) });
              } catch (error) {
                if (error === "signedOut") return JSON.stringify({ signedOut: true });
                throw error;
              }
            })()
            """
    }

    static func pullRequests(fromScriptResult json: String) throws -> [GitHubPullRequest] {
        let result = try JSONDecoder().decode(ScriptResult.self, from: Data(json.utf8))
        guard let lists = result.lists else { throw GitHubSession.Failure.notSignedIn }
        var seenURLs = Set<String>()
        return zip(searches, lists).flatMap { search, list in
            list.filter { seenURLs.insert($0.permalink).inserted }
                .map { $0.pullRequest(standing: search.standing) }
        }
    }

    private struct ScriptResult: Decodable {
        let signedOut: Bool?
        let lists: [[Item]]?
    }

    private struct Item: Decodable {
        struct Author: Decodable { let displayLogin: String }

        let permalink: String
        let number: Int
        let title: String
        let repoNameWithOwner: String
        let author: Author?
        let isDraft: Bool

        func pullRequest(standing: GitHubPullRequest.Standing) -> GitHubPullRequest {
            GitHubPullRequest(url: permalink, number: number, title: title, repository: repoNameWithOwner,
                              author: author?.displayLogin ?? "", isDraft: isDraft, standing: standing)
        }
    }
}
