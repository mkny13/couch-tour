package dev.mike.couchtour

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController

/**
 * Shows by the user's favorite artists at one venue (#908). [artist] is `{backend}/{id}` of the
 * artist whose venue was tapped; it's searched even if not a favorite.
 */
@Composable
fun VenueScreen(name: String, location: String, artist: String, nav: NavHostController) {
    val loaded = loadOnce(listOf(name, location, artist)) {
        val (backendId, artistId) = artist.split("/", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
        val known = runCatching { RelistenCatalogSource.artists() }.getOrDefault(emptyList())
        val tapped = Backend.from(backendId)?.takeIf { artistId.isNotEmpty() }?.let { b ->
            (known + PHISH).firstOrNull { it.backend == b && it.id == artistId } ?: ArtistRef(b, artistId, artistId)
        }
        loadVenueShows(name, location, venueArtists(Favorites.keys.value, known, tapped))
    }
    Column(Modifier.fillMaxSize().testTag(A11yTags.VENUE_SCREEN)) {
        Header(name.ifBlank { "Venue" }, nav)
        Loaded(loaded.value) { result ->
            LazyColumn {
                if (location.isNotBlank()) item {
                    Text(
                        location,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                    )
                }
                if (result.failedArtists.isNotEmpty()) item {
                    Text(
                        "Couldn't load shows for ${result.failedArtists.joinToString { it.name }}.",
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.padding(16.dp).testTag(A11yTags.VENUE_PARTIAL_NOTE),
                    )
                }
                if (result.shows.isEmpty() && result.failedArtists.isEmpty()) item {
                    Text(
                        "No shows by your favorite artists at this venue.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(16.dp).testTag(A11yTags.VENUE_EMPTY),
                    )
                }
                items(result.shows, key = { "${it.artist.key}/${it.date}" }) { show ->
                    RowItem(
                        title = show.date,
                        subtitle = listOfNotNull(show.artist.name, show.location?.takeIf { it.isNotBlank() })
                            .joinToString(" · "),
                        artUrl = show.artUrl,
                        show = show,
                        modifier = Modifier.testTag(A11yTags.venueRow(show.artist.key, show.date)),
                        onClick = { nav.navigate("recording/${show.artist.backend.id}/${show.artist.id}/${show.date}") },
                    )
                }
            }
        }
    }
}
