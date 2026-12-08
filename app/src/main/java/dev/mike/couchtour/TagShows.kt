package dev.mike.couchtour

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal const val TAG_ROUTE = "tag/{slug}"
internal const val TAGS_ROUTE = "tags"

internal fun tagRoute(slug: String): String = "tag/${android.net.Uri.encode(slug)}"

data class PagedResult<T>(
    val items: List<T>,
    val currentPage: Int,
    val totalPages: Int,
) {
    val hasMore: Boolean get() = currentPage < totalPages
}

/**
 * Session-cached catalog of phish.in tags (#987). Tag objects nested inside show/track payloads
 * carry `name` without `slug`, so this maps `name` (case-insensitively) to `slug`. Any tag
 * that does not resolve (Relisten shows, synthetic badges, or a failed `/tags` fetch) stays
 * plain text.
 */
object TagCatalog {
    private val mutex = Mutex()
    private val _tags = MutableStateFlow<List<TagInfo>>(emptyList())
    val tags: StateFlow<List<TagInfo>> = _tags.asStateFlow()

    @Volatile
    private var loaded = false

    @Volatile
    private var slugByLowerName: Map<String, String> = emptyMap()

    suspend fun ensureLoaded() {
        if (loaded) return
        mutex.withLock {
            if (loaded) return
            try {
                val all = mutableListOf<TagInfo>()
                val first = PhishInApi.tags(page = 1, perPage = 100)
                all += first.tags
                for (p in 2..first.totalPages) {
                    all += PhishInApi.tags(page = p, perPage = 100).tags
                }
                _tags.value = all
                slugByLowerName = all.associate { it.name.lowercase() to it.slug }
                loaded = true
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Failed /tags fetch leaves cache empty; tags stay non-tappable.
            }
        }
    }

    fun resolveTagSlug(name: String): String? = slugByLowerName[name.lowercase()]

    fun resolveTagSlug(name: String, tags: List<TagInfo>): String? =
        tags.firstOrNull { it.name.equals(name, ignoreCase = true) }?.slug

    fun findBySlug(slug: String): TagInfo? = _tags.value.firstOrNull { it.slug == slug }

    internal fun resetCache() {
        loaded = false
        slugByLowerName = emptyMap()
        _tags.value = emptyList()
    }
}

suspend fun loadTagShows(slug: String, page: Int = 1, perPage: Int = 50): PagedResult<ShowSummary> {
    val resp = PhishInApi.showsForTag(slug, page = page, perPage = perPage)
    return PagedResult(
        items = resp.shows.map { it.toShowSummary() },
        currentPage = resp.currentPage,
        totalPages = resp.totalPages,
    )
}

suspend fun loadTagTracks(slug: String, page: Int = 1, perPage: Int = 50): PagedResult<Track> {
    val resp = PhishInApi.tracksForTag(slug, page = page, perPage = perPage)
    return PagedResult(
        items = resp.tracks,
        currentPage = resp.currentPage,
        totalPages = resp.totalPages,
    )
}
