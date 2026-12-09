package dev.mike.couchtour

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch

private enum class TagSection { SHOWS, TRACKS }

private data class PagedListState<T>(
    val items: List<T> = emptyList(),
    val currentPage: Int = 0,
    val hasMore: Boolean = true,
    val loading: Boolean = false,
    val loadingMore: Boolean = false,
    val error: String? = null,
)

@Composable
fun TagScreen(slug: String, nav: NavHostController, vm: PlayerViewModel? = null) {
    val scope = rememberCoroutineScope()
    val signedIn by Session.username.collectAsState()
    val catalogTags by TagCatalog.tags.collectAsState()
    var catalogChecked by remember(slug) { mutableStateOf(false) }

    LaunchedEffect(slug) {
        TagCatalog.ensureLoaded()
        catalogChecked = true
    }

    val tagInfo = catalogTags.firstOrNull { it.slug == slug }
    val showShowsSection = tagInfo?.let { it.showsCount > 0 } ?: true
    val showTracksSection = tagInfo?.let { it.tracksCount > 0 } ?: true

    var selectedSection by remember(slug, tagInfo) {
        mutableStateOf(
            if (tagInfo != null && tagInfo.showsCount == 0 && tagInfo.tracksCount > 0) {
                TagSection.TRACKS
            } else {
                TagSection.SHOWS
            }
        )
    }

    var showsState by remember(slug) { mutableStateOf(PagedListState<ShowSummary>()) }
    var tracksState by remember(slug) { mutableStateOf(PagedListState<Track>()) }

    fun fetchShowsPage(page: Int) {
        if (page == 1 && showsState.loading) return
        if (page > 1 && (showsState.loadingMore || !showsState.hasMore)) return
        showsState = if (page == 1) showsState.copy(loading = true, error = null)
        else showsState.copy(loadingMore = true, error = null)
        scope.launch {
            try {
                val res = loadTagShows(slug, page = page)
                showsState = showsState.copy(
                    items = if (page == 1) res.items else showsState.items + res.items,
                    currentPage = res.currentPage,
                    hasMore = res.hasMore,
                    loading = false,
                    loadingMore = false,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                showsState = showsState.copy(
                    loading = false,
                    loadingMore = false,
                    error = e.message ?: "Failed to load shows",
                )
            }
        }
    }

    fun fetchTracksPage(page: Int) {
        if (page == 1 && tracksState.loading) return
        if (page > 1 && (tracksState.loadingMore || !tracksState.hasMore)) return
        tracksState = if (page == 1) tracksState.copy(loading = true, error = null)
        else tracksState.copy(loadingMore = true, error = null)
        scope.launch {
            try {
                val res = loadTagTracks(slug, page = page)
                tracksState = tracksState.copy(
                    items = if (page == 1) res.items else tracksState.items + res.items,
                    currentPage = res.currentPage,
                    hasMore = res.hasMore,
                    loading = false,
                    loadingMore = false,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                tracksState = tracksState.copy(
                    loading = false,
                    loadingMore = false,
                    error = e.message ?: "Failed to load tracks",
                )
            }
        }
    }

    LaunchedEffect(slug, catalogChecked, selectedSection) {
        if (!catalogChecked) return@LaunchedEffect
        if (selectedSection == TagSection.SHOWS && showShowsSection && showsState.currentPage == 0 && !showsState.loading && showsState.error == null) {
            fetchShowsPage(1)
        } else if (selectedSection == TagSection.TRACKS && showTracksSection && tracksState.currentPage == 0 && !tracksState.loading && tracksState.error == null) {
            fetchTracksPage(1)
        }
    }

    Column(Modifier.fillMaxSize().testTag(A11yTags.TAG_SCREEN)) {
        Header(tagInfo?.name ?: slug, nav)
        tagInfo?.description?.takeIf { it.isNotBlank() }?.let { desc ->
            Text(
                desc,
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
            )
        }
        if (showShowsSection && showTracksSection) {
            val sections = listOf(TagSection.SHOWS, TagSection.TRACKS)
            TabRow(selectedTabIndex = sections.indexOf(selectedSection)) {
                Tab(
                    selected = selectedSection == TagSection.SHOWS,
                    onClick = { selectedSection = TagSection.SHOWS },
                    text = {
                        val label = tagInfo?.let { "Shows (${it.showsCount})" } ?: "Shows"
                        Text(label)
                    },
                )
                Tab(
                    selected = selectedSection == TagSection.TRACKS,
                    onClick = { selectedSection = TagSection.TRACKS },
                    text = {
                        val label = tagInfo?.let { "Tracks (${it.tracksCount})" } ?: "Tracks"
                        Text(label)
                    },
                )
            }
        }

        if (selectedSection == TagSection.SHOWS && showShowsSection) {
            PagedListBody(
                state = showsState,
                emptyMessage = "No shows with this tag.",
                keyOf = { it.date },
                onLoadMore = { fetchShowsPage(showsState.currentPage + 1) },
            ) { show ->
                RowItem(
                    title = show.date,
                    subtitle = listOfNotNull(show.venue?.takeIf { it.isNotBlank() }, "Phish").joinToString(" · "),
                    artUrl = show.artUrl,
                    show = show,
                    modifier = Modifier.testTag(A11yTags.TAG_ROW_SHOW),
                    onClick = { nav.navigate("show/${show.date}") },
                )
            }
        } else if (showTracksSection) {
            PagedListBody(
                state = tracksState,
                emptyMessage = "No tracks with this tag.",
                keyOf = { it.id },
                onLoadMore = { fetchTracksPage(tracksState.currentPage + 1) },
            ) { track ->
                val likeState = rememberLikeState(Likable.Track, track.id, track.likedByUser, track.likesCount)
                var menuOpen by remember { mutableStateOf(false) }
                val canOpenMenu = signedIn != null || vm != null
                Box {
                    RowItem(
                        title = track.title,
                        subtitle = listOfNotNull(track.showDate, track.venueName)
                            .filter { it.isNotBlank() }
                            .joinToString(" · "),
                        artUrl = null,
                        showArtwork = false,
                        modifier = Modifier.testTag(A11yTags.TAG_ROW_TRACK),
                        onLongClick = if (canOpenMenu) { { menuOpen = true } } else null,
                        onClick = {
                            track.showDate?.takeIf { it.isNotBlank() }?.let { date ->
                                nav.navigate("show/$date")
                            }
                        },
                    )
                    if (canOpenMenu) {
                        TrackContextMenu(
                            expanded = menuOpen,
                            onDismiss = { menuOpen = false },
                            vm = vm,
                            likeState = likeState,
                            buildPlaylistRef = if (vm != null) {
                                {
                                    LocalPlaylistTrackEntity(
                                        playlistId = "",
                                        position = 0,
                                        backend = Backend.PHISHIN.id,
                                        trackId = track.id.toString(),
                                        showDate = track.showDate.orEmpty(),
                                        title = track.title,
                                        durationMs = track.duration,
                                        venueName = track.venueName,
                                        artUrl = track.showAlbumCoverUrl,
                                    )
                                }
                            } else {
                                null
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun <T> PagedListBody(
    state: PagedListState<T>,
    emptyMessage: String,
    keyOf: (T) -> Any,
    onLoadMore: () -> Unit,
    rowContent: @Composable (T) -> Unit,
) {
    when {
        state.loading && state.items.isEmpty() -> Loading()
        state.error != null && state.items.isEmpty() -> Text(
            state.error,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.padding(16.dp),
        )
        state.items.isEmpty() && state.currentPage > 0 -> Text(
            emptyMessage,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(16.dp),
        )
        else -> {
            val listState = rememberLazyListState()
            LaunchedEffect(listState, state.items.size, state.hasMore, state.loadingMore) {
                snapshotFlow { listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index }
                    .distinctUntilChanged()
                    .collect { lastIndex ->
                        if (lastIndex != null && lastIndex >= state.items.size - 5 && state.hasMore && !state.loadingMore) {
                            onLoadMore()
                        }
                    }
            }
            LazyColumn(state = listState, modifier = Modifier.fillMaxSize()) {
                items(state.items, key = keyOf) { item ->
                    rowContent(item)
                }
                if (state.loadingMore) {
                    item(key = "loading-more") {
                        Box(
                            Modifier.fillMaxWidth().padding(16.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator()
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun TagsIndexScreen(nav: NavHostController) {
    val loaded = loadOnce("tags-index") {
        TagCatalog.ensureLoaded()
        TagCatalog.tags.value
    }

    Column(Modifier.fillMaxSize().testTag(A11yTags.TAGS_INDEX)) {
        Header("Tags", nav)
        Text(
            "Tags from phish.in",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
        )
        Loaded(loaded.value) { tags ->
            if (tags.isEmpty()) {
                Text(
                    "Couldn't load tags.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(16.dp),
                )
            } else {
                val grouped = tags.groupBy { it.group?.takeIf { g -> g.isNotBlank() } ?: "Other" }
                LazyColumn(modifier = Modifier.fillMaxSize()) {
                    grouped.forEach { (group, groupTags) ->
                        item(key = "group-$group") {
                            SectionHeader(group, divided = true)
                        }
                        items(groupTags, key = { it.slug }) { tag ->
                            val counts = "${tag.showsCount} ${plural(tag.showsCount, "show")} · ${tag.tracksCount} ${plural(tag.tracksCount, "track")}"
                            val subtitle = listOfNotNull(tag.description?.takeIf { it.isNotBlank() }, counts)
                                .joinToString(" · ")
                            RowItem(
                                title = tag.name,
                                subtitle = subtitle,
                                artUrl = null,
                                showArtwork = false,
                                modifier = Modifier.testTag(A11yTags.TAGS_ROW),
                                onClick = { nav.navigate(tagRoute(tag.slug)) },
                            )
                        }
                    }
                }
            }
        }
    }
}
