package dev.mike.couchtour

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope

/** Nav route for the cross-artist venue page (#908). `artist` is `{backend}/{id}`. */
internal const val VENUE_ROUTE = "venue?name={name}&location={location}&artist={artist}"

/**
 * Builds the encoded venue route. [artist] is the artist whose venue was tapped: it's searched
 * even when it isn't a favorite. Every value is percent-encoded so a name with spaces, `&` or
 * `/` survives the round trip through the NavHost's query parsing.
 */
internal fun venueRoute(name: String, location: String?, artist: ArtistRef?): String =
    "venue?name=${android.net.Uri.encode(name)}" +
        "&location=${android.net.Uri.encode(location.orEmpty())}" +
        "&artist=${android.net.Uri.encode(artist?.let { "${it.backend.id}/${it.id}" }.orEmpty())}"

/**
 * A venue's identity across artists and backends: lower-cased, punctuation and a leading
 * "the" stripped, whitespace collapsed. Mirrors the macOS venue screen so both platforms
 * group the same rooms. Location is deliberately not part of it (see [pickVenueMatches]).
 */
internal fun normalizeVenueName(name: String): String =
    name.lowercase()
        .replace(Regex("[^\\p{L}\\p{N}\\s]"), "")
        .trim()
        .replace(Regex("\\s+"), " ")
        .removePrefix("the ")
        .trim()

/**
 * The venue-list entries that are "the same venue" as [name]. Location only breaks a tie: when
 * several entries share the normalized name but differ in location, keep those whose location
 * also matches (if any do) — otherwise the name alone decides.
 */
internal fun <T> pickVenueMatches(
    entries: List<T>,
    name: String,
    location: String?,
    nameOf: (T) -> String?,
    locationOf: (T) -> String?,
    otherNamesOf: (T) -> List<String> = { emptyList() },
): List<T> {
    val target = normalizeVenueName(name)
    val byName = entries.filter { entry ->
        nameOf(entry)?.let(::normalizeVenueName) == target ||
            otherNamesOf(entry).any { normalizeVenueName(it) == target }
    }
    if (location.isNullOrBlank()) return byName
    val wantLoc = normalizeVenueName(location)
    if (wantLoc.isEmpty()) return byName
    val byLoc = byName.filter { entry ->
        locationOf(entry)?.let(::normalizeVenueName)?.let { loc ->
            loc.isNotEmpty() && (loc.contains(wantLoc) || wantLoc.contains(loc))
        } == true
    }
    return if (byLoc.isEmpty() && byName.size == 1) emptyList() else byLoc.ifEmpty { byName }
}

data class VenueShowsResult(
    /** Newest first. */
    val shows: List<ShowSummary>,
    /** Artists whose lookup failed — their rows are missing, the rest are intact. */
    val failedArtists: List<ArtistRef>,
)

/** The artists to search: every favorite, plus [tapped] when it isn't one. Phish is always the
 *  phish.in artist (Relisten's separate "phish" copy is dropped, as everywhere else). */
internal fun venueArtists(
    favoriteKeys: Set<String>,
    knownArtists: List<ArtistRef>,
    tapped: ArtistRef?,
): List<ArtistRef> {
    val byKey = (knownArtists + PHISH).associateBy { it.key }
    val favs = favoriteKeys.mapNotNull { key ->
        byKey[key] ?: key.split(":", limit = 2).takeIf { it.size == 2 }?.let { (b, id) ->
            Backend.from(b)?.let { ArtistRef(it, id, id) }
        }
    }.filterNot { it.backend == Backend.RELISTEN && it.id == PHISH.id }
    return (favs + listOfNotNull(tapped)).distinctBy { it.key }
}

private suspend fun showsAtVenue(artist: ArtistRef, name: String, location: String?): List<ShowSummary> =
    when (artist.backend) {
        Backend.PHISHIN -> pickVenueMatches(
            PhishInApi.venues(),
            name,
            location,
            { it.name },
            { it.location },
            { it.otherNames.orEmpty() },
        ).flatMap { v -> PhishInApi.showsForVenue(v.slug).map { it.toShowSummary() } }
        Backend.RELISTEN -> pickVenueMatches(RelistenApi.venues(artist.id), name, location, { it.name }, { it.location })
            .flatMap { v -> RelistenApi.venue(artist.id, v.uuid).toShowSummaries(artist) }
        Backend.YOUTUBE -> emptyList()
    }

/** Fans out one lookup per artist concurrently and merges them newest-first. A failing artist
 *  is reported in [VenueShowsResult.failedArtists] instead of failing the whole load. */
suspend fun loadVenueShows(name: String, location: String?, artists: List<ArtistRef>): VenueShowsResult =
    coroutineScope {
        val results = artists.map { artist ->
            async {
                artist to try {
                    Result.success(showsAtVenue(artist, name, location))
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Result.failure(e)
                }
            }
        }.awaitAll()
        VenueShowsResult(
            shows = results.flatMap { it.second.getOrDefault(emptyList()) }
                .sortedWith(compareByDescending<ShowSummary> { it.date }.thenBy { it.artist.name }),
            failedArtists = results.filter { it.second.isFailure }.map { it.first },
        )
    }
