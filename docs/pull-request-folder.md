# Pull request folder

A sidebar folder that lists the user's open GitHub pull requests and the ones
waiting for their review. It is turned on per Space from the sidebar's context
menu and is not shown in incognito windows or the horizontal tab layout.

## GitHub access

`GitHubSession` asks github.com as the account the Space's browser profile is
signed in to, so Spaces on different profiles list different accounts' pull
requests. It opens a detached page of that profile (`newWebContentsForUrl:windowId:`),
runs a same-origin `fetch` in it over `AppDevToolsPageSession`, and closes it. The
session cookies stay in Chromium; Phi holds no GitHub token.

The request is the JSON form of GitHub's own `/pulls` page, which is not a
documented API. When its shape changes the folder keeps the last known rows and
shows a failure row.

## Refreshing

`PullRequestFolderStore` is shared by all windows and keeps one list per profile.
It refreshes the folders of open windows every 5 minutes, and also when the
pointer reaches a folder or the user opens it, at most every 15 seconds per
profile. A failed refresh keeps the last known rows.

## Order

The user's own pull requests, then review requests, then everything approved.

## Pages

A row owns the page opened from it, as a bookmark row does: a click opens or
returns to that page, the page is not in the tab list, and closing it leaves the
row. The binding is the tab's custom guid, `github-pr:<url>`, which Chromium
restores with the tab. See `BrowserState+PullRequest.swift`.

An open page whose pull request left the list, for example because it was merged,
keeps its row until it is closed. Removing the folder turns its pages into
ordinary tabs.

## Persistence

Only which Spaces show the folder, and where it is closed, is saved, in this
Mac's preferences. Pull requests stay in memory and are never written to the
bookmark store or synced.
