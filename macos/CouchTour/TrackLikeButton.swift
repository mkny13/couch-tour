import CouchTourKit
import SwiftUI

/// Likes for a track row (#58): phish.in's account-gated, server-side like (with a public
/// count) for `.phishin` tracks, Relisten's local-only `LikedTracks` heart (no count, no auth
/// check) for `.relisten` ones — port of Android's `LikeButton`/`LikeTrackButton` split, folded
/// into one view since this app already unified both backends' rows into one `TrackRow`.
struct TrackLikeButton: View {
    let backend: Backend
    let trackID: String
    let likesCount: Int
    let likedByUser: Bool
    /// Display metadata persisted when a Relisten or external track is liked, so the Library can
    /// list and play/open it (#539, #974). Unused for phish.in, whose likes live on the account.
    let record: LikedTrackRecord?
    /// Canonical like key override for external tracks (`archive:<id>/<file>` or `m3u:<hash>/<idx>`).
    let likeKey: String?

    @EnvironmentObject private var session: PhishInSession
    @EnvironmentObject private var likedTracks: LikedTracks

    @State private var liked: Bool
    @State private var count: Int

    init(
        backend: Backend,
        trackID: String,
        likesCount: Int,
        likedByUser: Bool,
        record: LikedTrackRecord? = nil,
        likeKey: String? = nil
    ) {
        self.backend = backend
        self.trackID = trackID
        self.likesCount = likesCount
        self.likedByUser = likedByUser
        self.record = record
        self.likeKey = likeKey
        _liked = State(initialValue: likedByUser)
        _count = State(initialValue: likesCount)
    }

    static func playerRecord(
        show: ShowSummary,
        track: PlayableTrack,
        queueKey: String?,
        recordingId: String?,
        externalSources: ExternalSourcesStore
    ) -> (likeKey: String?, record: LikedTrackRecord) {
        if let qKey = queueKey,
           isExternalSourceQueueKey(qKey),
           let extKey = externalLikeKey(queueKey: qKey, track: track) {
            let isM3u = qKey.hasPrefix("m3u:")
            let sourceUrl = isM3u ? externalSources.record(queueKey: qKey)?.value : nil
            let record = LikedTrackRecord(
                trackId: extKey,
                backend: isM3u ? "m3u" : "archive",
                showDate: "",
                artistSlug: nil,
                recordingId: nil,
                title: track.title,
                durationMs: track.durationMs,
                venueName: nil,
                artUrl: track.artURL,
                streamUrl: track.url,
                sourceUrl: sourceUrl,
                sourceTitle: show.artist.name
            )
            return (extKey, record)
        }
        let record = LikedTrackRecord(
            trackId: track.id,
            backend: Backend.relisten.rawValue,
            showDate: show.date,
            artistSlug: show.artist.id,
            recordingId: recordingId,
            title: track.title,
            durationMs: track.durationMs,
            venueName: show.where_,
            artUrl: track.artURL
        )
        return (nil, record)
    }

    var body: some View {
        if let likeKey {
            let isLiked = likedTracks.ids.contains(likeKey)
            Button {
                if var record {
                    record.likedAt = Int64(Date().timeIntervalSince1970 * 1000)
                    likedTracks.toggle(likeKey, record: record)
                } else {
                    likedTracks.toggle(likeKey)
                }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .foregroundStyle(isLiked ? .pink : .secondary)
            }
            .buttonStyle(.plain)
        } else {
            switch backend {
            case .relisten:
                let isLiked = likedTracks.ids.contains(trackID)
                Button {
                    if var record {
                        record.likedAt = Int64(Date().timeIntervalSince1970 * 1000)
                        likedTracks.toggle(record)
                    } else {
                        likedTracks.toggle(trackID)
                    }
                } label: {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(isLiked ? .pink : .secondary)
                }
                .buttonStyle(.plain)

            case .phishin:
                // Signed out it still shows the public count, but tapping is inert — matches
                // Android's Session.username gate.
                let signedIn = session.username != nil
                Button {
                    toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: liked ? "heart.fill" : "heart")
                            .foregroundStyle(liked ? .pink : .secondary)
                        if count > 0 {
                            Text("\(count)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!signedIn)
            }
        }
    }

    private func toggle() {
        guard let id = Int64(trackID) else { return }
        let wasLiked = liked
        liked.toggle()
        count += liked ? 1 : -1
        Task {
            do {
                if wasLiked {
                    try await PhishInAPI.unlike(.track, id)
                } else {
                    try await PhishInAPI.like(.track, id)
                }
            } catch {
                liked = wasLiked
                count += wasLiked ? 1 : -1
            }
        }
    }
}
