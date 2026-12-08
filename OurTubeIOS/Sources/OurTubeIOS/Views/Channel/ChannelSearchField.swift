#if !os(tvOS)
import SwiftUI

// MARK: - ChannelSearchField
//
// The filter field above the Home > Channels list. HomeView owns the text so it survives the
// list being swapped for a spinner while channels reload.

struct ChannelSearchField: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "Search channels", bundle: .module), text: $query)
                .autocorrectionDisabled()
                #if os(iOS)
            .textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier(AccessibilityID.ChannelList.searchField)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: AppSymbol.xmarkCircle)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear search", bundle: .module))
                .accessibilityIdentifier(AccessibilityID.ChannelList.clearSearch)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
#endif
