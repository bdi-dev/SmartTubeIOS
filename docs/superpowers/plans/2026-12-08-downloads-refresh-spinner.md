# Plan: pull-to-refresh spinner draws behind the Downloads search bar

## Problem
iOS 26 iPhone. Pulling to refresh on Downloads draws the spinner on top of / behind the
"Title or channel" search field, with a large blank gap below it.

## Likely cause
- `Views/Common/DownloadsView.swift` `iOSBody` wraps the `List` in a `VStack` (for the
  persistence error banner), so the scroll view is not the direct navigation content.
- `Views/Common/DownloadsListControls.swift` uses
  `.searchable(placement: .navigationBarDrawer(displayMode: .automatic))`, so the drawer
  collapses and expands while the refresh control is being pulled.

## Change (both files are in OurTubeIOS/Sources/OurTubeIOS/Views/Common/)
1. Remove the outer `VStack` in `iOSBody`. The root is the `if/else` (wrap it in `Group`):
   `refreshableEmptyState` or `libraryList(...)`.
2. Show the persistence error banner with `.safeAreaInset(edge: .top, spacing: 0)` on that
   `Group`, only when `downloadStore.persistenceError != nil`. Same text, same Retry button,
   same actions. Give it a background (`.background(.bar)`) and full width.
3. Change the search drawer to `displayMode: .always`.
4. Change nothing else. All existing modifiers (`.task(id:)`, toolbar,
   `.downloadsListControls`, `.nasFirstRunCard()`, sheets, alert) stay, in the same order.
   `.refreshable` stays on both the list and the empty-state scroll view.

## Checks
`swift test` builds for macOS and does NOT compile `#if os(iOS)` code, so compile for iOS:

    cd <worktree> && cp -n OurTubeApp/OurTubeApp/GoogleService-Info.plist.example OurTubeApp/OurTubeApp/GoogleService-Info.plist
    cd OurTubeIOS && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
      xcodebuild build -scheme OurTubeIOS -destination 'generic/platform=iOS' \
      -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO -quiet

(If the scheme name differs, `xcodebuild -list` shows it.) Delete the copied plist afterwards.

## Not verifiable here
No simulator runtime is installed. The look of the spinner must be checked on a phone.
