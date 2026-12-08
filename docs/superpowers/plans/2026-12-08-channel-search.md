# Plan: filter field on the Channels list

## Goal
The Home > Channels list gets a search field that narrows the list by channel name.
iOS and macOS only. Leave the tvOS branch unchanged.

## Change
1. New file `OurTubeIOS/Sources/OurTubeIOSCore/ChannelFilter.swift` (Foundation only):

       public enum ChannelFilter {
           /// Channels whose title contains every word of `query`, ignoring case and accents.
           /// A blank query returns the input unchanged. Order is preserved.
           public static func matching(_ channels: [Channel], query: String) -> [Channel]
       }

   Use `title.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil`.
2. New test `OurTubeIOS/Tests/OurTubeIOSTests/ChannelFilterTests.swift` (Swift Testing):
   blank and whitespace-only query; case-insensitive; accent-insensitive; two words in any
   order; no match gives empty; order preserved.
3. `OurTubeIOS/Sources/OurTubeIOS/Views/Channel/ChannelListView.swift`, non-tvOS branch:
   - `@State private var query = ""`.
   - Above the `ScrollView` (fixed, in a `VStack(spacing: 0)`), a rounded search field:
     magnifying-glass icon, `TextField("Search channels")`, and a clear button
     (xmark.circle.fill) shown only when the text is not empty. Use `AppSymbol` for symbols
     (`Views/ViewHelpers.swift`); add a case there if one is missing. `.autocorrectionDisabled()`.
     `.textInputAutocapitalization(.never)` only inside `#if os(iOS)`.
   - Filter `frequent` and `others` separately with `ChannelFilter.matching`. Keep the existing
     rule that headers show only when both filtered groups are non-empty.
   - If both are empty and the query is not blank, show "No matching channels", secondary,
     centred.
   - `.scrollDismissesKeyboard(.immediately)` on the ScrollView.
4. User-facing strings use `bundle: .module`. Add accessibility ids for the field and clear
   button in `Views/Common/AccessibilityID.swift`; never write the id string inline.

## Do not
Change how channels are loaded or ranked, or touch `HomeView.swift`.
