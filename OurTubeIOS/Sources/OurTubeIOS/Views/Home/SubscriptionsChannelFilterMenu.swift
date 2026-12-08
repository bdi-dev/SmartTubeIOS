import SwiftUI

// MARK: - SubscriptionsChannelFilterMenu

/// The channel filter above the Subscriptions feed: a pill shaped like the section chips, filled
/// when a channel is chosen, that opens the list of channels.
struct SubscriptionsChannelFilterMenu: View {
    let channels: [(id: String, title: String)]
    @Binding var selection: String?

    @Environment(\.colorScheme) private var colorScheme

    private var selectedTitle: String? {
        channels.first { $0.id == selection }?.title
    }

    var body: some View {
        HStack {
            Menu {
                Picker("Channel", selection: $selection) {
                    Text("All Channels").tag(String?.none)
                    ForEach(channels, id: \.id) { channel in
                        Text(channel.title).tag(String?.some(channel.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                pill
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.Home.subscriptionsChannelFilter)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var pill: some View {
        let isFiltering = selectedTitle != nil
        return HStack(spacing: 6) {
            if let selectedTitle {
                Text(selectedTitle).lineLimit(1)
            } else {
                Text("All Channels")
            }
            Image(systemName: AppSymbol.chevronDown)
                .font(.caption2.weight(.bold))
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(isFiltering ? Color.primary : Color.secondary.opacity(0.15), in: Capsule())
        .foregroundStyle(isFiltering ? Color(white: colorScheme == .dark ? 0 : 1) : Color.primary)
        .contentShape(Capsule())
    }
}
