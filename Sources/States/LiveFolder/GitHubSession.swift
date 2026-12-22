// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Foundation

/// Asks GitHub as the account a browser profile is signed in to. The request
/// runs inside a github.com page of that profile, so its cookies never leave
/// Chromium and Phi needs no token.
@MainActor
enum GitHubSession {
    enum Failure: Error, Equatable {
        case notSignedIn
        case requestFailed
    }

    /// Any small github.com document does: it only has to be same-origin with
    /// the pull request page.
    private static let hostPageURL = "https://github.com/robots.txt"

    static func pullRequests(profileId: String) async throws -> [GitHubPullRequest] {
        do {
            let response = try await runSearch(profileId: profileId)
            return try GitHubPullRequestSearch.pullRequests(fromScriptResult: response)
        } catch let failure as Failure {
            throw failure
        } catch {
            AppLogWarn("[LIVE_FOLDER] pull request search failed: \(error)")
            throw Failure.requestFailed
        }
    }

    private static func runSearch(profileId: String) async throws -> String {
        guard let window = BrowserWindowControllersManager.shared.getAllWindows()
            .first(where: { $0.browserState.profileId == profileId && !$0.browserState.isIncognito }),
              let page = ChromiumLauncher.sharedInstance().bridge?.newWebContents(
                forUrl: "about:blank", windowId: window.browserState.windowId.int64Value
              ) as? (WebContentWrapper & NSObject) else { throw Failure.requestFailed }
        defer { page.close() }
        guard let targetId = page.devToolsTargetId else { throw Failure.requestFailed }
        let session = try await AppDevToolsPageSession.open(targetId: targetId)
        defer { session.close() }

        let navigation = try await session.command("Page.navigate", params: ["url": hostPageURL])
        if let error = navigation["errorText"] as? String {
            throw AppDevToolsPageSession.SessionError.commandFailed(error)
        }
        let reply = try await session.command("Runtime.evaluate", params: [
            "expression": GitHubPullRequestSearch.script,
            "awaitPromise": true,
            "returnByValue": true,
        ], timeout: 30)
        guard let result = (reply["result"] as? [String: Any])?["value"] as? String else {
            throw AppDevToolsPageSession.SessionError.commandFailed("\(reply["exceptionDetails"] ?? reply)")
        }
        return result
    }
}
