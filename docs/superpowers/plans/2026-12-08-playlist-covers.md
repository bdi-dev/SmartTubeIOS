# Plan: playlist covers show the last video added; better empty-playlist art

## Root cause of the grey boxes (fix this first)
Playlist cards are placeholder `Video`s with `playlistId == id`.
`Views/Browse/ThumbnailSelection.swift`: `highRes` excludes them but `largeCardRung` does not,
so on wide cards (> 480 px) the URL is built as `/vi/<playlistId>/...`, and YouTube answers with
a grey "..." image. The fallbacks are built from the id too.

Fix: for a playlist placeholder (`playlistId == id`): no high-res, no large-card rung, no
DeArrow, primary = `thumbnailURL`, `fallbacks = []`. Add tests (see ThumbnailChainTests.swift
for the style) for a playlist placeholder with requiredPixelWidth 600, and check a normal
video is unchanged.

## "Last added" cover
YouTube gives no date-added. Use playlist order: new videos are appended to the end, except
Liked videos (id "LL"), which lists newest first.

1. New `OurTubeIOS/Sources/OurTubeIOSCore/PlaylistCover.swift` (Foundation only):

       public enum PlaylistCover {
           public static let maxPages = 10
           public static let concurrentFetches = 3
           public enum Result: Equatable, Sendable { case video(URL), empty, unknown }
           public static func load(playlistId: String, api: any InnerTubeAPIProtocol) async -> Result
       }

   - "LL": one page, first video.
   - Others: follow `nextPageToken` with `fetchPlaylistVideos(playlistId:continuationToken:)`
     and take the last video seen. If there is still a token after `maxPages`, return `.unknown`
     (we never reached the end).
   - No videos at all: `.empty`. Any thrown error or cancellation: `.unknown`.
   - The URL is `https://i.ytimg.com/vi/<videoId>/hqdefault.jpg` (use the existing
     `highQualityThumbnailURL` on `Video` if it is accessible).
2. `OurTubeIOSCore/BrowseViewModel.swift`, `case .playlists:`: publish `videoGroups` exactly as
   now, then start `coverTask` (cancel it wherever `rankTask` is cancelled, and before starting a
   new one). It loads covers at most `concurrentFetches` at a time and, for each result, updates
   that placeholder's `thumbnailURL` in `videoGroups` (find it by id; do nothing if the section
   or generation changed):
   - `.video(url)`: set `url`.
   - `.empty`: set nil, unless the current URL path contains "/vi/" (then keep it).
   - `.unknown`: leave it.
   Add a test-only `waitForPlaylistCovers()` like `waitForFrequentRanking()`.
3. Tests `OurTubeIOS/Tests/OurTubeIOSTests/PlaylistCoverTests.swift` with a fake API (see how
   other view-model tests fake `InnerTubeAPIProtocol`): last across two pages; LL takes first;
   empty; error; too many pages gives unknown. No sleeps, no network.

## Empty playlist art
In `Views/Browse/VideoCardView.swift` `thumbnailView`: keep the existing WL/LL system art.
Add: a playlist placeholder with `thumbnailURL == nil` shows an `emptyPlaylistThumbnail`:
a soft two-tone gradient of `Color.secondary` opacities with a large stacked-list symbol
(`music.note.list`, via `AppSymbol`) and nothing else. It must work in light and dark mode and
in both the grid and compact layouts. Also reset `thumbnailFallbackIndex = -1` with
`.onChange(of: video.thumbnailURL)` so a late cover replaces the old art.

## Do not
Persist covers, change the playlist parser, or change PlaylistView.
