import CouchTourKit
import SwiftUI

/// Left sidebar for the 3-pane macOS Ledger layout (Screen 2A/2B/2C/2E).
/// Displays Window traffic lights, primary navigation (Home, Search, Library, History, Settings),
/// FAVORITE ARTISTS with show counts and gradient hairline, and Synced with phone footer.
struct SidebarView: View {
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var player: Player
    @Environment(\.ledgerColors) private var colors
    @Environment(\.openSettings) private var openSettings

    let favoritedArtists: [ArtistRef]
    let followedChannels: [SidebarFollowedChannel]
    let isFavoritesLoaded: Bool
    let onSelectArtist: (ArtistRef) -> Void
    let onSelectChannel: (SidebarFollowedChannel) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Window Traffic Lights
            TrafficLights()
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 22)

            primaryNavigation

            favoriteArtistsSection

            Spacer()

            syncFooter
        }
        .frame(width: 236)
        .clipped()
        .background(colors.elevated)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var primaryNavigation: some View {
        // Primary Navigation
        VStack(spacing: 1) {
            SidebarNavItem(
                title: "Home",
                icon: "house",
                isSelected: appModel.path.isEmpty,
                identifier: AXIdentifiers.sidebarNavHome
            ) {
                appModel.path.removeAll()
            }

            SidebarNavItem(
                title: "Artists",
                icon: "music.mic",
                isSelected: appModel.path.last == .artists,
                identifier: AXIdentifiers.sidebarNavArtists
            ) {
                appModel.jump(to: .artists)
            }

            SidebarNavItem(
                title: "Search",
                icon: "magnifyingglass",
                isSelected: appModel.path.last == .search,
                identifier: AXIdentifiers.sidebarNavSearch
            ) {
                appModel.jump(to: .search)
            }

            SidebarNavItem(
                title: "Library",
                icon: "books.vertical",
                isSelected: appModel.path.last == .playlists,
                identifier: AXIdentifiers.sidebarNavLibrary
            ) {
                appModel.jump(to: .playlists)
            }

            SidebarNavItem(
                title: "History",
                icon: "clock",
                isSelected: appModel.path.last == .listening,
                identifier: AXIdentifiers.sidebarNavHistory
            ) {
                appModel.jump(to: .listening)
            }

            SidebarNavItem(
                title: "Settings",
                icon: "gearshape",
                isSelected: false,
                identifier: AXIdentifiers.sidebarNavSettings
            ) {
                openSettings()
            }
    }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var favoriteArtistsSection: some View {
        // FAVORITE ARTISTS Section
        Text("FAVORITE ARTISTS")
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(colors.textMuted)
            .padding(.horizontal, 18)
            .padding(.top, 26)
            .padding(.bottom, 8)
            .accessibilityIdentifier(AXIdentifiers.sidebarFavoritesHeader)

        GradientHairline(height: 1, opacity: 0.9)
            .padding(.horizontal, 18)
            .padding(.bottom, 6)

        ScrollView {
            switch sidebarFavoritesState(artists: favoritedArtists, channels: followedChannels, isLoaded: isFavoritesLoaded) {
            case .loading:
                EmptyView()
            case .empty:
                Text("Star artists to pin them here")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textSubtle)
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .lineLimit(2)
            case .artists(let sorted):
                favoritesListContainer {
                    ForEach(sorted, id: \.key) { artist in
                        favoriteArtistRow(artist)
                    }
                }
            case .favorites(let sortedArtists, let sortedChannels):
                favoritesListContainer {
                    ForEach(sortedArtists, id: \.key) { artist in
                        favoriteArtistRow(artist)
                    }
                    ForEach(sortedChannels, id: \.channelId) { channel in
                        favoriteChannelRow(channel)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func favoritesListContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        LazyVStack(alignment: .leading, spacing: 1) {
            content()
        }
        .padding(.horizontal, 8)
        // The list id lives on this contained group, not on the ScrollView: an
        // AXScrollArea also exposes its scroll bars as children, which the
        // no-unfavorited-in-favorites journey counted as unconfirmed rows (#614).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXIdentifiers.sidebarFavoritesList)
    }

    private func favoriteArtistRow(_ artist: ArtistRef) -> some View {
        Button {
            onSelectArtist(artist)
        } label: {
            HStack {
                Text(ArtistAbbreviations.label(for: artist.name))
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                if let showCountStr = formatShowCount(artist.showCount) {
                    Text(showCountStr)
                        .font(.system(size: 12))
                        .foregroundStyle(colors.textMuted)
                }
            }
            .frame(height: 32)
            .padding(.horizontal, 10)
            .background(Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("\(AXIdentifiers.sidebarFavoritesRow).\(artist.backend.rawValue).\(artist.id)")
    }

    private func favoriteChannelRow(_ channel: SidebarFollowedChannel) -> some View {
        Button {
            onSelectChannel(channel)
        } label: {
            HStack(spacing: 8) {
                Text(channel.title)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "play.rectangle")
                    .font(.system(size: 11))
                    .foregroundStyle(colors.textMuted)
            }
            .frame(height: 32)
            .padding(.horizontal, 10)
            .background(Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("\(AXIdentifiers.sidebarFavoritesChannelRow).\(channel.channelId)")
    }

    @ViewBuilder private var syncFooter: some View {
        if let profile = appModel.launchProfile {
            Text("Test profile: \(profile.name)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(colors.accent)
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                .accessibilityIdentifier("\(AXIdentifiers.sidebarProfile).\(profile.name)")
        }

        // SYNC STATUS Footer
        Divider().overlay(colors.divider)

        Button {
            appModel.settingsTab = .sync
            openSettings()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15))
                    .foregroundStyle(colors.accent)

                VStack(alignment: .leading, spacing: 1) {
                    Text(appModel.syncSession.paired ? "Synced with phone" : "Not paired")
                        .font(.system(size: 12))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)

                    if let lastSynced = appModel.syncSession.lastSyncedAt, lastSynced > 0 {
                        Text(relativeTime(lastSynced))
                            .font(.system(size: 11))
                            .foregroundStyle(colors.textMuted)
                    } else {
                        Text("Ready to sync")
                            .font(.system(size: 11))
                            .foregroundStyle(colors.textMuted)
                    }
                }

                Spacer()

                let isPaired = appModel.syncSession.paired
                Circle()
                    .fill(isPaired ? colors.accent : Color.gray.opacity(0.35))
                    .frame(width: 6, height: 6)
                    .shadow(color: isPaired ? colors.accent.opacity(0.9) : Color.clear, radius: 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
    }
        .buttonStyle(.plain)
    }
}

private struct SidebarNavItem: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let identifier: String
    let action: () -> Void

    @Environment(\.ledgerColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? colors.accentTintText : colors.textSubtle)

                Text(title)
                    .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? colors.accentTintText : colors.textSubtle)

                Spacer()
            }
            .frame(height: 34)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
            .background(
                isSelected ? (colors.isDark ? colors.accent.opacity(0.16) : colors.accentTintText.opacity(0.12)) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
