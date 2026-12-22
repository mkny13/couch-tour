package dev.mike.couchtour

/**
 * External sources (archive.org items, .m3u playlists) carry everything in one free-text title,
 * e.g. "Last Christmas - Pee Wee Ellis - 2013-12-xx - Germany". Splitting it lets the list show
 * the song first and the gig details underneath instead of one hard-to-scan line (#966).
 */
internal data class TitleParts(val song: String, val artist: String, val date: String, val venue: String)

/** "2013-12-15", "2013-12-xx", "1990-xx-xx": archive.org compilers mark unknown parts with x. */
private val DATE_RE = Regex("""\d{4}-(\d{2}|xx)-(\d{2}|xx)""", RegexOption.IGNORE_CASE)

/**
 * Two shapes are recognized, told apart by where the date sits:
 * "Song - Artist - Date[ - Venue]" (compilations) and "Artist - Date - Song" (single-show rips).
 * Anything else returns null and is shown as-is.
 */
internal fun parseTitleParts(title: String): TitleParts? {
    val parts = title.split(" - ").map { it.trim() }
    val di = parts.indexOfFirst { DATE_RE.matches(it) }
    return when {
        di >= 2 -> TitleParts(
            song = parts.take(di - 1).joinToString(" - "),
            artist = parts[di - 1],
            date = parts[di],
            venue = parts.drop(di + 1).joinToString(" - "),
        )
        di == 1 && parts.size >= 3 -> TitleParts(
            song = parts.drop(2).joinToString(" - "),
            artist = parts[0],
            date = parts[1],
            venue = "",
        )
        else -> null
    }?.takeIf { it.song.isNotEmpty() && it.artist.isNotEmpty() }
}

/** The title to show for a playing track: just the song when an external title carries the whole gig. */
internal fun displayTrackTitle(title: String, queueKey: String?): String =
    if (isExternalQueueKey(queueKey)) parseTitleParts(title)?.song ?: title else title

/**
 * The common `#EXTINF` convention "Artist - Title" as (artist, title) (#1081). Only exactly two
 * parts split, and never when either is a date, so #966's date-bearing titles stay whole.
 */
internal fun splitArtistTitle(label: String): Pair<String, String>? {
    val parts = label.split(" - ").map { it.trim() }
    if (parts.size != 2 || parts.any { it.isEmpty() || DATE_RE.containsMatchIn(it) }) return null
    return parts[0] to parts[1]
}

internal sealed interface ExternalLayout {
    /** Titles don't follow a recognized shape: show them as they are. */
    data object Plain : ExternalLayout

    /** Tracks from many gigs: each row carries its own artist, date and venue. */
    data class Compilation(val parts: List<TitleParts?>) : ExternalLayout

    /** Every track is from one gig: say it once in the header, rows show just the song. */
    data class SingleShow(val artist: String, val date: String, val venue: String, val parts: List<TitleParts?>) : ExternalLayout
}

/**
 * A stray intro or tuning file shouldn't throw a whole compilation back to raw titles, so most
 * (not all) titles have to parse; the ones that don't are shown raw.
 */
internal fun classifyExternalTitles(titles: List<String>): ExternalLayout {
    val parts = titles.map(::parseTitleParts)
    val parsed = parts.filterNotNull()
    if (parsed.isEmpty() || parsed.size * 5 < titles.size * 4) return ExternalLayout.Plain
    val gigs = parsed.map { it.artist.lowercase() to it.date.lowercase() }.toSet()
    if (gigs.size > 1) return ExternalLayout.Compilation(parts)
    val venue = parsed.map { it.venue }.distinct().singleOrNull().orEmpty()
    return ExternalLayout.SingleShow(parsed[0].artist, parsed[0].date, venue, parts)
}
