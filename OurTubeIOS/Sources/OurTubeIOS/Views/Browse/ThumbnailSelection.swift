import Foundation
import OurTubeIOSCore

// MARK: - ThumbnailSelection

/// Which thumbnail URL a card loads first, and the ones it falls back to. The one definition shared
/// by `VideoCardView` and `ThumbnailPrefetcher`, so the prefetcher warms the URL the card will use.
struct ThumbnailSelection {
    /// The community (DeArrow) thumbnail, when the feature is on and the video has a timestamp.
    let deArrowURL: URL?
    /// The first choice when DeArrow gives nothing.
    let primaryURL: URL?
    /// Tried in order after the first choice fails.
    let fallbacks: [URL]

    /// The URL the card requests first.
    var firstURL: URL? { deArrowURL ?? primaryURL ?? fallbacks.first }
}

extension Video {
    /// - Parameters:
    ///   - highResEnabled: the High Resolution thumbnails setting.
    ///   - deArrowEnabled: the DeArrow setting.
    ///   - requiredPixelWidth: the card's width in device pixels (points x display scale).
    ///
    /// By mode, for the primary URL:
    /// - High Resolution on: maxresdefault.jpg, then hq720.jpg and the standard chain.
    /// - Cards wider than hqdefault (480 px), e.g. iPad grids: the smallest `thumbnailChain` rung that
    ///   covers the card (hq720, sddefault, hqdefault, mqdefault).
    /// - Otherwise `thumbnailURL` (API-provided; too small for large cards).
    ///
    /// High-res URLs are built from `/vi/<id>/`, so they only make sense for real videos: playlist
    /// placeholder cards (id == playlistId) would walk the whole chain against a playlist ID, and
    /// Shorts would swap their portrait thumbnail for a landscape one. Playlist cards use only
    /// `thumbnailURL` (their cover), with no DeArrow and no fallbacks.
    func thumbnailSelection(
        highResEnabled: Bool, deArrowEnabled: Bool, requiredPixelWidth: CGFloat
    ) -> ThumbnailSelection {
        if isPlaylistPlaceholder {
            return ThumbnailSelection(deArrowURL: nil, primaryURL: thumbnailURL, fallbacks: [])
        }
        let highRes = highResEnabled && !isShort
        let largeCardRung = !highRes && !isShort && requiredPixelWidth > Video.hqPixelWidth
        let chain = largeCardRung ? thumbnailChain(requiredPixelWidth: requiredPixelWidth) : []
        let fallbacks =
            highRes
            ? highResThumbnailFallbackURLs : (largeCardRung ? Array(chain.dropFirst()) : thumbnailFallbackURLs)
        let primary: URL? = highRes ? maxResThumbnailURL : (largeCardRung ? chain.first : thumbnailURL)
        var deArrow: URL?
        if deArrowEnabled, let timestamp = deArrowThumbnailTimestamp {
            deArrow = URL(string: "https://i.ytimg.com/vi/\(id)/\(Int(timestamp)).jpg")
        }
        return ThumbnailSelection(deArrowURL: deArrow, primaryURL: primary, fallbacks: fallbacks)
    }
}
