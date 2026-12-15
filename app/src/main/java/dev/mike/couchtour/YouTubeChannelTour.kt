package dev.mike.couchtour

import kotlinx.serialization.Serializable

/**
 * Pure tour-progress math for a YouTube channel (#1109, D389).
 * Callers cap the uploads window to [MAX_CHANNEL_TOUR_VIDEOS]; these functions stay pure.
 */
const val MAX_CHANNEL_TOUR_VIDEOS = 500

private const val PLAYLIST_SCOPE_PREFIX = "playlist:"

@Serializable
data class ChannelVideo(
    val videoId: String,
    val title: String,
    val publishedAtMs: Long? = null,
    val position: Int = 0,
)

sealed interface ChannelTourScope {
    data object Uploads : ChannelTourScope
    data class Playlist(val playlistId: String) : ChannelTourScope
}

/**
 * Orders the active tour scope:
 * - [playlist] == null: [uploads] sorted oldest-first by [ChannelVideo.publishedAtMs], null dates last,
 *   ties broken by [ChannelVideo.videoId].
 * - [playlist] != null: the playlist's own videos in [ChannelVideo.position] order.
 */
fun tourScopeVideos(
    uploads: List<ChannelVideo>,
    playlist: List<ChannelVideo>? = null,
): List<ChannelVideo> =
    if (playlist != null) {
        playlist.sortedBy { it.position }
    } else {
        uploads.sortedWith(
            compareBy<ChannelVideo>(
                { it.publishedAtMs == null },
                { it.publishedAtMs ?: Long.MAX_VALUE },
                { it.videoId },
            )
        )
    }

/**
 * Returns `(heard, total)` for [scope] against [finishedKeys] (using `youtube:<videoId>` keys).
 */
fun heardCount(scope: List<ChannelVideo>, finishedKeys: Set<String>): Pair<Int, Int> {
    val heard = scope.count { "youtube:${it.videoId}" in finishedKeys }
    return heard to scope.size
}

/**
 * First video in [scope] (in scope order) whose `youtube:<videoId>` key is not in [finishedKeys].
 */
fun nextUnheard(scope: List<ChannelVideo>, finishedKeys: Set<String>): ChannelVideo? =
    scope.firstOrNull { "youtube:${it.videoId}" !in finishedKeys }

/**
 * Encodes [scope] for [ArtistTourPreferenceEntity.tourName]: `"playlist:<id>"` for a valid playlist
 * scope, or `null` for [ChannelTourScope.Uploads] (and invalid playlist ids).
 */
fun encodeChannelScopePreference(scope: ChannelTourScope): String? = when (scope) {
    ChannelTourScope.Uploads -> null
    is ChannelTourScope.Playlist ->
        scope.playlistId.takeIf(::isValidYouTubePlaylistId)?.let { "$PLAYLIST_SCOPE_PREFIX$it" }
}

/**
 * Decodes [tourName] from [ArtistTourPreferenceEntity.tourName]; `null` or invalid values fall back
 * to [ChannelTourScope.Uploads].
 */
fun decodeChannelScopePreference(tourName: String?): ChannelTourScope {
    if (tourName == null || !tourName.startsWith(PLAYLIST_SCOPE_PREFIX)) return ChannelTourScope.Uploads
    val playlistId = tourName.removePrefix(PLAYLIST_SCOPE_PREFIX)
    return if (isValidYouTubePlaylistId(playlistId)) {
        ChannelTourScope.Playlist(playlistId)
    } else {
        ChannelTourScope.Uploads
    }
}

fun decodeChannelScopePreference(preference: ArtistTourPreferenceEntity?): ChannelTourScope =
    decodeChannelScopePreference(preference?.tourName)
