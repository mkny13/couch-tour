package dev.mike.couchtour

import android.content.Context
import android.net.Uri
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.schabi.newpipe.extractor.InfoItem
import org.schabi.newpipe.extractor.ServiceList
import org.schabi.newpipe.extractor.channel.tabs.ChannelTabInfo
import org.schabi.newpipe.extractor.channel.tabs.ChannelTabs
import org.schabi.newpipe.extractor.exceptions.ContentNotAvailableException
import org.schabi.newpipe.extractor.playlist.PlaylistInfo
import org.schabi.newpipe.extractor.playlist.PlaylistInfoItem
import org.schabi.newpipe.extractor.stream.StreamInfoItem
import java.io.File
import java.security.MessageDigest
import org.schabi.newpipe.extractor.channel.ChannelInfo as NewPipeChannelInfo

internal const val CHANNEL_CACHE_TTL_MS = 6L * 60 * 60 * 1000
internal const val YOUTUBE_CHANNEL_ROUTE = "youtubeChannel/{locator}"

@Serializable
data class ChannelInfo(
    val channelId: String,
    val name: String,
    val avatarUrl: String? = null,
)

@Serializable
data class ChannelPlaylist(
    val id: String,
    val title: String,
    val count: Int,
)

class ChannelNotFoundException(
    message: String = "Couldn't find that channel",
    cause: Throwable? = null,
) : Exception(message, cause)

class ChannelExtractionException(
    message: String = "Couldn't load this channel. Check your connection and try again.",
    cause: Throwable? = null,
) : Exception(message, cause)

interface ChannelExtractorPort {
    suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo
    suspend fun uploads(channelId: String, max: Int = MAX_CHANNEL_TOUR_VIDEOS): List<ChannelVideo>
    suspend fun playlists(channelId: String): List<ChannelPlaylist>
    suspend fun playlistVideos(playlistId: String, max: Int = MAX_CHANNEL_TOUR_VIDEOS): List<ChannelVideo>
}

internal fun channelUrl(locator: YouTubeChannelLocator): String = when (locator) {
    is YouTubeChannelLocator.ChannelId -> "https://www.youtube.com/channel/${locator.id}"
    is YouTubeChannelLocator.Handle -> "https://www.youtube.com/@${locator.name}"
    is YouTubeChannelLocator.Custom -> "https://www.youtube.com/c/${locator.name}"
    is YouTubeChannelLocator.User -> "https://www.youtube.com/user/${locator.name}"
}

internal fun encodeChannelLocator(locator: YouTubeChannelLocator): String = when (locator) {
    is YouTubeChannelLocator.ChannelId -> "channel:${locator.id}"
    is YouTubeChannelLocator.Handle -> "handle:${locator.name}"
    is YouTubeChannelLocator.Custom -> "custom:${locator.name}"
    is YouTubeChannelLocator.User -> "user:${locator.name}"
}

internal fun decodeChannelLocator(raw: String?): YouTubeChannelLocator? {
    if (raw.isNullOrBlank()) return null
    val idx = raw.indexOf(':')
    if (idx <= 0) return null
    val kind = raw.substring(0, idx)
    val value = raw.substring(idx + 1)
    if (value.isBlank()) return null
    return when (kind) {
        "channel" -> value.takeIf(::isValidYouTubeChannelId)?.let { YouTubeChannelLocator.ChannelId(it) }
        "handle" -> YouTubeChannelLocator.Handle(value)
        "custom" -> YouTubeChannelLocator.Custom(value)
        "user" -> YouTubeChannelLocator.User(value)
        else -> null
    }
}

internal fun youtubeChannelRoute(locator: YouTubeChannelLocator): String =
    "youtubeChannel/${Uri.encode(encodeChannelLocator(locator))}"

internal fun channelErrorMessage(error: Throwable?): String = when (error) {
    is ChannelNotFoundException -> error.message?.takeIf { it.isNotBlank() } ?: "Couldn't find that channel"
    else -> "Couldn't load this channel. Check your connection and try again."
}

object NewPipeChannelExtractor : ChannelExtractorPort {
    override suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo = withContext(Dispatchers.IO) {
        NewPipeStreamResolver.ensureInit()
        val url = channelUrl(locator)
        val info = try {
            NewPipeChannelInfo.getInfo(ServiceList.YouTube, url)
        } catch (e: ContentNotAvailableException) {
            throw ChannelNotFoundException("Couldn't find that channel", e)
        } catch (e: Exception) {
            val msg = e.message.orEmpty().lowercase()
            if ("not found" in msg || "404" in msg || "does not exist" in msg) {
                throw ChannelNotFoundException("Couldn't find that channel", e)
            }
            throw ChannelExtractionException("Couldn't load channel: ${e.message}", e)
        }
        val avatarUrl = info.avatars.maxByOrNull { it.width * it.height }?.url
            ?: info.avatars.firstOrNull()?.url
        val channelId = info.id?.takeIf { it.isNotBlank() }
            ?: (locator as? YouTubeChannelLocator.ChannelId)?.id
            ?: throw ChannelExtractionException("Channel id missing for $url")
        ChannelInfo(
            channelId = channelId,
            name = info.name?.takeIf { it.isNotBlank() } ?: channelId,
            avatarUrl = avatarUrl,
        )
    }

    override suspend fun uploads(channelId: String, max: Int): List<ChannelVideo> = withContext(Dispatchers.IO) {
        NewPipeStreamResolver.ensureInit()
        val url = "https://www.youtube.com/channel/$channelId"
        val channelInfo = try {
            NewPipeChannelInfo.getInfo(ServiceList.YouTube, url)
        } catch (e: ContentNotAvailableException) {
            throw ChannelNotFoundException("Couldn't find that channel", e)
        } catch (e: Exception) {
            throw ChannelExtractionException("Couldn't load channel uploads: ${e.message}", e)
        }
        val videosTab = channelInfo.tabs.firstOrNull { ChannelTabs.VIDEOS in it.contentFilters }
            ?: return@withContext emptyList()
        val firstPage = try {
            ChannelTabInfo.getInfo(ServiceList.YouTube, videosTab)
        } catch (e: Exception) {
            throw ChannelExtractionException("Couldn't load uploads tab: ${e.message}", e)
        }

        val videos = mutableListOf<ChannelVideo>()
        fun collect(items: List<InfoItem>) {
            for (item in items) {
                if (videos.size >= max) break
                val stream = item as? StreamInfoItem ?: continue
                val videoRef = parseYouTubeUrl(stream.url.orEmpty()) as? YouTubeRef.Video ?: continue
                videos += ChannelVideo(
                    videoId = videoRef.videoId,
                    title = stream.name?.takeIf { it.isNotBlank() } ?: videoRef.videoId,
                    publishedAtMs = stream.uploadDate?.instant?.toEpochMilli(),
                    position = videos.size,
                )
            }
        }

        collect(firstPage.relatedItems)
        var nextPage = firstPage.nextPage
        while (videos.size < max && nextPage != null) {
            val more = try {
                ChannelTabInfo.getMoreItems(ServiceList.YouTube, videosTab, nextPage)
            } catch (e: Exception) {
                if (videos.isNotEmpty()) break
                throw ChannelExtractionException("Couldn't page uploads: ${e.message}", e)
            }
            collect(more.items)
            nextPage = if (more.hasNextPage()) more.nextPage else null
        }
        videos
    }

    override suspend fun playlists(channelId: String): List<ChannelPlaylist> = withContext(Dispatchers.IO) {
        NewPipeStreamResolver.ensureInit()
        val url = "https://www.youtube.com/channel/$channelId"
        val channelInfo = try {
            NewPipeChannelInfo.getInfo(ServiceList.YouTube, url)
        } catch (e: ContentNotAvailableException) {
            throw ChannelNotFoundException("Couldn't find that channel", e)
        } catch (e: Exception) {
            throw ChannelExtractionException("Couldn't load channel playlists: ${e.message}", e)
        }
        val playlistsTab = channelInfo.tabs.firstOrNull { ChannelTabs.PLAYLISTS in it.contentFilters }
            ?: return@withContext emptyList()
        val firstPage = try {
            ChannelTabInfo.getInfo(ServiceList.YouTube, playlistsTab)
        } catch (e: Exception) {
            throw ChannelExtractionException("Couldn't load playlists tab: ${e.message}", e)
        }

        val playlists = mutableListOf<ChannelPlaylist>()
        val seenIds = mutableSetOf<String>()
        fun collect(items: List<InfoItem>) {
            for (item in items) {
                val pl = item as? PlaylistInfoItem ?: continue
                val plRef = parseYouTubeUrl(pl.url.orEmpty()) as? YouTubeRef.Playlist ?: continue
                if (!seenIds.add(plRef.playlistId)) continue
                playlists += ChannelPlaylist(
                    id = plRef.playlistId,
                    title = pl.name?.takeIf { it.isNotBlank() } ?: plRef.playlistId,
                    count = pl.streamCount.toInt().coerceAtLeast(0),
                )
            }
        }

        collect(firstPage.relatedItems)
        var nextPage = firstPage.nextPage
        while (playlists.size < 200 && nextPage != null) {
            val more = try {
                ChannelTabInfo.getMoreItems(ServiceList.YouTube, playlistsTab, nextPage)
            } catch (e: Exception) {
                if (playlists.isNotEmpty()) break
                throw ChannelExtractionException("Couldn't page playlists: ${e.message}", e)
            }
            collect(more.items)
            nextPage = if (more.hasNextPage()) more.nextPage else null
        }
        playlists
    }

    override suspend fun playlistVideos(playlistId: String, max: Int): List<ChannelVideo> = withContext(Dispatchers.IO) {
        NewPipeStreamResolver.ensureInit()
        val url = "https://www.youtube.com/playlist?list=$playlistId"
        val info = try {
            PlaylistInfo.getInfo(ServiceList.YouTube, url)
        } catch (e: Exception) {
            throw ChannelExtractionException("Couldn't load playlist: ${e.message}", e)
        }

        val videos = mutableListOf<ChannelVideo>()
        fun collect(items: List<StreamInfoItem>) {
            for (item in items) {
                if (videos.size >= max) break
                val videoRef = parseYouTubeUrl(item.url.orEmpty()) as? YouTubeRef.Video ?: continue
                videos += ChannelVideo(
                    videoId = videoRef.videoId,
                    title = item.name?.takeIf { it.isNotBlank() } ?: videoRef.videoId,
                    publishedAtMs = item.uploadDate?.instant?.toEpochMilli(),
                    position = videos.size,
                )
            }
        }

        collect(info.relatedItems)
        var nextPage = info.nextPage
        while (videos.size < max && nextPage != null) {
            val more = try {
                PlaylistInfo.getMoreItems(ServiceList.YouTube, url, nextPage)
            } catch (e: Exception) {
                if (videos.isNotEmpty()) break
                throw ChannelExtractionException("Couldn't page playlist: ${e.message}", e)
            }
            collect(more.items)
            nextPage = if (more.hasNextPage()) more.nextPage else null
        }
        videos
    }
}

/**
 * Caching wrapper around [ChannelExtractorPort] (#1110).
 * - Channel uploads, playlists, playlist videos, and locator->channelId mappings are cached in memory
 *   and under `cacheDir` as JSON with a 6-hour TTL ([CHANNEL_CACHE_TTL_MS]).
 * - [ChannelInfo] (`name`, `avatarUrl`) per `channelId` is persisted with no TTL expiry so Home rows
 *   can display followed channel names without a network call.
 */
class YouTubeChannelSource(
    private val port: ChannelExtractorPort,
    private val cacheDir: File?,
    private val clock: () -> Long = System::currentTimeMillis,
    private val ttlMs: Long = CHANNEL_CACHE_TTL_MS,
) {
    @Serializable
    private data class CachedEntry<T>(
        val cachedAtMs: Long,
        val value: T,
    )

    private val lock = Any()
    private val json = Json { ignoreUnknownKeys = true }

    private val metaMem = HashMap<String, ChannelInfo>()
    private val locatorMem = HashMap<String, CachedEntry<String>>()
    private val uploadsMem = HashMap<String, CachedEntry<List<ChannelVideo>>>()
    private val playlistsMem = HashMap<String, CachedEntry<List<ChannelPlaylist>>>()
    private val playlistVideosMem = HashMap<String, CachedEntry<List<ChannelVideo>>>()

    fun cachedChannelInfo(channelId: String): ChannelInfo? = synchronized(lock) {
        metaMem[channelId]?.let { return it }
        val file = cacheFile("meta-$channelId.json") ?: return null
        val loaded = runCatching { json.decodeFromString<ChannelInfo>(file.readText()) }.getOrNull()
        if (loaded != null) metaMem[channelId] = loaded
        loaded
    }

    suspend fun resolveChannel(
        locator: YouTubeChannelLocator,
        forceRefresh: Boolean = false,
    ): Result<ChannelInfo> {
        if (!forceRefresh) {
            val channelId = if (locator is YouTubeChannelLocator.ChannelId) {
                locator.id
            } else {
                readTtl(locatorMem, "locator-${sha1Hex(encodeChannelLocator(locator))}")
            }
            if (channelId != null) {
                cachedChannelInfo(channelId)?.let { return Result.success(it) }
            }
        }
        return runCatchingCancellable {
            val info = port.channel(locator)
            persistChannelInfo(info)
            if (locator !is YouTubeChannelLocator.ChannelId) {
                writeTtl(
                    locatorMem,
                    "locator-${sha1Hex(encodeChannelLocator(locator))}",
                    info.channelId,
                )
            }
            info
        }
    }

    suspend fun loadUploads(
        channelId: String,
        forceRefresh: Boolean = false,
    ): Result<List<ChannelVideo>> {
        if (!forceRefresh) {
            readTtl(uploadsMem, "uploads-$channelId")?.let { return Result.success(it) }
        }
        return runCatchingCancellable {
            val videos = port.uploads(channelId, MAX_CHANNEL_TOUR_VIDEOS).take(MAX_CHANNEL_TOUR_VIDEOS)
            writeTtl(uploadsMem, "uploads-$channelId", videos)
            videos
        }
    }

    suspend fun loadPlaylists(
        channelId: String,
        forceRefresh: Boolean = false,
    ): Result<List<ChannelPlaylist>> {
        if (!forceRefresh) {
            readTtl(playlistsMem, "playlists-$channelId")?.let { return Result.success(it) }
        }
        return runCatchingCancellable {
            val playlists = port.playlists(channelId)
            writeTtl(playlistsMem, "playlists-$channelId", playlists)
            playlists
        }
    }

    suspend fun loadPlaylistVideos(
        playlistId: String,
        forceRefresh: Boolean = false,
    ): Result<List<ChannelVideo>> {
        if (!forceRefresh) {
            readTtl(playlistVideosMem, "playlist-$playlistId")?.let { return Result.success(it) }
        }
        return runCatchingCancellable {
            val videos = port.playlistVideos(playlistId, MAX_CHANNEL_TOUR_VIDEOS).take(MAX_CHANNEL_TOUR_VIDEOS)
            writeTtl(playlistVideosMem, "playlist-$playlistId", videos)
            videos
        }
    }

    private fun persistChannelInfo(info: ChannelInfo) {
        synchronized(lock) {
            metaMem[info.channelId] = info
            val file = cacheFile("meta-${info.channelId}.json") ?: return
            runCatching {
                file.parentFile?.mkdirs()
                file.writeText(json.encodeToString(info))
            }
        }
    }

    private inline fun <reified T> readTtl(mem: MutableMap<String, CachedEntry<T>>, key: String): T? =
        synchronized(lock) {
            val now = clock()
            mem[key]?.let { entry ->
                if (now - entry.cachedAtMs < ttlMs) return entry.value
                mem.remove(key)
            }
            val file = cacheFile("$key.json") ?: return null
            val disk = runCatching {
                json.decodeFromString<CachedEntry<T>>(file.readText())
            }.getOrNull() ?: return null
            if (now - disk.cachedAtMs < ttlMs) {
                mem[key] = disk
                disk.value
            } else {
                file.delete()
                null
            }
        }

    private inline fun <reified T> writeTtl(mem: MutableMap<String, CachedEntry<T>>, key: String, value: T) {
        synchronized(lock) {
            val entry = CachedEntry(clock(), value)
            mem[key] = entry
            val file = cacheFile("$key.json") ?: return
            runCatching {
                file.parentFile?.mkdirs()
                file.writeText(json.encodeToString(entry))
            }
        }
    }

    private fun cacheFile(name: String): File? = cacheDir?.let { File(it, name) }

    private fun sha1Hex(text: String): String {
        val digest = MessageDigest.getInstance("SHA-1").digest(text.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }

    private inline fun <T> runCatchingCancellable(block: () -> T): Result<T> = try {
        Result.success(block())
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        Result.failure(e)
    }

    companion object {
        @Volatile
        private var instance: YouTubeChannelSource? = null

        fun shared(context: Context): YouTubeChannelSource =
            instance ?: synchronized(this) {
                instance ?: YouTubeChannelSource(
                    port = NewPipeChannelExtractor,
                    cacheDir = File(context.applicationContext.cacheDir, "youtube-channels"),
                ).also { instance = it }
            }
    }
}
