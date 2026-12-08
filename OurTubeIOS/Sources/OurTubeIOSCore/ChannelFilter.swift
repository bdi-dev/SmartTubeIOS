import Foundation

/// Narrows a channel list by a free-text query typed in the Channels search field.
public enum ChannelFilter {
    /// Channels whose title contains every word of `query`, ignoring case and accents.
    /// A blank query returns the input unchanged. Order is preserved.
    public static func matching(_ channels: [Channel], query: String) -> [Channel] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return channels }
        return channels.filter { channel in
            words.allSatisfy { word in
                channel.title.range(
                    of: word,
                    options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}
