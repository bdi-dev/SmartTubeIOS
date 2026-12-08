# Plan: stop forcing the Recommended chip

## Problem
Home is the recommendation feed with one subscription video after every four, so the
Recommended chip beside it looks almost identical. Decision (user, 2026-12-08): do not add
Recommended automatically. It stays available to add in Settings (it is in
`BrowseSection.allSections`).

## Change
1. `OurTubeIOS/Sources/OurTubeIOS/Views/Home/HomeView.swift`, `visibleSections(for:)`: delete the
   block that inserts `.recommended` after `.home`, and its comment. Keep the hide-Shorts filter.
2. Keep the `.recommended` section type, its loading code and its Settings entry.
3. Search the repo for code that assumes the chip is always there:
   `grep -rn "recommended\|Recommended" OurTubeIOS/Tests OurTubeApp --include='*.swift'` and
   deep links / intents / tvOS sidebar. UI tests that tap the Recommended chip must enable the
   section first: if there is a `--uitesting-...` launch-argument mechanism for settings, include
   `.recommended` when `--uitesting-inject-recommended-ids=` is present (in `visibleSections`
   callers or the UI-test launch configuration, whichever is smaller). Report which tests are
   affected.
4. Add or update a unit test: default settings give no `.recommended` section; settings with
   `.recommended` enabled give it, in the user's order.
5. Fix any comment or doc under docs/ that says the chip is always shown.
