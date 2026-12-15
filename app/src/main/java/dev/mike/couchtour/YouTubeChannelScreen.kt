package dev.mike.couchtour

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import coil.compose.AsyncImage
import kotlinx.coroutines.flow.Flow

private enum class ChannelTab { UPLOADS, PLAYLISTS }

private sealed interface ChannelLoadUi {
    data object Loading : ChannelLoadUi
    data class Error(val message: String) : ChannelLoadUi
    data class Ready(
        val info: ChannelInfo,
        val uploads: List<ChannelVideo>,
    ) : ChannelLoadUi
}

private sealed interface PlaylistsLoadUi {
    data object Loading : PlaylistsLoadUi
    data class Error(val message: String) : PlaylistsLoadUi
    data class Ready(val playlists: List<ChannelPlaylist>) : PlaylistsLoadUi
}

private sealed interface PlaylistVideosUi {
    data object Loading : PlaylistVideosUi
    data class Error(val message: String) : PlaylistVideosUi
    data class Ready(val videos: List<ChannelVideo>) : PlaylistVideosUi
}

@Composable
fun YouTubeChannelScreen(
    locator: YouTubeChannelLocator,
    vm: PlayerViewModel,
    nav: NavHostController,
    source: YouTubeChannelSource = YouTubeChannelSource.shared(LocalContext.current),
    finishedKeysFlow: Flow<List<String>> = vm.progressDao.finishedKeys(),
) {
    val finishedList by finishedKeysFlow.collectAsState(initial = emptyList())
    val finishedKeys = remember(finishedList) { finishedList.toSet() }
    val favoriteKeys by Favorites.keys.collectAsState()
    val preferences by vm.artistTourPreferenceDao.getAllPreferences().collectAsState(initial = emptyList())

    var attempt by remember(locator) { mutableIntStateOf(0) }
    var forceRefresh by remember(locator) { mutableStateOf(false) }
    var uiState by remember(locator) { mutableStateOf<ChannelLoadUi>(ChannelLoadUi.Loading) }

    var selectedTab by remember(locator) { mutableStateOf(ChannelTab.UPLOADS) }
    var oldestFirst by remember(locator) { mutableStateOf(true) }
    var showTourPicker by remember(locator) { mutableStateOf(false) }
    var scopedPlaylistVideos by remember(locator) { mutableStateOf<List<ChannelVideo>?>(null) }

    var playlistsAttempt by remember(locator) { mutableIntStateOf(0) }
    var forcePlaylistsRefresh by remember(locator) { mutableStateOf(false) }
    var playlistsState by remember(locator) { mutableStateOf<PlaylistsLoadUi>(PlaylistsLoadUi.Loading) }
    var selectedPlaylist by remember(locator) { mutableStateOf<ChannelPlaylist?>(null) }
    var playlistVideosAttempt by remember(locator) { mutableIntStateOf(0) }
    var forcePlaylistVideosRefresh by remember(locator) { mutableStateOf(false) }
    var playlistVideosState by remember(locator) { mutableStateOf<PlaylistVideosUi>(PlaylistVideosUi.Loading) }

    LaunchedEffect(locator, attempt) {
        val refresh = forceRefresh
        forceRefresh = false
        uiState = ChannelLoadUi.Loading
        val infoResult = source.resolveChannel(locator, forceRefresh = refresh)
        val info = infoResult.getOrElse { e ->
            uiState = ChannelLoadUi.Error(channelErrorMessage(e))
            return@LaunchedEffect
        }
        val uploadsResult = source.loadUploads(info.channelId, forceRefresh = refresh)
        val uploads = uploadsResult.getOrElse { e ->
            uiState = ChannelLoadUi.Error(channelErrorMessage(e))
            return@LaunchedEffect
        }
        uiState = ChannelLoadUi.Ready(info = info, uploads = uploads)
    }

    val readyInfo = (uiState as? ChannelLoadUi.Ready)?.info
    val channelKey = readyInfo?.let { youtubeChannelArtistKey(it.channelId) }
    val channelPref = remember(preferences, channelKey) {
        channelKey?.let { key -> preferences.firstOrNull { it.artistKey == key } }
    }
    val activeScope = remember(channelPref) { decodeChannelScopePreference(channelPref) }

    LaunchedEffect(readyInfo?.channelId, selectedTab, showTourPicker, playlistsAttempt) {
        val channelId = readyInfo?.channelId ?: return@LaunchedEffect
        if (selectedTab != ChannelTab.PLAYLISTS && !showTourPicker) return@LaunchedEffect
        if (playlistsState is PlaylistsLoadUi.Ready && playlistsAttempt == 0) return@LaunchedEffect
        val refresh = forcePlaylistsRefresh
        forcePlaylistsRefresh = false
        playlistsState = PlaylistsLoadUi.Loading
        val res = source.loadPlaylists(channelId, forceRefresh = refresh)
        playlistsState = res.fold(
            onSuccess = { PlaylistsLoadUi.Ready(it) },
            onFailure = { PlaylistsLoadUi.Error(channelErrorMessage(it)) },
        )
    }

    LaunchedEffect(activeScope, attempt) {
        when (activeScope) {
            ChannelTourScope.Uploads -> scopedPlaylistVideos = null
            is ChannelTourScope.Playlist -> {
                val res = source.loadPlaylistVideos(activeScope.playlistId, forceRefresh = false)
                scopedPlaylistVideos = res.getOrNull()
            }
        }
    }

    LaunchedEffect(selectedPlaylist?.id, playlistVideosAttempt) {
        val playlist = selectedPlaylist ?: return@LaunchedEffect
        val refresh = forcePlaylistVideosRefresh
        forcePlaylistVideosRefresh = false
        playlistVideosState = PlaylistVideosUi.Loading
        val res = source.loadPlaylistVideos(playlist.id, forceRefresh = refresh)
        playlistVideosState = res.fold(
            onSuccess = { PlaylistVideosUi.Ready(tourScopeVideos(emptyList(), playlist = it)) },
            onFailure = { PlaylistVideosUi.Error(channelErrorMessage(it)) },
        )
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .testTag(A11yTags.YOUTUBE_CHANNEL_SCREEN),
    ) {
        Header(
            title = "YouTube channel",
            nav = nav,
            trailing = {
                IconButton(
                    onClick = {
                        forceRefresh = true
                        attempt++
                        if (selectedTab == ChannelTab.PLAYLISTS) {
                            forcePlaylistsRefresh = true
                            playlistsAttempt++
                            if (selectedPlaylist != null) {
                                forcePlaylistVideosRefresh = true
                                playlistVideosAttempt++
                            }
                        }
                    },
                ) {
                    Icon(Icons.Default.Refresh, contentDescription = "Refresh")
                }
            },
        )

        when (val s = uiState) {
            ChannelLoadUi.Loading -> Loading()
            is ChannelLoadUi.Error -> ChannelErrorBlock(
                message = s.message,
                onRetry = {
                    forceRefresh = true
                    attempt++
                },
            )
            is ChannelLoadUi.Ready -> {
                val key = youtubeChannelArtistKey(s.info.channelId)
                val isFollowed = key in favoriteKeys
                val uploadsScope = remember(s.uploads) { tourScopeVideos(s.uploads, playlist = null) }
                val activeScopeVideos = remember(uploadsScope, activeScope, scopedPlaylistVideos) {
                    when (activeScope) {
                        ChannelTourScope.Uploads -> uploadsScope
                        is ChannelTourScope.Playlist ->
                            scopedPlaylistVideos?.let { tourScopeVideos(s.uploads, playlist = it) } ?: uploadsScope
                    }
                }
                val (heard, total) = remember(activeScopeVideos, finishedKeys) {
                    heardCount(activeScopeVideos, finishedKeys)
                }
                val activePlaylistTitle = (activeScope as? ChannelTourScope.Playlist)?.let { sc ->
                    (playlistsState as? PlaylistsLoadUi.Ready)?.playlists?.firstOrNull { it.id == sc.playlistId }?.title
                }

                ChannelBanner(
                    info = s.info,
                    heard = heard,
                    total = total,
                    isFollowed = isFollowed,
                    onToggleFollow = { Favorites.toggle(key) },
                    tourLabel = when (activeScope) {
                        ChannelTourScope.Uploads -> "Tour: Uploads"
                        is ChannelTourScope.Playlist -> "Tour: ${activePlaylistTitle ?: "Playlist"}"
                    },
                    tourSelected = activeScope is ChannelTourScope.Playlist,
                    onOpenTourPicker = { showTourPicker = true },
                )

                if (showTourPicker) {
                    ChannelTourScopeDialog(
                        playlistsState = playlistsState,
                        activeScope = activeScope,
                        onSelectUploads = {
                            vm.clearArtistTourPreference(key)
                            showTourPicker = false
                        },
                        onSelectPlaylist = { pl ->
                            vm.setArtistTourPreference(
                                artistKey = key,
                                tourName = encodeChannelScopePreference(ChannelTourScope.Playlist(pl.id)),
                                year = null,
                            )
                            showTourPicker = false
                        },
                        onRetryPlaylists = {
                            forcePlaylistsRefresh = true
                            playlistsAttempt++
                        },
                        onDismiss = { showTourPicker = false },
                    )
                }

                PrimaryTabRow(selectedTabIndex = selectedTab.ordinal) {
                    Tab(
                        selected = selectedTab == ChannelTab.UPLOADS,
                        onClick = { selectedTab = ChannelTab.UPLOADS },
                        text = { Text("Uploads (${uploadsScope.size})") },
                        modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_TAB_UPLOADS),
                    )
                    Tab(
                        selected = selectedTab == ChannelTab.PLAYLISTS,
                        onClick = { selectedTab = ChannelTab.PLAYLISTS },
                        text = { Text("Playlists") },
                        modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS),
                    )
                }

                when (selectedTab) {
                    ChannelTab.UPLOADS -> {
                        val displayed = remember(uploadsScope, oldestFirst) {
                            if (oldestFirst) uploadsScope else uploadsScope.asReversed()
                        }
                        LazyColumn(Modifier.fillMaxSize()) {
                            item(key = "order-toggle") {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 16.dp, vertical = 8.dp),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        if (oldestFirst) "Oldest first" else "Newest first",
                                        fontSize = 13.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    FilterChip(
                                        selected = !oldestFirst,
                                        onClick = { oldestFirst = !oldestFirst },
                                        label = { Text(if (oldestFirst) "Show newest first" else "Show oldest first") },
                                        modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_ORDER_TOGGLE),
                                    )
                                }
                            }
                            if (displayed.isEmpty()) {
                                item(key = "empty-uploads") {
                                    Text(
                                        "No uploads found.",
                                        fontSize = 14.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.padding(16.dp),
                                    )
                                }
                            } else {
                                items(displayed, key = { it.videoId }) { video ->
                                    ChannelVideoRow(
                                        video = video,
                                        listened = "youtube:${video.videoId}" in finishedKeys,
                                        onClick = {
                                            nav.navigate(
                                                youtubeRoute(
                                                    videoId = video.videoId,
                                                    title = video.title,
                                                    thumbUrl = youtubeThumbUrl(video.videoId),
                                                    artistName = s.info.name,
                                                    artistId = s.info.channelId,
                                                )
                                            )
                                        },
                                    )
                                }
                            }
                        }
                    }
                    ChannelTab.PLAYLISTS -> {
                        val picked = selectedPlaylist
                        if (picked == null) {
                            when (val ps = playlistsState) {
                                PlaylistsLoadUi.Loading -> Loading()
                                is PlaylistsLoadUi.Error -> ChannelErrorBlock(
                                    message = ps.message,
                                    onRetry = {
                                        forcePlaylistsRefresh = true
                                        playlistsAttempt++
                                    },
                                )
                                is PlaylistsLoadUi.Ready -> {
                                    if (ps.playlists.isEmpty()) {
                                        Text(
                                            "No playlists found.",
                                            fontSize = 14.sp,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.padding(16.dp),
                                        )
                                    } else {
                                        LazyColumn(Modifier.fillMaxSize()) {
                                            items(ps.playlists, key = { it.id }) { pl ->
                                                ChannelPlaylistRow(
                                                    playlist = pl,
                                                    onClick = { selectedPlaylist = pl },
                                                )
                                                HorizontalDivider(
                                                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f),
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        } else {
                            ChannelPlaylistDetail(
                                playlist = picked,
                                channel = s.info,
                                state = playlistVideosState,
                                finishedKeys = finishedKeys,
                                onBack = { selectedPlaylist = null },
                                onRetry = {
                                    forcePlaylistVideosRefresh = true
                                    playlistVideosAttempt++
                                },
                                onPlayAll = {
                                    nav.navigate(externalRoute(ExternalSourceRef.YouTube(YouTubeRef.Playlist(picked.id))))
                                },
                                onVideoClick = { video ->
                                    nav.navigate(
                                        youtubeRoute(
                                            videoId = video.videoId,
                                            title = video.title,
                                            thumbUrl = youtubeThumbUrl(video.videoId),
                                            artistName = s.info.name,
                                            artistId = s.info.channelId,
                                        )
                                    )
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ChannelBanner(
    info: ChannelInfo,
    heard: Int,
    total: Int,
    isFollowed: Boolean,
    onToggleFollow: () -> Unit,
    tourLabel: String,
    tourSelected: Boolean,
    onOpenTourPicker: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AsyncImage(
                model = info.avatarUrl,
                contentDescription = info.name,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surfaceVariant),
            )
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    info.name,
                    fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    "$heard of $total heard",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_HEARD),
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FilterChip(
                selected = isFollowed,
                onClick = onToggleFollow,
                label = { Text(if (isFollowed) "Following" else "Follow") },
                modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_FOLLOW),
            )
            FilterChip(
                selected = tourSelected,
                onClick = onOpenTourPicker,
                label = { Text(tourLabel, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_TOUR_CHIP),
            )
        }
    }
}

@Composable
private fun ChannelTourScopeDialog(
    playlistsState: PlaylistsLoadUi,
    activeScope: ChannelTourScope,
    onSelectUploads: () -> Unit,
    onSelectPlaylist: (ChannelPlaylist) -> Unit,
    onRetryPlaylists: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_TOUR_PICKER),
        title = { Text("Tour scope") },
        text = {
            LazyColumn(modifier = Modifier.fillMaxWidth()) {
                item(key = "uploads") {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(onClick = onSelectUploads)
                            .padding(vertical = 10.dp)
                            .testTag(A11yTags.YOUTUBE_CHANNEL_TOUR_OPTION_UPLOADS),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "Uploads (oldest first)",
                            fontWeight = if (activeScope is ChannelTourScope.Uploads) FontWeight.Bold else FontWeight.Normal,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
                when (playlistsState) {
                    PlaylistsLoadUi.Loading -> item(key = "loading") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 10.dp),
                            horizontalArrangement = Arrangement.Center,
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(20.dp))
                        }
                    }
                    is PlaylistsLoadUi.Error -> item(key = "error") {
                        ChannelErrorBlock(message = playlistsState.message, onRetry = onRetryPlaylists)
                    }
                    is PlaylistsLoadUi.Ready -> {
                        items(playlistsState.playlists, key = { it.id }) { pl ->
                            val selected = (activeScope as? ChannelTourScope.Playlist)?.playlistId == pl.id
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable { onSelectPlaylist(pl) }
                                    .padding(vertical = 10.dp)
                                    .testTag(A11yTags.youtubeChannelTourOption(pl.id)),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    pl.title,
                                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("Close")
            }
        },
    )
}

@Composable
private fun ChannelErrorBlock(
    message: String,
    onRetry: () -> Unit,
) {
    Column(Modifier.padding(16.dp)) {
        Text(
            message,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_ERROR),
        )
        TextButton(
            onClick = onRetry,
            modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_RETRY),
        ) {
            Text("Retry")
        }
    }
}

@Composable
private fun ChannelVideoRow(
    video: ChannelVideo,
    listened: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp)
            .testTag(A11yTags.youtubeChannelVideoRow(video.videoId)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        AsyncImage(
            model = youtubeThumbUrl(video.videoId),
            contentDescription = video.title,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .width(112.dp)
                .height(63.dp)
                .clip(RoundedCornerShape(6.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant),
        )
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                video.title,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            video.publishedAtMs?.takeIf { it > 0 }?.let { ms ->
                Text(
                    relativeTime(ms),
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (listened) {
            Spacer(Modifier.width(8.dp))
            Icon(
                Icons.Default.CheckCircle,
                contentDescription = "Listened",
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier
                    .size(20.dp)
                    .testTag(A11yTags.youtubeChannelVideoHeard(video.videoId)),
            )
        }
    }
}

@Composable
private fun ChannelPlaylistRow(
    playlist: ChannelPlaylist,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .testTag(A11yTags.youtubeChannelPlaylistRow(playlist.id)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                playlist.title,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (playlist.count > 0) {
                Text(
                    "${playlist.count} ${plural(playlist.count, "video")}",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun ChannelPlaylistDetail(
    playlist: ChannelPlaylist,
    channel: ChannelInfo,
    state: PlaylistVideosUi,
    finishedKeys: Set<String>,
    onBack: () -> Unit,
    onRetry: () -> Unit,
    onPlayAll: () -> Unit,
    onVideoClick: (ChannelVideo) -> Unit,
) {
    Column(Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to playlists")
            }
            Text(
                playlist.title,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Button(
                onClick = onPlayAll,
                modifier = Modifier.testTag(A11yTags.YOUTUBE_CHANNEL_PLAYLIST_PLAY),
            ) {
                Text("Play")
            }
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f))
        when (state) {
            PlaylistVideosUi.Loading -> Loading()
            is PlaylistVideosUi.Error -> ChannelErrorBlock(message = state.message, onRetry = onRetry)
            is PlaylistVideosUi.Ready -> {
                if (state.videos.isEmpty()) {
                    Text(
                        "No videos in this playlist.",
                        fontSize = 14.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(16.dp),
                    )
                } else {
                    LazyColumn(Modifier.fillMaxSize()) {
                        items(state.videos, key = { "${it.position}:${it.videoId}" }) { video ->
                            ChannelVideoRow(
                                video = video,
                                listened = "youtube:${video.videoId}" in finishedKeys,
                                onClick = { onVideoClick(video) },
                            )
                        }
                    }
                }
            }
        }
    }
}

internal fun youtubeThumbUrl(videoId: String): String = "https://i.ytimg.com/vi/$videoId/hqdefault.jpg"
