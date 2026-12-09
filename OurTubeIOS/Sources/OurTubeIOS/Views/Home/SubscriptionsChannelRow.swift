import OurTubeIOSCore
import SwiftUI

// MARK: - SubscriptionsChannelRow

/// The channel filter above the Subscriptions feed: a scrolling row of channel pictures. Tapping
/// one shows only its videos; tapping it again shows everything.
struct SubscriptionsChannelRow: View {
    let channels: [(id: String, title: String)]
    @Binding var selection: String?

    @Environment(\.innerTubeAPI) private var api

    private static let avatarSize: CGFloat = 52
    private static let itemWidth: CGFloat = 68
    private static let ringWidth: CGFloat = 2.5
    private static let dimmedOpacity = 0.4

    private var store: ChannelAvatarStore { .shared }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 8) {
                ForEach(channels, id: \.id) { channel in
                    item(id: channel.id, title: channel.title)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: Self.avatarSize + 32)
        .padding(.vertical, 8)
        .task(id: channels.map(\.id)) {
            await store.resolve(channels.map(\.id), api: api)
        }
        .accessibilityIdentifier(AccessibilityID.Home.subscriptionsChannelFilter)
    }

    private func item(id: String, title: String) -> some View {
        let isSelected = selection == id
        return Button {
            selection = isSelected ? nil : id
        } label: {
            VStack(spacing: 4) {
                avatar(id: id, title: title)
                    .padding(Self.ringWidth * 1.5)
                    .overlay {
                        if isSelected {
                            Circle().strokeBorder(Color.primary, lineWidth: Self.ringWidth)
                        }
                    }
                Text(title)
                    .font(.caption2)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(width: Self.itemWidth)
            .opacity(selection == nil || isSelected ? 1 : Self.dimmedOpacity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func avatar(id: String, title: String) -> some View {
        let initial = ZStack {
            Circle().fill(Color.secondary.opacity(0.25))
            Text(String(title.prefix(1)).uppercased()).font(.headline)
        }
        #if canImport(UIKit)
        if let url = store.urls[id] {
            CachedAvatarImage(url: url, size: Self.avatarSize) { initial }
        } else {
            initial.frame(width: Self.avatarSize, height: Self.avatarSize)
        }
        #else
        AsyncImage(url: store.urls[id]) { image in
            image.resizable().scaledToFill().clipShape(Circle())
        } placeholder: {
            initial
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        #endif
    }
}
