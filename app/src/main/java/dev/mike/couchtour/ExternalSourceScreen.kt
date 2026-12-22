package dev.mike.couchtour

import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Headphones
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import androidx.compose.ui.window.Dialog
import androidx.navigation.NavHostController
import kotlinx.coroutines.CancellationException

/** Query args, not path segments: the value is a URL and would need its slashes escaped. */
internal const val EXTERNAL_ROUTE = "external?kind={kind}&value={value}"

internal fun externalRoute(ref: ExternalSourceRef): String = when (ref) {
    is ExternalSourceRef.Archive -> "external?kind=archive&value=${Uri.encode(ref.identifier)}"
    is ExternalSourceRef.M3u -> "external?kind=m3u&value=${Uri.encode(ref.url)}"
    is ExternalSourceRef.YouTube -> when (val yt = ref.ref) {
        is YouTubeRef.Video -> "external?kind=ytvideo&value=${Uri.encode(yt.videoId)}"
        is YouTubeRef.Playlist -> {
            val encoded = if (yt.startVideoId != null) "${yt.playlistId}:${yt.startVideoId}" else yt.playlistId
            "external?kind=ytlist&value=${Uri.encode(encoded)}"
        }
        is YouTubeRef.Channel -> youtubeChannelRoute(yt.locator)
    }
}

internal fun externalRefFromRoute(kind: String?, value: String?): ExternalSourceRef? = when {
    value.isNullOrBlank() -> null
    kind == "archive" -> value.takeIf(::isValidArchiveIdentifier)?.let { ExternalSourceRef.Archive(it) }
    kind == "m3u" -> ExternalSourceRef.M3u(value)
    kind == "ytvideo" -> value.takeIf(::isValidYouTubeVideoId)?.let { ExternalSourceRef.YouTube(YouTubeRef.Video(it)) }
    kind == "ytlist" -> {
        val parts = value.split(':', limit = 2)
        val listId = parts[0].takeIf(::isValidYouTubePlaylistId) ?: return null
        val startId = parts.getOrNull(1)?.takeIf { it.isNotEmpty() }
        if (startId != null && !isValidYouTubeVideoId(startId)) return null
        ExternalSourceRef.YouTube(YouTubeRef.Playlist(listId, startId))
    }
    else -> null
}

internal fun externalSubtitle(ref: ExternalSourceRef) = when (ref) {
    is ExternalSourceRef.Archive -> "archive.org"
    is ExternalSourceRef.M3u -> "M3U playlist"
    is ExternalSourceRef.YouTube -> when (ref.ref) {
        is YouTubeRef.Video -> "YouTube"
        is YouTubeRef.Playlist -> "YouTube playlist"
        is YouTubeRef.Channel -> "YouTube channel"
    }
}

private val URL_IN_TEXT = Regex("""https://[^\s<>"']+""", RegexOption.IGNORE_CASE)

/**
 * The share sheet hands over free text ("Check this out https://… so good"). Takes the first
 * https:// URL in it, trims trailing punctuation a sentence would add, and only returns it if
 * it is something we can open.
 */
fun sharedExternalRef(text: String?): ExternalSourceRef? {
    val url = URL_IN_TEXT.find(text ?: return null)?.value?.trimEnd('.', ',', ';', ')', '!', '?') ?: return null
    return parseExternalSourceUrl(url)
}

/** Navigates once to a source the activity pulled out of a share intent, then clears it. */
@Composable
fun OpenSharedSourceEffect(pending: MutableState<ExternalSourceRef?>, nav: NavHostController) {
    val ref = pending.value
    LaunchedEffect(ref) {
        if (ref != null) {
            pending.value = null
            nav.navigate(externalRoute(ref))
        }
    }
}

data class LoadedExternal(val title: String, val tracks: List<PlayableTrack>, val skipped: Int)

class NoPlayableEntriesException : Exception("No playable entries")

private fun m3uTitle(url: String): String {
    val name = runCatching { java.net.URI(url).path.orEmpty().trimEnd('/').substringAfterLast('/') }.getOrDefault("")
    val decoded = runCatching { java.net.URLDecoder.decode(name.replace("+", "%2B"), "UTF-8") }.getOrDefault(name)
    return decoded.removeSuffix(".m3u8").removeSuffix(".m3u").ifBlank { url }
}

/** Always fetches fresh: a saved M3U's whole point is that edits show up on reopen. */
suspend fun loadExternalSource(ref: ExternalSourceRef): LoadedExternal = when (ref) {
    is ExternalSourceRef.Archive -> {
        val q = fetchArchiveItem(ref.identifier)
        if (q.tracks.isEmpty()) throw NoPlayableEntriesException()
        LoadedExternal(q.title, q.tracks, 0)
    }
    is ExternalSourceRef.M3u -> {
        val r = fetchM3u(ref.url)
        if (r.entries.isEmpty()) throw NoPlayableEntriesException()
        LoadedExternal(m3uTitle(ref.url), r.entries, r.rejectedCount)
    }
    is ExternalSourceRef.YouTube -> throw UnsupportedOperationException("YouTube sources load via PlayerViewModel")
}

/**
 * Rebuilds an `archive:`/`m3u:` queue for resume (phone and Auto). An m3u hash with no local or
 * synced record has no URL to fetch, so it is unresumable: empty, not a crash. The phone UI
 * shows [M3U_MISSING_RECORD_MESSAGE] instead of reaching here.
 */
internal suspend fun externalResumeItems(ref: QueueRef): List<MediaItem> =
    externalResumeQueue(ref, null).items

/** Items plus where to start; [startIndex]/[found] come from [externalResumeIndex]. */
internal class ExternalResume(val items: List<MediaItem>, val startIndex: Int, val found: Boolean)

/**
 * Loads the source once and resolves the resume index against the *fresh* list. With no
 * [progress] (or when the saved track is gone) it starts from the top, never a stale index.
 */
internal suspend fun externalResumeQueue(ref: QueueRef, progress: Progress?): ExternalResume {
    val externalRef = when (ref.kind) {
        QueueKind.ARCHIVE -> ExternalSourceRef.Archive(ref.id)
        QueueKind.M3U -> ExternalSourcesStore.m3uUrlFor(ref.key)?.let { ExternalSourceRef.M3u(it) }
            ?: return ExternalResume(emptyList(), 0, false)
        else -> return ExternalResume(emptyList(), 0, false)
    }
    val loaded = loadExternalSource(externalRef)
    val items = externalTrackItems(ref.key, loaded.title, externalSubtitle(externalRef), loaded.tracks)
    val idx = progress?.let { externalResumeIndex(loaded.tracks, it) }
    return ExternalResume(items, idx ?: 0, idx != null)
}

/** Matches by title so an edited M3U doesn't resume on whatever now sits at the old index. */
internal fun externalResumeIndex(tracks: List<PlayableTrack>, progress: Progress): Int? {
    if (tracks.getOrNull(progress.trackIndex)?.title == progress.trackTitle) return progress.trackIndex
    return tracks.indexOfFirst { it.title == progress.trackTitle }.takeIf { it >= 0 }
}

private sealed interface ExternalUi {
    data object Loading : ExternalUi
    data class Failed(val message: String) : ExternalUi
    data class Ready(val data: LoadedExternal) : ExternalUi
}

private fun failureMessage(e: Throwable) = when (e) {
    is UnsupportedPlaylistException -> "This is a streaming (HLS) playlist, which Couch Tour can't play."
    is NoPlayableEntriesException -> "No playable https entries were found."
    else -> "Couldn't load this source. Check your connection and try again."
}

@Composable
fun ExternalSourceScreen(ref: ExternalSourceRef, vm: PlayerViewModel, nav: NavHostController) {
    if (ref is ExternalSourceRef.YouTube) {
        when (val yt = ref.ref) {
            is YouTubeRef.Video -> YouTubeVideoScreen(
                videoId = yt.videoId,
                title = "",
                thumbUrl = "",
                artistName = "",
                artistId = "",
                vm = vm,
                nav = nav,
            )
            is YouTubeRef.Playlist -> YouTubePlaylistScreen(yt, vm, nav)
            is YouTubeRef.Channel -> YouTubeChannelScreen(yt.locator, vm, nav)
        }
        return
    }
    var attempt by remember { mutableIntStateOf(0) }
    val ui by produceState<ExternalUi>(ExternalUi.Loading, ref, attempt) {
        value = ExternalUi.Loading
        value = try {
            val data = loadExternalSource(ref)
            ExternalSourcesStore.upsert(ref, data.title)
            // Other devices need this record to resume the m3u hash key (#1087).
            SyncSession.requestDebouncedPush(vm.progressDao)
            ExternalUi.Ready(data)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            ExternalUi.Failed(failureMessage(e))
        }
    }
    val key = externalQueueKey(ref)
    val records by ExternalSourcesStore.records.collectAsState()
    val saved = records.any { it.queueKey == key && it.saved }

    Column(Modifier.fillMaxSize()) {
        val title = (ui as? ExternalUi.Ready)?.data?.title ?: externalSubtitle(ref)
        Header(title, nav)
        when (val s = ui) {
            ExternalUi.Loading -> Loading()
            is ExternalUi.Failed -> Column(Modifier.padding(16.dp)) {
                Text(s.message, color = MaterialTheme.colorScheme.error, modifier = Modifier.testTag(A11yTags.EXTERNAL_ERROR))
                TextButton(onClick = { attempt++ }) { Text("Retry") }
            }
            is ExternalUi.Ready -> ExternalTrackList(ref, s.data, saved, key, vm)
        }
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
@Composable
private fun YouTubePlaylistScreen(ref: YouTubeRef.Playlist, vm: PlayerViewModel, nav: NavHostController) {
    val state by vm.state.collectAsState()
    val playbackError by vm.playbackError.collectAsState()
    val targetKey = ytlistQueueKey(ref.playlistId)
    val alreadyPlaying = state.queueKey == targetKey && state.hasQueue

    LaunchedEffect(ref, alreadyPlaying) {
        if (!alreadyPlaying) {
            vm.playYouTubePlaylist(ref)
        }
    }

    Column(Modifier.fillMaxSize()) {
        Header(state.queueTitle.takeIf { alreadyPlaying && it.isNotBlank() } ?: "YouTube playlist", nav)

        if (alreadyPlaying && state.youTubeMode == YouTubePlaybackMode.VIDEO && vm.player != null) {
            AndroidView(
                factory = { context ->
                    PlayerView(context).apply {
                        useController = false
                        setShutterBackgroundColor(android.graphics.Color.BLACK)
                    }
                },
                update = { view -> view.player = vm.player },
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 9f),
            )
        } else if (alreadyPlaying) {
            AsyncImage(
                model = state.artUrl,
                contentDescription = state.trackTitle,
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 9f)
                    .background(MaterialTheme.colorScheme.surfaceVariant),
            )
        }

        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
            if (alreadyPlaying) {
                Text(
                    state.trackTitle.ifBlank { "YouTube playlist" },
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
            } else if (playbackError == null) {
                Loading()
            }

            playbackError?.let { message ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(top = 12.dp),
                ) {
                    Text(
                        message,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.weight(1f).testTag(A11yTags.EXTERNAL_ERROR),
                    )
                    TextButton(onClick = { vm.playYouTubePlaylist(ref) }) {
                        Text("Retry")
                    }
                }
            }

            if (alreadyPlaying) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(top = 8.dp),
                ) {
                    IconButton(onClick = { vm.previous() }) {
                        Icon(Icons.Default.SkipPrevious, contentDescription = "Previous")
                    }
                    IconButton(onClick = { vm.togglePlayPause() }) {
                        if (state.isBuffering) {
                            CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp)
                        } else {
                            Icon(
                                if (state.isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                                contentDescription = if (state.isPlaying) "Pause" else "Play",
                            )
                        }
                    }
                    IconButton(onClick = { vm.next() }) {
                        Icon(Icons.Default.SkipNext, contentDescription = "Next")
                    }
                    TextButton(onClick = { vm.toggleYouTubeMode() }) {
                        Icon(
                            if (state.youTubeMode == YouTubePlaybackMode.VIDEO) Icons.Default.Headphones else Icons.Default.Videocam,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(if (state.youTubeMode == YouTubePlaybackMode.VIDEO) "Audio only" else "Watch video")
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ExternalTrackList(ref: ExternalSourceRef, data: LoadedExternal, saved: Boolean, key: String, vm: PlayerViewModel) {
    // A Listening row routes here, so resuming has to happen on this screen.
    val progress = loadOnce(key) { vm.progressFor(key) }.value?.getOrNull()?.takeIf { !it.finished }
    val playerState by vm.state.collectAsState()
    val ledger = LocalLedgerColors.current
    val layout = remember(data.tracks) { classifyExternalTitles(data.tracks.map { it.title }) }
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                if (layout is ExternalLayout.SingleShow) {
                    Text(
                        listOf(layout.artist, layout.date, layout.venue).filter { it.isNotEmpty() }.joinToString(" · "),
                        fontSize = 15.sp,
                        modifier = Modifier.padding(bottom = 4.dp).testTag(A11yTags.EXTERNAL_SHOW_INFO),
                    )
                }
                Text(
                    "${data.tracks.size} ${plural(data.tracks.size, "track")} · ${externalSubtitle(ref)}",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 13.sp,
                )
                if (data.skipped > 0) {
                    Text(
                        "${data.skipped} ${if (data.skipped == 1) "entry" else "entries"} skipped (not https or unreadable)",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontSize = 13.sp,
                        modifier = Modifier.padding(top = 4.dp),
                    )
                }
                if (progress != null) {
                    ResumeBanner(progress, Modifier.padding(top = 8.dp).testTag(A11yTags.EXTERNAL_RESUME)) {
                        val idx = externalResumeIndex(data.tracks, progress)
                        if (idx != null) {
                            vm.playExternal(ref, data.title, data.tracks, idx, progress.positionMs, isResume = true)
                        } else {
                            // The saved track left the list; its position belongs to a different track.
                            vm.playExternal(ref, data.title, data.tracks, progress.trackIndex.coerceIn(0, data.tracks.lastIndex))
                        }
                    }
                }
                Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { vm.playExternal(ref, data.title, data.tracks, 0) },
                        modifier = Modifier.testTag(A11yTags.EXTERNAL_PLAY),
                    ) { Text("Play") }
                    OutlinedButton(
                        onClick = {
                            ExternalSourcesStore.setSaved(key, !saved)
                            SyncSession.requestDebouncedPush(vm.progressDao)
                        },
                        modifier = Modifier.testTag(A11yTags.EXTERNAL_SAVE),
                    ) { Text(if (saved) "Saved" else "Save") }
                }
            }
        }
        itemsIndexed(data.tracks, key = { _, t -> t.id }) { i, t ->
            Column {
                if (t.setName.isNotBlank() && (i == 0 || data.tracks[i - 1].setName != t.setName)) {
                    Text(
                        t.setName,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier
                            .padding(start = 16.dp, top = 12.dp, bottom = 4.dp)
                            .testTag(A11yTags.externalSetHeader(t.setName)),
                    )
                }
                val isCurrent = playerState.isCurrentExternalTrack(key, t.id)
                val isPlaying = isCurrent && playerState.isPlaying
                var menuOpen by remember { mutableStateOf(false) }
                Box {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .testTag(A11yTags.externalTrack(i))
                            // Same tint as the show views' current-track row (#968).
                            .then(if (isCurrent) Modifier.background(Color(0x249184D9)) else Modifier)
                            .combinedClickable(
                                onClick = { vm.playExternal(ref, data.title, data.tracks, i) },
                                onLongClick = { menuOpen = true },
                            )
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = if (layout is ExternalLayout.Plain) Alignment.CenterVertically else Alignment.Top,
                    ) {
                        val parts = when (layout) {
                            is ExternalLayout.Compilation -> layout.parts[i]
                            is ExternalLayout.SingleShow -> layout.parts[i]
                            ExternalLayout.Plain -> null
                        }
                        when {
                            parts != null && layout is ExternalLayout.Compilation -> Column(Modifier.weight(1f)) {
                                Text(
                                    parts.song,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (isCurrent) ledger.textHeadline else Color.Unspecified,
                                )
                                Text(parts.artist, fontSize = 14.sp)
                                Text(
                                    listOf(parts.date, parts.venue).filter { it.isNotEmpty() }.joinToString(" · "),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    fontSize = 13.sp,
                                )
                            }
                            else -> Column(Modifier.weight(1f)) {
                                Text(
                                    parts?.song ?: t.title,
                                    // In a structured list a title that didn't parse is shown whole, so nothing is cut off.
                                    maxLines = if (layout is ExternalLayout.Plain) 2 else Int.MAX_VALUE,
                                    fontWeight = if (isCurrent) FontWeight.Medium else FontWeight.Normal,
                                    color = if (isCurrent) ledger.textHeadline else Color.Unspecified,
                                )
                                // Per-file performer (#1081); Compilation rows already show the title's artist.
                                t.artist?.takeIf { it.isNotBlank() }?.let { artist ->
                                    Text(
                                        artist,
                                        fontSize = 14.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                        if (isPlaying) {
                            Text(
                                "PLAYING",
                                fontSize = 10.sp,
                                fontWeight = FontWeight.SemiBold,
                                letterSpacing = 0.8.sp,
                                color = ledger.accentIcon,
                                modifier = Modifier.padding(horizontal = 8.dp),
                            )
                        }
                        if (t.durationMs > 0) {
                            Text(fmt(t.durationMs), color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 13.sp)
                        }
                    }
                    TrackContextMenu(
                        expanded = menuOpen,
                        onDismiss = { menuOpen = false },
                        likedTrackRef = externalLikedTrackRef(
                            trackId = t.id,
                            title = t.title,
                            durationMs = t.durationMs,
                            streamUrl = t.url,
                            sourceTitle = data.title,
                            sourceUrl = (ref as? ExternalSourceRef.M3u)?.url,
                            artUrl = t.artUrl,
                        ),
                    )
                }
            }
        }
    }
}

/** Library's "Open URL": validates inline so junk never reaches the network. */
@Composable
fun OpenUrlDialog(onDismiss: () -> Unit, onOpen: (ExternalSourceRef) -> Unit) {
    Dialog(onDismissRequest = onDismiss) {
        // A Dialog is its own window and composition, so the activity root's
        // testTagsAsResourceIds() doesn't reach it; without this the smoke runner can't see
        // open-url.field / open-url.confirm (#993).
        Surface(shape = MaterialTheme.shapes.extraLarge, tonalElevation = 6.dp, modifier = Modifier.testTagsAsResourceIds()) {
            OpenUrlContent(onDismiss, onOpen)
        }
    }
}

/** The dialog body, split out so tests can render it without a dialog window. */
@Composable
internal fun OpenUrlContent(onDismiss: () -> Unit, onOpen: (ExternalSourceRef) -> Unit, initialText: String = "") {
    var text by rememberSaveable { mutableStateOf(initialText) }
    var error by rememberSaveable { mutableStateOf(false) }
    val focusRequester = remember { FocusRequester() }
    LaunchedEffect(Unit) { focusRequester.requestFocus() }
    Column(Modifier.padding(24.dp)) {
        Text("Open URL", fontSize = 20.sp, fontWeight = FontWeight.Medium)
        OutlinedTextField(
            value = text,
            onValueChange = { text = it; error = false },
            label = { Text("archive.org, .m3u, or YouTube link") },
            singleLine = true,
            isError = error,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 12.dp)
                .focusRequester(focusRequester)
                .testTag(A11yTags.OPEN_URL_FIELD),
        )
        if (error) {
            Text(
                "That isn't an archive.org item, https .m3u playlist, or YouTube link.",
                color = MaterialTheme.colorScheme.error,
                fontSize = 12.sp,
                modifier = Modifier.padding(top = 4.dp).testTag(A11yTags.OPEN_URL_ERROR),
            )
        }
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.End) {
            TextButton(onClick = onDismiss) { Text("Cancel") }
            TextButton(
                onClick = {
                    val ref = parseExternalSourceUrl(text)
                    if (ref == null) error = true else onOpen(ref)
                },
                modifier = Modifier.testTag(A11yTags.OPEN_URL_CONFIRM),
            ) { Text("Open") }
        }
    }
}
