package dev.mike.couchtour

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlin.random.Random

/**
 * The backend-neutral catalog: just enough of a model to browse to a playable track.
 *
 * The app has never had a domain layer — phish.in's `@Serializable` DTOs went straight into
 * the UI, which was right while there was one backend. A second one needs somewhere for the
 * two to meet, on the browse path and now the search path too. Login, likes, and playlists
 * stay on the raw phish.in DTOs, because they are phish.in account features and routing them
 * through an abstraction with one implementation would buy nothing.
 *
 * The mapping lives in pure functions rather than inside the [MusicSource] implementations
 * so it can be tested without a network call (D36).
 */

@Serializable
data class TagRef(
    val name: String,
    val description: String? = null,
    val color: String? = null,
    val priority: Int = 0,
    val notes: String? = null,
)

val SYNTHETIC_TAG_SBD = TagRef(name = "SBD", description = "Soundboard recording", priority = 100)
val SYNTHETIC_TAG_MATRIX = TagRef(name = "Matrix", description = "Matrix recording (SBD + AUD)", priority = 90)
val SYNTHETIC_TAG_FLAC = TagRef(name = "FLAC", description = "Lossless FLAC audio", priority = 80)

fun deriveSyntheticTags(
    isSoundboard: Boolean = false,
    looksLikeMatrix: Boolean = false,
    hasFlac: Boolean = false,
): List<TagRef> {
    val tags = mutableListOf<TagRef>()
    if (isSoundboard) tags.add(SYNTHETIC_TAG_SBD)
    if (looksLikeMatrix) tags.add(SYNTHETIC_TAG_MATRIX)
    if (hasFlac) tags.add(SYNTHETIC_TAG_FLAC)
    return tags
}

fun deriveSyntheticTags(recording: RecordingRef): List<TagRef> =
    deriveSyntheticTags(
        isSoundboard = recording.isSoundboard,
        looksLikeMatrix = recording.looksLikeMatrix,
        hasFlac = recording.hasFlac,
    )

fun Tag.toTagRef() = TagRef(name = name, description = description, color = color, priority = priority, notes = notes)

@Serializable
data class Popularity(
    val momentumScore: Double = 0.0,
    val trendRatio: Double = 0.0,
    val hotScore48h: Double = 0.0,
    val hotScore7d: Double = 0.0,
    val hotScore30d: Double = 0.0,
)

enum class ShowSortMode(val label: String) {
    DATE_ASC("Date (Oldest)"),
    DATE_DESC("Date (Newest)"),
    TOP_RATED("Top Rated"),
    TRENDING_48H("Trending (48h)"),
    HOT_7D("Hot (7d)"),
    POPULAR_30D("Popular (30d)"),
    MOMENTUM("Momentum");
}

fun List<ShowSummary>.sortedByMode(mode: ShowSortMode): List<ShowSummary> = when (mode) {
    ShowSortMode.DATE_ASC -> sortedWith(compareBy({ it.date }, { it.artist.name }))
    ShowSortMode.DATE_DESC -> sortedWith(compareByDescending<ShowSummary> { it.date }.thenBy { it.artist.name })
    ShowSortMode.TOP_RATED -> sortedWith(
        compareByDescending<ShowSummary> { it.rating }
            .thenByDescending { it.date }
    )
    ShowSortMode.TRENDING_48H -> sortedWith(
        compareByDescending<ShowSummary> { it.hotScore48h }
            .thenByDescending { it.momentumScore }
            .thenByDescending { it.rating }
            .thenByDescending { it.date }
    )
    ShowSortMode.HOT_7D -> sortedWith(
        compareByDescending<ShowSummary> { it.hotScore7d }
            .thenByDescending { it.momentumScore }
            .thenByDescending { it.rating }
            .thenByDescending { it.date }
    )
    ShowSortMode.POPULAR_30D -> sortedWith(
        compareByDescending<ShowSummary> { it.hotScore30d }
            .thenByDescending { it.momentumScore }
            .thenByDescending { it.rating }
            .thenByDescending { it.date }
    )
    ShowSortMode.MOMENTUM -> sortedWith(
        compareByDescending<ShowSummary> { it.momentumScore }
            .thenByDescending { it.hotScore48h }
            .thenByDescending { it.rating }
            .thenByDescending { it.date }
    )
}

fun List<ShowSummary>.sortedBy(mode: ShowSortMode): List<ShowSummary> = sortedByMode(mode)

@JvmName("filterShowsByTag")
fun List<ShowSummary>.filterByTag(tagName: String): List<ShowSummary> =
    if (tagName.isBlank() || tagName.equals("All", ignoreCase = true)) this
    else filter { show -> show.tags.any { it.name.equals(tagName, ignoreCase = true) } }

@JvmName("filterTracksByTag")
fun List<PlayableTrack>.filterByTag(tagName: String): List<PlayableTrack> =
    if (tagName.isBlank() || tagName.equals("All", ignoreCase = true)) this
    else filter { track -> track.tags.any { it.name.equals(tagName, ignoreCase = true) } }

/**
 * Search results' sort control (#91). [RELEVANCE] is the order the backends already returned
 * (exact show first, etc.) — it exists so a sort menu can offer "clear the sort" rather than
 * forcing one of the other three at all times.
 */
enum class SearchSortMode(val label: String) {
    RELEVANCE("Relevance"),
    DATE_DESC("Newest"),
    DATE_ASC("Oldest"),
    MOST_LIKED("Most liked"),
}

@JvmName("sortedShowsForSearch")
fun List<ShowSummary>.sortedByMode(mode: SearchSortMode): List<ShowSummary> = when (mode) {
    SearchSortMode.RELEVANCE -> this
    SearchSortMode.DATE_DESC -> sortedWith(compareByDescending<ShowSummary> { it.date })
    SearchSortMode.DATE_ASC -> sortedWith(compareBy<ShowSummary> { it.date })
    // Relisten shows default likesCount to 0 (see ShowSummary), so they settle after every
    // phish.in hit under this sort with no branch needed for the mixed-backend case.
    SearchSortMode.MOST_LIKED -> sortedWith(
        compareByDescending<ShowSummary> { it.likesCount }.thenByDescending { it.date }
    )
}

@JvmName("sortedTracksForSearch")
fun List<Track>.sortedByMode(mode: SearchSortMode): List<Track> = when (mode) {
    SearchSortMode.RELEVANCE -> this
    SearchSortMode.DATE_DESC -> sortedWith(compareByDescending<Track> { it.showDate.orEmpty() })
    SearchSortMode.DATE_ASC -> sortedWith(compareBy<Track> { it.showDate.orEmpty() })
    SearchSortMode.MOST_LIKED -> sortedWith(
        compareByDescending<Track> { it.likesCount }.thenByDescending { it.showDate.orEmpty() }
    )
}

/** Artist list sort control (#116). */
enum class ArtistSortMode(val label: String) {
    POPULAR("Most shows"),
    ALPHABETICAL("A–Z"),
}

fun List<ArtistRef>.sortedByMode(mode: ArtistSortMode): List<ArtistRef> = when (mode) {
    ArtistSortMode.POPULAR -> sortedByDescending { it.showCount }
    ArtistSortMode.ALPHABETICAL -> sortedBy { it.name.lowercase() }
}

fun List<ArtistRef>.filterByName(query: String): List<ArtistRef> =
    if (query.isBlank()) this
    else filter { it.name.contains(query.trim(), ignoreCase = true) }

/**
 * Search within a playlist (#90). Returns matches paired with their index in the original,
 * unfiltered list — playback (and, for a local playlist, reordering) both operate on that
 * original position, so the index has to survive filtering intact rather than being
 * recomputed from the filtered list's own position.
 */
@JvmName("filterPlaylistEntriesByTitleIndexed")
fun List<PlaylistEntry>.filterByTitleIndexed(query: String): List<IndexedValue<PlaylistEntry>> =
    withIndex().filter { query.isBlank() || it.value.track.title.contains(query.trim(), ignoreCase = true) }

@JvmName("filterLocalPlaylistTracksByTitleIndexed")
fun List<LocalPlaylistTrackEntity>.filterByTitleIndexed(query: String): List<IndexedValue<LocalPlaylistTrackEntity>> =
    withIndex().filter { query.isBlank() || it.value.title.contains(query.trim(), ignoreCase = true) }

@Serializable
enum class Backend(val id: String) {
    PHISHIN("phishin"),
    RELISTEN("relisten"),
    // YouTube (#233): not a tape source — an artist's channel of videos browsed on the
    // artist page. No artist rows of its own ([YouTubeCatalogSource.artists] is empty), so
    // it never appears in the Home/Artists lists or the Auto browse tree.
    YOUTUBE("youtube");

    companion object {
        /** Null for anything unrecognised — these ids travel in nav routes and media IDs. */
        fun from(id: String): Backend? = entries.firstOrNull { it.id == id }
    }
}

@Serializable
data class ArtistRef(
    val backend: Backend,
    /** phish.in has one artist; on Relisten this is the artist's slug, e.g. "grateful-dead". */
    val id: String,
    val name: String,
    val showCount: Int = 0,
    /** Relisten's `features.sets`. False means sources carry one wrapper set named "Set",
     *  so a set-name divider would be a meaningless one. Always true for phish.in. */
    val hasSets: Boolean = true,
    /** Relisten's `features.multiple_sources`. False means there is no tape to switch. */
    val hasMultipleSources: Boolean = false,
) {
    /** Identifies this artist across backends for favoriting (#14) — stable, storable, and
     *  distinct from [name], which two artists on different backends can share (see
     *  [mergeArtists]'s Relisten-Phish dedup). */
    val key: String get() = "${backend.id}:$id"
}

/**
 * A browsable slice of an artist's catalog. On phish.in this is a *period* and may be a range
 * ("1983-1987"), which is why [id] is carried verbatim — `showsForPeriod` needs it back to
 * pick `year_range=` over `year=` (D11). On Relisten it is a year's uuid.
 */
data class PeriodRef(
    val id: String,
    val label: String,
    val showCount: Int = 0,
    val artUrl: String? = null,
)

@Serializable
enum class ExternalReleasePlatform {
    @SerialName("spotify")
    SPOTIFY,
    @SerialName("tidal")
    TIDAL
}

@Serializable
data class ExternalRelease(
    val platform: ExternalReleasePlatform,
    val url: String,
    /** True when this match was produced by the heuristic date+venue algorithm rather than
     *  hand-curated. The UI shows a confidence indicator so users know the match is automated. */
    val isHeuristic: Boolean = false,
)

@Serializable
data class ShowSummary(
    val artist: ArtistRef,
    val date: String,
    val venue: String? = null,
    val location: String? = null,
    val tourName: String? = null,
    val artUrl: String? = null,
    /** Some of the audio is missing. phish.in's `audio_status`; Relisten has no analogue. */
    val partial: Boolean = false,
    val recordingCount: Int = 1,
    /** Relisten's `avg_rating` (0-10), fetched free alongside the rest of a period's shows —
     *  there's no per-show equivalent on phish.in, where popularity means [Show.likesCount]
     *  and is queried server-side instead (see [POPULAR_PERIOD_ID]). */
    val rating: Double = 0.0,
    val popularity: Popularity? = null,
    val tags: List<TagRef> = emptyList(),
    /** phish.in's `Show.likesCount` (#91's search sort) — Relisten has no equivalent and
     *  leaves this at the default 0, which is what lets [SearchSortMode.MOST_LIKED] sort
     *  Relisten hits after every phish.in one without a special-cased branch. */
    val likesCount: Int = 0,
    /** phish.in's numeric show id and `liked_by_user` flag (#431) — what the show-detail
     *  header's Like pill toggles. Relisten has no show-like concept and leaves both at the
     *  defaults, which is how the pill knows to hide itself (`id == 0`). */
    val id: Long = 0,
    val likedByUser: Boolean = false,
    val externalRelease: ExternalRelease? = null,
) {
    /** "McNichols Arena · Denver, CO" */
    val where: String get() = listOfNotNull(venue, location).joinToString(" · ")

    val momentumScore: Double get() = popularity?.momentumScore ?: 0.0
    val hotScore48h: Double get() = popularity?.hotScore48h ?: 0.0
    val hotScore7d: Double get() = popularity?.hotScore7d ?: 0.0
    val hotScore30d: Double get() = popularity?.hotScore30d ?: 0.0
}

/**
 * One tape of one show.
 *
 * This is the concept phish.in doesn't have. Relisten carries around nine recordings of an
 * average Grateful Dead show — different tapers, different lineage, different soundboard or
 * audience provenance — and each splits the music into its own tracks. That last part is why
 * a recording is part of a queue key and not a display detail.
 */
@Serializable
data class RecordingRef(
    val id: String,
    val label: String,
    val isSoundboard: Boolean = false,
    val hasFlac: Boolean = false,
    val rating: Double = 0.0,
    val reviewCount: Int = 0,
    val taper: String? = null,
    val lineage: String? = null,
    val tags: List<TagRef> = emptyList(),
) {
    /**
     * Relisten has no structured "matrix" flag — only [isSoundboard]. Where a matrix mix
     * exists at all, it's folded into free text on [taper] or [lineage] (e.g. "SBD/AUD
     * Matrix"). This is a heuristic substring match on that text, not a guaranteed signal:
     * it can miss a matrix worded some other way, or flag something that mentions "matrix"
     * for an unrelated reason. Treat it as a hint in the UI, not a fact.
     */
    val looksLikeMatrix: Boolean
        get() = listOfNotNull(taper, lineage).any { it.contains("matrix", ignoreCase = true) }
}

@Serializable
data class PlayableTrack(
    val id: String,
    val title: String,
    val setName: String = "",
    val position: Int = 0,
    /** Milliseconds. Relisten reports seconds and is converted on the way in. */
    val durationMs: Long = 0,
    val url: String,
    val waveformUrl: String? = null,
    /** The show this track was played at — the album an external scrobbler reads (D50). */
    val showDate: String? = null,
    val venueName: String? = null,
    val artUrl: String? = null,
    val flacUrl: String? = null,
    val tags: List<TagRef> = emptyList(),
    /** Non-null for Relisten tracks — carries the source identity needed for queue keys
     *  and the loudness-leveling cache key (#265). */
    val recordingId: RecordingId? = null,
    val slug: String? = null,
    /** Per-track performer for external sources whose tracks differ in artist (archive.org
     *  per-file `artist`/`creator`, M3U `Artist - Title`); null = use the queue-level artist (#1081). */
    val artist: String? = null,
)

@Serializable
data class ShowDetail(
    val summary: ShowSummary,
    val recording: RecordingRef? = null,
    val alternates: List<RecordingRef> = emptyList(),
    val tracks: List<PlayableTrack> = emptyList(),
    val externalRelease: ExternalRelease? = null,
) {
    /**
     * Where this queue's progress is stored, or null if it isn't resumable.
     *
     * A phish.in show keys itself exactly as it always has, which is what lets a second
     * backend arrive without a migration. A Relisten show without a chosen tape has no key
     * at all rather than a broken one — recording nothing beats recording a position that
     * parses back to nothing, the same call shuffle makes (D42).
     */
    val queueKey: String?
        get() = when (summary.artist.backend) {
            Backend.PHISHIN -> showQueueKey(summary.date)
            Backend.RELISTEN -> recording?.let {
                recordingQueueKey(summary.artist.id, summary.date, it.id)
            }
            // A YouTube video queues under [youtubeProgressKey] (#234); a YouTube
            // artist never resolves to a [ShowDetail], so nothing here can resume.
            Backend.YOUTUBE -> null
        }
}

// -------------------------------------------------------------------- YouTube (#232)

/**
 * One video from an artist's YouTube channel — the Android twin of the macOS model from
 * #229, kept field-for-field so the two platforms stay comparable.
 *
 * Browse metadata comes from YouTube Data API v3's `search.list`, which carries no duration
 * and no playable URLs. Duration and the direct audio/video stream URLs (#234's toggle
 * needs both) arrive later, from a separate stream-resolution step — see
 * [withStreams] — so they start null here and are filled in on the way to playback.
 */
data class YouTubeVideo(
    val id: String,
    val title: String,
    val channelId: String,
    val thumbnailUrl: String? = null,
    val description: String? = null,
    val publishedAtMs: Long? = null,
    val durationMs: Long? = null,
    val audioStreamUrl: String? = null,
    val videoStreamUrl: String? = null,
)

/**
 * The listening-history key for a video (#234). The `youtube:<videoId>` prefix matches the
 * platform-wide convention for queue keys (`show:`, `playlist:`, `relisten:`) and is the
 * same on macOS, so a video's resume position survives on both — and stays separate from
 * the date-keyed show rows, which the `progress` table stores unmigrated. The prefix
 * literal lives in Queue.kt ([QueueKind.YOUTUBE]'s namespace) so [parseQueueKey] and this
 * builder can never drift apart.
 */
fun youtubeProgressKey(videoId: String) = YOUTUBE_KEY_PREFIX + videoId

/**
 * [YouTubeVideo.withStreams]'s payload: the resolved direct URLs and the video's true
 * duration (which `search.list` never carries). Audio is playable standalone — the
 * background audio-only mode #234 keeps — while video streams are muxed (video+audio),
 * so the toggle between the two never needs to merge separate tracks.
 */
data class ResolvedStreams(
    val audioStreamUrl: String,
    val videoStreamUrl: String,
    val durationMs: Long,
    val title: String? = null,
    val thumbnailUrl: String? = null,
)

fun YouTubeVideo.withStreams(resolved: ResolvedStreams): YouTubeVideo = copy(
    title = title.ifBlank { resolved.title.orEmpty() },
    thumbnailUrl = thumbnailUrl ?: resolved.thumbnailUrl,
    audioStreamUrl = resolved.audioStreamUrl,
    videoStreamUrl = resolved.videoStreamUrl,
    durationMs = resolved.durationMs,
)

interface MusicSource {
    val backend: Backend

    suspend fun artists(): List<ArtistRef>
    suspend fun periods(artist: ArtistRef): List<PeriodRef>
    suspend fun shows(artist: ArtistRef, period: PeriodRef): List<ShowSummary>

    /** [recordingId] null takes the source's own default — the best tape, where there's a choice. */
    suspend fun show(artist: ArtistRef, date: String, recordingId: String? = null): ShowDetail

    /** [term] is at least 3 characters — both APIs return nothing below that. A backend
     *  with nothing to offer returns empty hits rather than throwing. */
    suspend fun search(term: String): SearchHits

    /**
     * An artist channel's YouTube videos for the artist page's YouTube section (#233).
     * Backends that aren't YouTube keep the default — an empty list, which the artist
     * page treats the same as "no channel mapped": the section hides rather than
     * rendering an empty one. YouTube search (#233 out of scope) doesn't go through
     * [search], which stays about tape.
     */
    suspend fun youtubeContent(artist: ArtistRef): List<YouTubeVideo> = emptyList()

    /** The artist's top-rated shows, as ranked by the backend itself (Home's Discover row,
     *  #834). A backend with no ranking returns empty. */
    suspend fun topShows(artist: ArtistRef): List<ShowSummary> = emptyList()
}

/** Shared by MainActivity's screens and PlaybackService's Auto browse tree — one seam, two callers. */
internal fun sourceFor(backend: Backend): MusicSource = when (backend) {
    Backend.PHISHIN -> PhishInSource
    Backend.RELISTEN -> RelistenCatalogSource
    Backend.YOUTUBE -> YouTubeCatalogSource
}

/**
 * Every artist across every backend, for the Home screen's artist list. Phish is pinned
 * first — it is the only artist with an account, likes, and playlists behind it — and the
 * rest sort by how much tape exists (most-recorded first).
 *
 * Relisten separately archives Phish too (its own taper-community collection, slug "phish",
 * a different show count than phish.in's) — so without filtering, "Phish" would appear
 * twice with two different numbers. The pinned phish.in entry wins; Relisten's copy is
 * dropped rather than shown as a second, confusing "Phish".
 *
 * [favorites] (#14, [ArtistRef.key]s) pin their artists to the front of the *rest* of the
 * list, right after Phish rather than ahead of it — Phish's position-1 slot is earned by its
 * special account features, not by being liked, so favoriting never displaces it. Within each
 * group (favorited, then not) the existing show-count-descending order still applies.
 */
internal fun mergeArtists(
    perBackend: Map<Backend, List<ArtistRef>>,
    favorites: Set<String> = emptySet(),
): List<ArtistRef> {
    val groups = groupArtistsForBrowse(perBackend, favorites)
    return listOfNotNull(groups.phish) +
        groups.favorited.sortedByDescending { it.showCount } +
        groups.others.sortedByDescending { it.showCount }
}

/**
 * The same phish-pinned / favorited / everyone-else split [mergeArtists] flattens, kept apart
 * so [ArtistsScreen] can render favorites as their own pinned section (#116) and re-sort or
 * filter each group independently while Phish — whose position-1 slot predates favoriting and
 * isn't earned by being liked, see [mergeArtists]'s doc — stays outside either section.
 */
data class ArtistGroups(
    val phish: ArtistRef?,
    val favorited: List<ArtistRef>,
    val others: List<ArtistRef>,
)

internal fun groupArtistsForBrowse(
    perBackend: Map<Backend, List<ArtistRef>>,
    favorites: Set<String> = emptySet(),
): ArtistGroups {
    val phish = perBackend[Backend.PHISHIN].orEmpty().firstOrNull()
    val rest = perBackend.filterKeys { it != Backend.PHISHIN }.values.flatten()
        .filterNot { it.name.equals(PHISH.name, ignoreCase = true) }
    val (favorited, others) = rest.partition { it.key in favorites }
    return ArtistGroups(phish, favorited, others)
}

/**
 * Fetches Phish (a phish.in constant with its show count summed from `years()`) alongside
 * every Relisten artist. A Relisten outage still leaves Phish browsable; only surfaces an
 * error if *both* backends fail.
 *
 * Returns the raw per-backend map rather than calling [mergeArtists] itself — merging also
 * needs the favorited set, which is a [Favorites]-backed [kotlinx.coroutines.flow.StateFlow]
 * callers recompose on, not something to fetch once and cache alongside the network data.
 */
internal suspend fun loadArtistsByBackend(): Map<Backend, List<ArtistRef>> = coroutineScope {
    // Routed through PhishInSource.periods() (#61) rather than PhishInApi.years() directly,
    // so the Home screen's artist list shares the same cached years fetch ShowsScreen's
    // period picker uses instead of a second, uncached round trip for the same data. The
    // synthetic "Popular" period contributes 0 to the sum, so this totals the same as before.
    val phishDeferred = async { runCatching { PhishInSource.periods(PHISH).sumOf { it.showCount } } }
    val relistenDeferred = async { runCatching { RelistenCatalogSource.artists() } }
    val phishShows = phishDeferred.await()
    val relistenArtists = relistenDeferred.await()
    if (phishShows.isFailure && relistenArtists.isFailure) {
        throw relistenArtists.exceptionOrNull() ?: phishShows.exceptionOrNull()!!
    }
    val phish = PHISH.copy(showCount = phishShows.getOrDefault(0))
    mapOf(
        Backend.PHISHIN to listOf(phish),
        Backend.RELISTEN to relistenArtists.getOrDefault(emptyList()),
    )
}

/**
 * Restricts the "Surprise me" draw to favorited artists, so the result is a show the user has
 * actually expressed interest in rather than any of the ~200+ artist merged catalog (#101,
 * supersedes D157). Falls back to the full merged list when nothing is favorited yet — the
 * only way the button stays usable before a first-run user has starred anything.
 */
internal fun surpriseMeArtists(favorited: List<ArtistRef>, merged: List<ArtistRef>): List<ArtistRef> =
    favorited.ifEmpty { merged }

/**
 * Picks a random show for the Home screen's "Surprise me" button (#20). Neither backend
 * exposes a random-show endpoint, so this walks the same artist → period → show path the
 * browse screens do: a random artist from the merged list, a random period of that artist,
 * then a random show within it — 2-3 sequential calls, same as browsing by hand.
 *
 * [random] and [source] are parameters rather than the real [sourceFor] so the selection is
 * deterministic and network-free in tests. A period with only partial-audio shows falls back
 * to picking among them anyway, rather than costing another round trip to find a period that
 * has a complete one.
 */
suspend fun pickRandomShow(
    artists: List<ArtistRef>,
    random: Random = Random,
    source: (Backend) -> MusicSource = ::sourceFor,
): ShowSummary {
    val artist = artists.random(random)
    val src = source(artist.backend)
    val period = src.periods(artist).random(random)
    val shows = src.shows(artist, period)
    val candidates = shows.filterNot { it.partial }.ifEmpty { shows }
    return candidates.random(random)
}

/** What a song or venue hit resolves to: a named slice of one artist's catalog. */
enum class SliceKind(val heading: String) { SONG("Songs"), VENUE("Venues") }

data class SliceHit(val kind: SliceKind, val artist: ArtistRef, val period: PeriodRef)

/**
 * The merged result of searching every backend. Kept flat (not grouped by artist) so
 * [SearchResultsList] can render one section per type, matching the phish.in-only layout it
 * already had; [artistsPresent] and [filteredTo] are what let the UI narrow to one artist
 * without a second fetch.
 */
data class SearchHits(
    val artists: List<ArtistRef> = emptyList(),
    val shows: List<ShowSummary> = emptyList(),
    val slices: List<SliceHit> = emptyList(),
    /** phish.in only, raw DTOs on purpose: playing a hit queues its whole show
     *  (PlayerViewModel.playTrack) and the row carries a like button — both account
     *  features with no Relisten analogue. */
    val tracks: List<Track> = emptyList(),
    val playlists: List<Playlist> = emptyList(),
    /** Backends whose search failed, so partial results can say so instead of reading as
     *  "nothing matched". */
    val failed: Set<Backend> = emptySet(),
) {
    val isEmpty: Boolean
        get() = artists.isEmpty() && shows.isEmpty() && slices.isEmpty() &&
            tracks.isEmpty() && playlists.isEmpty()

    operator fun plus(other: SearchHits) = SearchHits(
        artists = artists + other.artists,
        shows = shows + other.shows,
        slices = slices + other.slices,
        tracks = tracks + other.tracks,
        playlists = playlists + other.playlists,
        failed = failed + other.failed,
    )

    /** The chip row's contents — every backend+artist that produced at least one hit. */
    val artistsPresent: List<ArtistRef>
        get() = (artists + shows.map { it.artist } + slices.map { it.artist } +
            tracks.map { PHISH } + playlists.map { PHISH })
            .distinctBy { it.backend to it.id }

    /** Narrows to one artist's hits, or returns everything for a null [key]. phish.in's
     *  tracks and playlists are Phish's alone, so they drop out for any other artist. */
    fun filteredTo(key: ArtistRef?): SearchHits {
        if (key == null) return this
        return SearchHits(
            artists = artists.filter { it.backend == key.backend && it.id == key.id },
            shows = shows.filter { it.artist.backend == key.backend && it.artist.id == key.id },
            slices = slices.filter { it.artist.backend == key.backend && it.artist.id == key.id },
            tracks = if (key.backend == Backend.PHISHIN && key.id == PHISH.id) tracks else emptyList(),
            playlists = if (key.backend == Backend.PHISHIN && key.id == PHISH.id) playlists else emptyList(),
            failed = failed,
        )
    }
}

/** Fans out a search across every backend; one backend's failure doesn't cost the rest. */
suspend fun searchAll(term: String): SearchHits = coroutineScope {
    Backend.entries
        .map { b ->
            async {
                runCatching { sourceFor(b).search(term) }.getOrElse { SearchHits(failed = setOf(b)) }
            }
        }
        .awaitAll()
        .fold(SearchHits()) { acc, hits -> acc + hits }
}

// ------------------------------------------------------------------- phish.in

/** phish.in is a single-artist archive, so its artist is a constant rather than a fetch. */
val PHISH = ArtistRef(Backend.PHISHIN, "phish", "Phish")

/**
 * A synthetic [PeriodRef.id], not a real year — [PhishInSource.periods] prepends it so
 * "Popular" (#21) rides the same periods()/shows() seam MainActivity and Android Auto's
 * browse tree already consume, rather than a one-off screen bolted on beside it. "Popular"
 * sorts ahead of every numeric year label when a caller orders periods by label descending
 * (`'P' > '9'`), so no separate pinning logic is needed to keep it first.
 */
const val POPULAR_PERIOD_ID = "popular"
const val POPULAR_PERIOD_LABEL = "Popular"
/** What every UI shows in place of a show count for [POPULAR_PERIOD_ID] — it has none of
 *  its own, unlike a real year (MainActivity.kt's `ArtistScreen`, PlaybackService.kt's
 *  `yearsChildren`/`artistPeriodsChildren` all render this rather than "0 shows"). */
const val POPULAR_PERIOD_SUBTITLE = "Top rated by likes"

/**
 * Adapts the existing [PhishInApi] to the seam. Deliberately thin: it reuses the client
 * untouched, including the period/year-range branch and the audio filtering, so nothing
 * about the Phish path changes and none of the existing tests move.
 */
object PhishInSource : MusicSource {
    override val backend = Backend.PHISHIN

    // Periods, shows, and show detail (#61) — O4's deliberate scope cut on everything below
    // the artist list, which needed no cache of its own here since phish.in's "artist list"
    // is the [PHISH] constant. [periodsCache] only ever holds the one key below; a TtlCache
    // is still the right shape for it so [resetCache] and the TTL logic aren't duplicated.
    private const val PERIODS_KEY = "phish"
    internal val periodsCache = TtlCache<String, List<PeriodRef>>(CATALOG_CACHE_TTL_MS, maxEntries = 1)
    internal val showsCache = TtlCache<String, List<ShowSummary>>(CATALOG_CACHE_TTL_MS, maxEntries = 60)
    internal val showDetailCache = TtlCache<String, ShowDetail>(CATALOG_CACHE_TTL_MS, maxEntries = 200)

    override suspend fun artists() = listOf(PHISH)

    override suspend fun periods(artist: ArtistRef): List<PeriodRef> =
        periodsCache.get(PERIODS_KEY)
            ?: (listOf(PeriodRef(POPULAR_PERIOD_ID, POPULAR_PERIOD_LABEL)) + PhishInApi.years().map { it.toPeriodRef() })
                .also { periodsCache.put(PERIODS_KEY, it) }

    override suspend fun shows(artist: ArtistRef, period: PeriodRef): List<ShowSummary> {
        showsCache.get(period.id)?.let { return it }
        val shows = if (period.id == POPULAR_PERIOD_ID) PhishInApi.popularShows().map { it.toShowSummary() }
            else PhishInApi.showsForPeriod(period.id).map { it.toShowSummary() }
        showsCache.put(period.id, shows)
        return shows
    }

    override suspend fun show(artist: ArtistRef, date: String, recordingId: String?): ShowDetail {
        showDetailCache.get(date)?.let { return it }
        return PhishInApi.show(date).toShowDetail().also { showDetailCache.put(date, it) }
    }

    override suspend fun search(term: String) = PhishInApi.search(term).toSearchHits()

    override suspend fun topShows(artist: ArtistRef): List<ShowSummary> =
        shows(artist, PeriodRef(POPULAR_PERIOD_ID, POPULAR_PERIOD_LABEL))

    /** Test-only hook: clears every cache above in one call, the way [RelistenCatalogSource] does. */
    internal fun resetCache() {
        periodsCache.clear()
        showsCache.clear()
        showDetailCache.clear()
    }
}

internal fun Period.toPeriodRef() =
    PeriodRef(id = period, label = period, showCount = showsWithAudioCount, artUrl = coverArtUrls?.medium)

internal fun Show.toShowSummary() = ShowSummary(
    artist = PHISH,
    date = date,
    venue = venueName,
    location = location,
    tourName = tourName,
    artUrl = albumCoverUrl ?: coverArtUrls?.medium,
    partial = audioStatus == "partial",
    recordingCount = 1,
    tags = tags.map { it.toTagRef() },
    likesCount = likesCount,
    id = id,
    likedByUser = likedByUser,
    externalRelease = CuratedMatches.match(Backend.PHISHIN, PHISH.id, date) ?: if (externalReleasePlatform != null && externalReleaseUrl != null) {
        runCatching {
            ExternalRelease(
                platform = ExternalReleasePlatform.valueOf(externalReleasePlatform!!.uppercase()),
                url = externalReleaseUrl!!
            )
        }.getOrNull()
    } else {
        HeuristicMatches.match(Backend.PHISHIN, PHISH.id, date)
    },
)

internal fun Show.toShowDetail(): ShowDetail {
    val summary = toShowSummary()
    return ShowDetail(
        summary = summary,
        // Filtering here is what keeps the UI and the queue builder agreeing on what index
        // 4 means (D12) — they both read this list rather than filtering separately.
        tracks = tracks.filter { it.playable }.map { it.toPlayableTrack(summary.artUrl) },
        externalRelease = summary.externalRelease,
    )
}

internal fun SearchResults.toSearchHits() = SearchHits(
    shows = shows.map { it.toShowSummary() },
    tracks = tracks,
    playlists = playlists,
)

internal fun Track.toPlayableTrack(showArt: String?) = PlayableTrack(
    id = id.toString(),
    title = title,
    setName = setName,
    position = position,
    // Already milliseconds. Relisten's are seconds — see RelistenTrack.toPlayableTrack.
    durationMs = duration,
    url = mp3Url.orEmpty(),
    waveformUrl = waveformImageUrl,
    showDate = showDate,
    venueName = venueName,
    artUrl = showAlbumCoverUrl ?: showArt,
    tags = tags.map { it.toTagRef() },
    slug = slug,
)

// -------------------------------------------------------------------- sharing

/**
 * The public web page for a show — what a share sheet should link to so a recipient without
 * the app can still open it. A function of [Backend] rather than a field on [ShowSummary],
 * matching this file's existing backend-dispatch pattern (D36): it's a derivation of data
 * the model already carries, not new data of its own.
 *
 * Both URLs confirmed live (#19): phish.in's `/<date>` returns its own `og:url` matching
 * exactly; Relisten's `/<artist-slug>/<year>/<month>/<day>` renders that show's own `<title>`
 * and tracks, while an unknown artist or date 404s with a real "404 - Page Not Found" page.
 */
fun showShareUrl(artist: ArtistRef, date: String): String = when (artist.backend) {
    Backend.PHISHIN -> "https://phish.in/$date"
    Backend.RELISTEN -> "https://relisten.net/${artist.id}/${date.replace('-', '/')}"
    // YouTube has no per-show page; the channel is the closest real destination a
    // YouTube-backend share can point at (the artist id *is* the channel id).
    Backend.YOUTUBE -> "https://www.youtube.com/channel/${artist.id}"
}

/**
 * The public web page for one track, or null when the backend doesn't have one — callers
 * fall back to [showShareUrl] rather than share a broken link.
 *
 * phish.in publishes one per track, `/<date>/<track-slug>` (confirmed live: its own `og:url`
 * and `og:title` echo the slug back, and an unrecognised slug falls back to the show's own
 * title rather than 404ing — so the page is real and slug-validated, not decorative).
 * Relisten has no equivalent: unlike phish.in, `/<artist>/<date>/<source-uuid>` 404s live,
 * the same as any other unknown Relisten route — there's nothing to link to.
 */
fun trackShareUrl(artist: ArtistRef, date: String, trackSlug: String?): String? = when (artist.backend) {
    Backend.PHISHIN -> trackSlug?.let { "https://phish.in/$date/$it" }
    Backend.RELISTEN -> null
    Backend.YOUTUBE -> null
}
