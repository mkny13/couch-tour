package dev.mike.couchtour

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController

/**
 * A show date, artist or venue that navigates to its own screen (#910). Its click is consumed
 * here, so inside a tappable row the rest of the row keeps the row's action.
 *
 * [minTouchHeight] pads the hit area up to 48dp tall where the row has the room; dense rows
 * pass a smaller value rather than grow.
 */
@Composable
fun EntityLink(
    text: String,
    onClick: () -> Unit,
    color: Color,
    fontSize: TextUnit,
    tag: String,
    modifier: Modifier = Modifier,
    fontWeight: FontWeight? = null,
    underline: Boolean = false,
    maxLines: Int = Int.MAX_VALUE,
    minTouchHeight: androidx.compose.ui.unit.Dp = 48.dp,
    lineHeight: TextUnit = TextUnit.Unspecified,
    letterSpacing: TextUnit = TextUnit.Unspecified,
) {
    Text(
        text = text,
        color = color,
        fontSize = fontSize,
        fontWeight = fontWeight,
        lineHeight = lineHeight,
        letterSpacing = letterSpacing,
        maxLines = maxLines,
        overflow = TextOverflow.Ellipsis,
        textDecoration = if (underline) TextDecoration.Underline else null,
        modifier = modifier
            .testTag(tag)
            // Bounded ripple is clickable's default; the min height is the touch target.
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = minTouchHeight),
    )
}

/** Nav route for a show: phish.in by date, Relisten by artist + date. */
internal fun showRouteFor(backend: Backend, artistId: String, date: String): String? = when (backend) {
    Backend.PHISHIN -> "show/$date"
    Backend.RELISTEN -> "recording/relisten/$artistId/$date"
    Backend.YOUTUBE -> null
}

internal fun artistRouteFor(backend: Backend, artistId: String): String =
    "artist/${backend.id}/$artistId"

internal fun NavHostController.openShow(ref: ArtistRef, date: String) {
    showRouteFor(ref.backend, ref.id, date)?.let { navigate(it) }
}

internal fun NavHostController.openArtist(ref: ArtistRef) = navigate(artistRouteFor(ref.backend, ref.id))

internal fun NavHostController.openVenue(name: String, location: String?, ref: ArtistRef?) =
    navigate(venueRoute(name, location, ref))

/** Splits a `"Venue · Location"` subtitle on the last `" · "` into `(venueName, location)`. */
internal fun splitVenueSubtitle(subtitle: String): Pair<String, String?> {
    val sep = " · "
    val idx = subtitle.lastIndexOf(sep)
    if (idx < 0) return subtitle to null
    val name = subtitle.substring(0, idx).trim()
    val location = subtitle.substring(idx + sep.length).trim().ifEmpty { null }
    return name to location
}

/** The artist a show/recording queue belongs to; null for playlists and other non-show queues. */
internal fun artistRefForQueue(queueKey: String, artistName: String): ArtistRef? {
    val ref = parseQueueKey(queueKey) ?: return null
    return when (ref.kind) {
        QueueKind.SHOW -> PHISH
        QueueKind.RECORDING -> parseRecordingId(ref.id)?.let { ArtistRef(Backend.RELISTEN, it.artistSlug, artistName) }
        else -> null
    }
}

/** Nav route for the show behind a show/recording queue key, null for any other kind. */
internal fun isShowQueue(queueKey: String): Boolean =
    parseQueueKey(queueKey)?.kind.let { it == QueueKind.SHOW || it == QueueKind.RECORDING }
